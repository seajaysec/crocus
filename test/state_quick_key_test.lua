-- scripts/crocus/test/state_quick_key_test.lua
-- Phase 5 / Task 5.3 (P5, 2026-05-11): Quick-Key Select kernel reducer wiring.
--
-- Spec quotes:
--   §5.4 step 3: "In QUICK_KEY: next root-pad press →
--     key_root_pc = grid_pad_pc(x) ...
--     key_quality = "Minor" if any Min chord-type pad is held during the tap
--       else "Major"
--     key_mode = 1
--     exit QUICK_KEY, return to home"
--
--   §11 Quick-Key Select + active-root stack ramification:
--     "If user holds 2 root pads, then K2-long → enter Quick-Key, then taps a
--      3rd root pad to set key: the 3rd root pad press is consumed by Quick-Key,
--      NOT added to the active-root stack, AND does not trigger a chord. The 2
--      still-held pads remain in the stack (with their chord sounding); after
--      Quick-Key exits, the key change takes effect on the next regular trigger."
--
-- Phase 5 reopen (2026-05-11) — spec mapping:
--   spec key_root_pc → kernel params.key_root_pc
--   spec key_mode = 1 → params.key_mode = 1
--
-- Modal-scales refactor (2026-05-11) — spec mapping:
--   spec key_quality 'Minor' → params.key_quality = 1
--   spec key_quality 'Major' → params.key_quality = 0
--   spec scale_mode → params.scale_mode (preserved if valid, reset to 0
--     Natural otherwise). See findings/modal-scales-extension.md.
--
-- Previous (Phase 5 initial) collapsed these onto params.root. That was
-- wrong: params.root is the per-chord played pc (varies every press) while
-- key_root_pc is the key tonic (changes only via Quick-Key or the Key
-- screen). Per Orchid §10.3, snapRootToScale uses key_root_pc as the
-- snap reference. Setting params.root from Quick-Key would have made the
-- next regular root press overwrite the key tonic on every press.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')

local T = {}

-- ─── ENTER_QUICK_KEY reducer ──────────────────────────────────────────

function T.test_enter_quick_key_sets_active()
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'ENTER_QUICK_KEY', now = 1.5 },
    undo.createUndoRing(32))
  assert_eq.truthy(r.state.quick_key)
  assert_eq.eq(r.state.quick_key.active, true)
  assert_eq.eq(r.state.quick_key.entered_at, 1.5)
end

function T.test_enter_quick_key_default_now_zero()
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'ENTER_QUICK_KEY' },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.quick_key.entered_at, 0)
end

-- ─── Quick-Key root-tap intercept in GRID_KEY_DOWN ────────────────────

function T.test_quick_key_root_tap_sets_key_root_pc()
  -- Press R8C4 (the visible "Root" cell, cell.value=0 → pc 0).
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local prior_root = s.params.root
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_root_pc, 0, 'C key tonic from R8C4')
  assert_eq.eq(r.state.params.key_mode, 1, 'key_mode forced on')
  assert_eq.eq(r.state.params.key_quality, 0, 'no Min held → Major (key_quality=0)')
  assert_eq.eq(r.state.params.root, prior_root,
    'params.root untouched by Quick-Key (per-chord pc is distinct from key tonic)')
end

function T.test_quick_key_root_tap_e_natural()
  -- R8C7 has cell.value = 7-3 = 4 → pc 4 (E natural).
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local prior_root = s.params.root
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_root_pc, 4, 'E key tonic from R8C7')
  assert_eq.eq(r.state.params.key_quality, 0)
  assert_eq.eq(r.state.params.root, prior_root, 'params.root unchanged')
end

function T.test_quick_key_root_tap_clears_active()
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.falsy(r.state.quick_key.active, 'tap exits quick_key mode')
end

function T.test_quick_key_min_held_sets_minor_key_quality()
  -- Min chord-type pad is at R2C1 (y=1, x=1). Mark it as active first.
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  s.active_grid_keys = { { x = 1, y = 1 } }
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_quality, 1, 'Min held → key_quality=1 (Minor)')
  assert_eq.eq(r.state.params.key_root_pc, 4, 'E key tonic regardless')
