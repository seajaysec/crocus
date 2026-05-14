-- scripts/crocus/test/views_hint_test.lua
-- Phase 6 / Task 6.4 (P6, 2026-05-11): Hint 4-page enhancement.
--
-- Spec §6.1:
--   page 1 — Triads
--   page 2 — 7th chords
--   page 3 — Substitutions
--   page 4 — Modal interchange
--
-- K2-short on the Hint view cycles pages 1→2→3→4→1 (router emits
-- CYCLE_HINT_PAGE; reducer bumps state.hint_page).
--
-- This test asserts the view's render_lines returns the correct content
-- for each page, plus the CYCLE_HINT_PAGE reducer wraps correctly.

local assert_eq = require('assert_eq')
local hint = require('hint')

local T = {}

-- Helper: state in C Major Natural with anchor on tonic, hint_page
-- configurable. Modal-scales refactor (2026-05-11): (key_quality,
-- scale_mode) replaces scale.
local function default_state(page)
  return {
    params = {
      root = 0,
      key_quality = 0,
      scale_mode  = 0,
      key_root_pc = 0,
      diatonic_hint = 1,
    },
    anchor = 0,
    hint_page = page or 1,
  }
end

-- ─── Top-strip / page indicator ─────────────────────────────────────────

function T.test_render_lines_page_indicator_page_1()
  local lines = hint.render_lines(default_state(1))
  -- Top strip carries "Hints p1/4 triads".
  assert_eq.truthy(lines[1]:find('p1/4', 1, true) ~= nil,
    'p1/4 indicator, got: ' .. lines[1])
  assert_eq.truthy(lines[1]:find('triads', 1, true) ~= nil,
    'triads label, got: ' .. lines[1])
end

function T.test_render_lines_page_indicator_page_2()
  local lines = hint.render_lines(default_state(2))
  assert_eq.truthy(lines[1]:find('p2/4', 1, true) ~= nil)
  assert_eq.truthy(lines[1]:find('7ths', 1, true) ~= nil)
end

function T.test_render_lines_page_indicator_page_3()
  local lines = hint.render_lines(default_state(3))
  assert_eq.truthy(lines[1]:find('p3/4', 1, true) ~= nil)
  assert_eq.truthy(lines[1]:find('subs', 1, true) ~= nil)
end

function T.test_render_lines_page_indicator_page_4()
  local lines = hint.render_lines(default_state(4))
  assert_eq.truthy(lines[1]:find('p4/4', 1, true) ~= nil)
  assert_eq.truthy(lines[1]:find('modal', 1, true) ~= nil)
end

-- ─── Page 1: Triads (chord_suggestions.next_chords) ───────────────────

function T.test_page_1_triads_shows_suggestions()
  -- C Major, anchor on I → next_chords returns V, IV, vi.
  local lines = hint.render_lines(default_state(1))
  -- Row 1 (top suggestion = V → "G").
  assert_eq.truthy(lines[2]:find('V', 1, true) ~= nil,
    'page 1 row 1 contains V, got: ' .. lines[2])
end

-- ─── Page 2: 7th chords ─────────────────────────────────────────────────

function T.test_page_2_shows_7th_chord_labels()
  local lines = hint.render_lines(default_state(2))
  -- Row 1 = I maj7 (first diatonic 7th in Major).
  assert_eq.truthy(lines[2]:find('I', 1, true) ~= nil
                    and lines[2]:find('maj7', 1, true) ~= nil,
    'page 2 row 1 = "I maj7", got: ' .. lines[2])
  -- Row 2 = ii m7.
  assert_eq.truthy(lines[3]:find('ii', 1, true) ~= nil
                    and lines[3]:find('m7', 1, true) ~= nil,
    'page 2 row 2 = "ii m7", got: ' .. lines[3])
end

-- ─── Page 3: Substitutions ──────────────────────────────────────────────

function T.test_page_3_shows_substitution_arrows()
  local lines = hint.render_lines(default_state(3))
  -- Substitutions render as "from -> to" rows. At least one of the 3 subs
  -- should contain '->' (sub arrow).
  local found = false
  for i = 2, 4 do
    if lines[i] and lines[i]:find('->', 1, true) ~= nil then found = true end
  end
  assert_eq.truthy(found, 'page 3 contains at least one sub arrow')
end

-- ─── Page 4: Modal interchange ─────────────────────────────────────────

function T.test_page_4_shows_borrowed_chords()
  local lines = hint.render_lines(default_state(4))
  -- C Major borrows from C Natural Minor; row 1 = bIII (Eb).
  assert_eq.truthy(lines[2]:find('bIII', 1, true) ~= nil
                    or lines[2]:find('iv', 1, true) ~= nil
                    or lines[2]:find('bVI', 1, true) ~= nil,
    'page 4 row 1 contains a borrowed-chord label, got: ' .. lines[2])
end

-- ─── CYCLE_HINT_PAGE reducer ────────────────────────────────────────────

function T.test_cycle_hint_page_initial_value_is_1()
  local state = require('state')
  local s = state.createInitialState()
  assert_eq.eq(s.hint_page, 1, 'default hint_page = 1 (triads)')
end

function T.test_cycle_hint_page_advances_1_to_2()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'CYCLE_HINT_PAGE' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.hint_page, 2)
end

function T.test_cycle_hint_page_wraps_4_to_1()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.hint_page = 4
  local r = state.dispatch(s, { type = 'CYCLE_HINT_PAGE' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.hint_page, 1)
end

function T.test_cycle_hint_page_full_cycle()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local ring = undo.createUndoRing(8)
  local r = state.dispatch(s,    { type = 'CYCLE_HINT_PAGE' }, ring); ring = r.undoRing
  assert_eq.eq(r.state.hint_page, 2)
  r = state.dispatch(r.state,    { type = 'CYCLE_HINT_PAGE' }, ring); ring = r.undoRing
  assert_eq.eq(r.state.hint_page, 3)
  r = state.dispatch(r.state,    { type = 'CYCLE_HINT_PAGE' }, ring); ring = r.undoRing
  assert_eq.eq(r.state.hint_page, 4)
  r = state.dispatch(r.state,    { type = 'CYCLE_HINT_PAGE' }, ring); ring = r.undoRing
  assert_eq.eq(r.state.hint_page, 1, 'wrap 4 → 1')
end

return T
