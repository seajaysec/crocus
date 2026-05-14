-- scripts/crocus/test/midi_clock_out_test.lua
-- Tier A (2026-05-13). Pure-Lua unit tests for the MIDI Clock Out module.
-- Mocks the norns globals (midi.connect, clock.run, clock.cancel,
-- clock.sync) just enough to exercise enable/disable transitions, device
-- swap, and start/stop gating.

local assert_eq = require('assert_eq')

-- ─── Mock norns globals (loaded before require'midi_clock_out') ──────

local sends = {}           -- captured raw byte streams (each entry = array)
local fake_handle = {
  send = function(self, bytes)
    -- Copy to avoid alias issues across mock reuse.
    local copy = {}
    for i, b in ipairs(bytes) do copy[i] = b end
    table.insert(sends, copy)
  end,
}

midi = midi or {}
midi.connect = function(idx)
  -- Return the same handle regardless of idx — tests only care about
  -- bytes seen, not which physical vport they came from.
  fake_handle._last_idx = idx
  return fake_handle
end

clock = clock or {}
clock.run = function(fn) return 'fake_clock_id' end
clock.cancel = function(id) end
clock.sync = function(beats) end  -- no-op; tests don't drive the loop

local mc = require('midi_clock_out')

-- ─── Test helpers ────────────────────────────────────────────────────

local function reset()
  -- Force-clean module state between tests.
  mc._device = nil
  mc._device_idx = nil
  mc._enabled = false
  mc._start_stop = true
  mc._clock_id = nil
  mc._stop_requested = false
  sends = {}
end

local function last_sent()
  return sends[#sends]
end

-- ─── Tests ───────────────────────────────────────────────────────────

local T = {}

function T.test_init_does_not_open_device()
  reset()
  mc.init()
  local s = mc._test_get_state()
  assert_eq.eq(s.device_idx, nil, 'init does not select a device')
  assert_eq.eq(s.enabled, false, 'init does not enable')
  assert_eq.eq(#sends, 0, 'init sends nothing')
end

function T.test_set_device_does_not_emit_when_disabled()
  reset()
  mc.set_device(2)
  assert_eq.eq(#sends, 0, 'no transport bytes while disabled')
  assert_eq.eq(mc._test_get_state().device_idx, 2)
end

function T.test_enable_with_device_sends_start()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  assert_eq.eq(#sends, 1, 'one byte stream sent on enable')
  assert_eq.eq(last_sent()[1], 0xFA, 'start byte 0xFA')
end

function T.test_disable_sends_stop()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.set_enabled(false)
  assert_eq.eq(#sends, 1)
  assert_eq.eq(last_sent()[1], 0xFC, 'stop byte 0xFC')
end

function T.test_enable_idempotent()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.set_enabled(true)
  assert_eq.eq(#sends, 0, 'second enable does not re-emit')
end

function T.test_start_stop_gated()
  reset()
  mc.set_device(1)
  mc.set_start_stop(false)
  mc.set_enabled(true)
  assert_eq.eq(#sends, 0, 'no 0xFA when start_stop gate off')
  mc.set_enabled(false)
  assert_eq.eq(#sends, 0, 'no 0xFC when start_stop gate off')
end

function T.test_device_swap_while_enabled()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.set_device(3)
  -- Should: stop old, swap, start new → 2 byte streams
  assert_eq.eq(#sends, 2, 'stop+start on device swap')
  assert_eq.eq(sends[1][1], 0xFC, 'stop on prior device first')
  assert_eq.eq(sends[2][1], 0xFA, 'start on new device second')
end

function T.test_cleanup_emits_stop_and_releases()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.cleanup()
  assert_eq.eq(#sends, 1)
  assert_eq.eq(last_sent()[1], 0xFC, 'cleanup emits 0xFC')
  assert_eq.eq(mc._test_get_state().enabled, false)
end

function T.test_no_device_no_send()
  reset()
  -- Enable without setting a device first; bytes have nowhere to go.
  mc.set_enabled(true)
  -- The module attempts to send 0xFA but the device handle is nil so
  -- the safe-send path swallows it without throwing.
  assert_eq.eq(#sends, 0, 'no device → no send, no crash')
end

function T.test_send_start_one_shot()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.send_start()
  assert_eq.eq(#sends, 1)
  assert_eq.eq(last_sent()[1], 0xFA)
end

function T.test_send_stop_one_shot()
  reset()
  mc.set_device(1)
  mc.set_enabled(true)
  sends = {}
  mc.send_stop()
  assert_eq.eq(#sends, 1)
  assert_eq.eq(last_sent()[1], 0xFC)
end

function T.test_one_shot_emits_blocked_when_disabled()
  reset()
  mc.set_device(1)
  mc.send_start()
  mc.send_stop()
  assert_eq.eq(#sends, 0, 'one-shot helpers no-op while disabled')
end

return T
