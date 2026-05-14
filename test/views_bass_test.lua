-- scripts/crocus/test/views_bass_test.lua
-- Phase 3 / Task 3.4 (P3, 2026-05-11): Bass dedicated screen.
--
-- Asserts the bass view's pure render_lines helper produces the expected
-- text content for each value of state.params.bass_mode and bass_enabled,
-- and that bass_dial is signed.

local assert_eq = require('assert_eq')

-- The view module uses screen.* + include() at module-init time when loaded
-- via norns. For tests we stub include() (to dofile relative to lib/) and
-- screen.* (to no-op stubs) — same trick used by other view tests.
-- bass.lua doesn't use include() directly, so we only need the screen stub
-- for the draw() path; render_lines is pure.
local bass = require('bass')

local T = {}

function T.test_render_lines_chords_only()
  local state = {
    params = { bass_mode = 0, bass_dial = 0, bass_enabled = 1 },
  }
  local lines = bass.render_lines(state)
  assert_eq.eq(lines[1], 'BASS')
  assert_eq.eq(lines[2], 'Chords Only')
  assert_eq.eq(lines[3], 'octave +0')
  assert_eq.eq(lines[4], 'bass ON')
end

function T.test_render_lines_unison()
  local lines = bass.render_lines({
    params = { bass_mode = 1, bass_dial = 0, bass_enabled = 1 },
  })
  assert_eq.eq(lines[2], 'Unison')
end

function T.test_render_lines_single_notes()
  local lines = bass.render_lines({
    params = { bass_mode = 2, bass_dial = 0, bass_enabled = 1 },
  })
  assert_eq.eq(lines[2], 'Single Notes')
end

function T.test_render_lines_solo()
  local lines = bass.render_lines({
    params = { bass_mode = 3, bass_dial = 0, bass_enabled = 1 },
  })
  assert_eq.eq(lines[2], 'Solo')
end

function T.test_render_lines_bass_dial_signed()
  local pos = bass.render_lines({
    params = { bass_mode = 0, bass_dial = 2, bass_enabled = 1 },
  })
  assert_eq.eq(pos[3], 'octave +2')
  local neg = bass.render_lines({
    params = { bass_mode = 0, bass_dial = -1, bass_enabled = 1 },
  })
  assert_eq.eq(neg[3], 'octave -1')
end

function T.test_render_lines_bass_off()
  local lines = bass.render_lines({
    params = { bass_mode = 0, bass_dial = 0, bass_enabled = 0 },
  })
  assert_eq.eq(lines[4], 'bass off')
end

function T.test_render_lines_defaults_to_chords_only_when_missing()
  -- Defensive: state.params nil/empty → defaults to bass_mode=0, dial=0, enabled=1.
  local lines = bass.render_lines({})
  assert_eq.eq(lines[2], 'Chords Only')
  assert_eq.eq(lines[3], 'octave +0')
  assert_eq.eq(lines[4], 'bass ON')
end

function T.test_render_lines_unknown_mode_returns_placeholder()
  local lines = bass.render_lines({
    params = { bass_mode = 99, bass_dial = 0, bass_enabled = 1 },
  })
  assert_eq.eq(lines[2], '?')
end

-- Encoder routing: E2/E3 on Bass view → bass_mode / bass_dial.
function T.test_encoder_routing_bass_view_e2_bass_mode()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 4)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'bass_mode')
  assert_eq.eq(out.delta, 1)
end

function T.test_encoder_routing_bass_view_e3_bass_dial()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -1 }, 4)
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'bass_dial')
  assert_eq.eq(out.delta, -1)
end

function T.test_encoder_routing_non_bass_view_unchanged()
  -- view_mode=0 (Home/chord_keyboard, post-Phase-6) still uses defaults
  -- (voicing_dial / octave).
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 0)
  assert_eq.eq(out.id, 'voicing_dial')
end

function T.test_encoder_routing_bass_view_binding_diagnostic()
  local er = require('encoder_routing')
  assert_eq.eq(er.binding(2, 4), 'bass_mode')
  assert_eq.eq(er.binding(3, 4), 'bass_dial')
end

return T
