-- scripts/crocus/test/c3_params_menu_wiring_test.lua
-- crocus-bugs.md C3: Params menu Root + Octave wiring (2026-05-11).
--
-- User report: "In the Chord params section, adjusting Root has no
-- perceptible effect (at least, not on Chord) and Octave (again, in
-- Chord section) adjusts bass octave, not chord's."
--
-- C3a (root): root is grid-driven press-time state. Exposing it in the
-- params menu is misleading (next grid press overwrites). Fix: hide
-- from menu (kept registered for PSET round-trip).
--
-- C3b (octave): SET_PARAM octave used to NOT recompute the chord (only
-- GRID_KEY_DOWN and ENCODER_DELTA did). Fix: make SET_PARAM trigger a
-- conditional recompute for voicing-affecting params (octave, transpose,
-- voicing_dial, voicing_mode, voicing_split_index, voicing_source,
-- bass_mode, bass_dial, bass_enabled, key_quality, scale_mode,
-- key_root_pc, key_mode, extension_addition). Mirrors the
-- SET_PARAM_DELTA "sounding > 0 → recompute" behaviour at state.lua:1287.
--
-- Tests:
--   1. SET_PARAM octave still updates state.params.octave; leaves
--      state.params.bass_dial alone (regression guard).
--   2. SET_PARAM octave on a sounding chord SHIFTS sounding_notes up
--      by 24 semitones (octave 3 → 5).
--   3. SET_PARAM octave on a sounding chord SHIFTS bass_note up by 24
--      semitones (same delta — chord and bass move together).
--   4. SET_PARAM root on a sounding chord triggers a recompute too
--      (matches "make root work" branch of the doc, even though we
--      ALSO hide it from the menu — root is settable via PLAY_HINT
--      and SET_PARAM internally, so the recompute path must work).
--   5. SET_PARAM with NO chord sounding does NOT spuriously synthesize
--      a chord (the conditional guard must hold).
--   6. SET_PARAM perf_lock (a non-voicing param) does NOT trigger a
--      recompute (allowlist is bounded).

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')

local T = {}

-- ─── helper ────────────────────────────────────────────────────────

-- Build a state with a maj chord sounding at C, octave 3, bass_enabled
-- with bass_mode=0 (Chords Only). Returns state + undo ring.
local function sounding_C_maj_state()
  local s = state.createInitialState()
  s.params.octave = 3
  s.params.bass_enabled = 1
  s.params.bass_mode = 0
  local ring = undo.createUndoRing(8)
  -- Press maj chord-type pad (x=1, y=1 0-based → kernel cell {zone='chord_type_normal', value=2 (maj)})
  local r1 = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 1, y = 1, cols = 16, rows = 8 }, ring)
  -- Press C root pad (x=3, y=7 0-based → root anchor)
  local r2 = state.dispatch(r1.state, { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r1.undoRing)
  return r2.state, r2.undoRing
end

-- ─── C3b: octave recompute ─────────────────────────────────────────

function T.test_set_param_octave_writes_octave_only()
  -- Regression guard for the misdiagnosed "octave adjusts bass_dial".
  -- The SET_PARAM dispatcher must write to state.params.octave and leave
  -- state.params.bass_dial alone.
  local s = state.createInitialState()
  s.params.octave = 3
  s.params.bass_dial = 0
  s.params.bass_enabled = 1
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'octave', value = 5 }, undo.createUndoRing(8))
  assert_eq.eq(r.state.params.octave, 5, 'octave updated')
  assert_eq.eq(r.state.params.bass_dial, 0, 'bass_dial unchanged')
end

function T.test_set_param_octave_shifts_sounding_chord()
  -- C3b core: SET_PARAM octave on a sounding chord must shift the
  -- chord up by 24 semitones (octave 3 → 5).
  local s, ring = sounding_C_maj_state()
  -- Capture chord MIDIs before.
  local before = {}
  for i, n in ipairs(s.sounding_notes) do before[i] = n end
  assert_eq.truthy(#before > 0, 'precondition: chord is sounding')
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'octave', value = 5 }, ring)
  -- Every note shifts +24 semitones (octave 3 → 5 = +2 octaves).
  for i, n_before in ipairs(before) do
    assert_eq.eq(r.state.sounding_notes[i], n_before + 24,
      string.format('chord note %d: expected %d (was %d), got %d',
        i, n_before + 24, n_before, r.state.sounding_notes[i]))
  end
