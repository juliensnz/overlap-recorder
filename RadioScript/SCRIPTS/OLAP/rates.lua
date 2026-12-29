-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link: reads the quad's rates, read only (nothing is written).
--
--   1. MSP_STATUS_EX: the active rate profile (byte 15), every RATES_INTERVAL.
--   2. MSP_RC_TUNING: that profile's rates, when the profile changed, or every
--      TUNING_INTERVAL (an edit in the Configurator or the OSD menu).
-- A request goes out only when the name has nothing to write (name.lua's
-- texts come first), one at a time, sent again after RATES_RETRY.
--
-- The rates as `ratesLine` (link.lua) sends them: the CLI values, in the
-- order `R <profile> <type> <roll rc srate expo> <pitch ...> <yaw ...>
-- <thr_mid> <thr_expo> <limit type> <limit %>`. Profile 1..6, as the
-- Configurator numbers them; type 0 Betaflight, 1 Raceflight, 2 KISS,
-- 3 Actual, 4 Quick.

local M = {}

M.MSP_RC_TUNING = 111
M.MSP_STATUS_EX = 150

function M.new(cfg, msp, P)
  return {
    cfg = cfg, msp = msp, P = P,
    phase = M.MSP_STATUS_EX,
    awaiting = nil, reqT = -1e9, nextT = -1e9, tuningT = -1e9,
    profile = nil,   -- active profile, 1..6
    readProfile = nil,
    values = nil,    -- { profile, type, 9 axis values, thr_mid, thr_expo, limit type, limit % }
    unsupported = false,
  }
end

-- The link came back: the FC may be another quad, read again.
function M.reset(Rt)
  Rt.phase, Rt.awaiting, Rt.nextT, Rt.tuningT = M.MSP_STATUS_EX, nil, -1e9, -1e9
  Rt.profile, Rt.readProfile = nil, nil
end

local function u8(b, i) return b[i] or 0 end

-- MSP_RC_TUNING (Betaflight 4.2+, API 1.43+: 23 bytes or more).
local function parseTuning(Rt, b, n)
  if n < 23 then
    Rt.unsupported = true
    return
  end
  Rt.unsupported = false
  Rt.values = {
    Rt.readProfile, u8(b, 23),
    u8(b, 1), u8(b, 3), u8(b, 2),       -- roll: rc rate, srate, expo
    u8(b, 13), u8(b, 4), u8(b, 14),     -- pitch
    u8(b, 12), u8(b, 5), u8(b, 11),     -- yaw
    u8(b, 7), u8(b, 8),                 -- thr_mid, thr_expo
    u8(b, 15), u8(b, 16),               -- throttle_limit_type, throttle_limit_percent
  }
end

-- A full reply (msp.pollReply): cmd, err, its bytes and length.
function M.onReply(Rt, cmd, err, b, n, t)
  if cmd ~= Rt.awaiting then return end
  Rt.awaiting = nil
  if err then Rt.nextT = t + Rt.cfg.RATES_INTERVAL; return end
  if cmd == M.MSP_STATUS_EX then
    if n < 15 then Rt.nextT = t + Rt.cfg.RATES_INTERVAL; return end
    local p = u8(b, 15) + 1
    Rt.profile = p
    if p ~= Rt.readProfile or t - Rt.tuningT >= Rt.cfg.TUNING_INTERVAL then
      Rt.phase, Rt.nextT = M.MSP_RC_TUNING, t
    else
      Rt.nextT = t + Rt.cfg.RATES_INTERVAL
    end
  elseif cmd == M.MSP_RC_TUNING then
    Rt.readProfile = Rt.profile
    parseTuning(Rt, b, n)
    Rt.tuningT = t
    Rt.phase, Rt.nextT = M.MSP_STATUS_EX, t + Rt.cfg.RATES_INTERVAL
  end
end

-- canSend: the RF link is up, the quad answered MSP and the name is idle.
function M.tick(Rt, t, canSend)
  if not canSend or Rt.msp.busy(Rt.P) then return end
  if Rt.awaiting ~= nil and t - Rt.reqT < Rt.cfg.RATES_RETRY then return end
  if Rt.awaiting == nil and t < Rt.nextT then return end
  Rt.msp.read(Rt.P, Rt.phase)
  Rt.awaiting, Rt.reqT = Rt.phase, t
end

return M
