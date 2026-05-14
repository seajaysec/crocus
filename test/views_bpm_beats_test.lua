-- scripts/crocus/test/views_bpm_beats_test.lua
-- Phase 5 / Task 5.7 (P5, 2026-05-11): BPM+Beats dedicated screen.
--
-- Spec §5.3 BPM+Beats screen:
--   E2: bpm (40..240)
--   E3: cycle drum pattern_id (1..N from beats roster)
--   K2 short: toggle beats_running
--   K3 long: cycle time_sig (4/4 → 3/4 → 6/8) — new param time_sig
--
-- Layout (mirrors bass.lua's layout(state) → render_lines pattern):
--   y=8   'BPM' (small label)
--   y=24  large BPM value ('120')
--   y=40  time signature + pattern name ('4/4 ▸ 4-on-floor')
--   y=52  beats_running indicator ('beats ON' / 'beats off')

local assert_eq = require('assert_eq')
local bpm_view = require('bpm_beats')

local T = {}

function T.test_render_lines_default()
  local state = {
    params = { bpm = 120, pattern_id = 1, time_sig = 0 },
    beats_running = 0,
  }
  local lines = bpm_view.render_lines(state)
  assert_eq.eq(lines[1], 'BPM')
  assert_eq.eq(lines[2], '120')
  -- Line 3: time_sig + pattern. Default time_sig=0=4/4, pattern_id=1='4-on-floor'.
  assert_eq.truthy(lines[3]:find('4/4', 1, true), 'shows 4/4')
  assert_eq.truthy(lines[3]:find('4-on-floor', 1, true), 'shows pattern name')
  assert_eq.eq(lines[4], 'beats off')
end

function T.test_render_lines_bpm_value()
  local lines = bpm_view.render_lines({
    params = { bpm = 95, pattern_id = 1, time_sig = 0 },
  })
  assert_eq.eq(lines[2], '95')
end

function T.test_render_lines_time_sig_3_4()
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 1, time_sig = 1 },
  })
  assert_eq.truthy(lines[3]:find('3/4', 1, true))
end

function T.test_render_lines_time_sig_6_8()
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 1, time_sig = 2 },
  })
  assert_eq.truthy(lines[3]:find('6/8', 1, true))
end

function T.test_render_lines_pattern_id()
  -- pattern_id=2 → BEATS[2] = 'rock'.
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 2, time_sig = 0 },
  })
  assert_eq.truthy(lines[3]:find('rock', 1, true))
end

function T.test_render_lines_beats_running_on()
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 1, time_sig = 0 },
    beats_running = 1,
  })
  assert_eq.eq(lines[4], 'beats ON')
end

function T.test_render_lines_beats_running_off()
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 1, time_sig = 0 },
    beats_running = 0,
  })
  assert_eq.eq(lines[4], 'beats off')
end

function T.test_render_lines_defensive_missing_params()
  local lines = bpm_view.render_lines({})
  assert_eq.eq(lines[1], 'BPM')
  -- bpm default = 120 per param_spec; view falls back to 120 when missing.
  assert_eq.eq(lines[2], '120')
  assert_eq.truthy(lines[3]:find('4/4', 1, true), 'default time_sig=0=4/4')
  assert_eq.eq(lines[4], 'beats off', 'defaults to off when no running flag')
end

function T.test_render_lines_unknown_pattern_id_safe()
  -- pattern_id 99 falls outside the BEATS array — view should not crash.
  local lines = bpm_view.render_lines({
    params = { bpm = 120, pattern_id = 99, time_sig = 0 },
  })
  -- Some placeholder label is acceptable; just assert non-empty and stable.
  assert_eq.truthy(#lines[3] > 0)
end

-- ─── Encoder routing for BPM+Beats view ──────────────────────────────

function T.test_encoder_routing_bpm_view_e2_bpm()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 6)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'bpm')
  assert_eq.eq(out.delta, 1)
end

function T.test_encoder_routing_bpm_view_e3_pattern_id()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -1 }, 6)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'pattern_id')
  assert_eq.eq(out.delta, -1)
end

function T.test_encoder_routing_bpm_view_binding_diagnostic()
  local er = require('encoder_routing')
  assert_eq.eq(er.binding(2, 6), 'bpm')
  assert_eq.eq(er.binding(3, 6), 'pattern_id')
end

return T
