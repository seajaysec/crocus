-- scripts/crocus/test/grid_new_cells_test.lua
-- Master-row cells. Coordinates updated 2026-05-13 per user-spec reorg:
--   * R5 col 16 (x=15, y=4) → chord_hold_toggle
--   * R6 col 7  (x=6,  y=5) → voicing_mode_toggle (Octave/Split)
--   * R6 col 8  (x=7,  y=5) → key_mode_toggle     (0/1 binary)
--   * R6 col 10 (x=9,  y=5) → play_style_cycle_minus
--   * R6 col 11 (x=10, y=5) → play_style_cycle_plus  (pair-held with minus = reset)
-- (shift_stub removed; voicing±, octave±, hold_mode all moved to R5.)
--
-- play_style cycle MUST flush per-press performance state the same way
-- SET_PARAM 'play_style' does (sounding, stack, ext map, bass nil) — the
-- cycle is just a grid shortcut for the same SET_PARAM effect.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local grid_layout = require('grid_layout')
local brightness = require('brightness')
local param_spec = require('param_spec')

local T = {}

-- ─── Helper: grid_state flat shape for computeGridLEDs ─────────────
local function grid_state(opts)
  opts = opts or {}
  return {
    root              = 0,
    chord_type        = 0,
    extensions_normal = 0,
    extensions_spicy  = 0,
    key_quality       = 0,
    scale_mode        = 0,
    key_mode          = opts.key_mode or 0,
    key_root_pc       = 0,
    arp_enabled       = 0,
    bass_enabled      = 0,
    voicing_dial      = 0,
    voicing_dial_min  = -4, voicing_dial_max = 4,
    octave            = 3, octave_min = 1, octave_max = 7,
    anchor            = 0,
    diatonic_hint     = 0,
    hold_mode         = 1,
    arp_rate          = 0, arp_rate_min = 0, arp_rate_max = 8,
    arp_mode          = 0, arp_mode_min = 0, arp_mode_max = 3,
    perf_mode         = 0, perf_mode_min = 0, perf_mode_max = 7,
    bass_dial         = 0, bass_dial_min = -2, bass_dial_max = 2,
    beats_running     = 0,
    beat_div = 1, beat_div_min = 1, beat_div_max = 16,
    beats_volume = 0, beats_volume_min = 0, beats_volume_max = 1,
    beat_pattern = 1, beat_pattern_min = 1, beat_pattern_max = 1,
    bass_voice = 1, bass_voice_min = 1, bass_voice_max = 1,
    active_keys = {},
    play_style   = opts.play_style or 0,
    voicing_mode = opts.voicing_mode or 0,
  }
end

local function led_at(gs, x, y)
  local leds = grid_layout.computeGridLEDs(gs, 16, 8)
  return leds[y + 1][x + 1]
end

-- ─── LAYOUT entries (post-2026-05-13 reorg) ────────────────────────

function T.test_layout_play_style_cycle_minus_at_r6c10()
  local cell = grid_layout.gridToZone(9, 5, 16, 8)
  assert_eq.eq(cell.zone, 'play_style_cycle_minus')
end

function T.test_layout_play_style_cycle_plus_at_r6c11()
  local cell = grid_layout.gridToZone(10, 5, 16, 8)
  assert_eq.eq(cell.zone, 'play_style_cycle_plus')
end

function T.test_layout_key_mode_toggle_at_r6c16()
  -- 2026-05-13 follow-up: moved from R6 C8 to R6 C16 (right-edge toggle column).
  local cell = grid_layout.gridToZone(15, 5, 16, 8)
  assert_eq.eq(cell.zone, 'key_mode_toggle')
end

function T.test_layout_voicing_mode_toggle_at_r5c16()
  -- 2026-05-13 follow-up: moved from R6 C7 to R5 C16 (right-edge toggle column).
  local cell = grid_layout.gridToZone(15, 4, 16, 8)
  assert_eq.eq(cell.zone, 'voicing_mode_toggle')
end

function T.test_layout_chord_hold_toggle_at_r7c16()
  -- 2026-05-13 follow-up: moved from R5 C16 to R7 C16 (right-edge toggle column).
  local cell = grid_layout.gridToZone(15, 6, 16, 8)
  assert_eq.eq(cell.zone, 'chord_hold_toggle')