end

-- ─── Modal-scales refactor: scale_mode preservation ───────────────────

function T.test_quick_key_preserves_valid_scale_mode()
  -- Start: Minor + Dorian (mode=1). Quick-Key with Min held on a new root
  -- keeps Minor; Dorian remains valid → scale_mode stays 1.
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  s.active_grid_keys = { { x = 1, y = 1 } }   -- Min held
  s.params.key_quality = 1
  s.params.scale_mode  = 1
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_quality, 1)
  assert_eq.eq(r.state.params.scale_mode, 1,
    'Minor + Dorian preserved across Quick-Key Min held')
end

function T.test_quick_key_resets_invalid_scale_mode()
  -- Start: Minor + Melodic Minor (mode=5). Quick-Key with NO Min held flips
  -- to Major. Mode 5 invalid for Major → reset to 0 (Natural).
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  -- No Min held this time.
  s.params.key_quality = 1
  s.params.scale_mode  = 5
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_quality, 0, 'flipped to Major')
  assert_eq.eq(r.state.params.scale_mode, 0,
    'Melodic Minor invalid for Major → reset to Natural')
end

function T.test_quick_key_preserves_mode_3_across_families()
  -- Start: Minor + Locrian (mode=3). Quick-Key NO Min held → Major. Mode 3
  -- is Harmonic Major (valid for Major) → preserved.
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  s.params.key_quality = 1
  s.params.scale_mode  = 3
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.key_quality, 0)
  assert_eq.eq(r.state.params.scale_mode, 3,
    'mode=3 valid in both families → preserved')
end

-- ─── Consume-but-don't-trigger ramification (spec §11) ────────────────

function T.test_quick_key_root_tap_does_not_push_active_root_stack()
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.active_root_stack, 0,
    'Quick-Key consumes press; no stack push')
end

function T.test_quick_key_root_tap_does_not_trigger_chord()
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.sounding_notes, 0,
    'Quick-Key consume does not recomputeChord')
end

function T.test_quick_key_does_not_disturb_existing_stack()
  -- Two roots already held, then a Quick-Key tap. The two should remain.
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  -- Simulate 2 roots already in stack (C, E held).
  s.active_root_stack = {
    { pc = 0, octave_offset = 0, velocity = 100 },
    { pc = 4, octave_offset = 0, velocity = 100 },
  }
  -- Player taps R8C10 (cell.value = 7 → pc 7 = G).
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 10, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.active_root_stack, 2, 'pre-existing stack untouched')
  assert_eq.eq(r.state.active_root_stack[1].pc, 0)
  assert_eq.eq(r.state.active_root_stack[2].pc, 4)
  -- Key tonic did change; per-chord root left alone.
  assert_eq.eq(r.state.params.key_root_pc, 7, 'G key tonic set')
end

-- ─── QUICK_KEY_TIMEOUT reducer ────────────────────────────────────────

function T.test_quick_key_timeout_clears_active()
  local s = state.createInitialState()
  s.quick_key = { active = true, entered_at = 0 }
  local r = state.dispatch(s, { type = 'QUICK_KEY_TIMEOUT' },
    undo.createUndoRing(32))
  assert_eq.falsy(r.state.quick_key.active, 'timeout clears active')
end

function T.test_quick_key_timeout_when_not_active_is_noop()
  local s = state.createInitialState()
  -- s.quick_key is nil from createInitialState.
  local r = state.dispatch(s, { type = 'QUICK_KEY_TIMEOUT' },
    undo.createUndoRing(32))
  -- No crash, no state mutation. quick_key still nil or active=false.
  if r.state.quick_key then
    assert_eq.falsy(r.state.quick_key.active)
  end
end

function T.test_quick_key_timeout_after_already_cleared_is_noop()
  local s = state.createInitialState()
  s.quick_key = { active = false, entered_at = 0 }
  local r = state.dispatch(s, { type = 'QUICK_KEY_TIMEOUT' },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.quick_key.active, false)
end

-- ─── Inactive Quick-Key — root press behaves normally ──────────────────

