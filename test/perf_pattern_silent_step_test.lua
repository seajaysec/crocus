-- scripts/crocus/test/perf_pattern_silent_step_test.lua
-- Audit Item 20 (2026-05-11): Pattern silent-step note-off contract
-- (Orchid §9.6 fire_pattern_step).
--
-- Spec: silent step releases the previously-held note (audible rest
-- between plays=true steps). The previous "sustain across silent steps"
-- behavior diverged from Orchid and is now corrected.

local assert_eq = require('assert_eq')
local Dispatcher = require('dispatcher')

local T = {}

local function mk_player()
  local calls = {}
  local player = {
    note_on  = function(self, midi, vel)
      calls[#calls + 1] = { kind = 'on', midi = midi, vel = vel }
    end,
    note_off = function(self, midi)
      calls[#calls + 1] = { kind = 'off', midi = midi }
    end,
  }
  return player, calls
end

local function mk_ctx(player) return { player = player, voice_stack = {} } end

local function mk_state(sounding_notes, pattern_id_perf)
  return {
    params = {
      perf_mode       = 7,        -- PATTERN (post-S3 enum: STRUM_2OCT/ARP_2OCT inserted)
      pattern_id_perf = pattern_id_perf or 1,  -- 8th pulse (plays even steps)
    },
    sounding_notes = sounding_notes,
    active_root_stack = {
      { pc = 0, octave_offset = 0, velocity = 100 },
    },
  }
end

local function new_dispatcher()
  return Dispatcher.new({
    clock_run    = function(fn) fn(); return 1 end,
    clock_cancel = function() end,
    clock_sleep  = function() end,
  })
end

-- ─── Silent step releases held note ──────────────────────────────────

function T.test_silent_step_clears_pattern_held_midi()
  -- Pattern 1 plays step 0, silent on step 1. After tick 0 + tick 1, the
  -- dispatcher's _pattern_held_midi must be nil (released).
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state({ 60, 64, 67 })

  d:on_tick(s, ctx, 0)  -- plays: note_on 60
  assert_eq.eq(d._pattern_held_midi, 60, 'after plays tick, held is set')

  d:on_tick(s, ctx, 1)  -- silent: must release per Orchid §9.6
  assert_eq.eq(d._pattern_held_midi, nil,
    'silent step must release held note; got '..tostring(d._pattern_held_midi))
end

function T.test_silent_step_emits_note_off_for_held_note()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state({ 60, 64, 67 })

  d:on_tick(s, ctx, 0)  -- plays: note_on 60
  d:on_tick(s, ctx, 1)  -- silent: note_off 60

  assert_eq.eq(#calls, 2, 'expected 2 calls (on at tick0, off at tick1)')
  assert_eq.eq(calls[1].kind, 'on');  assert_eq.eq(calls[1].midi, 60)
  assert_eq.eq(calls[2].kind, 'off'); assert_eq.eq(calls[2].midi, 60)
end

function T.test_silent_step_with_no_held_note_is_noop()
  -- If no note was held before a silent step (e.g. first tick happens to
  -- land on a silent step), the silent-step release branch must be a no-op
  -- (no spurious note_off, no error).
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state({ 60, 64, 67 })

  -- Tick 1 is silent in pattern 1; nothing held yet.
  d:on_tick(s, ctx, 1)
  assert_eq.eq(#calls, 0, 'no calls expected for silent step with nothing held')
  assert_eq.eq(d._pattern_held_midi, nil)
end

function T.test_consecutive_silent_steps_only_release_once()
  -- Stinger pattern (P11) plays only step 0; steps 1..15 are all silent.
  -- The first silent step after a plays releases. Subsequent silent steps
  -- have nothing to release — must be no-op.
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state({ 60, 64, 67 }, 11)   -- stinger

  d:on_tick(s, ctx, 0)  -- plays: on 60
  d:on_tick(s, ctx, 1)  -- silent: off 60
  d:on_tick(s, ctx, 2)  -- silent: noop
  d:on_tick(s, ctx, 3)  -- silent: noop

  -- Only 2 calls expected (on at 0, off at 1).
  assert_eq.eq(#calls, 2)
  assert_eq.eq(calls[1].kind, 'on')
  assert_eq.eq(calls[2].kind, 'off')
end

return T