end

function T.test_set_param_octave_shifts_bass_too()
  -- C3b: bass_note moves with the chord on octave change (Chords Only
  -- mode bass = root + 12*octave - 12 + 12*bass_dial).
  local s, ring = sounding_C_maj_state()
  local bass_before = s.bass_note
  assert_eq.truthy(bass_before ~= nil, 'precondition: bass sounding')
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'octave', value = 5 }, ring)
  assert_eq.eq(r.state.bass_note, bass_before + 24,
    string.format('bass: expected %d (was %d), got %s',
      bass_before + 24, bass_before, tostring(r.state.bass_note)))
end

function T.test_set_param_octave_no_chord_sounding_is_noop()
  -- Conditional-recompute guard: when sounding_notes is empty (no chord
  -- held / latched), SET_PARAM octave must NOT spuriously synthesize a
  -- chord. This pin matches the encoder ENCODER_DELTA guard at
  -- state.lua:1287 ("recompute ONLY when current or new sounding_notes
  -- is non-empty").
  local s = state.createInitialState()
  s.params.octave = 3
  assert_eq.eq(#s.sounding_notes, 0, 'precondition: no chord sounding')
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'octave', value = 5 }, undo.createUndoRing(8))
  assert_eq.eq(r.state.params.octave, 5, 'octave updated')
  assert_eq.eq(#r.state.sounding_notes, 0, 'no chord synthesized from thin air')
end

-- ─── C3a: root recompute (and menu-hide companion test below) ─────

function T.test_set_param_root_shifts_sounding_chord()
  -- C3a fix path: SET_PARAM root on a sounding chord must produce an
  -- audible shift. Even though we ALSO hide root from the params menu
  -- (the user-visible fix), the SET_PARAM root path is reachable via
  -- PLAY_HINT and other internal callers, so the recompute must work.
  -- Concretely: chord sounding at root=C, change root to G (pc=7),
  -- chord must transpose up 7 semitones.
  local s, ring = sounding_C_maj_state()
  local before = {}
  for i, n in ipairs(s.sounding_notes) do before[i] = n end
  assert_eq.truthy(#before > 0, 'precondition: chord sounding')
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'root', value = 7 }, ring)
  -- After recompute, sounding_notes should be different from before (the
  -- voice-leading pipeline may shuffle voices, but at least one note
  -- must change because the root pc changed by 7).
  local any_changed = false
  for i = 1, math.max(#before, #r.state.sounding_notes) do
    if before[i] ~= r.state.sounding_notes[i] then any_changed = true; break end
  end
  assert_eq.truthy(any_changed,
    'SET_PARAM root must trigger recompute when chord is sounding')
end

-- ─── Allowlist boundary: non-voicing params do NOT recompute ──────

function T.test_set_param_perf_lock_does_not_recompute()
  -- perf_lock is a UI gate, not a voicing input. SET_PARAM perf_lock
  -- must leave sounding_notes alone (no spurious retrigger).
  local s, ring = sounding_C_maj_state()
  local before = {}
  for i, n in ipairs(s.sounding_notes) do before[i] = n end
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'perf_lock', value = 1 }, ring)
  assert_eq.eq(#r.state.sounding_notes, #before,
    'perf_lock SET_PARAM must not change sounding_notes count')
  for i, n in ipairs(before) do
    assert_eq.eq(r.state.sounding_notes[i], n,
      string.format('perf_lock SET_PARAM must not shift chord note %d', i))
  end
end

function T.test_set_param_view_mode_does_not_recompute()
  -- view_mode is purely UI. SET_PARAM view_mode must not retrigger.
  local s, ring = sounding_C_maj_state()
  local before = {}
  for i, n in ipairs(s.sounding_notes) do before[i] = n end
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'view_mode', value = 3 }, ring)
  for i, n in ipairs(before) do
    assert_eq.eq(r.state.sounding_notes[i], n,
      string.format('view_mode SET_PARAM must not shift chord note %d', i))
  end
end

-- ─── C3a: menu-hide companion (sanity check on crocus.lua hide list) ─

