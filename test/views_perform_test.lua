-- scripts/crocus/test/views_perform_test.lua
-- Phase 4 / Task 4.7 (P4, 2026-05-11): Perform dedicated screen.
-- S3 (crocus-spec-alignment.md, 2026-05-11): perf_mode enum REORDERED with
-- STRUM_2OCT (=2) and ARP_2OCT (=5) inserted after their base modes. Mode
-- mapping after S3:
--   0=off, 1=strum, 2=strum 2oct, 3=slop, 4=arp, 5=arp 2oct, 6=harp, 7=pattern.
-- Tests below were updated to use the new indices.
--
-- Asserts the perform view's pure render_lines helper produces the expected
-- text content for each perf_mode value, plus the encoder routing on
-- view_mode=3 (Perform slot in the canonical E1 cycle).

local assert_eq = require('assert_eq')
local perform = require('perform')

local T = {}

local function st(params)
  return { params = params }
end

-- ─── Label + primary value per mode ──────────────────────────────────

function T.test_render_lines_off_mode()
  local lines = perform.render_lines(st({ perf_mode = 0 }))
  assert_eq.eq(lines[1], 'PERFORM')
  assert_eq.eq(lines[2], 'off')
  assert_eq.eq(lines[3], '(no perf)')
end

function T.test_render_lines_strum_mode()
  local lines = perform.render_lines(st({ perf_mode = 1, strum_speed = 30 }))
  assert_eq.eq(lines[2], 'strum')
  assert_eq.eq(lines[3], 'strum 30 ms')
end

function T.test_render_lines_strum_mode_alternate_speed()
  local lines = perform.render_lines(st({ perf_mode = 1, strum_speed = 150 }))
  assert_eq.eq(lines[3], 'strum 150 ms')
end

function T.test_render_lines_slop_mode()
  -- post-S3: SLOP=3 (was 2 pre-S3).
  local lines = perform.render_lines(st({ perf_mode = 3, slop_amount = 0.5 }))
  assert_eq.eq(lines[2], 'slop')
  assert_eq.eq(lines[3], 'slop 50%')
end

function T.test_render_lines_slop_mode_at_zero()
  local lines = perform.render_lines(st({ perf_mode = 3, slop_amount = 0 }))
  assert_eq.eq(lines[3], 'slop 0%')
end

function T.test_render_lines_arp_mode()
  -- post-S3: ARP=4 (was 3 pre-S3).
  local lines = perform.render_lines(st({ perf_mode = 4, arp_rate = 2, arp_mode = 0 }))
  assert_eq.eq(lines[2], 'arp')
  assert_eq.eq(lines[3], 'rate 2 up')
end

function T.test_render_lines_arp_mode_labels_for_all_modes()
  for arp_mode_id, label in ipairs({ 'up', 'down', 'up-down', 'rand' }) do
    local lines = perform.render_lines(st({
      perf_mode = 4, arp_rate = 0, arp_mode = arp_mode_id - 1,
    }))
    assert_eq.eq(lines[3], 'rate 0 '..label)
  end
end

function T.test_render_lines_harp_mode()
  -- post-S3: HARP=6 (was 4 pre-S3).
  local lines = perform.render_lines(st({ perf_mode = 6, strum_speed = 60 }))
  assert_eq.eq(lines[2], 'harp')
  assert_eq.eq(lines[3], 'harp 60 ms')
end

function T.test_render_lines_pattern_mode()
  -- post-S3: PATTERN=7 (was 5 pre-S3).
  local lines = perform.render_lines(st({ perf_mode = 7, pattern_id_perf = 3 }))
  assert_eq.eq(lines[2], 'pattern')
  assert_eq.eq(lines[3], 'pattern 3')
end

function T.test_render_lines_pattern_mode_default()
  -- Defensive: missing pattern_id_perf falls back to 1.
  local lines = perform.render_lines(st({ perf_mode = 7 }))
  assert_eq.eq(lines[3], 'pattern 1')
end

-- ─── Lock indicator ──────────────────────────────────────────────────

function T.test_render_lines_lock_indicator_off()
  local lines = perform.render_lines(st({ perf_mode = 0, perf_lock = 0 }))
  assert_eq.eq(lines[4], '')
