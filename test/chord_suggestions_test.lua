-- scripts/crocus/test/chord_suggestions_test.lua
-- Phase 6 / Task 6.4 (P6, 2026-05-11): Hint pages 2-4 helpers.
-- Modal-scales refactor (2026-05-11): all helpers take
-- (key_quality, scale_mode) instead of single-axis scale.
--
-- Spec §6.1 hint pages:
--   page 1: triads (existing next_chords — covered by hint behavior in view tests)
--   page 2: 7th chords            (M.diatonic_7ths)
--   page 3: substitutions         (M.substitutions)
--   page 4: modal interchange     (M.modal_interchange)

local assert_eq = require('assert_eq')
local cs = require('chord_suggestions')

local T = {}

-- ─── diatonic_7ths ─────────────────────────────────────────────────────

function T.test_diatonic_7ths_major_natural_returns_7_entries()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(#list, 7, 'Major Natural has 7 diatonic 7ths')
end

function T.test_diatonic_7ths_major_natural_ii_is_m7()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(list[2].ext, 'm7')
  assert_eq.eq(list[2].roman, 'ii')
end

function T.test_diatonic_7ths_major_natural_v_is_dominant_7()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(list[5].ext, '7')
  assert_eq.eq(list[5].roman, 'V')
end

function T.test_diatonic_7ths_major_natural_i_is_maj7()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(list[1].ext, 'maj7')
  assert_eq.eq(list[1].roman, 'I')
end

function T.test_diatonic_7ths_major_natural_vii_is_m7b5()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(list[7].ext, 'm7b5')
end

function T.test_diatonic_7ths_minor_natural_first_is_m7()
  local list = cs.diatonic_7ths(1, 0)
  assert_eq.eq(list[1].ext, 'm7')
end

function T.test_diatonic_7ths_minor_dorian_iv_is_maj7()
  -- Dorian: i ii III IV v vi° VII. Degree IV is maj → maj7.
  local list = cs.diatonic_7ths(1, 1)
  assert_eq.eq(list[4].ext, 'maj7')
end

function T.test_diatonic_7ths_major_lydian_iv_is_m7b5()
  -- Lydian degree iv° is dim → m7b5.
  local list = cs.diatonic_7ths(0, 1)
  assert_eq.eq(list[4].ext, 'm7b5')
end

function T.test_diatonic_7ths_invalid_returns_empty()
  -- Unknown key_quality → empty.
  assert_eq.eq(#cs.diatonic_7ths(2, 0), 0)
end

function T.test_diatonic_7ths_label_combines_roman_and_ext()
  local list = cs.diatonic_7ths(0, 0)
  assert_eq.eq(list[5].label, 'V 7')
  assert_eq.eq(list[2].label, 'ii m7')
end

-- ─── substitutions ─────────────────────────────────────────────────────

function T.test_substitutions_major_natural_returns_at_least_3()
  local list = cs.substitutions(0, 0)
  assert_eq.truthy(#list >= 3,
    'Major Natural subs: at least 3 sensible entries, got: ' .. #list)
end

function T.test_substitutions_major_natural_includes_tritone_sub()
  -- Spec §6.1: "tritone sub for V7" → V7 → bII7.
  local list = cs.substitutions(0, 0)
  local found = false
  for _, e in ipairs(list) do
    if e.to == 'bII7' or (e.from == 'V7' and e.to:find('bII', 1, true)) then
      found = true
      break
    end
  end
  assert_eq.truthy(found, 'tritone sub V7 → bII7 present')
end

function T.test_substitutions_major_natural_includes_relative_major_proxy()
  -- Spec §6.1: "iii → I (relative-major)".
  local list = cs.substitutions(0, 0)
  local found = false
  for _, e in ipairs(list) do
    if e.from == 'iii' and e.to == 'I' then found = true end
  end
  assert_eq.truthy(found, 'iii → I relative major proxy')
end

function T.test_substitutions_minor_dorian_distinct_from_natural()
  -- Dorian has its own table (e.g. IV→iv natural-6 reference).
  local list = cs.substitutions(1, 1)
  assert_eq.truthy(#list >= 3, 'Dorian subs: at least 3 entries')
  local found_dorian_specific = false
  for _, e in ipairs(list) do
    if e.reason:find('Dorian', 1, true) or e.reason:find('natural 6', 1, true) then
      found_dorian_specific = true
    end
  end
  assert_eq.truthy(found_dorian_specific,
    'Dorian table includes a characteristic mode-specific entry')
end

function T.test_substitutions_minor_harmonic_has_V7()
  local list = cs.substitutions(1, 4)
  local found = false
  for _, e in ipairs(list) do
    if e.from == 'V7' or e.from:find('V7', 1, true) then found = true end
  end
  assert_eq.truthy(found, 'Harmonic Minor: V7 sub present')
end

function T.test_substitutions_invalid_returns_empty()
  -- Unknown key_quality → falls through to nil → empty.
  assert_eq.eq(#cs.substitutions(2, 0), 0)
end

-- ─── modal_interchange ─────────────────────────────────────────────────

function T.test_modal_interchange_c_major_borrows_from_c_minor()
  -- C Major Natural (key_quality=0, scale_mode=0, root_pc=0).
  local list = cs.modal_interchange(0, 0, 0)
  assert_eq.eq(#list, 4, 'Major borrowing from parallel minor: 4 entries')

  assert_eq.eq(list[1].label, 'bIII')
  assert_eq.eq(list[1].root_pc, 3)
  assert_eq.eq(list[1].quality, 'maj')

  assert_eq.eq(list[2].label, 'iv')
  assert_eq.eq(list[2].root_pc, 5)
  assert_eq.eq(list[2].quality, 'min')

  assert_eq.eq(list[3].label, 'bVI')
  assert_eq.eq(list[3].root_pc, 8)
  assert_eq.eq(list[3].quality, 'maj')

  assert_eq.eq(list[4].label, 'bVII')
  assert_eq.eq(list[4].root_pc, 10)
  assert_eq.eq(list[4].quality, 'maj')
end

function T.test_modal_interchange_a_major_root_pcs_shift()
  local list = cs.modal_interchange(0, 0, 9)
  assert_eq.eq(list[1].root_pc, 0,  'bIII of A Major = C')
  assert_eq.eq(list[2].root_pc, 2,  'iv of A Major = D')
  assert_eq.eq(list[3].root_pc, 5,  'bVI of A Major = F')
  assert_eq.eq(list[4].root_pc, 7,  'bVII of A Major = G')
end

function T.test_modal_interchange_natural_minor_borrows_from_major()
  local list = cs.modal_interchange(1, 0, 0)
  assert_eq.eq(#list, 4)
  assert_eq.eq(list[1].label, 'III')
  assert_eq.eq(list[1].root_pc, 4)
  assert_eq.eq(list[2].label, 'IV')
  assert_eq.eq(list[2].root_pc, 5)
end

function T.test_modal_interchange_major_lydian_borrows_from_minor()
  -- Modal modes borrow from their parallel-family Natural. Major Lydian
  -- borrows from Minor Natural.
  local list = cs.modal_interchange(0, 1, 0)
  assert_eq.eq(#list, 4)
  assert_eq.eq(list[1].label, 'bIII', 'Lydian → borrows bIII from parallel minor')
end

function T.test_modal_interchange_minor_dorian_borrows_from_major()
  local list = cs.modal_interchange(1, 1, 0)
  assert_eq.eq(#list, 4)
  assert_eq.eq(list[1].label, 'III', 'Dorian → borrows III from parallel major')
end

function T.test_modal_interchange_uses_default_root_pc_zero()
  -- Calling without explicit root_pc defaults to 0.
  local list = cs.modal_interchange(0, 0)
  assert_eq.truthy(#list > 0)
  assert_eq.eq(list[1].root_pc, 3,  'default root_pc = 0 → bIII = Eb (pc 3)')
end

return T
