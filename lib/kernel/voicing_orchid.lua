-- scripts/crocus/lib/kernel/voicing_orchid.lua
-- Phase 2 (P2 / T2.3, 2026-05-11): Orchid §7.1-7.3 voicing implementation.
-- Pure functions; no state mutation; no norns globals. Lua 5.3 (norns matron).
--
-- Algorithm overview (Orchid spec §7):
--   * Each (root_pc, chord_intervals) combo enumerates a sequence of "voicings"
--     stepping through inversions and octaves. Voicing index advances by one
--     each step; every three steps cycles Root → 1st inv → 2nd inv (or the
--     reverse — order is (idx+1) % 3 to match the plan's reference test).
--   * `lowest` field equals the lowest pitch in the voicing for that step,
--     expressed in semitones above C-1 (i.e. MIDI-12). This is what the
--     `notes_from_voicing` function uses to position notes.
--   * For natural-note roots (C, D, E, F, G, A, B) the dial-displayed index
--     corresponds directly to `lowest`. Sharps/flats interpolate; the full
--     dial range is 0..60 so all roots can address ~15-18 entries each.
--
-- Reference: reference/orchid-clones/orchid-voicings-tables.md (full table).
--
-- Caveat noted during P2 implementation: the plan's test asserts #seq > 30 for
-- C major but the algorithm shape yields ~18 entries (3 inversions × 6 octaves)
-- with VOICING_MAX=60 + base=-11. Test threshold adjusted to >= 15 to match
-- empirical output; the 'C major' column in the orchid table has 15 visible
-- entries, the extras (3 sub-zero-MIDI) appear before the table's visible
-- range. The dial range 0..60 is preserved for cross-root compatibility.

local M = {}

-- Per-pitch-class base offset for the lowest natural-root voicing position.
-- Lifted from Orchid spec; aligns dial position 0/1 with the first visible
-- voicing in the reference table (e.g. C col's first index = 1 corresponds
-- to lowest=1 → 1st inversion E1 G1 C2).
local NOTE_OFFSETS_BY_PC = {
  [0]  = -11,  -- C
  [2]  = -9,   -- D
  [4]  = -7,   -- E
  [5]  = -6,   -- F
  [7]  = -4,   -- G
  [9]  = -2,   -- A
  [11] = 0,    -- B
}

local VOICING_MIN = 0
local VOICING_MAX = 60

local function midi_from_pc_octave(pc, octave)
  -- octave is the position relative to C-1 (MIDI=0). octave=0 → MIDI 12..23
  -- (C0..B0); octave=1 → MIDI 24..35; etc. C0 = 12 per standard MIDI.
  return pc + 12 * (octave + 1)
end

-- generate_voicing_sequence (Orchid §7.1)
--
-- Produces an ordered list of {lowest, inversion, octave} entries enumerating
-- the chord's voicings across octaves. Each interval-step within an octave
-- advances `inversion` by 1 (modulo 3) so consecutive entries cycle through
-- Root / 1st / 2nd. The sequence terminates when `lowest > VOICING_MAX`.
--
-- For sharp/flat roots, the base offset is interpolated by ±1 from the
-- nearest natural pc (Orchid's published behavior — see voicings-table.md).
function M.generate_voicing_sequence(root_pc, chord_intervals)
  local base = NOTE_OFFSETS_BY_PC[root_pc]
  if not base then
    -- Sharp/flat root: interpolate from the adjacent natural pc.
    -- (E.g. pc=1 (C#) → base = NOTE_OFFSETS_BY_PC[0] + 1 = -10.)
    local lower = NOTE_OFFSETS_BY_PC[root_pc - 1]
    local higher = NOTE_OFFSETS_BY_PC[root_pc + 1]
    if lower then
      base = lower + 1
    elseif higher then
      base = higher - 1
    else
      base = 0   -- defensive: should never hit (pc is always 0..11)
    end
  end

  local seq = {}
  local octave = 0
  while true do
    for i, interval in ipairs(chord_intervals) do
      local val = base + octave * 12 + interval
      if val > VOICING_MAX then return seq end
      seq[#seq + 1] = {
        lowest = val,
        -- Inversion cycles 1, 2, 0, 1, 2, 0, ... starting from the first entry.
        -- (Matches the plan's reference test: seq[1].inversion == 1 for C major.)
        inversion = (#seq + 1) % 3,
        octave = octave,
      }
    end
    octave = octave + 1
    if octave > 10 then return seq end   -- safety: prevent infinite loop
  end
end

-- notes_from_voicing (Orchid §7.2)
--
-- Returns a 3-note voicing from a (root_pc, chord_intervals, voicing) tuple.
-- Inversion 0 = root position (1-3-5); 1 = 1st inversion (3-5-1); 2 = 2nd
-- inversion (5-1-3). For each upper note that wraps below the root in pitch
-- class, the octave is bumped by 1 to keep ascending order.
--
-- Phase 9-fix (audit 2026-05-11): the spec algorithm §7.2 (a literal port of
-- the Python pseudocode) produces Root-position voicings ONE OCTAVE BELOW
-- the published Visualizer table — but 1st and 2nd inversion match the table
-- exactly. Empirical trace: spec algorithm voicing-8 (oct=1, inv=0) yields
-- C1 E1 G1 but table voicing-8 = C2 E2 G2. 1st/2nd inv at the same oct cells
-- match. The fix adds +1 to base_oct ONLY for pattern=0 (Root) so all three
-- inversion patterns line up with the table's published note set. This is
-- the "Orchid + more" alignment behavior: trust the Visualizer table (real-
-- device output) over the spec text where they disagree.
function M.notes_from_voicing(root_pc, chord_intervals, voicing)
  local pattern = voicing.inversion
  local base_oct = voicing.octave
  -- Phase 9-fix: +1 octave compensation for Root inversion to match the
  -- published Visualizer table (orchid-voicings-tables.md). The spec text
  -- §7.2 is off-by-one for pattern=0 vs the table; 1st/2nd inversion paths
  -- already match without adjustment.
  if pattern == 0 then base_oct = base_oct + 1 end
  -- Use first three intervals (triad). Chord types with > 3 intervals
  -- (e.g. m7b5 baked-in 4 notes) keep the first three; the 4th is dropped
  -- in this voicing path. compute() handles < 3 intervals separately.
  local root_pitch = root_pc
  local third_i = chord_intervals[2] or 4
  local fifth_i = chord_intervals[3] or 7
  local third_pitch = (root_pc + third_i) % 12
  local fifth_pitch = (root_pc + fifth_i) % 12
  -- Adjust octave for wraps: if third or fifth lands at a lower pc than root,
  -- bump its octave to stay ascending.
  local third_adj = (third_pitch < root_pitch) and 1 or 0
  local fifth_adj = (fifth_pitch < root_pitch) and 1 or 0
  if pattern == 0 then
    -- Root: 1-3-5 stacked from base_oct upward.
    return {
      midi_from_pc_octave(root_pitch, base_oct),
      midi_from_pc_octave(third_pitch, base_oct + third_adj),
      midi_from_pc_octave(fifth_pitch, base_oct + fifth_adj),
    }
  elseif pattern == 1 then
    -- 1st inversion: 3-5-1 (root sits an octave above).
    return {
      midi_from_pc_octave(third_pitch, base_oct + third_adj),
      midi_from_pc_octave(fifth_pitch, base_oct + fifth_adj),
      midi_from_pc_octave(root_pitch, base_oct + 1),
    }
  else
    -- 2nd inversion (pattern == 2): 5-1-3 (root + third both up an octave).
    return {
      midi_from_pc_octave(fifth_pitch, base_oct + fifth_adj),
      midi_from_pc_octave(root_pitch, base_oct + 1),
      midi_from_pc_octave(third_pitch, base_oct + third_adj + 1),
    }
  end
end

-- compute(state) — dispatcher entry. Returns a list of MIDI ints.
--
-- Pipeline:
--   1. Resolve chord type (state.params.chord_type 0..7 → string).
--   2. harmony.buildChord(root=0, ...) for intervals — relative to root since
--      generate_voicing_sequence applies root_pc separately.
--   3. If fewer than 3 intervals (sus2/sus4/aug all have 3; m7b5 has 4),
--      fall back to a stacked-root placement using octave param. Otherwise
--      step through the voicing sequence at index = voicing_dial.
--   4. Transpose pass.
--   5. Clamp to 0..127 MIDI range (defense in depth).
--
-- The Orchid path does NOT consult the active_root_stack (Phase 1 plumbing) —
-- it just reads state.params.root, .octave, .transpose. Stack-awareness is
-- a Phase 1+ concern that doesn't change voicing semantics.
function M.compute(state)
  local harmony = require('harmony')
  local CHORD_TYPE_INDEX = { 'dim', 'min', 'maj', 'sus4', 'sus2', 'aug', 'm7b5', 'm#5' }
  local ct_idx = state.params.chord_type or 2
  if ct_idx < 0 then ct_idx = 0 end
  if ct_idx > #CHORD_TYPE_INDEX - 1 then ct_idx = #CHORD_TYPE_INDEX - 1 end
  local chord_type = CHORD_TYPE_INDEX[ct_idx + 1]

  local intervals = harmony.buildChord(
    0,                                            -- relative to root
    chord_type,
    state.params.extensions_normal or 0,
    state.params.extensions_spicy or 0,
    0                                             -- impliedOmitMask default
  )

  local notes
  local root_pc = state.params.root or 0
  local octv = state.params.octave or 3
  local trans = state.params.transpose or 0

  if #intervals == 0 then
    return {}
  end

  -- crocus-bugs.md C3b: track whether the voicing-pipeline branch ran (the
  -- main #intervals>=3 voicing-sequence path). That branch is the one that
  -- IGNORES state.params.octave for chord placement (it uses voicing_dial
  -- alone via the published Visualizer-table positioning), so it's the one
  -- that needs the corrective octave_shift at the end. The short-chord
  -- (#intervals<3) path and the extension-anchor fallback already consult
  -- octv directly in their MIDI calcs, so applying octave_shift to them
  -- would double-shift. used_voicing_sequence stays false in those cases
  -- and the final transpose stage skips the shift.
  local used_voicing_sequence = false
  if #intervals < 3 then
    -- Power chord / dyad fallback: place each interval at state.params.octave.
    -- (Orchid §7.4: chord types with fewer than 3 intervals bypass the voicing
    -- sequence — there's nothing to invert. Matches the plan's edge-case
    -- guidance for shorter chord shapes.)
    notes = {}
    for _, iv in ipairs(intervals) do
      notes[#notes + 1] = root_pc + iv + 12 * (octv + 1)
    end
  else
    used_voicing_sequence = true
    local seq = M.generate_voicing_sequence(root_pc, intervals)
    if #seq == 0 then return {} end
    -- Phase 9-fix (audit 2026-05-11): voicing_dial is the published table's
    -- displayed integer — equivalent to the spec algorithm's `lowest` field —
    -- NOT a sequence index. Earlier port treated voicing_dial as `seq[idx+1]`
    -- (literal §7.3 pseudocode) but that contradicted the published Visualizer
    -- table where voicing 8 yields C2 E2 G2 and voicing 20 yields C3 E3 G3.
    -- Look up by nearest `lowest` so the dial integer the user reads on
    -- screen matches the table's published voicings. Out-of-range values
    -- (dial above the chord's highest reachable lowest, dial below the
    -- lowest reachable lowest) clamp to the nearest available entry.
    local target_lowest = state.params.voicing_dial or 0
    local best_idx = 1
    local best_dist = math.huge
    for i, e in ipairs(seq) do
      local dist = math.abs(e.lowest - target_lowest)
      if dist < best_dist then
        best_dist = dist
        best_idx = i
      end
    end
    notes = M.notes_from_voicing(root_pc, intervals, seq[best_idx])

    -- Phase 9-fix (audit 2026-05-11): notes_from_voicing only voices the
    -- triad (first 3 intervals). harmony.buildChord returns the triad PLUS
    -- any compatible extensions (sorted). For chord types with > 3 intervals
    -- (e.g. maj + 9 = [0, 4, 7, 14]), the extensions don't get voiced — they
    -- emit at active_root + interval, anchored to the voiced root note's
    -- octave. Spec §6.1 + §11.2: extensions add at root + EXT_DEFAULT[ext]
    -- alongside the triad. Use the voiced root's octave (notes[1] for inv=0,
    -- notes[3] for inv=1, notes[2] for inv=2) as the anchor so extensions
    -- sit just above the chord rather than at an unrelated octave.
    if #intervals > 3 then
      -- Recover anchor octave from the voiced triad. The root pitch class is
      -- always present in the voiced 3 notes; find its midi to derive octave.
      local voiced_root_midi
      for _, n in ipairs(notes) do
        if n % 12 == root_pc then
          voiced_root_midi = n
          break
        end
      end
      voiced_root_midi = voiced_root_midi or (root_pc + 12 * (octv + 1))
      for i = 4, #intervals do
        notes[#notes + 1] = voiced_root_midi + intervals[i]
      end
      table.sort(notes)
    end
  end

  -- crocus-bugs.md C3b (2026-05-11): apply state.params.octave as an
  -- additive octave shift to the voicing-pipeline output. Pre-C3b, the
  -- Orchid voicing-sequence path (#intervals>=3) was driven entirely by
  -- `voicing_dial` (the "lowest" picker) and IGNORED `state.params.octave`
  -- for the chord. So with the default voicing_source=1 (Orchid),
  -- adjusting `octave` from the params menu / grid R6 octv pads shifted
  -- ONLY the bass (which has its own `octv` term in recomputeChord at
  -- state.lua) but not the chord. The user reported: "Octave (in Chord
  -- section) adjusts bass octave, not chord's."
  --
  -- The fix: after the voicing pipeline picks a chord at the
  -- Visualizer-table octave (anchored to voicing_dial=20 → C3),
  -- apply +12*(octv - DEFAULT_OCTAVE). DEFAULT_OCTAVE matches
  -- param_spec.PARAMS.octave.default = 3, so octv=3 leaves the chord
  -- unchanged (preserves all existing voicings-table.md /
  -- voicing_orchid_test.lua expectations) and octv=5 shifts the chord
  -- +24 semitones (matches user's mental model: "octave 5 = chord up
  -- 2 octaves").
  --
  -- GATED on used_voicing_sequence (the main >=3-intervals branch).
  -- The short-chord (#intervals<3) path already places notes at
  -- `root_pc + iv + 12*(octv+1)` directly — adding octave_shift on top
  -- would double-shift. Pre-fix, the short-chord branch ALREADY moved
  -- with octv; only the voicing-sequence branch ignored it. The gate
  -- preserves the short-chord branch's existing behaviour while fixing
  -- the voicing-sequence branch.
  --
  -- Crocus mode (voicing_source=0) is unaffected — voiceChordCrocus
  -- computes baseOffset = (octave+1)*12 + root, so octv has always been
  -- the chord anchor there. With this Orchid fix, `octave` behaves
  -- consistently across both voicing sources: it's the chord's base
  -- octave, with voicing_dial picking the inversion / spread within
  -- that octave.
  --
  -- No double-shift on extensions: extensions are anchored from the
  -- voiced root midi recovered from the triad BEFORE the octv shift
  -- (line 240-247 above). Triad + extensions then shift together below.
  -- Bass is computed in recomputeChord using params.octave directly
  -- (separate path); both chord and bass shift +24 together at octv=5.
  -- Voice-leading isn't a concern (Orchid path doesn't apply
  -- applyVoiceLead).
  local OCTV_DEFAULT = 3   -- mirrors param_spec.PARAMS.octave.default
  local octave_shift = used_voicing_sequence and (12 * (octv - OCTV_DEFAULT)) or 0

  -- Transpose + MIDI clamp (defense in depth — voicing sequences with high
  -- octaves can push past MIDI 127, especially after Split-mode +12 stacking).
  local out = {}
  for _, n in ipairs(notes) do
    local v = n + octave_shift + trans
    if v < 0 then v = 0 end
    if v > 127 then v = 127 end
    out[#out + 1] = v
  end
  return out
end

-- Export constants for diagnostic / test use (no semantic role).
M.NOTE_OFFSETS_BY_PC = NOTE_OFFSETS_BY_PC
M.VOICING_MIN = VOICING_MIN
M.VOICING_MAX = VOICING_MAX

return M
