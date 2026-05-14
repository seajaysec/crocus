-- scripts/crocus/test/voicing_split_test.lua
-- Phase 2 / Tasks 2.6 + 2.7: voicing_mode Split adds +12 to chord notes when
-- the last root-pad press x-coord is greater than voicing_split_index.
-- Boundary tests: split=0 (everything shifts except x=0), split=15 (nothing shifts).

local assert_eq = require('assert_eq')
local voicing = require('voicing')
local state_mod = require('state')
local T = {}

function T.test_split_shifts_high_pad_plus12()
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1   -- Split
  s.params.voicing_split_index = 8
  s.last_root_pad_x = 10      -- right of split → should +12
  local octave_notes = voicing.compute_voiced_notes(s)
  s.last_root_pad_x = 5       -- left of split → no shift
  local normal_notes = voicing.compute_voiced_notes(s)
  -- Each note in octave_notes should be normal_notes + 12 (or clamped at 127).
  assert_eq.eq(#octave_notes, #normal_notes, 'note count must match across pad x')
  for i, n in ipairs(normal_notes) do
    local expected = n + 12
    if expected > 127 then expected = 127 end
    assert_eq.eq(octave_notes[i], expected, 'note ' .. i .. ' should be +12 in split')
  end
end

function T.test_octave_mode_no_shift()
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 0   -- Octave
  s.last_root_pad_x = 10
  local high = voicing.compute_voiced_notes(s)
  s.last_root_pad_x = 5
  local low = voicing.compute_voiced_notes(s)
  assert_eq.eq(high, low, 'Octave mode should ignore pad position')
end

function T.test_split_pad_at_split_no_shift()
  -- Boundary: pad x EQUAL to split_index does NOT shift (strict greater-than).
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 8
  s.last_root_pad_x = 8     -- equal → no shift
  local notes = voicing.compute_voiced_notes(s)
  s.params.voicing_mode = 0
  local ref = voicing.compute_voiced_notes(s)
  assert_eq.eq(notes, ref, 'pad x == split should NOT shift')
end

function T.test_split_nil_last_root_pad_x_no_shift()
  -- Defensive: nil last_root_pad_x (no root press yet) must not crash and
  -- must produce the same notes as Octave mode.
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 8
  s.last_root_pad_x = nil
  local notes = voicing.compute_voiced_notes(s)
  s.params.voicing_mode = 0
  local ref = voicing.compute_voiced_notes(s)
  assert_eq.eq(notes, ref, 'nil last_root_pad_x should behave as Octave mode')
end

-- ─── Task 2.7: boundary tests ─────────────────────────────────────

function T.test_split_at_0_shifts_pad_1_through_15()
  -- split=0 → any pad x > 0 shifts +12. pad x=0 does NOT shift.
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 0
  s.last_root_pad_x = 1   -- > 0
  local notes = s and voicing.compute_voiced_notes(s)
  s.params.voicing_mode = 0
  local ref = voicing.compute_voiced_notes(s)
  for i, n in ipairs(ref) do
    local expected = n + 12
    if expected > 127 then expected = 127 end
    assert_eq.eq(notes[i], expected, 'split=0 + pad x=1 should shift everything')
  end
end

function T.test_split_at_0_pad_x_0_no_shift()
  -- split=0: pad x=0 is NOT > 0 → no shift.
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 0
  s.last_root_pad_x = 0
  local notes = voicing.compute_voiced_notes(s)
  s.params.voicing_mode = 0
  local ref = voicing.compute_voiced_notes(s)
  assert_eq.eq(notes, ref, 'split=0 + pad x=0 should NOT shift (strict >)')
end

function T.test_split_at_15_shifts_nothing()
  -- split=15: no pad x can satisfy x > 15 (pads are 0..15) → nothing shifts.
  local s = state_mod.createInitialState()
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 15
  s.last_root_pad_x = 15      -- not > 15 → no shift
  local notes = voicing.compute_voiced_notes(s)
  s.params.voicing_mode = 0
  local ref = voicing.compute_voiced_notes(s)
  assert_eq.eq(notes, ref, 'split=15 + pad=15 should not shift')
end

function T.test_split_applies_to_orchid_source()
  -- Split is a dispatcher concern — must apply to BOTH voicing sources.
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1   -- Orchid
  s.params.voicing_dial = 0
  s.params.voicing_mode = 1
  s.params.voicing_split_index = 8
  s.last_root_pad_x = 10
  local high = voicing.compute_voiced_notes(s)
  s.last_root_pad_x = 5
  local low = voicing.compute_voiced_notes(s)
  for i, n in ipairs(low) do
    local expected = n + 12
    if expected > 127 then expected = 127 end
    assert_eq.eq(high[i], expected, 'Orchid source must also respect Split')
  end
end

-- ─── State plumbing: last_root_pad_x updates on root press ────────

function T.test_root_press_updates_last_root_pad_x()
  -- GRID_KEY_DOWN on a root cell (y=7) should set state.last_root_pad_x.
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.last_root_pad_x, 7, 'root press should set last_root_pad_x')
end

function T.test_non_root_press_does_not_update_last_root_pad_x()
  -- Chord-type press (y=0 or y=1) should NOT touch last_root_pad_x.
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.last_root_pad_x = 9
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, undo.createUndoRing(32))
  assert_eq.eq(r.state.last_root_pad_x, 9, 'non-root press should leave last_root_pad_x alone')
end

return T
