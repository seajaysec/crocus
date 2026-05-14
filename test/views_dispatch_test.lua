-- scripts/crocus/test/views_dispatch_test.lua
-- Phase 6 / Task 6.2 (P6, 2026-05-11): VIEW_MODE_DISPATCH reorder.
--
-- Spec §5.1 canonical E1 cycle:
--   0 Home (chord_keyboard) → 1 Geek Out → 2 Hint → 3 Perform → 4 Bass
--   → 5 Key → 6 BPM+Beats → 7 Options
--
-- This test verifies the encoder_routing.binding diagnostic returns the
-- right param id (or nil for INACTIVE views) for each view in the new
-- canonical order. Spec §5.2 drops the standalone chord-alone view (was
-- index 0); index 0 is now chord_keyboard (Home). Geek Out (1) and Options
-- (7) are read-only / custom dispatch — encoder_routing returns nil for
-- those views' encoders, per the INACTIVE sentinel.

local assert_eq = require('assert_eq')
local er = require('encoder_routing')

local T = {}

-- Home (0) = chord_keyboard. Default routing: E2=voicing_dial, E3=octave.
function T.test_view_0_home_e2_default_voicing_dial()
  assert_eq.eq(er.binding(2, 0), 'voicing_dial')
end

function T.test_view_0_home_e3_default_octave()
  assert_eq.eq(er.binding(3, 0), 'octave')
end

-- Geek Out (1): spec §5.3 "Read-only; E2/E3 inactive." binding returns nil.
function T.test_view_1_geek_out_e2_inactive()
  assert_eq.eq(er.binding(2, 1), nil,
    'Geek Out E2 inactive per spec §5.3')
end

function T.test_view_1_geek_out_e3_inactive()
  assert_eq.eq(er.binding(3, 1), nil,
    'Geek Out E3 inactive per spec §5.3')
end

-- Hint (2): default routing (cursor + inversion are UI-only state managed
-- in crocus.lua's enc() callback; the router doesn't know about them).
function T.test_view_2_hint_e2_default_voicing_dial()
  assert_eq.eq(er.binding(2, 2), 'voicing_dial')
end

function T.test_view_2_hint_e3_default_octave()
  assert_eq.eq(er.binding(3, 2), 'octave')
end

-- Perform (3): E2 → perf_mode; E3 mode-dependent (off → nil).
function T.test_view_3_perform_e2_perf_mode()
  assert_eq.eq(er.binding(2, 3), 'perf_mode')
end

function T.test_view_3_perform_e3_off_returns_nil()
  assert_eq.eq(er.binding(3, 3, 0), nil)
end

function T.test_view_3_perform_e3_strum()
  assert_eq.eq(er.binding(3, 3, 1), 'strum_speed')
end

-- Bass (4): E2 → bass_mode; E3 → bass_dial.
function T.test_view_4_bass_e2_bass_mode()
  assert_eq.eq(er.binding(2, 4), 'bass_mode')
end

function T.test_view_4_bass_e3_bass_dial()
  assert_eq.eq(er.binding(3, 4), 'bass_dial')
end

-- Key (5): E2 → key_quality; E3 → transpose.
-- Modal-scales refactor (2026-05-11): E2 binds to key_quality (was `scale`).
function T.test_view_5_key_e2_key_quality()
  assert_eq.eq(er.binding(2, 5), 'key_quality')
end

function T.test_view_5_key_e3_transpose()
  assert_eq.eq(er.binding(3, 5), 'transpose')
end

-- BPM+Beats (6): E2 → bpm; E3 → pattern_id.
function T.test_view_6_bpm_e2_bpm()
  assert_eq.eq(er.binding(2, 6), 'bpm')
end

function T.test_view_6_bpm_e3_pattern_id()
  assert_eq.eq(er.binding(3, 6), 'pattern_id')
end

-- Options (7): custom dispatch (E2 cursor, E3 entry-value-edit). binding
-- returns nil because no fixed param is bound; the route() function emits
-- OPTIONS_E2_DELTA / OPTIONS_E3_DELTA actions instead.
function T.test_view_7_options_e2_inactive_binding()
  assert_eq.eq(er.binding(2, 7), nil)
end

function T.test_view_7_options_e3_inactive_binding()
  assert_eq.eq(er.binding(3, 7), nil)
end

-- Verify route() emits the OPTIONS_* actions on view 7.
function T.test_view_7_options_route_e2_emits_options_e2_delta()
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 7)
  assert_eq.eq(out.type, 'OPTIONS_E2_DELTA')
  assert_eq.eq(out.delta, 1)
end

function T.test_view_7_options_route_e3_emits_options_e3_delta()
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -2 }, 7)
  assert_eq.eq(out.type, 'OPTIONS_E3_DELTA')
  assert_eq.eq(out.delta, -2)
end

-- Verify route() returns the ENCODER_DELTA action unchanged on Geek Out
-- (view 1) for E2/E3 — the INACTIVE sentinel means no SET_PARAM_DELTA
-- emission, so the kernel reducer's ENCODER_DELTA branch is a no-op.
function T.test_view_1_geek_out_route_e2_returns_action_unchanged()
  local input_action = { type = 'ENCODER_DELTA', encoder = 2, delta = 3 }
  local out = er.route(input_action, 1)
  -- Returned action should be the input ENCODER_DELTA, NOT a SET_PARAM_DELTA.
  assert_eq.eq(out.type, 'ENCODER_DELTA',
    'Geek Out E2 = INACTIVE → route returns input ENCODER_DELTA unchanged')
end

function T.test_view_1_geek_out_route_e3_returns_action_unchanged()
  local input_action = { type = 'ENCODER_DELTA', encoder = 3, delta = -1 }
  local out = er.route(input_action, 1)
  assert_eq.eq(out.type, 'ENCODER_DELTA')
end

return T
