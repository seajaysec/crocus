-- scripts/crocus/test/state_scale_mode_test.lua
-- Modal-scales refactor (2026-05-11): state.lua reducer must
--   * clamp scale_mode SET_PARAM values to the current key_quality's max
--   * reset scale_mode to 0 (Natural) when key_quality changes to a
--     family in which the current scale_mode is invalid
--
-- See reference/orchid-clones/findings/modal-scales-extension.md for the
-- "Recommended: when Quick-Key writes a new quality and the current
--  scale_mode isn't valid for that quality, reset scale_mode to Natural"
-- decision (extended here to all SET_PARAM key_quality writes).

local assert_eq = require('assert_eq')
local state     = require('state')
local undo      = require('undo')

local T = {}

-- ─── SET_PARAM key_quality: scale_mode preserved or reset ──────────────

function T.test_key_quality_flip_preserves_valid_scale_mode()
  -- Start: Minor + scale_mode=3 (Locrian). Flip to Major. Major has 0..3
  -- (Natural/Lydian/Mixolydian/Harmonic Major) — mode 3 is valid → preserved.
  local s = state.createInitialState()
  s.params.key_quality = 1
  s.params.scale_mode  = 3   -- Locrian under Minor, Harmonic Major under Major
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'key_quality', value = 0 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.key_quality, 0)
  assert_eq.eq(r.state.params.scale_mode, 3,
    'mode=3 valid for Major (Harmonic Major) → preserved')
end

function T.test_key_quality_flip_resets_invalid_scale_mode()
  -- Start: Minor + scale_mode=5 (Melodic Minor). Flip to Major. Major max
  -- is 3 → mode 5 invalid → reset to 0 (Natural).
  local s = state.createInitialState()
  s.params.key_quality = 1
  s.params.scale_mode  = 5
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'key_quality', value = 0 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.key_quality, 0)
  assert_eq.eq(r.state.params.scale_mode, 0,
    'mode=5 invalid for Major → reset to Natural')
end

function T.test_key_quality_minor_to_major_mode_2_preserved()
  -- Minor + mode=2 (Phrygian) → Major. Major mode=2 is Mixolydian (valid).
  local s = state.createInitialState()
  s.params.key_quality = 1
  s.params.scale_mode  = 2
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'key_quality', value = 0 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.scale_mode, 2,
    'mode=2 valid in both families → preserved across flip')
end

function T.test_key_quality_major_to_minor_mode_3_preserved()
  -- Major + mode=3 (Harmonic Major) → Minor. Minor mode=3 is Locrian (valid).
  local s = state.createInitialState()
  s.params.key_quality = 0
  s.params.scale_mode  = 3
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'key_quality', value = 1 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.scale_mode, 3, 'mode=3 valid for Minor → preserved')
end

-- ─── SET_PARAM scale_mode: clamped to current family's max ─────────────

function T.test_scale_mode_clamped_for_major()
  -- 2026-05-13: Major caps at 4 (was 3 before Pentatonic). Set scale_mode=7
  -- (out of Major range) → clamp to 4.
  local s = state.createInitialState()
  s.params.key_quality = 0
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'scale_mode', value = 7 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.scale_mode, 4,
    'Major-family clamps scale_mode 7 → 4 (max for Major after Pentatonic)')
end

function T.test_scale_mode_allowed_for_minor()
  -- Minor accepts 0..5. Set scale_mode=5 (Melodic Minor) → stays 5.
  local s = state.createInitialState()
  s.params.key_quality = 1
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'scale_mode', value = 5 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.scale_mode, 5)
end

function T.test_scale_mode_negative_clamped_to_zero()
  local s = state.createInitialState()
  s.params.key_quality = 0
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'scale_mode', value = -3 },
    undo.createUndoRing(8))
  assert_eq.eq(r.state.params.scale_mode, 0)
end

return T
