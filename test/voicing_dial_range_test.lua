-- scripts/crocus/test/voicing_dial_range_test.lua
-- Phase 2 / Task 2.4: voicing_dial range is source-aware.
--   * Crocus (voicing_source=0): clamps to ±4 (param_spec default).
--   * Orchid (voicing_source=1): clamps to 0..60.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

function T.test_crocus_source_clamps_dial_high_to_4()
  local s = state.createInitialState()
  s.params.voicing_source = 0
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = 99 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_dial, 4, 'Crocus high clamp is +4')
end

function T.test_crocus_source_clamps_dial_low_to_neg4()
  local s = state.createInitialState()
  s.params.voicing_source = 0
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = -99 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_dial, -4, 'Crocus low clamp is -4')
end

function T.test_orchid_source_clamps_dial_high_to_60()
  local s = state.createInitialState()
  s.params.voicing_source = 1
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = 99 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_dial, 60, 'Orchid high clamp is 60')
end

function T.test_orchid_source_clamps_dial_low_to_0()
  local s = state.createInitialState()
  s.params.voicing_source = 1
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = -10 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_dial, 0, 'Orchid low clamp is 0')
end

function T.test_orchid_source_preserves_midrange()
  local s = state.createInitialState()
  s.params.voicing_source = 1
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'voicing_dial', value = 30 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.voicing_dial, 30, 'in-range value preserved')
end

return T
