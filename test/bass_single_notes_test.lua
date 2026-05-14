-- scripts/crocus/test/bass_single_notes_test.lua
-- Phase 3 / Task 3.3 (P3, 2026-05-11): Single Notes bare-root path.
--
-- When bass_mode=2 (Single Notes), bass_enabled=1, no chord-type pad held,
-- and play_style != Free: a root press emits bass only (no chord engine).
-- Release clears the bass (strict mode).

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function set_param(s, id, value)
  return state.dispatch(s, { type = 'SET_PARAM', id = id, value = value }, undo.createUndoRing(32)).state
end

function T.test_single_notes_bare_root_emits_bass_no_chord()
  -- Strict + Simple + no chord-type held + Single Notes → bass only.
  local s = state.createInitialState()
  s.params.bass_mode = 2     -- Single Notes
  s.params.bass_enabled = 1
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.sounding_notes, 0, 'Single Notes bare-root: chord engine silent')
  assert_eq.truthy(r.state.bass_note ~= nil, 'Single Notes bare-root: bass note emitted')
end

function T.test_single_notes_bare_root_bass_pitch_matches_played_pad()
  -- Pad x=3 (cell.value=0 → pc=0, C); octave=3; bass = 0 + 36 = 36.
  local s = state.createInitialState()
  s.params.bass_mode = 2
  s.params.bass_enabled = 1
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.bass_note, 0 + 12 * (s.params.octave or 3))
end

function T.test_single_notes_bare_root_release_clears_bass()
  -- Strict mode + bare-root + Single Notes → release pops stack → bass cleared.
  local s = state.createInitialState()
  s.params.bass_mode = 2
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  assert_eq.truthy(r.state.bass_note ~= nil)
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.bass_note, nil, 'release should clear bass in strict mode')
end

function T.test_single_notes_with_chord_type_held_plays_full_chord_and_bass()
  -- When chord-type held, Single Notes behaves like Chords Only: chord + bass.
  local s = state.createInitialState()
  s.params.bass_mode = 2
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)   -- maj
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'Single Notes + chord-type held: chord plays')
  assert_eq.truthy(r.state.bass_note ~= nil, 'Single Notes + chord-type held: bass plays')
end

function T.test_single_notes_free_still_has_no_bass()
  -- Free play_style + Single Notes: spec §1.4 says Free has no bass regardless.
  local s = state.createInitialState()
  s = set_param(s, 'play_style', 2)   -- Free
  s.params.bass_mode = 2               -- Single Notes
  s.params.bass_enabled = 1
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.bass_note, nil, 'Free + Single Notes still has no bass')
  assert_eq.eq(#r.state.sounding_notes, 1, 'Free still plays its direct-note')
end

-- Audit Item 11 (2026-05-11): latch + Single Notes + bare-root same-pad
-- re-press toggles bass off (spec §1.1 "same-root re-press stops").

function T.test_latch_single_notes_same_pad_repress_clears_bass()
  -- Setup: latch mode, Single Notes, bass enabled. First press emits bass;
  -- second press of the SAME pad should clear bass (toggle off).
  local s = state.createInitialState()
  s.params.hold_mode = 0          -- latch
  s.params.bass_mode = 2          -- Single Notes
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)

  -- First press at x=3, y=7 (C root). Bass should be emitted.
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  assert_eq.truthy(r.state.bass_note ~= nil, 'first press emits bass')
  local bass1 = r.state.bass_note

  -- Release (latch persists across release).
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.bass_note, bass1, 'latch persists bass after release')

  -- Same-pad re-press: bass should toggle OFF per latch contract.
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.bass_note, nil,
    'latch + Single Notes + same-pad re-press should clear bass')
end

function T.test_latch_single_notes_different_pad_replaces_bass()
  -- Latch + Single Notes: pressing a DIFFERENT pad should REPLACE bass,
  -- not toggle off. (Same as the existing latch "replace single entry" behavior.)
  local s = state.createInitialState()
  s.params.hold_mode = 0
  s.params.bass_mode = 2
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)

  -- Press C (x=3, y=7).
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  local bass1 = r.state.bass_note
  assert_eq.truthy(bass1 ~= nil)
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)

  -- Press D (x=5, y=7, cell.value=2 → D).
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 5, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(r.state.bass_note ~= nil, 'different-pad press still emits bass')
  assert_eq.truthy(r.state.bass_note ~= bass1, 'different-pad press changes bass pitch')
end

function T.test_strict_single_notes_same_pad_repress_is_still_release_on_lift()
  -- Strict mode (hold_mode=1) preserves the existing release-on-lift behavior:
  -- press → bass on, release → bass off, press again → bass on (NOT toggle-off).
  local s = state.createInitialState()
  s.params.hold_mode = 1
  s.params.bass_mode = 2
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)

  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  assert_eq.truthy(r.state.bass_note ~= nil)
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.bass_note, nil, 'strict: release clears bass')
  -- Same-pad re-press: bass should fire AGAIN (strict has no toggle behavior).
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(r.state.bass_note ~= nil,
    'strict mode: same-pad re-press should re-emit bass')
end

function T.test_single_notes_disabled_does_nothing_bare_root()
  -- bass_enabled=0 + Single Notes bare-root: no chord, no bass.
  local s = state.createInitialState()
  s.params.bass_mode = 2
  s.params.bass_enabled = 0
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.sounding_notes, 0)
  assert_eq.eq(r.state.bass_note, nil)
end

return T