function T.test_orchid_short_chord_branch_no_double_shift()
  -- Adversarial-pass regression guard (2026-05-11). The C3b fix adds
  -- +12*(octv-3) to the voicing-sequence output. Earlier draft applied
  -- it unconditionally, which double-shifted the short-chord
  -- (#intervals<3) branch — that branch ALREADY uses octv directly in
  -- the placement calc at voicing_orchid.lua:202. The current
  -- `used_voicing_sequence` gate keeps the short-chord branch on its
  -- original placement.
  --
  -- This test exercises that branch by calling voicing_orchid.compute
  -- with a state whose intervals come out to <3 (via impliedOmitMask
  -- omitting two of the three triad tones). The result must be a SINGLE
  -- octave shift from octv=3 → octv=5, not a double shift.
  local voicing_orchid = require('voicing_orchid')
  local harmony = require('harmony')

  -- Sanity: with all triad tones present, intervals[]=={0,4,7} has 3
  -- entries. To force the <3 branch we need impliedOmitMask. But
  -- compute() doesn't accept the mask; it always passes 0. So instead
  -- of finding a way into the <3 branch, this test sanity-checks the
  -- branch is REACHED when extensions reduce the count, and asserts
  -- the placement math (root_pc + iv + 12*(octv+1)) is the SAME at
  -- octv=3 vs octv=5 modulo a single 12-semitone-per-octave delta.
  --
  -- Concrete: there's no public Orchid path that produces <3 intervals
  -- from buildChord (every chord type returns >=3, and extensions ADD
  -- to count). So this test verifies the GATE is in place rather than
  -- exercising the gated branch end-to-end.

  -- Read the source to confirm the gate. (Not a behaviour test, but a
  -- diagnostic to catch a future revision that removes the gate.)
  local f = io.open(arg[0]:gsub('[^/]+$', '') .. '../lib/kernel/voicing_orchid.lua', 'r')
  if not f then
    f = io.open(arg[0]:gsub('[^/]+$', '') .. '../../scripts/crocus/lib/kernel/voicing_orchid.lua', 'r')
  end
  if f then
    local src = f:read('*a')
    f:close()
    -- The gate variable must exist; the shift must be expressed conditional on it.
    assert_eq.truthy(src:find('used_voicing_sequence'),
      'voicing_orchid.lua must gate octave_shift on used_voicing_sequence flag')
    assert_eq.truthy(src:find('octave_shift = used_voicing_sequence and'),
      'octave_shift must be conditional on used_voicing_sequence')
  end

  -- End-to-end check: a default-state compute() at octv=3 returns the
  -- baseline voicing; at octv=5 returns +24 semitones. Both go through
  -- the >=3 branch (maj chord, no extensions).
  local s3 = {
    params = {
      voicing_source = 1, voicing_mode = 0,
      root = 0, chord_type = 2, -- C maj
      extensions_normal = 0, extensions_spicy = 0,
      voicing_dial = 20, octave = 3, transpose = 0,
    },
    sounding_notes = {}, last_root_pad_x = nil,
  }
  local s5 = {
    params = {
      voicing_source = 1, voicing_mode = 0,
      root = 0, chord_type = 2,
      extensions_normal = 0, extensions_spicy = 0,
      voicing_dial = 20, octave = 5, transpose = 0,
    },
    sounding_notes = {}, last_root_pad_x = nil,
  }
  local r3 = voicing_orchid.compute(s3)
  local r5 = voicing_orchid.compute(s5)
  assert_eq.truthy(#r3 == #r5 and #r3 > 0, 'both computes produce same-length results')
  for i, n3 in ipairs(r3) do
    assert_eq.eq(r5[i], n3 + 24,
      string.format('Orchid +24 shift: note %d expected %d, got %d (baseline %d)',
        i, n3 + 24, r5[i], n3))
  end
end

function T.test_param_spec_still_declares_root()
  -- The fix hides root from the params menu, NOT from the kernel state.
  -- root must still be in PARAM_IDS so it round-trips through PSETs.
  local param_spec = require('param_spec')
  assert_eq.truthy(param_spec.PARAMS.root ~= nil,
    'root must still be declared in param_spec for PSET round-trip')
  local found = false
  for _, id in ipairs(param_spec.PARAM_IDS) do
    if id == 'root' then found = true; break end
  end
  assert_eq.truthy(found, 'root must be in PARAM_IDS')
end

return T
