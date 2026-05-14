-- scripts/crocus/test/views_options_test.lua
-- Phase 6 / Task 6.7 (P6, 2026-05-11): Options dedicated view.
--
-- Spec §5.3 Options:
--   "Linear list view; E2 scrolls cursor; E3 adjusts selected entry's value;
--    K2 confirms selection (where applicable); K3 long: perf_lock."
--   Entries: play_style, hold_mode, extension_addition, voicing_source,
--            voicing_mode, bass_mode, diatonic_hint, diagnostic_display,
--            modal_auto_dismiss_sec, Reset to defaults.
--
-- The view defines M.ENTRIES (10 entries) and pure helpers M.render_lines /
-- M.current_param_id / M.current_action. State.options_cursor is the
-- cursor index (1..10). Custom-dispatch actions OPTIONS_E2_DELTA /
-- OPTIONS_E3_DELTA flow through the kernel reducer.

local assert_eq = require('assert_eq')
local options = require('options')

local T = {}

-- ─── ENTRIES static surface ─────────────────────────────────────────────

function T.test_entries_count_is_15()
  -- 2026-05-13 fix: added key_mode toggle to Options (was hidden behind
  -- Quick-Key gesture only). Total now 14 param entries + 1 action row = 15.
  assert_eq.eq(options.ENTRY_COUNT, 15,
    'spec §5.3 + scale ext + quantization + key_mode: 14 param entries + 1 action row')
end

function T.test_entries_first_is_play_style()
  assert_eq.eq(options.ENTRIES[1].param_id, 'play_style')
end

function T.test_entries_last_is_reset_action()
  assert_eq.eq(options.ENTRIES[15].action, 'RESET_TO_DEFAULTS')
  assert_eq.eq(options.ENTRIES[15].param_id, nil,
    'action rows have no param_id')
end

function T.test_scale_block_entries_in_order()
  -- 2026-05-13: scale block lives at entries 4-7: key_mode, key_root,
  -- key_quality, scale_mode.
  assert_eq.eq(options.ENTRIES[4].param_id, 'key_mode')
  assert_eq.eq(options.ENTRIES[5].param_id, 'key_root_pc')
  assert_eq.eq(options.ENTRIES[6].param_id, 'key_quality')
  assert_eq.eq(options.ENTRIES[7].param_id, 'scale_mode')
end

function T.test_entries_has_scale_mode()
  local found_at = nil
  for i, e in ipairs(options.ENTRIES) do
    if e.param_id == 'scale_mode' then found_at = i end
  end
  assert_eq.truthy(found_at, 'scale_mode entry present')
end

function T.test_render_lines_scale_mode_natural()
  -- Major Natural: scale_mode=0 → "Natural". 2026-05-13: scale_mode now at
  -- entry 6 (after play_style/hold_mode/extension_addition/key_root/key_quality).
  local lines = options.render_lines({
    params = { key_quality = 0, scale_mode = 0 },
    options_cursor = 7,
  })
  -- VISIBLE_ROWS=6, cursor=6 → window [1..6], scale_mode at row 7 (Options
  -- header + 6 entries = row index 7).
  assert_eq.truthy(lines[7]:find('Natural', 1, true) ~= nil,
    'scale_mode=0 Major shows "Natural", got: ' .. (lines[7] or '<nil>'))
end

function T.test_render_lines_scale_mode_lydian_under_major()
  local lines = options.render_lines({
    params = { key_quality = 0, scale_mode = 1 },
    options_cursor = 7,
  })
  assert_eq.truthy(lines[7]:find('Lydian', 1, true) ~= nil,
    'scale_mode=1 under Major shows "Lydian", got: ' .. (lines[7] or '<nil>'))
end

function T.test_render_lines_scale_mode_dorian_under_minor()
  local lines = options.render_lines({
    params = { key_quality = 1, scale_mode = 1 },
    options_cursor = 7,
  })
  assert_eq.truthy(lines[7]:find('Dorian', 1, true) ~= nil,
    'scale_mode=1 under Minor shows "Dorian", got: ' .. (lines[7] or '<nil>'))
