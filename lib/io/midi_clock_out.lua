-- scripts/crocus/lib/io/midi_clock_out.lua
-- Tier A (crocus-spec-alignment §5, Orchid spec §5, 2026-05-13).
--
-- Sends MIDI Clock (0xF8) at 24 PPQN to a user-selected vport, plus
-- start (0xFA) / stop (0xFC) transport bytes when enable flips. Defaults
-- to OFF so external gear isn't surprised on first boot.
--
-- Module lifecycle:
--   1. M.init() — call once from script init. Allocates the vport handle
--                 but starts NO clock loop until M.set_enabled(true).
--   2. M.set_device(vport_idx)   — change the output vport (1..16). When
--                                  enabled and previous device exists,
--                                  emits 0xFC on the old device first.
--   3. M.set_enabled(on)         — flips the run-state. Emits 0xFA on
--                                  start, 0xFC on stop, spawns/cancels
--                                  the 1/24-beat clock loop.
--   4. M.set_start_stop(on)      — gates the 0xFA/0xFC bytes only; the
--                                  0xF8 pulse stream is unaffected.
--   5. M.cleanup() — called from script cleanup(). Sends 0xFC + cancels.
--
-- Live-toggle semantics: flipping `enabled` mid-run sends the appropriate
-- transport byte and starts/stops the pulse loop in one step. No need to
-- restart the whole script. The 1/24-beat cadence is synchronized to
-- norns's BPM-locked global clock (clock.sync(1/24)), so changing BPM
-- changes the wall-clock pulse rate automatically — no manual rescale.
--
-- Why a separate clock.run rather than piggybacking the master walker
-- (which runs at 1/4 = 16th-note rate): MIDI Clock is 24 PPQN = 6× the
-- master walker rate. A simple multiplier inside master_tick would skew
-- the 0xF8 emit phase against the walker's sync edge; running an
-- independent clock.sync(1/24) coroutine keeps the cadence locked to
-- the global clock natively.

local M = {}

-- ─── Module state ────────────────────────────────────────────────────
M._device = nil          -- midi.connect(vport) handle
M._device_idx = nil      -- 1..16 last set; nil if never set
M._enabled = false       -- master on/off
M._start_stop = true     -- emit 0xFA/0xFC on enable/disable
M._clock_id = nil        -- clock.run id for the 1/24 pulse loop
M._stop_requested = false -- coroutine sentinel; set by cancel + checked in loop

-- MIDI realtime bytes (Orchid spec §5 + standard MIDI 1.0).
local CLOCK_TICK = 0xF8
local START      = 0xFA
local CONTINUE   = 0xFB  -- unused; reserved for future "resume" semantic
local STOP       = 0xFC

-- ─── Internal: try-emit + safe send ──────────────────────────────────
local function send(bytes)
  if M._device == nil then return end
  -- midi handle's .send method is the universal norns API path. Wrap in
  -- pcall because a vport with no physical device behind it can throw
  -- on send — we silently swallow so a missing/unplugged device doesn't
  -- crash the script.
  pcall(function() M._device:send(bytes) end)
end

-- ─── Pulse loop ──────────────────────────────────────────────────────
-- Runs in a coroutine spawned by clock.run. clock.sync(1/24) yields
-- until the next 1/24-beat tick of the global BPM clock; on resume we
-- emit one 0xF8 and loop. The _stop_requested sentinel is the cleanest
-- exit path (clock.cancel returns immediately but the coroutine may be
-- mid-sync when cancelled, so we check after each yield).
local function pulse_loop()
  while not M._stop_requested do
    clock.sync(1/24)
    if M._stop_requested then return end
    if M._enabled then send({ CLOCK_TICK }) end
  end
end

-- ─── Public API ──────────────────────────────────────────────────────

--- Initialize. Idempotent — safe to call from init() on every script load.
function M.init()
  M._stop_requested = false
  -- Default device picker leaves M._device nil; set_device() must be
  -- called to actually emit. This avoids opening a vport behind the
  -- user's back at boot.
end

--- Change output device. Sends 0xFC on the prior device if enabled.
function M.set_device(idx)
  if idx == M._device_idx then return end
  -- Politely stop the previous device before switching.
  if M._enabled and M._start_stop and M._device ~= nil then
    send({ STOP })
  end
  M._device_idx = idx
  if idx ~= nil and idx >= 1 and idx <= 16 then
    M._device = midi.connect(idx)
  else
    M._device = nil
  end
  -- If still enabled, send 0xFA on the new device so it locks.
  if M._enabled and M._start_stop and M._device ~= nil then
    send({ START })
  end
end

--- Toggle the master enable. Spawns/cancels the pulse loop.
function M.set_enabled(on)
  on = (on == true) or (on == 1)
  if on == M._enabled then return end
  M._enabled = on
  if on then
    if M._start_stop then send({ START }) end
    M._stop_requested = false
    if clock and clock.run then
      M._clock_id = clock.run(pulse_loop)
    end
  else
    if M._start_stop then send({ STOP }) end
    M._stop_requested = true
    if M._clock_id ~= nil and clock and clock.cancel then
      clock.cancel(M._clock_id)
      M._clock_id = nil
    end
  end
end

--- Gate the 0xFA/0xFC bytes only. The pulse loop is unaffected.
function M.set_start_stop(on)
  M._start_stop = (on == true) or (on == 1)
end

--- One-shot transport emit, e.g. for a future "tap to restart" gesture.
function M.send_start() if M._enabled then send({ START }) end end
function M.send_stop()  if M._enabled then send({ STOP }) end end

--- Stop the pulse loop, send 0xFC, release vport handle. Call from cleanup().
function M.cleanup()
  if M._enabled and M._start_stop then send({ STOP }) end
  M._enabled = false
  M._stop_requested = true
  if M._clock_id ~= nil and clock and clock.cancel then
    clock.cancel(M._clock_id)
    M._clock_id = nil
  end
  M._device = nil
end

-- ─── Test seam (kernel-test only) ────────────────────────────────────
-- For unit tests: inject a fake midi.connect that records sends.
function M._test_set_device_handle(handle)
  M._device = handle
end

function M._test_get_state()
  return {
    device_idx = M._device_idx,
    enabled = M._enabled,
    start_stop = M._start_stop,
    has_clock_id = M._clock_id ~= nil,
  }
end

return M
