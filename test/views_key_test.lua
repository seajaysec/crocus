-- scripts/crocus/test/views_key_test.lua
-- Phase 5 / Task 5.6 (P5, 2026-05-11): Key dedicated screen.
-- Modal-scales refactor (2026-05-11): big label now shows
--   "<KeyRoot> <QualityShort> [<ModeShort>]" — e.g. "C maj", "C min dor".
--
-- Spec §5.3 Key screen:
--   E2: cycle key_quality (0=Major, 1=Minor) — was scale enum pre-refactor
--   E3: transpose (-12..+12 semitones)
--   K2 short: toggle key_mode
--   K2 long: enter Quick-Key Select mode
--   K3 long: perf_lock (consistent across screens)
--
-- The view renders:
--   y=8   'KEY' (small label)
--   y=24  "<KeyRoot> maj|min [<mode>]" (e.g. "C maj", "C maj lyd")
--   y=40  transpose readout
--   y=52  key_mode indicator ('key ON' / 'key off') OR
--         "Pick key" modal hint when quick_key.active

local assert_eq = require('assert_eq')
local key_view = require('key')

local T = {}

function T.test_render_lines_default()
  -- Defaults: key_root_pc=0 (C), key_quality=0 (Major), scale_mode=0 (Natural)
  -- → "C maj" (no mode suffix; Natural is implicit).
  local state = {
    params = { key_quality = 0, scale_mode = 0, transpose = 0, key_mode = 0, key_root_pc = 0 },
  }
  local lines = key_view.render_lines(state)
  assert_eq.eq(lines[1], 'KEY')
  assert_eq.eq(lines[2], 'C maj')
  assert_eq.eq(lines[3], 'transpose +0')
  assert_eq.eq(lines[4], 'key off')
end

function T.test_render_lines_minor_natural()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 0, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min')
  assert_eq.eq(lines[4], 'key ON')
end

function T.test_render_lines_major_lydian()
  local lines = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 1, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C maj lyd')
end

function T.test_render_lines_major_mixolydian()
  local lines = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 2, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C maj mix')
end

function T.test_render_lines_major_harmonic()
  local lines = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 3, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C maj har')
end

function T.test_render_lines_minor_dorian()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 1, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min dor')
end

function T.test_render_lines_minor_phrygian()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 2, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min phr')
end

function T.test_render_lines_minor_locrian()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 3, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min loc')
end

function T.test_render_lines_minor_harmonic()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 4, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min har')
end

function T.test_render_lines_minor_melodic()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 5, transpose = 0, key_mode = 1, key_root_pc = 0 },
  })
  assert_eq.eq(lines[2], 'C min mel')
end

function T.test_render_lines_a_major()
  local lines = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 0, transpose = 0, key_mode = 1, key_root_pc = 9 },
  })
  assert_eq.eq(lines[2], 'A maj')
end

function T.test_render_lines_f_minor_natural()
  local lines = key_view.render_lines({
    params = { key_quality = 1, scale_mode = 0, transpose = 0, key_mode = 1, key_root_pc = 5 },
  })
  assert_eq.eq(lines[2], 'F min')
end

function T.test_render_lines_transpose_signed()
  local pos = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 0, transpose = 3, key_mode = 0, key_root_pc = 0 },
  })
  assert_eq.eq(pos[3], 'transpose +3')
  local neg = key_view.render_lines({
    params = { key_quality = 0, scale_mode = 0, transpose = -5, key_mode = 0, key_root_pc = 0 },
  })
  assert_eq.eq(neg[3], 'transpose -5')
end

function T.test_render_lines_shows_pick_key_when_quick_key_active()
  -- Spec §5.4 step 2: "Show 'Pick key' modal text on current screen."
  local state = {
    params = { key_quality = 0, scale_mode = 0, transpose = 0, key_mode = 0, key_root_pc = 0 },
    quick_key = { active = true, entered_at = 0 },
  }
  local lines = key_view.render_lines(state)
  assert_eq.eq(lines[4], 'Pick key')
end

function T.test_render_lines_no_modal_when_quick_key_inactive()
  local state = {
    params = { key_quality = 0, scale_mode = 0, transpose = 0, key_mode = 1, key_root_pc = 0 },
    quick_key = { active = false, entered_at = 0 },
  }
  local lines = key_view.render_lines(state)
  assert_eq.eq(lines[4], 'key ON', 'inactive quick_key → normal key_mode line')
end

function T.test_render_lines_defensive_missing_params()
  -- Empty state should not crash; defaults to C maj / +0 / off.
  local lines = key_view.render_lines({})
  assert_eq.eq(lines[1], 'KEY')
  assert_eq.eq(lines[2], 'C maj',
    'defaults: key_quality=0 + scale_mode=0 + key_root_pc=0 → "C maj"')
  assert_eq.eq(lines[3], 'transpose +0')
  assert_eq.eq(lines[4], 'key off')
end

-- ─── Encoder routing for Key view ────────────────────────────────────

function T.test_encoder_routing_key_view_e2_key_quality()
  -- Modal-scales refactor (2026-05-11): E2 binds to key_quality.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 5)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'key_quality')
  assert_eq.eq(out.delta, 1)
end

function T.test_encoder_routing_key_view_e3_transpose()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -1 }, 5)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'transpose')
  assert_eq.eq(out.delta, -1)
end

function T.test_encoder_routing_key_view_binding_diagnostic()
  local er = require('encoder_routing')
  assert_eq.eq(er.binding(2, 5), 'key_quality')
  assert_eq.eq(er.binding(3, 5), 'transpose')
end

return T
