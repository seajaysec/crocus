-- scripts/crocus/test/perf_pattern_test.lua
-- Phase 4 / Task 4.3 (P4, 2026-05-11): Pattern perf mode in planEvents.
--
-- Asserts the Pattern branch in perf_mode.planEvents walks chord tones via
-- the beats step engine `chord_tone` source. Covers velocity scaling,
-- chord_index walk, empty-chord guard, step wrap, and silent steps.

local assert_eq = require('assert_eq')
local pm = require('perf_mode')
local patterns = require('patterns')

local T = {}

function T.test_pattern_mode_enum_exists()
  assert_eq.eq(pm.PERF_MODES.PATTERN, 7)
end

function T.test_pattern_mode_returns_empty_on_empty_chord()
  local events = pm.planEvents({}, pm.PERF_MODES.PATTERN, { pattern_id_perf = 1, key_velocity = 100, step_index = 0 })
  assert_eq.eq(#events, 0)
end

function T.test_pattern_mode_emits_event_on_play_step()
  -- P1 (8th pulse) plays on step 0.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 100, step_index = 0, chord_index = 0,
  })
  assert_eq.eq(#events, 1)
  assert_eq.eq(events[1].midi, 60)
  assert_eq.truthy(events[1].vel > 0)
  assert_eq.eq(events[1].t_offset_sec, 0)
  assert_eq.eq(events[1].dur_sec, -1)
end

function T.test_pattern_mode_silent_step_emits_no_event()
  -- P1 is silent on step 1 (only even steps play).
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 100, step_index = 1, chord_index = 0,
  })
  assert_eq.eq(#events, 0)
end

function T.test_pattern_mode_walks_chord_tones_via_chord_index()
  -- chord_index=0 → notes[1]; chord_index=1 → notes[2]; chord_index=2 → notes[3].
  local notes = { 60, 64, 67 }
  local p = { pattern_id_perf = 1, key_velocity = 100, step_index = 0 }
  p.chord_index = 0
  assert_eq.eq(pm.planEvents(notes, pm.PERF_MODES.PATTERN, p)[1].midi, 60)
  p.chord_index = 1
  assert_eq.eq(pm.planEvents(notes, pm.PERF_MODES.PATTERN, p)[1].midi, 64)
  p.chord_index = 2
  assert_eq.eq(pm.planEvents(notes, pm.PERF_MODES.PATTERN, p)[1].midi, 67)
end

function T.test_pattern_mode_chord_index_wraps_modulo_chord_size()
  -- 3-note chord; chord_index=3 wraps to notes[1].
  local notes = { 60, 64, 67 }
  local p = { pattern_id_perf = 1, key_velocity = 100, step_index = 0, chord_index = 3 }
  assert_eq.eq(pm.planEvents(notes, pm.PERF_MODES.PATTERN, p)[1].midi, 60)
end

function T.test_pattern_mode_step_index_wraps_modulo_16()
  -- step_index=16 → step 0; step_index=17 → step 1 (silent for P1).
  local notes = { 60, 64, 67 }
  local at_16 = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 100, step_index = 16, chord_index = 0,
  })
  assert_eq.eq(#at_16, 1)
  local at_17 = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 100, step_index = 17, chord_index = 0,
  })
  assert_eq.eq(#at_17, 0)
end

function T.test_pattern_mode_velocity_scales_step_x_key()
  -- velocity = (step_vel/127) * (key_velocity/127)
  -- P1 step 0 velocity is 100; key_velocity 127 → expected ≈ 100/127.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 127, step_index = 0, chord_index = 0,
  })
  local expected = (100 / 127) * (127 / 127)
  -- Allow tiny float tolerance.
  assert_eq.truthy(math.abs(events[1].vel - expected) < 1e-6,
    'velocity should be (step_vel/127)*(key_velocity/127); got '..tostring(events[1].vel))
end

function T.test_pattern_mode_velocity_halved_by_low_key_velocity()
  -- key_velocity=64 (about half) should roughly halve the resulting velocity.
  local notes = { 60, 64, 67 }
  local hi = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 127, step_index = 0, chord_index = 0,
  })
  local lo = pm.planEvents(notes, pm.PERF_MODES.PATTERN, {
    pattern_id_perf = 1, key_velocity = 64, step_index = 0, chord_index = 0,
  })
  assert_eq.truthy(lo[1].vel < hi[1].vel * 0.6, 'low key_velocity should produce lower event velocity')
end

function T.test_pattern_mode_defaults_to_pattern_1_when_id_missing()
  -- params.pattern_id_perf nil should not crash; defaults to 1.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.PATTERN, { key_velocity = 100, step_index = 0, chord_index = 0 })
  assert_eq.eq(#events, 1)
end

function T.test_pattern_mode_pattern_11_stinger_only_at_step_0()
  -- P11 plays only at step 0. Steps 1..15 silent.
  local notes = { 60, 64, 67 }
  local p = { pattern_id_perf = 11, key_velocity = 100, chord_index = 0 }
  for step = 0, 15 do
    p.step_index = step
    local events = pm.planEvents(notes, pm.PERF_MODES.PATTERN, p)
    if step == 0 then
      assert_eq.eq(#events, 1)
    else
      assert_eq.eq(#events, 0)
    end
  end
end

return T