end

function T.test_layout_voicing_minus_at_r5c10()
  local cell = grid_layout.gridToZone(9, 4, 16, 8)
  assert_eq.eq(cell.zone, 'voicing_minus')
end

function T.test_layout_octave_plus_at_r5c14()
  local cell = grid_layout.gridToZone(13, 4, 16, 8)
  assert_eq.eq(cell.zone, 'octave_plus')
end

function T.test_layout_perf_mode_minus_at_r6c13()
  local cell = grid_layout.gridToZone(12, 5, 16, 8)
  assert_eq.eq(cell.zone, 'perf_mode_minus')
end

function T.test_layout_old_shift_stub_position_now_buffer()
  -- The pre-reorg shift_stub at (14, 5) is now empty.
  local cell = grid_layout.gridToZone(14, 5, 16, 8)
  -- BUFFER cells return a stable buffer marker — zone is 'buffer'.
  assert_eq.truthy(cell == nil or cell.zone == 'buffer',
    'old shift_stub position should now be buffer/empty, got: ' ..
    (cell and cell.zone or 'nil'))
end

-- ─── play_style cycle ± (NEW 2026-05-13) ───────────────────────────

function T.test_play_style_cycle_plus_increments_from_0_to_1()
  local s = state.createInitialState()
  s.params.play_style = 0
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.play_style, 1)
end

function T.test_play_style_cycle_plus_increments_from_1_to_2()
  local s = state.createInitialState()
  s.params.play_style = 1
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.play_style, 2)
end

function T.test_play_style_cycle_plus_wraps_from_2_to_0()
  local s = state.createInitialState()
  s.params.play_style = 2
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.play_style, 0)
end

function T.test_play_style_cycle_minus_decrements_from_2_to_1()
  local s = state.createInitialState()
  s.params.play_style = 2
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.play_style, 1)
end

function T.test_play_style_cycle_minus_wraps_from_0_to_2()
  local s = state.createInitialState()
  s.params.play_style = 0
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.play_style, 2)
end

function T.test_play_style_pair_held_resets_to_default()
  -- Pair-hold play_style cycle ± → reset to default (0 = Simple).
  local s = state.createInitialState()
  s.params.play_style = 2  -- not the default
  -- Hold the minus partner first.
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  -- play_style cycled from 2 → 1 (single press, no pair yet).
  assert_eq.eq(r.state.params.play_style, 1)
  -- Now press the plus partner with minus still held — pair_held() fires reset.
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.params.play_style, 0, 'pair-held → reset to default 0 (Simple)')
end

