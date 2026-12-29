-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link: the EdgeTX telemetry script. It only loads the modules
-- in /SCRIPTS/OLAP/ (see radio.lua) and hands EdgeTX's calls to them.
-- EdgeTX limits telemetry script names to 6 characters.

local DIR = "/SCRIPTS/OLAP/"
local radio

local function load(file)
  local chunk, err = loadScript(DIR .. file)
  if not chunk then error(file .. ": " .. tostring(err), 0) end
  local m = chunk()
  collectgarbage()
  return m
end

local function init()
  radio = load("radio.lua")
  radio.init(load)
end

-- EdgeTX calls background() periodically and run() while the screen is shown;
-- radio.tick() does its work once per 10 ms tick whichever calls it.
local function background()
  radio.tick()
end

local function run(event)
  radio.tick()
  radio.draw()
  return 0
end

return { init = init, background = background, run = run }
