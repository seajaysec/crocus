-- scripts/crocus/test/state_reset_test.lua
-- Phase 7 (P7 / T7.2, 2026-05-11): RESET_TO_DEFAULTS reducer.
--
-- Spec §7.3 (Reset-to-Orchid-defaults gesture) + §8.3 (clean-break).
-- The reducer snaps every param to param_spec.createDefaultState() values
-- and clears the transient performance fields. The pre-reset state is
-- pushed onto the undo ring so K2-undo (where wired) can recover.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local param_spec = require('param_spec')

local T = {}

-- ─── Param reset ──────────────────────────────────────────────────

function T.test_reset_returns_all_params_to_defaults()
  local s = state.createInitialState()
  -- Mutate a representative spread of params.
  s.params.perf_mode = 4   -- ARP (post-S3 enum)
  s.params.bass_mode = 1   -- Unison
  s.params.scale_mode = 2  -- Mixolydian (Major) / Phrygian (Minor)
  s.params.key_quality = 1 -- Minor
  s.params.voicing_dial = 3
  s.params.octave = 5
  s.params.root = 5

  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))

  for _, id in ipairs(param_spec.PARAM_IDS) do
    local expected = param_spec.PARAMS[id].default
    assert_eq.eq(r.state.params[id], expected,
      string.format('param %s reset to default %s', id, tostring(expected)))
  end
end

function T.test_reset_stamps_schema_version_6()
  local s = state.createInitialState()
  s.params.schema_version = 99   -- defensively perturb
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.params.schema_version, 6,
    'S3 (2026-05-11): reset payload stamped at v6 (was v5)')
end

-- ─── Transient field reset ───────────────────────────────────────

function T.test_reset_clears_active_root_stack()
  local s = state.createInitialState()
  s.active_root_stack = { { pc = 5, octave_offset = 0, velocity = 100 } }
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(#r.state.active_root_stack, 0,
    'active_root_stack cleared')
end

function T.test_reset_clears_ext_note_map()
  local s = state.createInitialState()
  s.ext_note_map = { ['normal:1'] = 67 }
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  -- next() on cleared map returns nil.
  assert_eq.eq(next(r.state.ext_note_map), nil,
    'ext_note_map cleared')
end

function T.test_reset_clears_quick_key()
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 12345 }
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.quick_key, nil, 'quick_key cleared to nil')
end

function T.test_reset_clears_set_split_active()
  local s = state.createInitialState()
  s.set_split_active = true
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.set_split_active, false,
    'set_split_active cleared')
end

function T.test_reset_clears_sounding_notes()
  local s = state.createInitialState()
  s.sounding_notes = { 60, 64, 67 }
  s.chord_name = 'Cmaj'
  s.bass_note = 48
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(#r.state.sounding_notes, 0, 'sounding_notes drained')
  assert_eq.eq(r.state.chord_name, '', 'chord_name cleared')
  assert_eq.eq(r.state.bass_note, nil, 'bass_note drained (nil)')
end

function T.test_reset_clears_active_grid_keys()
  local s = state.createInitialState()
  s.active_grid_keys = { { x = 5, y = 7 }, { x = 9, y = 2 } }
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(#r.state.active_grid_keys, 0,
    'active_grid_keys cleared')
end

function T.test_reset_clears_options_cursor()
  local s = state.createInitialState()
  s.options_cursor = 11
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.options_cursor, 1, 'options_cursor returns to 1')
end

function T.test_reset_clears_hint_page()
  local s = state.createInitialState()
  s.hint_page = 4
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.hint_page, 1, 'hint_page returns to 1')
end

-- ─── Undo ring preserves pre-reset state ─────────────────────────

function T.test_reset_pushes_pre_reset_state_to_undo()
  -- Decision: reset is undo-able so a stray gesture can be recovered.
  -- The pre-reset state is seeded onto the undo ring; the post-reset
  -- state is the current cursor entry. Calling undo.undo() should
  -- return the pre-reset state.
  local s = state.createInitialState()
  s.params.perf_mode = 4   -- ARP (post-S3 enum)
  s.params.root = 5
  s.sounding_notes = { 60, 64, 67 }

  local ring = undo.createUndoRing(8)
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, ring)
  -- Undo ring should now have the pre-reset state seeded + the post-reset state pushed.
  assert_eq.truthy(undo.canUndo(r.undoRing),
    'undo available after RESET_TO_DEFAULTS')
  local u = undo.undo(r.undoRing)
  assert_eq.truthy(u.state, 'undo returns the pre-reset state')
  assert_eq.eq(u.state.params.perf_mode, 4,
    'pre-reset perf_mode = 4 (ARP) recoverable via undo')
  assert_eq.eq(u.state.params.root, 5,
    'pre-reset root = 5 recoverable via undo')
end

-- ─── Idempotent reset ────────────────────────────────────────────

function T.test_reset_on_default_state_is_no_op_param_wise()
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  -- All params match defaults already; reset returns same content.
  for _, id in ipairs(param_spec.PARAM_IDS) do
    assert_eq.eq(r.state.params[id], param_spec.PARAMS[id].default,
      string.format('idempotent reset preserves %s default', id))
  end
end

return T