function T.test_play_style_cycle_flushes_sounding_chord()
  -- Same flush contract as SET_PARAM 'play_style': clear sounding_notes,
  -- chord_name, active_root_stack, ext_note_map; drain bass.
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  -- Press maj chord-type pad (R2 col 2, x=2 y=1) + C-root pad (R8 col 4, x=3 y=7).
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'chord should be sounding pre-cycle')
  -- Cycle play_style via grid (use plus).
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, 0, 'play_style cycle should flush sounding_notes')
  assert_eq.eq(r.state.chord_name, '', 'play_style cycle should clear chord_name')
  assert_eq.eq(#r.state.active_root_stack, 0, 'play_style cycle should clear active_root_stack')
  assert_eq.eq(r.state.bass_note, nil, 'play_style cycle should drain bass_note')
end

function T.test_play_style_cycle_matches_set_param_observable_behavior()
  -- Parity check: cycle via grid vs cycle via SET_PARAM should leave the
  -- same observable state (params.play_style + transient flush fields).
  local s1 = state.createInitialState()
  local s2 = state.createInitialState()
  local ring1 = undo.createUndoRing(32)
  local r1 = state.dispatch(s1, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring1)
  r1 = state.dispatch(r1.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r1.undoRing)
  local ring2 = undo.createUndoRing(32)
  local r2 = state.dispatch(s2, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring2)
  r2 = state.dispatch(r2.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r2.undoRing)
  -- Path A: SET_PARAM play_style = 1.
  r1 = state.dispatch(r1.state, { type = 'SET_PARAM', id = 'play_style', value = 1 }, r1.undoRing)
  -- Path B: grid plus cycle.
  r2 = state.dispatch(r2.state, { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, r2.undoRing)
  assert_eq.eq(r1.state.params.play_style, r2.state.params.play_style, 'play_style equal')
  assert_eq.eq(#r1.state.sounding_notes, #r2.state.sounding_notes)
  assert_eq.eq(r1.state.chord_name, r2.state.chord_name)
  assert_eq.eq(#r1.state.active_root_stack, #r2.state.active_root_stack)
  assert_eq.eq(r1.state.bass_note, r2.state.bass_note)
end

-- ─── key_mode toggle (now at R6 C8 = x=7) ──────────────────────────

function T.test_key_mode_toggle_off_to_on()
  local s = state.createInitialState()
  s.params.key_mode = 0
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 15, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_mode, 1)
end

function T.test_key_mode_toggle_on_to_off()
  local s = state.createInitialState()
  s.params.key_mode = 1
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 15, y = 5, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_mode, 0)
end

function T.test_key_mode_toggle_does_not_retrigger_chord()
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  local sounding_before = #r.state.sounding_notes
  assert_eq.truthy(sounding_before > 0, 'chord should be sounding')
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 15, y = 5, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, sounding_before, 'key_mode toggle does NOT clear sounding')
end

-- ─── voicing_mode toggle (now at R6 C7 = x=6) ──────────────────────

function T.test_voicing_mode_toggle_octave_to_split()
  local s = state.createInitialState()
  s.params.voicing_mode = 0
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 15, y = 4, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_mode, 1)
end

function T.test_voicing_mode_toggle_split_to_octave()
  local s = state.createInitialState()
  s.params.voicing_mode = 1
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 15, y = 4, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_mode, 0)
end

function T.test_voicing_mode_toggle_does_not_retrigger_chord()
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  local sounding_before = #r.state.sounding_notes
  assert_eq.truthy(sounding_before > 0, 'chord should be sounding')
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 15, y = 4, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, sounding_before, 'voicing_mode toggle does NOT clear sounding')
end

-- ─── Brightness ────────────────────────────────────────────────────

function T.test_play_style_cycle_plus_brightness_simple_is_dim()
  local b = led_at(grid_state{ play_style = 0 }, 10, 5)
  assert_eq.eq(b, brightness.DIM)
end

function T.test_play_style_cycle_plus_brightness_advanced_is_mid_high()
  local b = led_at(grid_state{ play_style = 1 }, 10, 5)
  assert_eq.eq(b, brightness.MID_HIGH)
end

function T.test_play_style_cycle_plus_brightness_free_is_active()
  local b = led_at(grid_state{ play_style = 2 }, 10, 5)
  assert_eq.eq(b, brightness.ACTIVE)
end

function T.test_play_style_cycle_minus_brightness_matches_plus()
  -- Both halves of the pair share the same 3-tier brightness.
  local b_minus = led_at(grid_state{ play_style = 1 }, 9, 5)
  local b_plus  = led_at(grid_state{ play_style = 1 }, 10, 5)
  assert_eq.eq(b_minus, b_plus, 'minus and plus halves share brightness')
end

function T.test_key_mode_toggle_brightness_off_is_low()
  local b = led_at(grid_state{ key_mode = 0 }, 15, 5)
  assert_eq.eq(b, brightness.LOW)
end

function T.test_key_mode_toggle_brightness_on_is_active()
  local b = led_at(grid_state{ key_mode = 1 }, 15, 5)
  assert_eq.eq(b, brightness.ACTIVE)
end

function T.test_voicing_mode_toggle_brightness_octave_is_low()
  local b = led_at(grid_state{ voicing_mode = 0 }, 15, 4)
  assert_eq.eq(b, brightness.LOW)
end

function T.test_voicing_mode_toggle_brightness_split_is_active()
  local b = led_at(grid_state{ voicing_mode = 1 }, 15, 4)
  assert_eq.eq(b, brightness.ACTIVE)
end

return T