end

function T.test_render_lines_scale_mode_melodic_under_minor()
  local lines = options.render_lines({
    params = { key_quality = 1, scale_mode = 5 },
    options_cursor = 7,
  })
  assert_eq.truthy(lines[7]:find('Melodic', 1, true) ~= nil,
    'scale_mode=5 under Minor shows "Melodic", got: ' .. (lines[7] or '<nil>'))
end

function T.test_render_lines_scale_mode_blues_under_minor()
  -- 2026-05-13: new scale_mode=7 → "Blues" in Minor family.
  local lines = options.render_lines({
    params = { key_quality = 1, scale_mode = 7 },
    options_cursor = 7,
  })
  assert_eq.truthy(lines[7]:find('Blues', 1, true) ~= nil,
    'scale_mode=7 under Minor shows "Blues", got: ' .. (lines[7] or '<nil>'))
end

function T.test_render_lines_scale_mode_pentatonic_under_major()
  -- 2026-05-13: new scale_mode=4 → "Pentatonic" in Major family.
  local lines = options.render_lines({
    params = { key_quality = 0, scale_mode = 4 },
    options_cursor = 7,
  })
  assert_eq.truthy(lines[7]:find('Pentatonic', 1, true) ~= nil,
    'scale_mode=4 under Major shows "Pentatonic", got: ' .. (lines[7] or '<nil>'))
end

-- ─── render_lines content ──────────────────────────────────────────────

function T.test_render_lines_header_first()
  local lines = options.render_lines({
    params = {},
    options_cursor = 1,
  })
  assert_eq.eq(lines[1], 'Options', 'header is the first line')
end

function T.test_render_lines_cursor_marks_selected_row()
  local lines = options.render_lines({
    params = { play_style = 0 },
    options_cursor = 1,
  })
  -- Row 2 (first entry) should have the '> ' cursor marker.
  assert_eq.truthy(lines[2]:sub(1, 2) == '> ',
    'cursor marker on selected row, got: ' .. lines[2])
end

function T.test_render_lines_non_cursor_row_has_no_marker()
  local lines = options.render_lines({
    params = { play_style = 0 },
    options_cursor = 1,
  })
  -- Row 3 (second entry) should NOT have the cursor marker.
  assert_eq.truthy(lines[3]:sub(1, 2) == '  ',
    'non-cursor row has plain indent, got: ' .. lines[3])
end

function T.test_render_lines_play_style_value_label()
  -- play_style=0 → "Simple"; play_style=2 → "Free".
  local lines_simple = options.render_lines({
    params = { play_style = 0 },
    options_cursor = 1,
  })
  assert_eq.truthy(lines_simple[2]:find('Simple', 1, true) ~= nil,
    'play_style=0 shows "Simple", got: ' .. lines_simple[2])

  local lines_free = options.render_lines({
    params = { play_style = 2 },
    options_cursor = 1,
  })
  assert_eq.truthy(lines_free[2]:find('Free', 1, true) ~= nil,
    'play_style=2 shows "Free", got: ' .. lines_free[2])
end

function T.test_render_lines_diatonic_hint_on_off()
  -- 2026-05-13: diatonic_hint shifted to entry 11 after adding key_mode.
  local lines = options.render_lines({
    params = { diatonic_hint = 1 },
    options_cursor = 11,
  })
  assert_eq.truthy(lines[7]:find('on', 1, true) ~= nil,
    'diatonic_hint=1 shows "on", got: ' .. (lines[7] or '<nil>'))
  assert_eq.truthy(lines[7]:sub(1, 2) == '> ',
    'cursor marker on diatonic_hint row when cursor=11')
end

function T.test_current_param_id_returns_selected_entry_id()
  -- 2026-05-13: voicing_source shifted from entry 7 → 8 (after key_mode insertion).
  local s = { options_cursor = 8, params = {} }
  assert_eq.eq(options.current_param_id(s), 'voicing_source',
    'cursor on entry 8 → voicing_source')
