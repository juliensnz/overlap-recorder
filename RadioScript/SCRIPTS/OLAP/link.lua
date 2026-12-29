-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link: the USB serial protocol with the computer. Pure Lua (no
-- EdgeTX calls), so radio/tests/run.lua runs it on a desktop Lua.
--
-- One ASCII line per message, "\n" terminated. See radio/README.md.
--   Computer -> radio:
--     O <text>   show <text> on the OSD (craft name; uppercased, max 16 chars)
--     O          restore the original craft name
--     P          ping (keeps the text shown; see cfg.HOST_TIMEOUT)
--   Radio -> computer:
--     S <t> <roll> <pitch> <yaw> <thr> <aux> <armed> <link>
--                sticks: t in 10 ms ticks, sticks and aux -1024..1024,
--                armed 1 / 0 / -1 (unknown), link 1 / 0
--     N <state> [name]   MSP state: READING, OK <original name>, FAIL
--     A <text>   the FC acknowledged showing <text> ("A" alone: restored)
--     R <profile> <type> <roll rc srate expo> <pitch ...> <yaw ...> <thr_mid>
--       <thr_expo> <limit type> <limit %>   the quad's active rate profile
--                (1..6) and its rates as the CLI stores them
--     R OLD      the quad's Betaflight is too old to read its rates (< 4.2)

local M = {}

M.MAX = 16               -- Betaflight craft name length
local BUF_MAX = 128      -- a line longer than this is garbage: drop it

local sub, find, byte, char, upper = string.sub, string.find, string.byte, string.char, string.upper

function M.new()
  return { buf = "", text = nil, lastHostT = -1e9, lines = 0, bad = 0 }
end

-- Uppercase, printable ASCII only, trimmed, at most MAX characters.
function M.clean(s)
  s = upper(s)
  local out = ""
  for i = 1, #s do
    local c = byte(s, i)
    if c >= 32 and c <= 126 then out = out .. char(c) end
  end
  out = string.match(out, "^%s*(.-)%s*$")
  return sub(out, 1, M.MAX)
end

function M.line(H, line, t)
  if sub(line, -1) == "\r" then line = sub(line, 1, -2) end
  local cmd = sub(line, 1, 1)
  if cmd == "O" and (#line == 1 or sub(line, 2, 2) == " ") then
    local text = M.clean(sub(line, 3))
    if text == "" then text = nil end
    H.text = text
  elseif cmd == "P" and #line == 1 then
    -- ping: only refreshes lastHostT
  else
    H.bad = H.bad + 1
    return
  end
  H.lines = H.lines + 1
  H.lastHostT = t
end

-- Feed bytes read from the port (any chunking). t: seconds.
function M.feed(H, s, t)
  if not s or s == "" then return end
  local buf = H.buf .. s
  while true do
    local i = find(buf, "\n", 1, true)
    if not i then break end
    M.line(H, sub(buf, 1, i - 1), t)
    buf = sub(buf, i + 1)
  end
  if #buf > BUF_MAX then buf = ""; H.bad = H.bad + 1 end
  H.buf = buf
end

function M.hostUp(H, t, timeout)
  return t - H.lastHostT <= timeout
end

-- Text the OSD should show now, or nil to restore the original name. The text
-- goes away when the computer stops talking, so a closed app or unplugged
-- cable never leaves a stale lap time on the pilot's screen.
function M.desired(H, t, timeout)
  if not M.hostUp(H, t, timeout) then return nil end
  return H.text
end

local floor = math.floor
local function int(v) return floor((v or 0) + 0.5) end

function M.stickLine(tick, r, p, y, thr, aux, armed, link)
  local a = -1
  if armed == true then a = 1 elseif armed == false then a = 0 end
  return string.format("S %d %d %d %d %d %d %d %d\n", int(tick), int(r), int(p), int(y),
    int(thr), int(aux), a, link and 1 or 0)
end

-- values: rates.lua's list, nil when the rates are unsupported.
function M.ratesLine(values)
  if values == nil then return "R OLD\n" end
  local s = "R"
  for i = 1, #values do s = s .. " " .. int(values[i]) end
  return s .. "\n"
end

return M
