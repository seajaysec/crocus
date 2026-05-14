-- scripts/crocus/test/state_split_gesture_test.lua
-- Phase 2 / Task 2.8: split-point gesture state machine.
-- In Split mode, pair-holding voicing- (x=9,y=5) + voicing+ (x=10,y=5)
-- enters SET_SPLIT_MODE. Next root-pad press sets voicing_split_index = action.x
-- and exits the gesture.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

function T.test_pair_held_voicing_in_split_mode_enters_set_split()
  local s = state.createInitialState()
  s.params.voicing_mode = 1   -- Split mode
  local ring = undo.createUndoRing(32)
  -- Press voicing_minus (R6 col 9 → x=9, y=5)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 4, cols = 16, rows = 8 }, ring)
  assert_eq.falsy(r.state.set_split_active, 'single press does NOT enter set-split')
  -- Press voicing_plus (R6 col 10 → x=10, y=5) while minus still held
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 10, y = 4, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(r.state.set_split_active, 'pair-held in Split mode should enter set-split')
end

function T.test_pair_held_voicing_in_octave_mode_resets_dial()
  -- Existing behavior must be preserved: in Octave mode (voicing_mode=0),
  -- pair-held voicing± resets voicing_dial to default.
  -- Phase 9-fix (audit 2026-05-11): voicing_dial default raised to 20 to
  -- match Orchid spec §3 (mid-register default). Reset target tracks the
  -- spec.default value via param_spec.PARAMS.voicing_dial.default.
  local s = state.createInitialState()
  s.params.voicing_mode = 0   -- Octave
  s.params.voicing_dial = 3
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 4, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 10, y = 4, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.falsy(r.state.set_split_active, 'Octave mode does NOT enter set-split')
  assert_eq.eq(r.state.params.voicing_dial, 20, 'Octave mode pair-held resets dial to default (20 per spec §3)')
end

function T.test_next_root_press_sets_split_then_exits()
  -- With set_split_active already active, the next root press at x=11 sets
  -- voicing_split_index = 11 and clears the flag.
  local s = state.createInitialState()
  s.params.voicing_mode = 1
  s.set_split_active = true
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 11, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_split_index, 11, 'split index set from action.x')
  assert_eq.falsy(r.state.set_split_active, 'should exit set-split mode')
end

function T.test_set_split_consumed_press_does_not_trigger_audio()
  -- The gesture-consume press must NOT push to the root stack, must NOT
  -- recompute the chord, must NOT update last_root_pad_x.
  local s = state.createInitialState()
  s.params.voicing_mode = 1
  s.params.hold_mode = 0   -- latch — root press would normally trigger
  s.set_split_active = true
  local before_sounding = #s.sounding_notes
  local before_stack = #s.active_root_stack
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 11, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(#r.state.sounding_notes, before_sounding, 'no audio trigger')
  assert_eq.eq(#r.state.active_root_stack, before_stack, 'no stack push')
  assert_eq.eq(r.state.last_root_pad_x, nil, 'last_root_pad_x NOT updated by gesture press')
end

function T.test_set_split_gesture_full_flow()
  -- End-to-end: enter Split mode → pair-press voicing± → press root at x=4 →
  -- voicing_split_index = 4; subsequent normal root press triggers normally.
  local s = state.createInitialState()
  s.params.voicing_mode = 1
  local ring = undo.createUndoRing(32)
  -- 1) enter gesture
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 9, y = 4, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 10, y = 4, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(r.state.set_split_active, 'gesture entered')
  -- 2) configure split index by root press at x=4
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 4, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.params.voicing_split_index, 4, 'split index set to 4')
  assert_eq.falsy(r.state.set_split_active, 'gesture exited')
  -- 3) a normal root press now (with chord-type held) triggers as usual.
  --    (We use the latch path to keep it simple — sounding notes appear.)
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'hold_mode', value = 0 }, r.undoRing)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.last_root_pad_x, 7, 'subsequent root press updates last_root_pad_x normally')
end

-- Audit Item 9 (2026-05-11) — Design spec §2.3: 3-sec idle timeout.

function T.test_split_gesture_timeout_clears_flag()
  local s = state.createInitialState()
  s.set_split_active = true
  local r = state.dispatch(s, { type = 'SPLIT_GESTURE_TIMEOUT' }, undo.createUndoRing(32))
  assert_eq.falsy(r.state.set_split_active,
    'SPLIT_GESTURE_TIMEOUT should clear set_split_active')
end

function T.test_split_gesture_timeout_noop_when_flag_already_clear()
  -- If the flag is already false (e.g. a root press consumed it before the
  -- timeout fired), the action must be a clean no-op (no spurious side effects).
  local s = state.createInitialState()
  -- set_split_active is false by default.
  local r = state.dispatch(s, { type = 'SPLIT_GESTURE_TIMEOUT' }, undo.createUndoRing(32))
  assert_eq.falsy(r.state.set_split_active, 'no change when flag was already clear')
end

function T.test_pair_held_voicing_plus_first_in_split_mode()
  -- Press order doesn't matter: voicing_plus first, then voicing_minus while
  -- plus is held should also enter set-split.
  local s = state.createInitialState()
  s.params.voicing_mode = 1
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 10, y = 4, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 9, y = 4, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(r.state.set_split_active, 'pair-held (plus first) should enter set-split')
end

return T
