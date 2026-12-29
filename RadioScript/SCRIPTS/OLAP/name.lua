-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link: shows a text on the OSD through the Betaflight craft
-- name, and puts the quad's own name back afterwards.
--
--   1. Read the craft name (MSP_NAME) once the RF link is up: that's `own`.
--   2. Write the wanted text (MSP_SET_NAME) when it differs from what the FC
--      confirmed showing (`shown`). One write in flight at a time, spaced
--      by cfg.WRITE_INTERVAL, sent again if unconfirmed after WRITE_RETRY.
--   3. No text wanted: write `own` back.
-- Nothing is saved to the FC's EEPROM, so a reboot restores the name too.

local M = {}

-- msp: msp.lua. store: { load = fn() -> own, last; save = fn(own, last) },
-- keeps the names on the SD card so a restarted script can still restore.
function M.new(cfg, msp, P, store)
  local own, last = nil, nil
  if store then own, last = store.load() end
  return {
    cfg = cfg, msp = msp, P = P, store = store,
    savedOwn = own, savedLast = last,
    state = "READING",   -- READING, OK, FAIL
    own = nil, shown = nil,
    reads = 0, readT = -1e9,
    pending = nil, sentT = -1e9,
  }
end

-- The link came back: the FC may have rebooted, read and confirm again.
function M.reset(N)
  N.state, N.reads, N.readT = "READING", 0, -1e9
  N.shown, N.pending = nil, nil
end

local function gotName(N, s)
  if N.savedLast ~= nil and s == N.savedLast then
    -- Our own text from before a script restart: keep the saved name.
    N.own = N.own or N.savedOwn
  else
    N.own = s
    if N.store and s ~= N.savedOwn then
      N.savedOwn = s
      N.store.save(s, N.savedLast)
    end
  end
  N.shown = s
  N.state = "OK"
end

-- A full reply (msp.pollReply, polled by radio.lua for every module).
function M.onReply(N, cmd, err)
  local msp, P = N.msp, N.P
  if cmd == msp.MSP_NAME and not err and N.state == "READING" then
    gotName(N, msp.replyString(P))
  elseif cmd == msp.MSP_SET_NAME and not err and N.pending ~= nil then
    N.shown, N.pending = N.pending, nil
  end
end

-- Nothing to write now or soon: other MSP requests may go out.
function M.idle(N, want)
  if N.state ~= "OK" or N.pending ~= nil then return false end
  local target = want or N.own
  return target == nil or target == N.shown
end

local function readName(N, t)
  local cfg = N.cfg
  if t - N.readT < cfg.READ_RETRY then return end
  if N.reads >= cfg.READ_GIVEUP then
    N.state = "FAIL"
    return
  end
  N.msp.read(N.P, N.msp.MSP_NAME)
  N.reads, N.readT = N.reads + 1, t
end

-- want: text to show, or nil for the quad's own name. linkUp: RF link ok.
function M.tick(N, t, want, linkUp)
  local cfg = N.cfg
  if not linkUp or N.msp.busy(N.P) then return end

  if N.state == "READING" then
    readName(N, t)
    return
  end

  local target = want
  if target == nil then
    target = N.own
    if target == nil and cfg.FALLBACK_NAME ~= "" then target = cfg.FALLBACK_NAME end
  end
  if target == nil or (N.state == "FAIL" and want ~= nil and not cfg.WRITE_WITHOUT_NAME) then
    return
  end
  if target == N.shown and N.pending == nil then return end
  if N.pending ~= nil and t - N.sentT < cfg.WRITE_RETRY then return end
  if t - N.sentT < cfg.WRITE_INTERVAL then return end

  N.msp.write(N.P, N.msp.MSP_SET_NAME, target)
  N.pending, N.sentT = target, t
  if N.store and target ~= N.own and target ~= N.savedLast then
    N.savedLast = target
    N.store.save(N.savedOwn, target)
  end
end

return M
