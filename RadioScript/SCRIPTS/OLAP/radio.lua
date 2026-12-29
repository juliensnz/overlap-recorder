-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link, radio side: reads the computer's lines from the USB
-- serial port (link.lua), shows the wanted text on the OSD (name.lua over
-- msp.lua), reads the quad's rates (rates.lua) and streams the sticks back. Loaded by SCRIPTS/TELEMETRY/olap.lua.
--
-- Needs SYS > Hardware > USB-VCP = LUA, and the radio plugged in as
-- "USB Serial (VCP)".

local R = {}
local cfg, link, msp, name, rates
local host, N, Rt
local src = {}             -- input name -> EdgeTX field id
local lastFind, lastTick, lastStick, linkWas = -1e9, -1, -1e9, false
local reported, confirmed = nil, nil
local ratesSent = nil       -- the last rates line sent

local INPUTS = { "ROLL", "PITCH", "YAW", "THROTTLE", "AUX", "FLIGHT_MODE" }

local function findSources()
  for i = 1, #INPUTS do
    local key = INPUTS[i]
    if not src[key] then
      local names = cfg[key]
      for j = 1, #names do
        local info = getFieldInfo(names[j])
        if info then src[key] = info.id; break end
      end
    end
  end
  R.sticksFound = src.ROLL and src.PITCH and src.YAW and src.THROTTLE and true or false
end

local function get(key)
  local id = src[key]
  if id == nil then return 0 end
  return getValue(id)
end

-- Betaflight's FM sensor text ends with "*" while disarmed, "!" in failsafe
-- and "?" when arming is blocked.
local function isArmed(fm)
  if type(fm) ~= "string" or #fm == 0 then return nil end
  local last = string.sub(fm, -1)
  return last ~= "*" and last ~= "!" and last ~= "?"
end

local function write(s)
  if serialWrite then serialWrite(s) end
end

-- names.txt: two lines, the quad's own name and the last text we showed.
local store = {}
function store.load()
  local f = io.open(cfg.NAMES_FILE, "r")
  if not f then return nil, nil end
  local s = io.read(f, 40) or ""
  io.close(f)
  local own, last = string.match(s, "^([^\n]*)\n([^\n]*)")
  if own == "" then own = nil end
  if last == "" then last = nil end
  return own, last
end
function store.save(own, last)
  local f = io.open(cfg.NAMES_FILE, "w")
  if not f then return end
  io.write(f, (own or "") .. "\n" .. (last or "") .. "\n")
  io.close(f)
end

-- Tell the computer about name state changes and confirmed texts.
local function report()
  local state = N.state
  if state == "OK" then state = "OK " .. (N.own or "") end
  if state == "FAIL" then
    -- frames sent to the quad, frames received, of which MSP replies
    state = string.format("FAIL sent=%d got=%d msp=%d", N.P.sent, N.P.popped, N.P.replies)
  end
  if state ~= reported then
    write("N " .. state .. "\n")
    reported = state
  end
  if N.pending == nil and N.shown ~= nil and N.shown ~= confirmed and N.state ~= "READING" then
    confirmed = N.shown
    if N.shown == N.own then write("A\n") else write("A " .. N.shown .. "\n") end
  end
  if Rt and (Rt.values or Rt.unsupported) then
    local line = link.ratesLine(not Rt.unsupported and Rt.values or nil)
    if line ~= ratesSent then
      write(line)
      ratesSent = line
    end
  end
end

function R.tick()
  local now = getTime()
  if now == lastTick then return end
  lastTick = now
  local t = now / 100

  if t - lastFind >= 2 and not (R.sticksFound and src.AUX and src.FLIGHT_MODE) then
    findSources()
    lastFind = t
  end

  R.linkUp = getRSSI() > 0
  if N and R.linkUp and not linkWas then
    name.reset(N)
    confirmed = nil
    if Rt then rates.reset(Rt) end
  end
  linkWas = R.linkUp
  R.armed = nil
  if R.linkUp and src.FLIGHT_MODE then R.armed = isArmed(getValue(src.FLIGHT_MODE)) end

  if serialRead then
    for _ = 1, 8 do
      local s = serialRead(64)
      if s == nil or s == "" then break end
      link.feed(host, s, t)
    end
  end
  local hostWas = R.hostUp
  R.hostUp = link.hostUp(host, t, cfg.HOST_TIMEOUT)
  if R.hostUp and not hostWas then
    reported, confirmed, ratesSent = nil, nil, nil   -- a new host: tell it the state again
  end

  -- half a tick of slack: t moves in 10 ms steps and float sums drift
  if cfg.STICKS and t - lastStick >= cfg.STICK_INTERVAL - 0.005 then
    lastStick = t
    write(link.stickLine(now, get("ROLL"), get("PITCH"), get("YAW"), get("THROTTLE"),
      get("AUX"), R.armed, R.linkUp))
  end

  if N then
    msp.processTxQ(N.P)
    local cmd, err = msp.pollReply(N.P)
    if cmd ~= nil then
      name.onReply(N, cmd, err)
      if Rt then rates.onReply(Rt, cmd, err, N.P.rxBuf, N.P.rxLen, t) end
    end
    local want = link.desired(host, t, cfg.HOST_TIMEOUT)
    name.tick(N, t, want, R.linkUp)
    if Rt then rates.tick(Rt, t, R.linkUp and name.idle(N, want)) end
    report()
  end
end

-- The 128x64 screen.
function R.draw()
  local F = SMLSIZE
  lcd.clear()
  lcd.drawFilledRectangle(0, 0, LCD_W, 9)
  lcd.drawText(1, 1, "OVERLAP", F + INVERS)
  local status = "NO LINK"
  if R.linkUp then
    status = (R.armed == true and "ARMED") or (R.armed == false and "DISARMED") or "LINK"
  end
  lcd.drawText(LCD_W - 1, 1, status, F + INVERS + RIGHT)
  lcd.drawText(0, 12, "USB", F)
  lcd.drawText(30, 12, R.hostUp and "CONNECTED" or "NO HOST", F)
  lcd.drawText(0, 22, "MSP", F)
  lcd.drawText(30, 22, N and N.state or "OFF", F)
  if N then
    lcd.drawText(LCD_W - 1, 22, N.P.sent .. "/" .. N.P.popped .. "/" .. N.P.replies, F + RIGHT)
  end
  lcd.drawText(0, 32, "NAME", F)
  lcd.drawText(30, 32, (N and N.own) or "-", F)
  lcd.drawText(0, 44, "OSD", F)
  lcd.drawText(30, 42, (N and N.shown) or "-", MIDSIZE)
  if not R.sticksFound then lcd.drawText(0, 56, "STICKS NOT FOUND", F) end
end

-- load(file) returns the module in /SCRIPTS/OLAP/<file>.
function R.init(load)
  cfg = load("config.lua")
  link = load("link.lua")
  host = link.new()
  if cfg.OSD and crossfireTelemetryPush and crossfireTelemetryPop then
    msp = load("msp.lua")
    name = load("name.lua")
    N = name.new(cfg, msp, msp.new(crossfireTelemetryPush, crossfireTelemetryPop), store)
    if cfg.RATES then
      rates = load("rates.lua")
      Rt = rates.new(cfg, msp, N.P)
    end
  end
  findSources()
end

return R
