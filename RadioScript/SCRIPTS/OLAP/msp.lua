-- SPDX-License-Identifier: GPL-3.0-or-later
-- OverLap radio link: MSP over CRSF.
--
-- Ported from betaflight-tx-lua-scripts (GPL-3.0,
-- https://github.com/betaflight/betaflight-tx-lua-scripts, commit 872aa79):
-- src/SCRIPTS/BF/MSP/common.lua (MSP v1 chunking) and MSP/crsf.lua (the CRSF
-- transport), with the CRSF buffer sizes from protocols.lua. Changes: one
-- module with its state in a table instead of globals, the push/pop
-- functions passed in (so tests can fake the flight controller), and no
-- `table` library use (EdgeTX B&W radios don't have it).

local M = {}

M.MSP_NAME     = 10
M.MSP_SET_NAME = 11

local MSP_VERSION   = 0x20     -- bit32.lshift(1, 5)
local MSP_STARTFLAG = 0x10     -- bit32.lshift(1, 4)

local CRSF_ADDRESS_BETAFLIGHT        = 0xC8
local CRSF_ADDRESS_RADIO_TRANSMITTER = 0xEA
local CRSF_FRAMETYPE_MSP_REQ         = 0x7A
local CRSF_FRAMETYPE_MSP_RESP        = 0x7B
local CRSF_FRAMETYPE_MSP_WRITE       = 0x7C

local MAX_TX = 8               -- protocols.lua crsf.maxTxBufferSize
local MAX_RX = 58              -- protocols.lua crsf.maxRxBufferSize

local band, bxor, btest, rshift = bit32.band, bit32.bxor, bit32.btest, bit32.rshift

-- push(cmd, payload) sends a CRSF frame; push() with no arguments tells
-- whether the module can take one. pop() returns cmd, data or nil.
function M.new(push, pop)
  return {
    push = push, pop = pop, cmd = 0,
    seq = 0, remoteSeq = 0,
    txBuf = {}, txLen = 0, txIdx = 1, txCRC = 0,
    rxBuf = {}, rxLen = 0, rxError = false, rxSize = 0, rxCRC = 0, rxReq = 0,
    started = false, lastReq = 0,
    sent = 0, popped = 0, replies = 0,   -- counters for diagnostics
  }
end

local function send(P, payload, n)
  local out = { CRSF_ADDRESS_BETAFLIGHT, CRSF_ADDRESS_RADIO_TRANSMITTER }
  for i = 1, n do out[i + 2] = payload[i] end
  P.sent = P.sent + 1
  return P.push(P.cmd, out)
end

-- common.lua mspProcessTxQ: send the next chunk. True while more remain.
function M.processTxQ(P)
  if P.txLen == 0 then return false end
  if not P.push() then return true end
  local payload = {}
  payload[1] = P.seq + MSP_VERSION
  P.seq = band(P.seq + 1, 0x0F)
  if P.txIdx == 1 then payload[1] = payload[1] + MSP_STARTFLAG end
  local i = 2
  while i <= MAX_TX and P.txIdx <= P.txLen do
    payload[i] = P.txBuf[P.txIdx]
    P.txIdx = P.txIdx + 1
    P.txCRC = bxor(P.txCRC, payload[i])
    i = i + 1
  end
  if i <= MAX_TX then
    payload[i] = P.txCRC
    send(P, payload, i)
    P.txLen, P.txIdx, P.txCRC = 0, 1, 0
    return false
  end
  send(P, payload, i - 1)
  return true
end

function M.busy(P) return P.txLen ~= 0 end

-- common.lua mspSendRequest. payload: a string of bytes.
local function sendRequest(P, cmd, payload)
  if P.txLen ~= 0 or not cmd then return nil end
  local n = #payload
  P.txBuf[1] = n
  P.txBuf[2] = band(cmd, 0xFF)
  for i = 1, n do P.txBuf[i + 2] = string.byte(payload, i) end
  P.txLen = n + 2
  P.lastReq = cmd
  return M.processTxQ(P)
end

-- crsf.lua protocol.mspRead / protocol.mspWrite
function M.read(P, cmd)
  P.cmd = CRSF_FRAMETYPE_MSP_REQ
  return sendRequest(P, cmd, "")
end

function M.write(P, cmd, payload)
  P.cmd = CRSF_FRAMETYPE_MSP_WRITE
  return sendRequest(P, cmd, payload)
end

-- common.lua mspReceivedReply. data: the CRSF frame body, the MSP payload
-- starts at data[3] (crsf.lua mspPoll strips the two addresses).
local function receivedReply(P, data)
  local function at(i) return data[i + 2] end
  local idx = 1
  local status = at(idx)
  if status == nil then return nil end
  local version = rshift(band(status, 0x60), 5)
  local start = btest(status, 0x10)
  local seq = band(status, 0x0F)
  idx = idx + 1
  if start then
    P.rxLen = 0
    P.rxError = btest(status, 0x80)
    P.rxSize = at(idx) or 0
    P.rxReq = P.lastReq
    idx = idx + 1
    if version == 1 then
      P.rxReq = at(idx)
      idx = idx + 1
    end
    P.rxCRC = bxor(P.rxSize, P.rxReq or 0)
    if P.rxReq == P.lastReq then P.started = true end
  elseif not P.started then
    return nil
  elseif band(P.remoteSeq + 1, 0x0F) ~= seq then
    P.started = false
    return nil
  end
  while idx <= MAX_RX and P.rxLen < P.rxSize do
    local v = at(idx)
    if v == nil then P.started = false; return nil end
    P.rxLen = P.rxLen + 1
    P.rxBuf[P.rxLen] = v
    P.rxCRC = bxor(P.rxCRC, v)
    idx = idx + 1
  end
  if idx > MAX_RX then
    P.remoteSeq = seq
    return false
  end
  P.started = false
  if P.rxCRC ~= at(idx) and version == 0 then return nil end
  return true
end

-- common.lua mspPollReply + crsf.lua mspPoll. Returns cmd, error once a full
-- reply arrived (its bytes in P.rxBuf[1..P.rxLen]), nil otherwise. Reads a
-- few frames per call so a busy link can't stall the script.
function M.pollReply(P)
  for _ = 1, 8 do
    local cmd, data = P.pop()
    if cmd == nil then return nil end
    P.popped = P.popped + 1
    if cmd == CRSF_FRAMETYPE_MSP_RESP then P.replies = P.replies + 1 end
    if cmd == CRSF_FRAMETYPE_MSP_RESP and data[1] == CRSF_ADDRESS_RADIO_TRANSMITTER
        and data[2] == CRSF_ADDRESS_BETAFLIGHT and receivedReply(P, data) then
      P.lastReq = 0
      return P.rxReq, P.rxError
    end
  end
  return nil
end

function M.replyString(P)
  local s = ""
  for i = 1, P.rxLen do s = s .. string.char(P.rxBuf[i]) end
  return s
end

return M
