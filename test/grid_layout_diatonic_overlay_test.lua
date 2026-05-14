-- scripts/crocus/test/grid_layout_diatonic_overlay_test.lua
-- Phase 6 / Task 6.5 (P6, 2026-05-11): Row-8 diatonic LED overlay.
--
-- Spec §6.2:
--   Behind diatonic_hint param (already exists, default 1).
--   Row 8 root pads brighten by chord-quality of scale degree:
--     Major   → ACTIVE
--     Minor   → MID_HIGH
--     Dim/Aug → MID_DIM
--     Out-of-scale → LOW (never below DIM per CLAUDE.md rule)
--   Press-overlay still wins.
--
-- Modal-scales refactor (2026-05-11):
--   * (key_quality, scale_mode) replaces single-axis scale.
--   * "Chromatic suppression" replaced by key_mode=0 suppression — when
--     no key is active there's no scale to render against.
--   * Tests below set key_mode=1 explicitly to exercise the overlay path.
--
-- Row-7 (y=7 in 0-indexed; 8th row visually) gridToZone: cell.value = x - 3.
-- So at x=3, value=0 (C "Root"); x=10, value=7 (G); x=11, value=8 (G#).
--
-- For C Major scale (key_root_pc=0), intervals = {0,2,4,5,7,9,11}.
-- Scale degree qualities (Major scale):
--   I (0)   → maj    → ACTIVE
--   ii (2)  → min    → MID_HIGH
--   iii (4) → min    → MID_HIGH
--   IV (5)  → maj    → ACTIVE
--   V (7)   → maj    → ACTIVE
--   vi (9)  → min    → MID_HIGH
--   vii (11)→ dim    → MID_DIM

local assert_eq = require('assert_eq')
local grid_layout = require('grid_layout')
local brightness = require('brightness')

local T = {}

-- Build a minimal grid_state (the flat shape that grid_layout.computeGridLEDs
-- consumes — produced by lib/ui/grid.state_to_grid_state in the production
-- code path).
local function grid_state(opts)
  opts = opts or {}
  return {
    root              = opts.root or 0,
    chord_type        = opts.chord_type or 0,
    extensions_normal = 0,
    extensions_spicy  = 0,
    -- Modal-scales refactor: two-axis (key_quality, scale_mode). Tests
    -- default to key_mode=1 to exercise the diatonic-hint overlay path
    -- (matches pre-refactor behavior where scale=0 + diatonic_hint=1
    -- always rendered overlay regardless of key_mode).
    key_quality       = opts.key_quality or 0,
    scale_mode        = opts.scale_mode or 0,
    key_mode          = (opts.key_mode == nil) and 1 or opts.key_mode,
    key_root_pc       = opts.key_root_pc or 0,
    arp_enabled       = 0,
    bass_enabled      = 0,
    voicing_dial      = 0,
    voicing_dial_min  = -4, voicing_dial_max = 4,
    octave            = 3, octave_min = 1, octave_max = 7,
    anchor            = 0,
    diatonic_hint     = (opts.diatonic_hint == nil) and 1 or opts.diatonic_hint,
    hold_mode         = 1,
    arp_rate          = 0, arp_rate_min = 0, arp_rate_max = 8,
    arp_mode          = 0, arp_mode_min = 0, arp_mode_max = 3,
    perf_mode         = 0, perf_mode_min = 0, perf_mode_max = 7,  -- post-S3
    bass_dial         = 0, bass_dial_min = -2, bass_dial_max = 2,
    beats_running     = 0,
    beat_div = 1, beat_div_min = 1, beat_div_max = 16,
    beats_volume = 0, beats_volume_min = 0, beats_volume_max = 1,
    beat_pattern = 1, beat_pattern_min = 1, beat_pattern_max = 1,
    bass_voice = 1, bass_voice_min = 1, bass_voice_max = 1,
    active_keys = opts.active_keys or {},
  }
end

-- Helper: get the brightness at (x, y=7) in the rendered grid. y=7 in
-- 0-indexed coordinates → row 8 in 1-indexed grid[y+1] = grid[8].
local function r8_brightness(state, x)
  local leds = grid_layout.computeGridLEDs(state, 16, 8)
  return leds[8][x + 1]
end

-- ─── C Major scale (default) — diatonic_hint = 1 ─────────────────────

function T.test_c_major_tonic_is_active()
  -- x=3 → value=0 → pc=0 (C) → I (maj) → ACTIVE.
  local b = r8_brightness(grid_state(), 3)
  assert_eq.eq(b, brightness.ACTIVE, 'C Major I = Major = ACTIVE')
end

function T.test_c_major_supertonic_is_mid_high()
  -- x=5 → value=2 → pc=2 (D) → ii (min) → MID_HIGH.
  local b = r8_brightness(grid_state(), 5)
  assert_eq.eq(b, brightness.MID_HIGH, 'C Major ii = Minor = MID_HIGH')
end

function T.test_c_major_dominant_is_active()
  -- x=10 → value=7 → pc=7 (G) → V (maj) → ACTIVE.
  local b = r8_brightness(grid_state(), 10)
  assert_eq.eq(b, brightness.ACTIVE, 'C Major V = Major = ACTIVE')
end

function T.test_c_major_subdominant_is_active()
  -- x=8 → value=5 → pc=5 (F) → IV (maj) → ACTIVE.
  local b = r8_brightness(grid_state(), 8)
  assert_eq.eq(b, brightness.ACTIVE, 'C Major IV = Major = ACTIVE')
end

function T.test_c_major_submediant_is_mid_high()
  -- x=12 → value=9 → pc=9 (A) → vi (min) → MID_HIGH.
  local b = r8_brightness(grid_state(), 12)
  assert_eq.eq(b, brightness.MID_HIGH, 'C Major vi = Minor = MID_HIGH')
end

function T.test_c_major_leading_tone_is_mid_dim()
  -- x=14 → value=11 → pc=11 (B) → vii° (dim) → MID_DIM.
  local b = r8_brightness(grid_state(), 14)
  assert_eq.eq(b, brightness.MID_DIM, 'C Major vii° = Dim = MID_DIM')
end

function T.test_c_major_g_sharp_out_of_scale_is_low()
  -- x=11 → value=8 → pc=8 (G#) → out-of-scale → LOW.
  local b = r8_brightness(grid_state(), 11)
  assert_eq.eq(b, brightness.LOW,
    'G# is out-of-scale in C Major → LOW (never below DIM)')
end

-- ─── A Major (key_root_pc = 9) — scale rotated ────────────────────────

function T.test_a_major_tonic_is_active()
  -- A Major: tonic = A (pc 9). x=0 → value=-3 → pc=9 (A).
  local s = grid_state({ key_quality = 0, scale_mode = 0, key_root_pc = 9 })
  local b = r8_brightness(s, 0)
  assert_eq.eq(b, brightness.ACTIVE, 'A Major I (A) = Major = ACTIVE')
end

function T.test_a_major_c_natural_out_of_scale_is_low()
  -- A Major intervals from pc 9: {9, 11, 1, 2, 4, 6, 8}. C (pc 0) is NOT in
  -- A Major. x=3 → value=0 → pc=0.
  local s = grid_state({ key_quality = 0, scale_mode = 0, key_root_pc = 9 })
  local b = r8_brightness(s, 3)
  assert_eq.eq(b, brightness.LOW, 'C natural is out-of-scale in A Major → LOW')
end

-- ─── C Natural Minor ──────────────────────────────────────────────────

function T.test_c_natural_minor_tonic_is_mid_high()
  -- Minor + Natural (key_quality=1, scale_mode=0): i is min → MID_HIGH.
  local s = grid_state({ key_quality = 1, scale_mode = 0, key_root_pc = 0 })
  local b = r8_brightness(s, 3)
  assert_eq.eq(b, brightness.MID_HIGH, 'C Natural Minor i = Minor = MID_HIGH')
end

function T.test_c_natural_minor_c_sharp_out_of_scale_is_low()
  -- C Natural Minor intervals: {0,2,3,5,7,8,10}. C# (pc 1) is out-of-scale.
  -- x=4 → value=1 → pc=1.
  local s = grid_state({ key_quality = 1, scale_mode = 0, key_root_pc = 0 })
  local b = r8_brightness(s, 4)
  assert_eq.eq(b, brightness.LOW, 'C# is out-of-scale in C Natural Minor → LOW')
end

-- ─── Modal scale: Major Lydian (key_quality=0, scale_mode=1) ─────────

function T.test_c_lydian_sharp_4_is_mid_dim()
  -- C Lydian: I II iii iv° V vi vii. Degree iv is the #4 = F# (pc 6),
  -- and iv° is Dim → MID_DIM.
  -- x=9 → value=6 → pc=6 (F#).
  local s = grid_state({ key_quality = 0, scale_mode = 1, key_root_pc = 0 })
  local b = r8_brightness(s, 9)
  assert_eq.eq(b, brightness.MID_DIM, 'C Lydian iv° (F#) = Dim = MID_DIM')
end

function T.test_c_lydian_f_natural_out_of_scale()
  -- C Lydian intervals: {0,2,4,6,7,9,11}. F natural (pc 5) is NOT in scale
  -- (Lydian has F# not F). x=8 → value=5 → pc=5.
  local s = grid_state({ key_quality = 0, scale_mode = 1, key_root_pc = 0 })
  local b = r8_brightness(s, 8)
  assert_eq.eq(b, brightness.LOW, 'F natural out-of-scale in C Lydian → LOW')
end

-- ─── Modal scale: Minor Dorian (key_quality=1, scale_mode=1) ─────────

function T.test_c_dorian_natural_6_is_dim()
  -- C Dorian: i ii III IV v vi° VII. Degree vi (natural 6 = A, pc 9) is
  -- diminished → MID_DIM. x=12 → value=9 → pc=9.
  local s = grid_state({ key_quality = 1, scale_mode = 1, key_root_pc = 0 })
  local b = r8_brightness(s, 12)
  assert_eq.eq(b, brightness.MID_DIM, 'C Dorian vi° (A) = Dim = MID_DIM')
end

function T.test_c_dorian_iv_is_major()
  -- C Dorian degree IV (= F, pc 5) → Major → ACTIVE. x=8 → pc=5.
  local s = grid_state({ key_quality = 1, scale_mode = 1, key_root_pc = 0 })
  local b = r8_brightness(s, 8)
  assert_eq.eq(b, brightness.ACTIVE, 'C Dorian IV (F) = Major = ACTIVE')
end

-- ─── diatonic_hint = 0 → legacy fall-through ──────────────────────────

function T.test_diatonic_hint_disabled_uses_legacy_brightness()
  -- With diatonic_hint = 0, the legacy rule kicks in:
  --   cell.value == 0 → ACTIVE
  --   in inScalePCs   → MID_HIGH
  --   else            → MID_DIM
  -- x=3 → value=0 (C "Root") → ACTIVE under legacy.
  local s = grid_state({ diatonic_hint = 0 })
  local b = r8_brightness(s, 3)
  assert_eq.eq(b, brightness.ACTIVE,
    'diatonic_hint=0 → legacy: cell.value=0 → ACTIVE (cell at x=3)')
end

function T.test_diatonic_hint_disabled_out_of_scale_is_mid_dim()
  -- Legacy: G# is out-of-scale → MID_DIM. With Phase 6 (diatonic_hint=1),
  -- it would be LOW.
  local s = grid_state({ diatonic_hint = 0 })
  local b = r8_brightness(s, 11)   -- value=8, pc=8 (G#)
  assert_eq.eq(b, brightness.MID_DIM, 'legacy: G# out-of-scale → MID_DIM')
end

-- ─── key_mode=0 → overlay suppressed (replaces Chromatic suppression) ──

function T.test_key_mode_off_suppresses_overlay()
  -- Modal-scales refactor (2026-05-11): Chromatic enum dropped; key_mode=0
  -- IS the "no scale filtering" state. The diatonic-hint overlay requires
  -- key_mode=1 — with key_mode=0 we fall through to the legacy ACTIVE-or-
  -- MID_HIGH rule and ALL pcs are considered in-scale (every cell paints
  -- as if Chromatic).
  local s = grid_state({ key_mode = 0 })
  local b_root = r8_brightness(s, 3)
  assert_eq.eq(b_root, brightness.ACTIVE,
    'key_mode=0: x=3 cell.value=0 → ACTIVE via legacy fall-through')
  local b_other = r8_brightness(s, 11)  -- pc=8; all pcs in-scale → MID_HIGH
  assert_eq.eq(b_other, brightness.MID_HIGH,
    'key_mode=0 mirrors Chromatic: every pc in-scale via legacy → MID_HIGH')
end

-- ─── Press-overlay wins ────────────────────────────────────────────────

function T.test_press_overlay_always_wins()
  -- Press-overlay (active_keys) sets the cell to ACTIVE regardless of the
  -- diatonic-overlay computation. x=11 (G#) would be LOW under Phase 6 but
  -- ACTIVE when pressed.
  local s = grid_state({ active_keys = { { x = 11, y = 7 } } })
  local b = r8_brightness(s, 11)
  assert_eq.eq(b, brightness.ACTIVE,
    'press-overlay (active_keys) wins over diatonic dimming')
end

return T
