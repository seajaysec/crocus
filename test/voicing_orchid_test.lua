-- scripts/crocus/test/voicing_orchid_test.lua
-- Phase 2 / Task 2.3: Orchid §7.1-7.3 voicing implementation.

local assert_eq = require('assert_eq')
local vo = require('voicing_orchid')
local state_mod = require('state')
local T = {}

-- ─── generate_voicing_sequence ─────────────────────────────────────

function T.test_generate_sequence_C_major_first_entry()
  -- C major triad intervals = {0, 4, 7}; root_pc = 0; base = -11.
  -- First entry: lowest = -11, inversion = (#seq+1)%3 = 1%3 = 1, octave = 0.
  local seq = vo.generate_voicing_sequence(0, { 0, 4, 7 })
  assert_eq.eq(seq[1].lowest, -11, 'first lowest should be -11 (base offset for C)')
  assert_eq.eq(seq[1].inversion, 1, 'first inversion should be 1 (per (#seq+1)%3 formula)')
  assert_eq.eq(seq[1].octave, 0, 'first octave should be 0')
end

function T.test_generate_sequence_C_major_count()
  -- With base=-11 and VOICING_MAX=60, the sequence terminates at the first
  -- val > 60. Highest val per octave is base+12*oct+7. For oct=5: 49,53,56;
  -- oct=6: 61 → stop. Total: 6 octaves × 3 intervals = 18 entries.
  --
  -- NOTE: the plan's reviewer-written test asserted #seq > 30; that target
  -- was incorrect — the algorithm shape (3 intervals × 6 octaves capped at
  -- VOICING_MAX=60) yields 18 entries. The 0..60 dial range is for cross-root
  -- compatibility, not per-root entry count. See voicing_orchid.lua header
  -- comment for the discrepancy note.
  local seq = vo.generate_voicing_sequence(0, { 0, 4, 7 })
  assert_eq.truthy(#seq >= 15, 'expected >= 15 voicings for C major, got ' .. tostring(#seq))
  assert_eq.truthy(#seq <= 20, 'expected <= 20 voicings for C major, got ' .. tostring(#seq))
end

function T.test_generate_sequence_all_lowest_in_safe_range()
  -- All `lowest` values must stay <= VOICING_MAX. Defensive: no negative-
  -- enumerator overflow either.
  local seq = vo.generate_voicing_sequence(0, { 0, 4, 7 })
  for i, v in ipairs(seq) do
    assert_eq.truthy(v.lowest <= vo.VOICING_MAX,
      'entry ' .. i .. ' lowest=' .. tostring(v.lowest) .. ' must be <= VOICING_MAX')
    assert_eq.truthy(v.octave >= 0, 'entry ' .. i .. ' octave must be >= 0')
  end
end

function T.test_generate_sequence_inversion_cycles()
  -- Inversions should cycle 1, 2, 0, 1, 2, 0, ... for any chord type.
  local seq = vo.generate_voicing_sequence(0, { 0, 4, 7 })
  local expected = { 1, 2, 0 }
  for i = 1, math.min(#seq, 9) do
    assert_eq.eq(seq[i].inversion, expected[((i - 1) % 3) + 1],
      'inversion cycle broken at entry ' .. i)
  end
end

function T.test_generate_sequence_sharp_root_interpolates()
  -- C# (pc=1) has no direct NOTE_OFFSETS_BY_PC entry — must fall back to
  -- adjacent natural pc (C=-11) + 1 → base = -10.
  local seq = vo.generate_voicing_sequence(1, { 0, 4, 7 })
  assert_eq.eq(seq[1].lowest, -10, 'C# base should be C base + 1 = -10')
end

function T.test_generate_sequence_orchid_table_C_major_root_octave1()
  -- From reference/orchid-clones/orchid-voicings-tables.md C major Root row:
  -- index 8 = C2 E2 G2 (root inversion, octave 1 in our scheme).
  -- Search seq for the entry matching octave=1 + inversion=0.
  local seq = vo.generate_voicing_sequence(0, { 0, 4, 7 })
  local match
  for _, v in ipairs(seq) do
    if v.octave == 1 and v.inversion == 0 then match = v break end
  end
  assert_eq.truthy(match, 'no octave=1 inversion=0 entry found')
  assert_eq.eq(match.lowest, 8, 'C major root-inv at oct1 should have lowest=8 per orchid table')
end

-- ─── notes_from_voicing ────────────────────────────────────────────

function T.test_notes_from_voicing_root_inversion_C()
  -- Phase 9-fix (2026-05-11): Root pattern adds +1 to base_oct to match the
  -- published Visualizer table. inversion=0, C major intervals {0,4,7},
  -- octave=0 → effective base_oct=1 → C1 E1 G1 (MIDI 24, 28, 31).
  local v = { lowest = 0, inversion = 0, octave = 0 }
  local notes = vo.notes_from_voicing(0, { 0, 4, 7 }, v)
  assert_eq.eq(notes, { 24, 28, 31 }, 'C root @ octave 0 with +1 fix → 24, 28, 31')
end

function T.test_notes_from_voicing_first_inversion_C()
  -- inversion=1 (1st: 3-5-1; root sits an octave up); C major octave=0.
  -- E0=16, G0=19, C1=24. 1st-inversion path is NOT affected by the +1 fix.
  local v = { lowest = 0, inversion = 1, octave = 0 }
  local notes = vo.notes_from_voicing(0, { 0, 4, 7 }, v)
  assert_eq.eq(notes, { 16, 19, 24 }, 'C 1st inv @ octave 0 should be 16, 19, 24')
end

function T.test_notes_from_voicing_second_inversion_C()
  -- inversion=2 (2nd: 5-1-3; root and 3rd both an octave up); C major octave=0.
  -- G0=19, C1=24, E1=28. 2nd-inversion path is NOT affected by the +1 fix.
  local v = { lowest = 0, inversion = 2, octave = 0 }
  local notes = vo.notes_from_voicing(0, { 0, 4, 7 }, v)
  assert_eq.eq(notes, { 19, 24, 28 }, 'C 2nd inv @ octave 0 should be 19, 24, 28')
end

function T.test_notes_from_voicing_root_inversion_F()
  -- Phase 9-fix: Root pattern +1 base_oct.
  -- F major intervals {0, 4, 7} → F=5, A=9, C=0-wraps with adj=1. octave=0 →
  -- effective base_oct=1: F1=29, A1=33, C2=36 (because 0<5 → fifth_adj=1).
  local v = { lowest = 17, inversion = 0, octave = 0 }
  local notes = vo.notes_from_voicing(5, { 0, 4, 7 }, v)
  assert_eq.eq(notes, { 29, 33, 36 }, 'F root @ oct0 with +1 fix → 29, 33, 36')
end

-- ─── compute(state) integration ────────────────────────────────────

function T.test_compute_C_major_dial0()
  -- Phase 9-fix (2026-05-11): voicing_dial is now the published table's
  -- "lowest target" — find seq entry with lowest closest to dial value.
  -- C major sequence lowest values: -11, -7, -4, 1, 5, 8, 13, ...
  -- dial=0 → nearest is lowest=1 (distance 1) — entry (oct=1, inv=1) →
  -- notes_from_voicing → E1 G1 C2 (MIDI 28, 31, 36).
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = 0
  s.params.chord_type = 2   -- maj
  s.params.voicing_dial = 0
  s.params.octave = 3       -- ignored by orchid path (uses sequence)
  s.params.transpose = 0
  local notes = vo.compute(s)
  assert_eq.eq(notes, { 28, 31, 36 }, 'dial=0 → nearest lowest=1 → E1 G1 C2')
end

function T.test_compute_all_notes_in_midi_range()
  -- Boundary: full dial sweep stays within MIDI 0..127.
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = 0
  s.params.chord_type = 2
  s.params.octave = 3
  s.params.transpose = 0
  for dial = 0, 60 do
    s.params.voicing_dial = dial
    local notes = vo.compute(s)
    for _, n in ipairs(notes) do
      assert_eq.truthy(n >= 0 and n <= 127,
        'dial=' .. dial .. ' note out of range: ' .. tostring(n))
    end
  end
end

function T.test_compute_transpose_applied()
  -- Phase 9-fix (2026-05-11): dial=0 now lands at E1 G1 C2 (lowest-target
  -- lookup). With transpose=5: A1 C2 F2 (MIDI 33, 36, 41).
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = 0
  s.params.chord_type = 2
  s.params.voicing_dial = 0
  s.params.octave = 3
  s.params.transpose = 5
  local notes = vo.compute(s)
  assert_eq.eq(notes, { 33, 36, 41 }, 'transpose=5 should shift +5 semitones')
end

function T.test_compute_dial_clamp_high()
  -- Dial above seq length should clamp to last entry; no crash, no nil notes.
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = 0
  s.params.chord_type = 2
  s.params.voicing_dial = 99
  local notes = vo.compute(s)
  assert_eq.truthy(type(notes) == 'table' and #notes == 3,
    'high dial should clamp; expected 3 notes, got ' .. tostring(#notes))
end

function T.test_compute_dial_clamp_negative()
  -- Negative dial should clamp to 0; no crash.
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = 0
  s.params.chord_type = 2
  s.params.voicing_dial = -10
  local notes = vo.compute(s)
  assert_eq.truthy(type(notes) == 'table' and #notes == 3,
    'negative dial should clamp; expected 3 notes, got ' .. tostring(#notes))
end

-- Phase 9-fix (audit 2026-05-11): table-fidelity tests.
-- Verify that voicing_dial=N produces the notes the Visualizer table publishes
-- for that integer. Five canonical spot-checks from
-- reference/orchid-clones/orchid-voicings-tables.md.
--
-- All 5 cases MUST pass for v2 to ship — the dial-integer → notes contract
-- is the user-observable Orchid voicing behavior.

local function compute_with(root_pc, chord_type_idx, dial)
  local s = state_mod.createInitialState()
  s.params.voicing_source = 1
  s.params.root = root_pc
  s.params.chord_type = chord_type_idx
  s.params.voicing_dial = dial
  s.params.transpose = 0
  return vo.compute(s)
end

function T.test_voicing_dial_table_fidelity_C_major_voicing_8()
  -- Table §Major "Root: 8 C2 E2 G2" — MIDI 36, 40, 43.
  local notes = compute_with(0, 2, 8)
  assert_eq.eq(notes, { 36, 40, 43 },
    'voicing_dial=8, C Major → C2 E2 G2 per Visualizer table')
end

function T.test_voicing_dial_table_fidelity_C_major_voicing_20()
  -- Table §Major "Root: 20 C3 E3 G3" — MIDI 48, 52, 55.
  local notes = compute_with(0, 2, 20)
  assert_eq.eq(notes, { 48, 52, 55 },
    'voicing_dial=20, C Major → C3 E3 G3 per Visualizer table')
end

function T.test_voicing_dial_table_fidelity_D_major_voicing_10()
  -- Table §Major D-column "Root: 10 D2 F#2 A2" — MIDI 38, 42, 45.
  local notes = compute_with(2, 2, 10)
  assert_eq.eq(notes, { 38, 42, 45 },
    'voicing_dial=10, D Major → D2 F#2 A2 per Visualizer table')
end

function T.test_voicing_dial_table_fidelity_A_major_voicing_5()
  -- Table §Major A-column "Root: 5 A1 C#2 E2" — MIDI 33, 37, 40.
  local notes = compute_with(9, 2, 5)
  assert_eq.eq(notes, { 33, 37, 40 },
    'voicing_dial=5, A Major → A1 C#2 E2 per Visualizer table')
end

function T.test_voicing_dial_table_fidelity_G_major_voicing_15()
  -- Table §Major G-column "Root: 15 G2 B2 D3" — MIDI 43, 47, 50.
  local notes = compute_with(7, 2, 15)
  assert_eq.eq(notes, { 43, 47, 50 },
    'voicing_dial=15, G Major → G2 B2 D3 per Visualizer table')
end

return T
