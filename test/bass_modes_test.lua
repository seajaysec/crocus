-- scripts/crocus/test/bass_modes_test.lua
-- Phase 3 / Task 3.2 (P3, 2026-05-11): bass-mode dispatch in recomputeChord.
--
-- Asserts that each value of state.params.bass_mode produces the expected
-- bass_note + sounding_notes shape after a maj-chord-type + root press.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

-- Press maj (R2C2) then a root pad. Returns the resulting state.
-- mode = 0..3; root_x = grid column for the root pad on R8 (y=7).
local function press_chord(mode, root_x)
  local s = state.createInitialState()
  s.params.bass_mode = mode
  s.params.bass_enabled = 1
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)   -- maj
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = root_x or 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  return r.state
end

function T.test_chords_only_bass_at_root_minus_12()
  -- Mode 0 (default): bass = root + 12*octave - 12 + 12*bass_dial.
  -- Root C (x=3 → cell.value=0, pc=0); octave=3; bass_dial=0 → bass=24.
  local s = press_chord(0, 3)
  local expected = s.params.root + 12 * (s.params.octave or 3) - 12
  assert_eq.eq(s.bass_note, expected)
  assert_eq.truthy(#s.sounding_notes > 0, 'Chords Only should sound chord notes')
end

function T.test_unison_bass_follows_played_pad()
  -- Mode 1: bass follows the played pad. Pad x=5 → cell.value=2 → pc=2 (D).
  -- octave_offset=0, bass_dial=0 → bass = 2 + 36 = 38.
  local s = press_chord(1, 5)
  local pc = (5 - 3) % 12
  local expected = pc + 12 * (s.params.octave or 3)
  assert_eq.eq(s.bass_note, expected, 'Unison bass should follow played pad pitch class')
  assert_eq.truthy(#s.sounding_notes > 0, 'Unison should still play chord')
end

function T.test_single_notes_bass_same_as_chords_only_in_chord_press()
  -- Mode 2 (Single Notes) WITH chord-type held: bass = chord_root - 12;
  -- chord engine still emits. (Bare-root-no-chord-type path is T3.3.)
  local s = press_chord(2, 3)
  local expected = s.params.root + 12 * (s.params.octave or 3) - 12
  assert_eq.eq(s.bass_note, expected)
  assert_eq.truthy(#s.sounding_notes > 0,
    'Single Notes with chord-type held should still play chord')
end

function T.test_solo_mutes_chord_synth()
  -- Mode 3: bass plays, chord synth silent.
  local s = press_chord(3, 3)
  assert_eq.eq(#s.sounding_notes, 0, 'Solo should mute chord notes')
  assert_eq.truthy(s.bass_note ~= nil, 'Solo should still emit bass')
end

function T.test_bass_enabled_zero_silences_bass_in_any_mode()
  -- bass_enabled=0 → bass_note nil regardless of mode.
  for mode = 0, 3 do
    local s = state.createInitialState()
    s.params.bass_mode = mode
    s.params.bass_enabled = 0
    local ring = undo.createUndoRing(32)
    local r = state.dispatch(s,
      { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
    r = state.dispatch(r.state,
      { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
    assert_eq.eq(r.state.bass_note, nil, 'bass_enabled=0 should produce nil bass_note')
  end
end

-- Phase 3-fix (2026-05-11, unison-keymode-snap.md): regression lock.
-- Spec §8.1 compute_bass_note(keyboard_midi_note, chord_root_midi_note):
-- Unison branch uses keyboard_midi_note (physical). active_root_stack MUST
-- store the physical pc; snap is applied on-demand inside the chord engine
-- path only. Without this, Unison Bass + Key Mode + out-of-key press
-- silently collapses to Chords Only behavior — the Unison distinction is
-- erased.
function T.test_unison_keymode_out_of_key_press_uses_physical_pc()
  -- C Major Key Mode, Unison Bass, press C# (out of key).
  local s = state.createInitialState()
  s.params.bass_mode = 1        -- Unison
  s.params.bass_enabled = 1
  s.params.key_mode = 1         -- on
  s.params.scale = 0            -- Major
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)   -- maj
  -- Press C# (pad x=4 → cell.value=1 → physical pc=1; snapped pc=0 in C major)
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 4, y = 7, cols = 16, rows = 8 }, r.undoRing)

  -- Chord engine should use SNAPPED pc (chord root = C).
  assert_eq.eq(r.state.params.root, 0,
    'chord engine should see snapped root pc = 0 (C) when key_mode + out-of-key')

  -- Unison Bass should use PHYSICAL pc (bass = C#).
  -- Expected bass note: pc=1 (C#) + 12*octave (3) + 0 dial + 0 transpose = 37.
  assert_eq.eq(r.state.bass_note, 1 + 12 * (s.params.octave or 3),
    'Unison bass should follow physical key (C#), NOT snapped (C)')
end

function T.test_unison_keymode_in_key_press_unchanged()
  -- Control: in-key press should produce identical bass for Unison whether
  -- key_mode is on or off, since snap is a no-op for in-scale notes.
  local function press(key_mode_on)
    local s = state.createInitialState()
    s.params.bass_mode = 1
    s.params.bass_enabled = 1
    s.params.key_mode = key_mode_on and 1 or 0
    s.params.scale = 0
    local ring = undo.createUndoRing(32)
    local r = state.dispatch(s,
      { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
    -- Press D (pad x=5 → pc=2, in C major scale)
    r = state.dispatch(r.state,
      { type = 'GRID_KEY_DOWN', x = 5, y = 7, cols = 16, rows = 8 }, r.undoRing)
    return r.state
  end
  assert_eq.eq(press(false).bass_note, press(true).bass_note,
    'in-key Unison bass should be identical regardless of key_mode')
end

function T.test_chords_only_keymode_uses_snapped_pc()
  -- Control: Chords Only with key_mode + out-of-key press should use SNAPPED
  -- pc for bass (the spec's non-Unison branch). Confirms the snap path itself
  -- still works for modes that want it.
  local s = state.createInitialState()
  s.params.bass_mode = 0        -- Chords Only
  s.params.bass_enabled = 1
  s.params.key_mode = 1
  s.params.scale = 0
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 4, y = 7, cols = 16, rows = 8 }, r.undoRing)  -- C#
  -- Bass should be at snapped root (pc=0, C) minus 12 octave.
  assert_eq.eq(r.state.bass_note, 0 + 12 * (s.params.octave or 3) - 12,
    'Chords Only bass should use snapped pc (C, not C#)')
end

function T.test_bass_dial_octave_offset_applies()
  -- bass_dial = +1 → bass shifts +12 from Chords Only baseline.
  local s = state.createInitialState()
  s.params.bass_mode = 0
  s.params.bass_enabled = 1
  s.params.bass_dial = 1
  local ring = undo.createUndoRing(32)
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  local baseline = r.state.params.root + 12 * (r.state.params.octave or 3) - 12
  assert_eq.eq(r.state.bass_note, baseline + 12,
    'bass_dial=+1 should shift bass up 12 semitones')
end

return T
