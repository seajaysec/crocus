-- scripts/crocus/test/state_root_octave_test.lua
-- C1 (crocus-bugs.md, 2026-05-11): grid R8 root row left-anchor cells (x=0..2)
-- carry cell.value = -3, -2, -1 — the relative-minor anchor "A, A#, B in the
-- octave BELOW the C anchor at x=3". The clamp `math.max(0, math.floor(offset
-- / 12))` was forcing those negative offsets to 0, so the relative-minor
-- anchor cells played in the same octave as the right-side A/A#/B cells (the
-- user-visible "shared octaves" symptom).
--
-- These tests pin:
--   1. The kernel `root_octave_offset` after a left-anchor press (-1 expected).
--   2. The downstream MIDI delta: cell x=0 (A2) sounds one octave below
--      cell x=12 (A3). Both produce the chord, and the lowest A in the chord
--      from x=0 must be 12 semitones below the lowest A from x=12.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function dispatch(s, action, ring)
  ring = ring or undo.createUndoRing(32)
  return state.dispatch(s, action, ring)
end

-- Set up a state where a chord-type pad is held so root presses trigger
-- chord engine output (Simple/Strict + maj held).
local function with_maj_held(octave)
  local s = state.createInitialState()
  -- Set octave param before any presses.
  s.params.octave = octave or 3
  -- Hold maj chord-type pad (R2C2 = chord_type_normal value 2 = 'maj').
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 })
  return r.state, r.undoRing
end

-- ─── Pin the kernel root_octave_offset value ─────────────────────────

function T.test_relative_minor_anchor_drops_one_octave()
  -- The doc-specified test diagnostic from §C.C1.
  -- Cell x=0 on R8 root row -> cell.value = -3 -> floor(-3/12) = -1 octave.
  -- Pre-fix: math.max(0, -1) = 0 (clamp), wrong octave.
  -- Post-fix: -1 (the relative-minor anchor drops one octave below C).
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 0, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 9, 'cell x=0 -> A (pc=9)')
  assert_eq.eq(r.state.root_octave_offset, -1,
    'cell x=0 must produce octave_offset = -1 (relative-minor anchor below C)')
end

function T.test_relative_minor_anchor_x1_drops_one_octave()
  -- cell.value = -2 -> floor(-2/12) = -1.
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 1, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 10, 'cell x=1 -> A# (pc=10)')
  assert_eq.eq(r.state.root_octave_offset, -1,
    'cell x=1 must produce octave_offset = -1')
end

function T.test_relative_minor_anchor_x2_drops_one_octave()
  -- cell.value = -1 -> floor(-1/12) = -1.
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 11, 'cell x=2 -> B (pc=11)')
  assert_eq.eq(r.state.root_octave_offset, -1,
    'cell x=2 must produce octave_offset = -1')
end

function T.test_c_anchor_x3_octave_offset_zero()
  -- cell.value = 0 -> floor(0/12) = 0. C anchor itself.
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 0, 'cell x=3 -> C (pc=0)')
  assert_eq.eq(r.state.root_octave_offset, 0, 'cell x=3 (C anchor) -> oct offset 0')
end

function T.test_right_side_a_x12_octave_offset_zero()
  -- cell.value = 9 -> floor(9/12) = 0. Right-side A in same octave as C anchor.
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 12, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 9, 'cell x=12 -> A (pc=9)')
  assert_eq.eq(r.state.root_octave_offset, 0, 'cell x=12 -> oct offset 0')
end

function T.test_high_c_x15_octave_offset_one()
  -- cell.value = 12 -> floor(12/12) = 1. Right-end C, one octave above C anchor.
  local s = state.createInitialState()
  s.params.octave = 3
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 15, y = 7, cols = 16, rows = 8 })
  assert_eq.eq(r.state.params.root, 0, 'cell x=15 -> C (pc=0)')
  assert_eq.eq(r.state.root_octave_offset, 1, 'cell x=15 -> oct offset 1 (high C)')
end

-- ─── Pin the downstream MIDI delta ────────────────────────────────────

local function lowest(notes)
  local m = nil
  for _, n in ipairs(notes) do
    if m == nil or n < m then m = n end
  end
  return m
end

function T.test_left_anchor_a_sounds_one_octave_below_right_a()
  -- Hold maj. Press cell x=0 (left A). Observe sounding_notes lowest. Then
  -- press cell x=12 (right A) — same A, one octave higher. Lowest of the
  -- right-A chord must be exactly 12 semitones above the lowest of the left-A
  -- chord. Both chords are A maj triad voiced from the same algorithm; the
  -- only difference is the octave shift.
  local s, ring = with_maj_held(3)
  -- Press left-anchor A at x=0.
  local r_left = dispatch(s, { type = 'GRID_KEY_DOWN', x = 0, y = 7, cols = 16, rows = 8 }, ring)
  assert_eq.truthy(#r_left.state.sounding_notes > 0,
    'left A press must produce sounding chord notes')
  local left_lowest = lowest(r_left.state.sounding_notes)

  -- Reset to a fresh maj-held state so left chord doesn't influence voice-leading.
  local s2, ring2 = with_maj_held(3)
  local r_right = dispatch(s2, { type = 'GRID_KEY_DOWN', x = 12, y = 7, cols = 16, rows = 8 }, ring2)
  assert_eq.truthy(#r_right.state.sounding_notes > 0,
    'right A press must produce sounding chord notes')
  local right_lowest = lowest(r_right.state.sounding_notes)

  assert_eq.eq(right_lowest - left_lowest, 12,
    string.format('right-side A must sound one octave (12 semitones) above left-side A; left=%d right=%d',
      left_lowest, right_lowest))
end

function T.test_left_anchor_a_lowest_note_is_a2_at_octave_3()
  -- octave=3, oct_offset=-1, root=9 (A): the chord-engine baseOffset is
  -- (octave+1)*12 + root = 48 + 9 = 57 (A3). After post-voicing shift of
  -- -12 (the oct_offset), A3 -> A2 = MIDI 45. Confirm the chord contains 45.
  --
  -- Note: with maj already held and a prior C chord sounding, voice-leading
  -- (state.lua recomputeChord -> voicing.applyVoiceLead) may rotate the
  -- voicing so the "lowest" is not 45. The invariant we need is that 45 is
  -- in the chord set (the A2 must sound). The earlier delta test already
  -- pins the 12-semitone shift between left-A and right-A.
  local s, ring = with_maj_held(3)
  local r = dispatch(s, { type = 'GRID_KEY_DOWN', x = 0, y = 7, cols = 16, rows = 8 }, ring)
  assert_eq.truthy(#r.state.sounding_notes > 0, 'left A press must produce notes')
  local has_a2 = false
  for _, n in ipairs(r.state.sounding_notes) do
    if n == 45 then has_a2 = true end
  end
  assert_eq.truthy(has_a2,
    'left-A at octave=3 must include MIDI 45 (A2) somewhere in the chord (sounding=' ..
    table.concat(r.state.sounding_notes, ',') .. ')')
end

return T
