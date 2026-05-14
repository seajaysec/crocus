-- scripts/crocus/test/voicing_source_clamp_test.lua
-- Phase 2 reviewer fix (I-Important, 2026-05-11): voicing_source SET_PARAM
-- must re-clamp voicing_dial to the new source's range.
--
-- Scenario: user sets voicing_source=1 (Orchid), voicing_dial=30 (valid in
-- 0..60). User flips voicing_source=0 (Crocus, range ±4). Without re-clamp,
-- voicing_dial stays at 30 → next chord trigger hits apply_voicing stage 2
-- with v=30 → semitones=240 → MIDI clamp to 127 → silent garbage.
--
-- Fix clamps the dial value at SET_PARAM time on the source flip. No
-- recompute (preserves the T2.5 no-retrigger contract); the corrected value
-- applies on the next chord press.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

function T.test_orchid_to_crocus_clamps_dial_into_pm4()
  -- Start: Orchid source, dial=30.
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_source', value = 1 }, ring)
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'voicing_dial', value = 30 }, r.undoRing)
  assert_eq.eq(r.state.params.voicing_dial, 30, 'precondition: dial is 30 in Orchid')
  -- Flip to Crocus → dial must clamp to +4 (Crocus high bound).
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'voicing_source', value = 0 }, r.undoRing)
  assert_eq.eq(r.state.params.voicing_dial, 4, 'Crocus high clamp pulls 30 → +4')
  assert_eq.eq(r.state.params.voicing_source, 0, 'source itself updates')
end

function T.test_crocus_to_orchid_keeps_dial_if_in_range()
  -- Start: Crocus source, dial=2 (valid in both ranges).
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = 2 }, ring)
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'voicing_source', value = 1 }, r.undoRing)
  assert_eq.eq(r.state.params.voicing_dial, 2, 'dial within both ranges should not change')
end

function T.test_source_flip_does_not_retrigger()
  -- Verify the fix preserves the no-retrigger contract from T2.5.
  -- Sound a chord, capture sounding_notes, flip source — sounding must not change.
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  -- Press root pad then chord-type pad to trigger.
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'precondition: chord is sounding')
  local before_notes = {}
  for i, n in ipairs(r.state.sounding_notes) do before_notes[i] = n end
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'voicing_source', value = 1 }, r.undoRing)
  assert_eq.eq(r.state.sounding_notes, before_notes,
    'sounding_notes must NOT change on voicing_source flip (no retrigger contract)')
end

return T
