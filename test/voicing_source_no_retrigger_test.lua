-- scripts/crocus/test/voicing_source_no_retrigger_test.lua
-- Phase 2 / Task 2.5: voicing_source change does NOT retrigger mid-chord
-- (spec §11 ramification — switching voicing sources mid-performance should
-- NOT cause a voicing leap on the currently-sounding notes).
--
-- The general SET_PARAM contract is "no auto-recompute" (only GRID_KEY_DOWN
-- and ENCODER_DELTA recompute). voicing_source switch falls through that
-- default — no special-case needed. This test pins the behavior so a future
-- recompute-on-SET_PARAM widening doesn't silently break the ramification.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

function T.test_voicing_source_change_does_not_revoice_sounding_notes()
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  -- Sound a chord: press a root pad + a chord-type pad to trigger.
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'expected sounding notes after trigger')
  local before = {}
  for i, n in ipairs(r.state.sounding_notes) do before[i] = n end
  -- Now flip voicing_source. Sounding notes must NOT change.
  r = state.dispatch(r.state, { type = 'SET_PARAM', id = 'voicing_source', value = 1 }, r.undoRing)
  assert_eq.eq(r.state.sounding_notes, before,
    'sounding_notes should NOT change on voicing_source switch')
  assert_eq.eq(r.state.params.voicing_source, 1, 'param itself should update')
end

function T.test_voicing_source_change_with_no_chord_no_revoicing()
  -- Empty chord (no sounding notes) — switching source should still no-op
  -- on sounding_notes (already empty) and not crash.
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_source', value = 1 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.sounding_notes, {}, 'no sounding notes; no recompute')
  assert_eq.eq(r.state.params.voicing_source, 1, 'param itself should update')
end

return T