function T.test_root_press_with_no_quick_key_behaves_normally()
  -- Sanity check: without quick_key.active, the existing root-press path
  -- (push to stack, trigger if chord-type held) is unchanged.
  local s = state.createInitialState()
  -- Make sure we don't accidentally inherit quick_key from a different test.
  s.quick_key = nil
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  -- In strict + Simple play_style with no chord-type held, root push happens
  -- but no recompute. The stack should have the entry.
  assert_eq.eq(#r.state.active_root_stack, 1)
  assert_eq.eq(r.state.active_root_stack[1].pc, 4, 'E from R8C7')
end

function T.test_root_press_with_quick_key_inactive_behaves_normally()
  -- quick_key table present but active=false (e.g. after timeout) — should
  -- NOT intercept the press.
  local s = state.createInitialState()
  s.quick_key = { active = false, entered_at = 0 }
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(#r.state.active_root_stack, 1, 'normal push when not active')
end

-- ─── Phase 5 reopen (2026-05-11): subsequent root press snaps against
-- the NEW key_root_pc, not against the prior key tonic ─────────────────

function T.test_quick_key_then_root_press_snaps_against_new_key_root()
  -- Scenario: start in C-major key mode (key_root_pc=0, scale=0, key_mode=1).
  -- User enters Quick-Key, taps R8C10 (cell.value=7 → pc 7) to set key to G.
  -- Then user releases Quick-Key (consume cleared the active flag) and presses
  -- R8C5 (cell.value=2 → pc 2 = D). In G-major (key tonic 7), scale pcs are
  -- { 7, 9, 11, 0, 2, 4, 6 } = G A B C D E F#. The press of D should snap to D
  -- (already in G-major). If snap incorrectly used key_root_pc=0 (C major,
  -- scale pcs { 0,2,4,5,7,9,11 }), D is also in scale → both routes coincide
  -- for D in this case. Pick a press that distinguishes: F (cell.value=5,
  -- pc 5). F is NOT in G-major (would snap to F# or E); F IS in C-major. So
  -- a snap from F under the new key MUST NOT return F.
  local s = state.createInitialState()
  s.params.key_root_pc = 0
  s.params.key_quality = 0
  s.params.scale_mode  = 0
  s.params.key_mode = 1
  s.quick_key = { active = true, entered_at = 0 }

  -- Step 1: Quick-Key press R8C10 (pc 7 → G).
  local r1 = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 10, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r1.state.params.key_root_pc, 7, 'key tonic now G')
  assert_eq.eq(r1.state.params.key_mode, 1)
  assert_eq.eq(r1.state.quick_key.active, false, 'Quick-Key consumed')

  -- Step 2: regular root press R8C8 (cell.value=8-3=5 → pc 5 = F). With
  -- key_mode on + scale=Major + key_root_pc=7 (G), F is out-of-key.
  -- G-major pcs = { G, A, B, C, D, E, F# } = { 7, 9, 11, 0, 2, 4, 6 }. F (5)
  -- is equidistant from E (4) and F# (6); the snap's "round-half-down toward
  -- tonic" rule picks the lower-pitched neighbor → E (4).
  -- If the snap erroneously used key_root_pc=0 (C major), F is in-key and
  -- would return F (5) unchanged. So a non-5 result proves the key tonic
  -- carried over from the Quick-Key press.
  local r2 = state.dispatch(r1.state,
    { type = 'GRID_KEY_DOWN', x = 8, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r2.state.params.root, 4,
    'F press snaps to E (4) under G-major, not stays at F (5) under C-major')
  assert_eq.truthy(r2.state.params.root ~= 5,
    'snap must have used the new key_root_pc = 7 (G), not the prior 0 (C)')
end

-- Cross-check: same scenario but with key_root_pc still at C-major shows F
-- stays at F. Guards against an over-eager snap.
function T.test_root_press_under_c_major_keeps_f()
  local s = state.createInitialState()
  s.params.key_root_pc = 0
  s.params.key_quality = 0
  s.params.scale_mode  = 0
  s.params.key_mode = 1
  local r = state.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 8, y = 7, cols = 16, rows = 8 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.root, 5, 'F is in C-major; snap returns F (5)')
end

return T
