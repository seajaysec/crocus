-- scripts/crocus/test/harmony_test.lua
-- Plain Lua smoke tests for harmony.lua.

local assert_eq = require('assert_eq')
local harmony = require('harmony')

local T = {}

function T.test_root_names_length()
  assert_eq.eq(#harmony.ROOT_NAMES, 12)
end

function T.test_chord_types_count()
  local n = 0
  for _ in pairs(harmony.CHORD_TYPES) do n = n + 1 end
  assert_eq.eq(n, 8)
end

function T.test_buildChord_C_major_triad_no_ext()
  local notes = harmony.buildChord(0, 'maj', 0, 0)
  assert_eq.eq(notes, { 0, 4, 7 })
end

function T.test_buildChord_C_min7()
  local notes = harmony.buildChord(0, 'min', 1, 0)
  assert_eq.eq(notes, { 0, 3, 7, 10 })
end

function T.test_chordName_C_maj7()
  local name = harmony.chordName(0, 'maj', 2, 0)
  assert_eq.eq(name, 'CM7')
end

function T.test_isExtensionCompatible_m7b5_blocks_m7()
  assert_eq.falsy(harmony.isExtensionCompatible('m7b5', 'm7'))
end

function T.test_isExtensionCompatible_maj_allows_9()
  assert_eq.truthy(harmony.isExtensionCompatible('maj', '9'))
end

-- Reviewer-fix (M3, 2026-05-11): extension_interval must reject unknown
-- chord types. Without the guard, a bogus chord_type slipped past
-- isExtensionCompatible (permissive default) and yielded a numeric offset.
function T.test_extension_interval_unknown_chord_type_returns_nil()
  assert_eq.eq(harmony.extension_interval('bogus', 'normal', 0), nil)
end

-- Sanity: a known chord type with a valid bank+bit still returns a real value.
function T.test_extension_interval_maj_normal_bit2_is_9th()
  assert_eq.eq(harmony.extension_interval('maj', 'normal', 2), 14)
end

-- ─── Modal-scales refactor (2026-05-11): scale + (key_quality, scale_mode) ──

function T.test_scale_major_natural_intervals()
  -- Major Natural = Ionian: { 0,2,4,5,7,9,11 }.
  assert_eq.eq(harmony.scale(0, 0).intervals, { 0, 2, 4, 5, 7, 9, 11 })
end

function T.test_scale_minor_dorian_intervals()
  -- Minor Dorian: { 0,2,3,5,7,9,10 } (raised 6 vs Natural Minor).
  assert_eq.eq(harmony.scale(1, 1).intervals, { 0, 2, 3, 5, 7, 9, 10 })
end

function T.test_scale_major_harmonic_intervals()
  -- Harmonic Major: { 0,2,4,5,7,8,11 } (b6 vs Natural Major).
  assert_eq.eq(harmony.scale(0, 3).intervals, { 0, 2, 4, 5, 7, 8, 11 })
end

function T.test_scale_minor_melodic_intervals()
  -- Melodic Minor (ascending): { 0,2,3,5,7,9,11 }.
  assert_eq.eq(harmony.scale(1, 5).intervals, { 0, 2, 3, 5, 7, 9, 11 })
end

function T.test_scale_natural_suffix_empty()
  assert_eq.eq(harmony.scale(0, 0).suffix, '')
  assert_eq.eq(harmony.scale(1, 0).suffix, '')
end

function T.test_scale_modal_suffixes()
  assert_eq.eq(harmony.scale(0, 1).suffix, 'lyd')
  assert_eq.eq(harmony.scale(0, 2).suffix, 'mix')
  assert_eq.eq(harmony.scale(0, 3).suffix, 'har')
  assert_eq.eq(harmony.scale(1, 1).suffix, 'dor')
  assert_eq.eq(harmony.scale(1, 2).suffix, 'phr')
  assert_eq.eq(harmony.scale(1, 3).suffix, 'loc')
  assert_eq.eq(harmony.scale(1, 4).suffix, 'har')
  assert_eq.eq(harmony.scale(1, 5).suffix, 'mel')
end

function T.test_max_scale_mode_major_is_4()
  -- 2026-05-13 (user-requested): Major widened 3 → 4 to cover Pentatonic.
  assert_eq.eq(harmony.max_scale_mode(0), 4)
end

function T.test_max_scale_mode_minor_is_7()
  -- 2026-05-13: Minor widened 5 → 7 to cover Pentatonic (6) + Blues (7).
  assert_eq.eq(harmony.max_scale_mode(1), 7)
end

function T.test_is_valid_scale_mode_major_in_range()
  assert_eq.truthy(harmony.is_valid_scale_mode(0, 0))
  assert_eq.truthy(harmony.is_valid_scale_mode(0, 4))
  assert_eq.falsy(harmony.is_valid_scale_mode(0, 5),  'Major has only 0..4')
  assert_eq.falsy(harmony.is_valid_scale_mode(0, 8))
end

function T.test_is_valid_scale_mode_minor_in_range()
  assert_eq.truthy(harmony.is_valid_scale_mode(1, 0))
  assert_eq.truthy(harmony.is_valid_scale_mode(1, 7))
  assert_eq.falsy(harmony.is_valid_scale_mode(1, 8))
  assert_eq.falsy(harmony.is_valid_scale_mode(1, -1))
end

function T.test_major_pentatonic_intervals()
  -- 2026-05-13: Major Pentatonic at scale_mode 4.
  local s = harmony.scale(0, 4)
  assert_eq.eq(s.name, 'Pentatonic')
  assert_eq.eq(s.intervals, { 0, 2, 4, 7, 9 })
end

function T.test_minor_pentatonic_intervals()
  -- 2026-05-13: Minor Pentatonic at scale_mode 6.
  local s = harmony.scale(1, 6)
  assert_eq.eq(s.name, 'Pentatonic')
  assert_eq.eq(s.intervals, { 0, 3, 5, 7, 10 })
end

function T.test_blues_scale_intervals()
  -- 2026-05-13: Blues at scale_mode 7 (minor pentatonic + b5).
  local s = harmony.scale(1, 7)
  assert_eq.eq(s.name, 'Blues')
  assert_eq.eq(s.intervals, { 0, 3, 5, 6, 7, 10 })
end

function T.test_scale_invalid_mode_falls_back_to_natural()
  -- Defensive: Major + mode=8 (now out of range, was 4) → fall back to Natural.
  local s = harmony.scale(0, 8)
  assert_eq.truthy(s, 'falls back rather than nil')
  assert_eq.eq(s.intervals, { 0, 2, 4, 5, 7, 9, 11 }, 'Major Natural intervals')
end

function T.test_scale_invalid_quality_returns_nil()
  -- Unknown key_quality (e.g. 2) returns nil — caller decides.
  assert_eq.eq(harmony.scale(2, 0), nil)
end

-- ─── snapRootToScale: refactored (key_quality, scale_mode, keyRootPc) ─

function T.test_snapRootToScale_major_natural_c_snaps_csharp_to_c()
  -- Major Natural (key_quality=0, scale_mode=0), key_root_pc default 0 (C).
  -- C# (1) is equidistant from C (0) and D (2) → round-half-down → C (0).
  assert_eq.eq(harmony.snapRootToScale(1, 0, 0), 0)
end

function T.test_snapRootToScale_in_scale_pc_returns_unchanged()
  -- Pc 4 (E) is in C-major-natural → returns 4.
  assert_eq.eq(harmony.snapRootToScale(4, 0, 0), 4)
  -- Pc 4 (E) is in G-major (key_root_pc=7): pcs = {7,9,11,0,2,4,6}.
  assert_eq.eq(harmony.snapRootToScale(4, 0, 0, 7), 4)
end

function T.test_snapRootToScale_g_major_snaps_f_to_e()
  -- F (pc 5) in G-major (key_root_pc=7): pcs = {7,9,11,0,2,4,6}. F equidistant
  -- from E (4) and F# (6) → round-half-down → E (4).
  assert_eq.eq(harmony.snapRootToScale(5, 0, 0, 7), 4)
end

function T.test_snapRootToScale_minor_natural_f_minor_in_key()
  -- F Natural Minor (key_quality=1, scale_mode=0, key_root_pc=5).
  -- F-minor pcs = {5,7,8,10,0,1,3}. Pc 10 (Bb) is in scale.
  assert_eq.eq(harmony.snapRootToScale(10, 1, 0, 5), 10)
end

function T.test_snapRootToScale_major_lydian_out_of_key_pc_snaps()
  -- C Lydian (key_quality=0, scale_mode=1): pcs = {0,2,4,6,7,9,11}.
  -- F natural (pc 5) is out-of-key in Lydian (Lydian has F# not F).
  -- F snaps to nearest in-scale: F# (6) (distance 1) vs E (4) (distance 1)
  -- → round-half-down → E (4).
  assert_eq.eq(harmony.snapRootToScale(5, 0, 1, 0), 4,
    'C Lydian: F natural snaps to E (round-half-down)')
end

function T.test_snapRootToScale_minor_dorian_pc6_in_key()
  -- C Dorian (1, 1): pcs = {0,2,3,5,7,9,10}. Pc 9 (A) is in scale (Dorian
  -- has natural 6); whereas Natural Minor would have Ab (pc 8).
  assert_eq.eq(harmony.snapRootToScale(9, 1, 1, 0), 9, 'C Dorian: A is in-scale')
end

function T.test_snapRootToScale_unknown_quality_returns_input()
  -- Defensive: when scale lookup fails entirely, input is returned unchanged.
  assert_eq.eq(harmony.snapRootToScale(7, 2, 0, 0), 7)
end

-- ─── getScaleDegrees: refactored (key_quality, scale_mode) ─────────────

function T.test_getScaleDegrees_major_natural()
  local d = harmony.getScaleDegrees(0, 0)
  assert_eq.eq(#d, 7)
  assert_eq.eq(d[1].quality, 'maj')   -- I
  assert_eq.eq(d[2].quality, 'min')   -- ii
  assert_eq.eq(d[5].quality, 'maj')   -- V
  assert_eq.eq(d[7].quality, 'dim')   -- vii°
end

function T.test_getScaleDegrees_minor_natural()
  local d = harmony.getScaleDegrees(1, 0)
  -- Natural Minor: i ii° III iv v VI VII
  assert_eq.eq(d[1].quality, 'min')
  assert_eq.eq(d[2].quality, 'dim')
  assert_eq.eq(d[3].quality, 'maj')
end

function T.test_getScaleDegrees_major_lydian()
  -- Lydian: I II iii iv° V vi vii
  local d = harmony.getScaleDegrees(0, 1)
  assert_eq.eq(d[1].quality, 'maj')
  assert_eq.eq(d[2].quality, 'maj')
  assert_eq.eq(d[3].quality, 'min')
  assert_eq.eq(d[4].quality, 'dim')
  assert_eq.eq(d[5].quality, 'maj')
  assert_eq.eq(d[6].quality, 'min')
  assert_eq.eq(d[7].quality, 'min')
end

function T.test_getScaleDegrees_minor_dorian()
  -- Dorian: i ii III IV v vi° VII (per Dorian's quality table)
  local d = harmony.getScaleDegrees(1, 1)
  assert_eq.eq(d[1].quality, 'min')
  assert_eq.eq(d[2].quality, 'min')
  assert_eq.eq(d[3].quality, 'maj')
  assert_eq.eq(d[4].quality, 'maj')
  assert_eq.eq(d[5].quality, 'min')
  assert_eq.eq(d[6].quality, 'dim')
  assert_eq.eq(d[7].quality, 'maj')
end

function T.test_getScaleDegrees_minor_harmonic_has_aug_at_iii()
  -- Harmonic Minor: i ii° III+ iv V VI vii°
  local d = harmony.getScaleDegrees(1, 4)
  assert_eq.eq(d[3].quality, 'aug')
  assert_eq.eq(d[5].quality, 'maj')
end

function T.test_getScaleDegrees_invalid_returns_empty()
  -- Unknown key_quality → empty (caller treats as "no diatonic info").
  assert_eq.eq(harmony.getScaleDegrees(2, 0), {})
end

-- ─── S1 (spec-alignment, 2026-05-11): Dim+m7 = +9 (true Dim7) override ────
-- Spec §6.2: EXT_OVERRIDE = {"Dim": {"m7": 9}}. The Orchid manual labels
-- the Dim+m7 combo "Dim7" — fully-diminished (bb7), not half-diminished.
-- Without the override, Dim's m7 button stacks +10 on the dim triad
-- producing m7♭5 (half-diminished), which is already reachable via the
-- m7b5 chord-type pad — leaving Cdim7 unreachable.

function T.test_extension_interval_dim_normal_m7_returns_9_not_10()
  -- The override branch: Dim + m7 must yield +9 (bb7), not +10 (b7).
  assert_eq.eq(harmony.extension_interval('dim', 'normal', 0), 9)
end

function T.test_extension_interval_dim_normal_M7_unchanged()
  -- M7 (bit 1) on Dim must remain +11 (no override; only m7 bit is overridden).
  assert_eq.eq(harmony.extension_interval('dim', 'normal', 1), 11)
end

function T.test_extension_interval_min_normal_m7_unchanged_at_10()
  -- Override is dim-specific. min + m7 must still yield +10.
  assert_eq.eq(harmony.extension_interval('min', 'normal', 0), 10)
end

function T.test_buildChord_dim_plus_m7_produces_true_dim7()
  -- Spec §6.2 + Orchid manual §5.4: Dim+m7 must produce [0, 3, 6, 9]
  -- (fully-diminished, bb7), NOT [0, 3, 6, 10] (half-diminished).
  -- bit 0 = m7 in the normal bank.
  local result = harmony.buildChord(0, 'dim', 0x01, 0)
  assert_eq.eq(result, { 0, 3, 6, 9 })
end

function T.test_buildChord_dim_plus_M7_unchanged()
  -- Sanity: Dim + M7 (bit 1) is not overridden; should remain [0, 3, 6, 11].
  local result = harmony.buildChord(0, 'dim', 0x02, 0)
  assert_eq.eq(result, { 0, 3, 6, 11 })
end

function T.test_buildChord_min_plus_m7_unchanged()
  -- Sanity: min + m7 must still produce [0, 3, 7, 10] (m7 chord).
  local result = harmony.buildChord(0, 'min', 0x01, 0)
  assert_eq.eq(result, { 0, 3, 7, 10 })
end

-- ─── S2: spicy bank swap (natural-11 → #9) ────────────────────────
-- Per crocus-spec-alignment.md §S2: drop natural 11 from spicy bank, add
-- #9 (interval 15) so the Hendrix chord 7#9 = [0,4,7,10,15] is reachable.
-- New spicy bit order: { 'b9', '#9', '#11', 'b13' } (intervals 13,15,18,20).

function T.test_extension_interval_spicy_bit0_is_b9()
  -- After swap: bit 0 of spicy bank = b9 (interval 13).
  assert_eq.eq(harmony.extension_interval('maj', 'spicy', 0), 13)
end

function T.test_extension_interval_spicy_bit1_is_sharp9()
  -- After swap: bit 1 of spicy bank = #9 (interval 15).
  assert_eq.eq(harmony.extension_interval('maj', 'spicy', 1), 15)
end

function T.test_extension_interval_spicy_bit2_is_sharp11()
  -- After swap: bit 2 unchanged = #11 (interval 18).
  assert_eq.eq(harmony.extension_interval('maj', 'spicy', 2), 18)
end

function T.test_extension_interval_spicy_bit3_is_b13()
  -- After swap: bit 3 unchanged = b13 (interval 20).
  assert_eq.eq(harmony.extension_interval('maj', 'spicy', 3), 20)
end

function T.test_buildChord_hendrix_chord_reachable()
  -- Spec §6.3 Secret Chords: maj + m7 + #9 = Hendrix [0, 4, 7, 10, 15].
  -- m7 is bit 0 of normal bank (0x01); #9 is bit 1 of spicy bank (0x02) post-swap.
  local result = harmony.buildChord(0, 'maj', 0x01, 0x02)
  assert_eq.eq(result, { 0, 4, 7, 10, 15 })
end

function T.test_buildChord_altered_dominant_b9_sharp9()
  -- Jazz altered V: maj + m7 + b9 + #9 = [0, 4, 7, 10, 13, 15].
  local result = harmony.buildChord(0, 'maj', 0x01, 0x03)
  assert_eq.eq(result, { 0, 4, 7, 10, 13, 15 })
end

function T.test_spicy_bit_names_post_swap()
  -- Exposed bit-name array must reflect the swap (b9 first, then #9).
  assert_eq.eq(harmony.SPICY_BIT_NAMES, { 'b9', '#9', '#11', 'b13' })
end

function T.test_extension_spicy_intervals_post_swap()
  -- Natural 11 must be GONE from the spicy interval table.
  assert_eq.eq(harmony.EXTENSION_SPICY_INTERVALS['11'], nil,
    'natural 11 must be removed from spicy bank')
  assert_eq.eq(harmony.EXTENSION_SPICY_INTERVALS['#9'], 15,
    '#9 must be present at interval 15')
end

function T.test_chordName_renders_sharp9()
  -- Cmaj + m7 + #9 should render with the #9 fragment in the suffix
  -- (1 normal + 1 spicy = 2 totalCount → concatenated, not JAZZ).
  local name = harmony.chordName(0, 'maj', 0x01, 0x02)
  -- Expect '7#9' fragment after the 'C' root + '' (maj display).
  assert_eq.eq(name, 'C7#9',
    'Hendrix-style chord name should be C7#9, got: ' .. tostring(name))
end

return T
