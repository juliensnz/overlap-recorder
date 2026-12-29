-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link settings. Edit on the SD card, then restart the script
-- (switch models or power-cycle the radio).
return {
  -- Sticks to the computer ------------------------------------------------
  STICKS          = true,             -- false: don't send stick lines
  STICK_INTERVAL  = 0.02,             -- s between stick lines (50 Hz, or the script's own pace)
  -- Each input is a list of EdgeTX source names; the first that exists wins.
  -- The channel outputs in AETR order, as in USB Joystick mode (the stick
  -- sources "ail" and "rud" come out swapped on some radios, the Pocket among them).
  ROLL            = { "ch1" },
  PITCH           = { "ch2" },
  YAW             = { "ch4" },
  THROTTLE        = { "ch3" },
  AUX             = { "ch5" },        -- sent as is, usually the arm switch
  FLIGHT_MODE     = { "FM" },         -- Betaflight's flight mode sensor (armed state)

  -- Text on the OSD (Betaflight craft name) -------------------------------
  OSD             = true,             -- false: never send MSP to the quad
  HOST_TIMEOUT    = 5,                -- s of silence from the computer before the name comes back
  WRITE_INTERVAL  = 0.5,              -- s between two name writes, at least
  WRITE_RETRY     = 1.5,              -- s before an unconfirmed write is sent again
  READ_RETRY      = 1.0,              -- s between attempts to read the quad's name
  READ_GIVEUP     = 15,               -- attempts before giving up
  FALLBACK_NAME   = "",               -- name to restore if it couldn't be read ("" = none)
  WRITE_WITHOUT_NAME = false,         -- show texts even when the name couldn't be read

  NAMES_FILE      = "/SCRIPTS/OLAP/names.txt",  -- the quad's name + our last text

  -- The quad's rates, read only (Betaflight 4.2+) ---------------------------
  RATES           = true,             -- false: don't read the rates
  RATES_INTERVAL  = 2,                -- s between two reads of the active rate profile
  TUNING_INTERVAL = 10,               -- s between two reads of the same profile's rates
  RATES_RETRY     = 1.5,              -- s before an unanswered read is sent again
}