end

function T.test_render_lines_lock_indicator_on()
  local lines = perform.render_lines(st({ perf_mode = 0, perf_lock = 1 }))
  assert_eq.eq(lines[4], 'lock ON')
end

-- ─── Defensive defaults ──────────────────────────────────────────────

function T.test_render_lines_empty_state_defaults_to_off()
  local lines = perform.render_lines({})
  assert_eq.eq(lines[1], 'PERFORM')
  assert_eq.eq(lines[2], 'off')
  assert_eq.eq(lines[3], '(no perf)')
end

function T.test_render_lines_unknown_mode_returns_placeholder()
  local lines = perform.render_lines(st({ perf_mode = 99 }))
  assert_eq.eq(lines[2], '?')
  assert_eq.eq(lines[3], '?')
end

-- ─── Encoder routing: E2/E3 on Perform view ──────────────────────────

function T.test_encoder_routing_perform_view_e2_perf_mode()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 3, { perf_mode = 1 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'perf_mode')
  assert_eq.eq(out.delta, 1)
end

-- Audit Item 16 (2026-05-11): E3 on Perform view is mode-dependent per
-- design spec §5.3. Below: one test per perf_mode value.

function T.test_encoder_routing_perform_e3_off_mode_is_noop()
  -- perf_mode=0 (off): E3 should NOT emit a SET_PARAM_DELTA. The route
  -- returns the original action unchanged so state.lua's ENCODER_DELTA branch
  -- falls through without mutation.
  local er = require('encoder_routing')
  local action = { type = 'ENCODER_DELTA', encoder = 3, delta = 1 }
  local out = er.route(action, 3, { perf_mode = 0 })
  assert_eq.eq(out.type, 'ENCODER_DELTA',
    'off mode E3 should pass action through unchanged (no param edit)')
end

function T.test_encoder_routing_perform_e3_strum_mode()
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -2 }, 3,
    { perf_mode = 1 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'strum_speed')
  assert_eq.eq(out.delta, -2)
end

function T.test_encoder_routing_perform_e3_slop_mode()
  -- post-S3: SLOP=3.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 3 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'slop_amount')
end

function T.test_encoder_routing_perform_e3_arp_mode_routes_to_arp_rate()
  -- post-S3: ARP=4.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 4 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'arp_rate', 'arp mode E3 → arp_rate per spec §5.3')
end

function T.test_encoder_routing_perform_e3_harp_mode_reuses_strum_speed()
  -- post-S3: HARP=6.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 6 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'strum_speed',
    'harp mode E3 reuses strum_speed per spec §5.3')
end

function T.test_encoder_routing_perform_e3_pattern_mode()
  -- post-S3: PATTERN=7.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 7 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'pattern_id_perf')
end

function T.test_encoder_routing_perform_view_bindings_diagnostic()
  -- post-S3 enum: 0=off, 1=strum, 2=strum 2oct, 3=slop, 4=arp, 5=arp 2oct,
  --               6=harp, 7=pattern.
  local er = require('encoder_routing')
  assert_eq.eq(er.binding(2, 3), 'perf_mode')
  -- E3 binding now requires perf_mode disambiguation.
  assert_eq.eq(er.binding(3, 3, 1), 'strum_speed')        -- strum
  assert_eq.eq(er.binding(3, 3, 2), 'strum_speed')        -- strum 2oct (S3)
  assert_eq.eq(er.binding(3, 3, 3), 'slop_amount')        -- slop
  assert_eq.eq(er.binding(3, 3, 4), 'arp_rate')           -- arp
  assert_eq.eq(er.binding(3, 3, 5), 'arp_rate')           -- arp 2oct (S3)
  assert_eq.eq(er.binding(3, 3, 6), 'strum_speed')        -- harp
  assert_eq.eq(er.binding(3, 3, 7), 'pattern_id_perf')    -- pattern
  assert_eq.eq(er.binding(3, 3, 0), nil)                  -- off: no binding
end

function T.test_encoder_routing_other_views_unchanged()
  -- view_mode=0 (Home/chord_keyboard, post-Phase-6) still uses defaults;
  -- perform override doesn't leak.
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 0)
  assert_eq.eq(out.id, 'voicing_dial')
end

return T
