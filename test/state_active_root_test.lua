-- scripts/crocus/test/state_active_root_test.lua
-- Phase 1 / Task 1.3: active_root_stack wired into state.lua reducer.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function dispatch(s, action, ring)
  ring = ring or undo.createUndoRing(32)
  return state.dispatch(s, action, ring)
end

function T.test_initial_state_has_empty_stack()
  local s = state.createInitialState()
  assert_eq.eq(s.active_root_stack, {})
  assert_eq.eq(s.ext_note_map, {})
end

function T.test_root_pad_press_strict_simple_no_chord_type_held_no_audio()
  -- play_style=0 (Simple), hold_mode=1 (strict, default), no chord-type pad
  -- held → root press adds to stack but does NOT sound.
  local s = state.createInitialState()
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(#r.state.active_root_stack, 1)
  assert_eq.eq(#r.state.sounding_notes, 0)
end

function T.test_root_pad_press_strict_simple_with_chord_type_held_triggers()
  local s = state.createInitialState()
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 })   -- maj
  r = dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'expected sounding notes after root press')
  assert_eq.eq(#r.state.active_root_stack, 1)
  assert_eq.eq(r.state.active_root_stack[1].pc, 0)
end

function T.test_root_pad_press_latch_replaces_not_stacks()
  -- hold_mode=0 (latch): stack carries a single entry (replacement).
  local s = state.createInitialState()
  local r = dispatch(s, { type = 'SET_PARAM', id = 'hold_mode', value = 0 })
  r = dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)   -- C
  r = dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)   -- E
  assert_eq.eq(#r.state.active_root_stack, 1)
  assert_eq.eq(r.state.active_root_stack[1].pc, 4)   -- only E remains
end

return T
