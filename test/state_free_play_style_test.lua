-- scripts/crocus/test/state_free_play_style_test.lua
-- Phase 1 / Task 1.8: Free play_style direct-note path + flush on transition.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function set_param(s, id, value)
  return state.dispatch(s, { type = 'SET_PARAM', id = id, value = value }, undo.createUndoRing(32)).state
end

function T.test_free_root_press_plays_single_note()
  local s = state.createInitialState()
  s = set_param(s, 'play_style', 2)   -- Free
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(#r.state.sounding_notes, 1, 'Free should play single note')
end

function T.test_free_no_bass()
  local s = state.createInitialState()
  s = set_param(s, 'play_style', 2)
  s = set_param(s, 'bass_enabled', 1)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.bass_note, nil, 'Free should not produce bass note')
end

function T.test_play_style_change_flushes_perf()
  -- Simple → Free transition with chord sounding: all notes should clear.
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0)
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'play_style', value = 2 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, 0, 'play_style change should flush sounding')
  assert_eq.eq(#r.state.active_root_stack, 0)
  assert_eq.eq(next(r.state.ext_note_map), nil)
end

function T.test_free_release_drops_specific_note()
  local s = state.createInitialState()
  s = set_param(s, 'play_style', 2)
  -- Press C
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  -- Press E
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, 2)
  -- Release C → leaves just E
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, 1)
end

return T