end

function T.test_current_param_id_scale_mode_at_7()
  -- 2026-05-13: scale_mode shifted from entry 6 → 7.
  local s = { options_cursor = 7, params = {} }
  assert_eq.eq(options.current_param_id(s), 'scale_mode',
    'cursor on entry 7 → scale_mode')
end

function T.test_current_param_id_action_row_returns_nil()
  local s = { options_cursor = 15, params = {} }
  assert_eq.eq(options.current_param_id(s), nil,
    'action row (15) has no param_id')
end

function T.test_current_action_returns_reset()
  local s = { options_cursor = 15, params = {} }
  assert_eq.eq(options.current_action(s), 'RESET_TO_DEFAULTS')
end

-- ─── OPTIONS_E2_DELTA reducer (cursor scroll) ─────────────────────────

function T.test_options_e2_delta_advances_cursor()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  -- Default cursor = 1.
  assert_eq.eq(s.options_cursor, 1, 'default options_cursor = 1')
  local r = state.dispatch(s, { type = 'OPTIONS_E2_DELTA', delta = 1, max = 11 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.options_cursor, 2)
end

function T.test_options_e2_delta_clamps_at_lower_bound()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  -- Negative delta from cursor=1 should clamp to 1.
  local r = state.dispatch(s, { type = 'OPTIONS_E2_DELTA', delta = -5, max = 11 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.options_cursor, 1, 'clamp to lower bound 1')
end

function T.test_options_e2_delta_clamps_at_upper_bound()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  -- Big positive delta should clamp to action.max.
  local r = state.dispatch(s, { type = 'OPTIONS_E2_DELTA', delta = 99, max = 11 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.options_cursor, 11)
end

-- ─── OPTIONS_E3_DELTA reducer (entry-value edit) ──────────────────────

function T.test_options_e3_delta_increments_selected_param()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.params.play_style = 0
  -- Bump play_style by 1.
  local r = state.dispatch(s,
    { type = 'OPTIONS_E3_DELTA', delta = 1, param_id = 'play_style' },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.play_style, 1)
end

function T.test_options_e3_delta_clamps_to_param_range()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.params.play_style = 0
  -- Big delta should clamp to max=2.
  local r = state.dispatch(s,
    { type = 'OPTIONS_E3_DELTA', delta = 99, param_id = 'play_style' },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.play_style, 2, 'clamp to play_style.max = 2')
end

function T.test_options_e3_delta_unknown_param_is_noop()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local original_root = s.params.root
  local r = state.dispatch(s,
    { type = 'OPTIONS_E3_DELTA', delta = 1, param_id = 'no_such_param' },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.root, original_root, 'unknown param → no-op')
end

function T.test_options_e3_delta_nil_param_is_noop()
  -- Action rows (no param_id) → reducer no-ops.
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'OPTIONS_E3_DELTA', delta = 1 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state, s, 'nil param_id → state unchanged')
end

-- ─── Phase 7 (T7.4): K2-confirm on action row dispatches reset ───

function T.test_current_action_param_row_returns_nil()
  -- Cursor on a regular value row (play_style at entry 1) → no action id.
  local s = { options_cursor = 1, params = {} }
  assert_eq.eq(options.current_action(s), nil,
    'param-only rows have no action id')
end

function T.test_k2_confirm_on_reset_row_resets_via_reducer()
  -- The dispatch layer (crocus.lua) handles the K2-confirm resolution
  -- using ui_options.current_action(state). This test pins the contract
  -- the dispatch layer relies on: cursor=15 → action=RESET_TO_DEFAULTS,
  -- and the reducer applied with that action zeroes all params.
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.options_cursor = 15
  s.params.perf_mode = 3
  -- Confirm cursor is on the reset row.
  assert_eq.eq(options.current_action(s), 'RESET_TO_DEFAULTS')
  -- Simulate the dispatch layer resolving K2 → RESET_TO_DEFAULTS.
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.params.perf_mode, 0,
    'perf_mode reset to default after K2-confirm on reset row')
end

return T
