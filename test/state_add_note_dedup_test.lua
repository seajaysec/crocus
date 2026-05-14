-- scripts/crocus/test/state_add_note_dedup_test.lua
-- Reviewer-fix (I1, 2026-05-11): when the active-root pop+promote path
-- re-appends ext_note_map midis to the recomputed chord's sounding_notes,
-- it must dedup. Otherwise a held ext midi that coincides with a chord
-- tone in the promoted voicing gets two note-ons but only one note-off
-- (on ext release), leaving the OTHER copy dangling when the chord later
-- clears.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function chain(s, actions)
  local ring = undo.createUndoRing(32)
  local r = { state = s, undoRing = ring }
  for _, a in ipairs(actions) do
    r = state.dispatch(r.state, a, r.undoRing)
  end
  return r
end

local function count_occurrences(t, v)
  local n = 0
  for _, x in ipairs(t) do if x == v then n = n + 1 end end
  return n
end

-- White-box scenario: set up a 2-deep active-root stack, contrive an
-- ext_note_map entry whose midi will collide with a chord tone in the
-- promoted voicing, then release the active root and verify the collided
-- midi appears exactly once in sounding_notes.
function T.test_promotion_dedups_when_ext_matches_chord_tone()
  -- Hold maj + C root + E root. After this E is active; sounding holds an E-maj chord.
  local s = state.createInitialState()
  local r = chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },   -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },   -- C root
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },   -- E root (active)
  })

  -- Sanity: active root is E (pc=4), chord present.
  assert_eq.eq(r.state.params.root, 4, 'pre-release root should be E')

  -- Contrive an ext_note_map entry whose midi WILL be in the recomputed C-maj voicing.
  -- After release, C becomes active and recomputeChord(...) will rebuild the
  -- chord around C-maj. Pick one of those chord-tone midis and inject it as
  -- an ext_note_map pairing. The promotion code re-appends ext map midis;
  -- without dedup that midi would appear twice in sounding_notes.
  --
  -- We don't care what musical interval this maps to — we just need a midi
  -- that we KNOW is going to be in the post-promotion sounding_notes.
  --
  -- Strategy: simulate that the user had pressed an ext button earlier; pick
  -- the C from the post-promotion chord. We learn that midi by simulating
  -- the C-only state in a sandbox.
  local sandbox = state.createInitialState()
  local sr = chain(sandbox, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },   -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },   -- C root only
  })
  local target_midi = sr.state.sounding_notes[1]   -- a chord tone of C-maj voicing
  assert_eq.truthy(target_midi, 'sandbox should have produced a sounding chord tone')

  -- Inject the collision into the real run's ext_note_map. We construct a
  -- new state table via the public state container — copy fields explicitly
  -- to avoid relying on internal helpers from other modules.
  local injected_state = {}
  for k, v in pairs(r.state) do injected_state[k] = v end
  injected_state.ext_note_map = { ['normal:2'] = target_midi }
  r.state = injected_state

  -- Release E root. Promotion path runs; recompute rebuilds C-maj; ext map
  -- re-append should dedup target_midi against the already-present chord tone.
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.params.root, 0, 'promotion should restore C as root')

  local occurrences = count_occurrences(r.state.sounding_notes, target_midi)
  assert_eq.eq(occurrences, 1,
    'dedup: collided midi must appear exactly once in sounding_notes after promotion')
end

return T
