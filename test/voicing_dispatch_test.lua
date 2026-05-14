-- scripts/crocus/test/voicing_dispatch_test.lua
-- Phase 2 / Task 2.2: voicing.compute_voiced_notes dispatches based on
-- state.params.voicing_source. Both branches must return a table of MIDI ints.

local assert_eq = require('assert_eq')
local voicing = require('voicing')
local state_mod = require('state')
local T = {}

function T.test_crocus_source_dispatches()
  local s = state_mod.createInitialState()
  s.params.voicing_source = 0
  local notes = voicing.compute_voiced_notes(s)
  assert_eq.truthy(type(notes) == 'table', 'should return a table')
  assert_eq.truthy(#notes > 0, 'should return at least one note')
end

function T.test_orchid_source_dispatches()
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.voicing_dial = 20   -- valid Orchid range (0..60)
  local notes = voicing.compute_voiced_notes(s)
  assert_eq.truthy(type(notes) == 'table', 'should return a table')
  assert_eq.truthy(#notes > 0, 'should return at least one note')
end

function T.test_legacy_voiceChord_alias_routes_to_dispatcher()
  -- voiceChord() must alias to compute_voiced_notes so any straggler caller
  -- gets the same behavior.
  local s = state_mod.createInitialState()
  s.params.voicing_source = 0
  local a = voicing.voiceChord(s)
  local b = voicing.compute_voiced_notes(s)
  assert_eq.eq(a, b, 'voiceChord legacy alias should match compute_voiced_notes')
end

function T.test_crocus_specific_function_still_exists()
  -- Direct access to the Crocus pipeline must still work (audit/test affordance).
  assert_eq.truthy(type(voicing.voiceChordCrocus) == 'function',
    'voiceChordCrocus must still be callable')
end

return T
