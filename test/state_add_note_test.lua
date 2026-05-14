-- scripts/crocus/test/state_add_note_test.lua
-- Phase 1 / Task 1.6: extension_addition Add Note path — single-note emit
-- on press, single-note drop on release.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local enm = require('ext_note_map')
local T = {}

local function press_chain(s, actions)
  local ring = undo.createUndoRing(32)
  local r = { state = s, undoRing = ring }
  for _, a in ipairs(actions) do
    r = state.dispatch(r.state, a, r.undoRing)
  end
  return r
end

local function set_param(s, id, value)
  return state.dispatch(s, { type = 'SET_PARAM', id = id, value = value }, undo.createUndoRing(32)).state
end

function T.test_add_note_emits_single_note_no_revoice()
  -- Defaults: extension_addition=0 (Add Note). Press maj + C root → chord.
  -- Then press 9 (R4 col 2, normal bit 2). Expect: one new note added;
  -- ext_note_map records the pairing.
  local s = state.createInitialState()
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },   -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },   -- C root
  })
  local before_notes = {}
  for _, n in ipairs(r.state.sounding_notes) do before_notes[#before_notes + 1] = n end
  -- Press 9 extension (R4 col 2 → x=2, y=3, normal bit 2)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 2, y = 3, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, #before_notes + 1)
  local added = enm.get(r.state.ext_note_map, 'normal', 2)
  assert_eq.truthy(added, 'ext_note_map missing entry for normal/2')
end

function T.test_add_note_release_removes_only_added_note()
  local s = state.createInitialState()
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    { type = 'GRID_KEY_DOWN', x = 2, y = 3, cols = 16, rows = 8 },   -- add 9
  })
  local with_ext = #r.state.sounding_notes
  -- Release 9
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 2, y = 3, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, with_ext - 1)
  assert_eq.eq(enm.get(r.state.ext_note_map, 'normal', 2), nil)
end

function T.test_play_chord_path_recomputes()
  -- extension_addition=1 (Play Chord). Press 9 mid-chord → recomputeChord
  -- (the chord rebuilds with the 9 woven in via voicing pipeline).
  local s = state.createInitialState()
  s = set_param(s, 'extension_addition', 1)
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
  })
  local before = #r.state.sounding_notes
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 2, y = 3, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > before, 'chord should expand with 9 on Play Chord')
  -- No ext_note_map entry on Play Chord path.
  assert_eq.eq(enm.get(r.state.ext_note_map, 'normal', 2), nil)
end

return T
