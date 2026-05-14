-- scripts/crocus/test/quick_key_test.lua
-- Phase 5 / Task 5.2 (P5, 2026-05-11): Quick-Key Select state machine module.
--
-- Pure helpers that operate on a small state table:
--   { active = bool, entered_at = number?, timeout = number?,
--     key_root_pc = int?, key_quality = 'Major'|'Minor'? }
--
-- The kernel-state integration (state.quick_key under createInitialState,
-- the GRID_KEY_DOWN consume-but-don't-trigger ramification per spec §11,
-- and the QUICK_KEY_TIMEOUT reducer action) is T5.3 — these tests are
-- pure-module behavior only.
--
-- Spec quotes:
--   §5.4 step 3: "next root-pad press → key_root_pc = grid_pad_pc(x) ...
--     key_quality = "Minor" if any Min chord-type pad is held during the
--     tap else "Major" ... exit QUICK_KEY, return to home"
--   §5.4 step 4: "Idle timeout: 3 seconds with no activity → exit without
--     changes (new param `modal_auto_dismiss_sec`, default 3, range 0.5..10)"

local assert_eq = require('assert_eq')
local qk = require('quick_key')

local T = {}

function T.test_enter_sets_active_true()
  local s = qk.enter({})
  assert_eq.truthy(s.active, 'after enter, active=true')
end

function T.test_enter_records_entered_at()
  -- Default behavior: entered_at is set (live caller passes now from a clock).
  local s = qk.enter({}, 42)
  assert_eq.eq(s.entered_at, 42)
end

-- Modal-scales refactor (2026-05-11): key_quality is now numeric
-- (0=Major, 1=Minor) to match the kernel param. on_root_tap also handles
-- scale_mode preservation (preserve if valid for new quality, else reset 0).

function T.test_on_root_tap_major_when_no_min_held()
  local s = qk.enter({}, 0)
  s = qk.on_root_tap(s, 4, false)   -- E natural, no Min held
  assert_eq.eq(s.key_root_pc, 4)
  assert_eq.eq(s.key_quality, 0, '0 = Major')
  assert_eq.falsy(s.active, 'tap exits quick-key mode')
end

function T.test_on_root_tap_minor_when_min_held()
  local s = qk.enter({}, 0)
  s = qk.on_root_tap(s, 9, true)    -- A, Min chord-type held → Minor
  assert_eq.eq(s.key_root_pc, 9)
  assert_eq.eq(s.key_quality, 1, '1 = Minor')
  assert_eq.falsy(s.active)
end

function T.test_on_root_tap_clears_active_flag()
  local s = qk.enter({}, 0)
  s = qk.on_root_tap(s, 0, false)
  assert_eq.eq(s.active, false)
end

function T.test_on_root_tap_preserves_valid_scale_mode()
  -- Minor + Dorian (mode=1). Tap a root with Min held → stays Minor; Dorian
  -- is valid for Minor → preserved.
  local s = qk.enter({}, 0)
  s.scale_mode = 1
  s = qk.on_root_tap(s, 2, true)
  assert_eq.eq(s.key_quality, 1)
  assert_eq.eq(s.scale_mode, 1, 'Dorian preserved across Quick-Key Min held')
end

function T.test_on_root_tap_resets_invalid_scale_mode()
  -- Minor + Melodic (mode=5). Tap with NO Min held → quality flips to Major.
  -- Mode 5 invalid for Major (Major has 0..3) → reset to 0 (Natural).
  local s = qk.enter({}, 0)
  s.scale_mode = 5
  s = qk.on_root_tap(s, 0, false)
  assert_eq.eq(s.key_quality, 0)
  assert_eq.eq(s.scale_mode, 0, 'Melodic Minor invalid for Major → reset to Natural')
end

function T.test_on_root_tap_mode3_valid_in_both_families()
  -- Minor + Locrian (mode=3). Tap with NO Min held → Major. Mode 3 is
  -- Harmonic Major (valid for Major) → preserved.
  local s = qk.enter({}, 0)
  s.scale_mode = 3
  s = qk.on_root_tap(s, 0, false)
  assert_eq.eq(s.key_quality, 0)
  assert_eq.eq(s.scale_mode, 3, 'mode=3 valid for both families → preserved')
end

function T.test_tick_no_timeout_when_elapsed_less()
  local s = qk.enter({}, 0)
  s.timeout = 3.0
  s = qk.tick(s, 2.5)   -- 2.5s elapsed < 3.0 timeout
  assert_eq.truthy(s.active, 'still active before timeout')
end

function T.test_tick_clears_active_when_elapsed_greater()
  local s = qk.enter({}, 0)
  s.timeout = 3.0
  s = qk.tick(s, 4.0)   -- 4s > 3s timeout
  assert_eq.falsy(s.active, 'timed out')
end

function T.test_tick_default_timeout_is_3_sec()
  -- Spec §5.4: "default 3" seconds.
  local s = qk.enter({}, 0)
  -- No explicit s.timeout → default 3.0.
  s = qk.tick(s, 4.0)
  assert_eq.falsy(s.active, 'default timeout (3s) elapsed')
end

function T.test_tick_when_inactive_is_noop()
  local s = { active = false }
  s = qk.tick(s, 100)
  assert_eq.falsy(s.active, 'still inactive')
end

function T.test_is_active_reflects_flag()
  assert_eq.eq(qk.is_active({ active = true }), true)
  assert_eq.eq(qk.is_active({ active = false }), false)
  assert_eq.eq(qk.is_active({}), false, 'missing flag → not active')
  assert_eq.eq(qk.is_active(nil), false, 'nil state → not active')
end

return T
