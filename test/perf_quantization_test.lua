-- scripts/crocus/test/perf_quantization_test.lua
-- Tier A (crocus-spec-alignment §17, Orchid spec §17 + §4.3, 2026-05-13).
--
-- Quantization snaps per-note t_offset_sec in Strum / Slop / Harp planners
-- to a grid implied by the active division and BPM. None (index 0) is the
-- pass-through case (default). Pattern + Arp are NOT quantized (already
-- BPM-locked to a discrete step rate).
--
-- Grid math at BPM=120 (beat_sec = 0.5):
--   1/32 → 0.5 * 4/32 = 0.0625
--   1/16 → 0.5 * 4/16 = 0.125
--   1/8  → 0.5 * 4/8  = 0.25
--   1/4  → 0.5 * 4/4  = 0.5
--   1/16t → 0.125 / 1.5 ≈ 0.0833
--   1/8t  → 0.25 / 1.5 ≈ 0.1667

local assert_eq = require('assert_eq')
local pm = require('perf_mode')

local T = {}

-- helper: float near-equal within 1ms
local function near(a, b)
  return math.abs(a - b) < 0.001
end

-- ─── M.quantize_delay direct ─────────────────────────────────────────

function T.test_quantize_delay_none_is_passthrough()
  assert_eq.eq(pm.quantize_delay(0.123, 0, 120), 0.123,
    'division=0 means no snap')
end

function T.test_quantize_delay_zero_input()
  assert_eq.eq(pm.quantize_delay(0, 4, 120), 0,
    't=0 returns 0 regardless of grid')
end

function T.test_quantize_delay_negative_input_passthrough()
  -- Defensive: negative t (clamped upstream) should pass through unchanged.
  assert_eq.eq(pm.quantize_delay(-0.05, 4, 120), -0.05)
end

function T.test_quantize_delay_nil_inputs()
  assert_eq.eq(pm.quantize_delay(nil, 4, 120), 0, 'nil t → 0')
  assert_eq.eq(pm.quantize_delay(0.1, nil, 120), 0.1, 'nil div → passthrough')
  assert_eq.eq(pm.quantize_delay(0.1, 4, nil), 0.1, 'nil bpm → passthrough')
  assert_eq.eq(pm.quantize_delay(0.1, 4, 0), 0.1, 'bpm=0 → passthrough')
end

function T.test_quantize_delay_quarter_at_120bpm()
  -- 0.4s + 1/4 grid (0.5s) → nearest is 0.5
  assert(near(pm.quantize_delay(0.4, 4, 120), 0.5),
    'expected ~0.5 got ' .. tostring(pm.quantize_delay(0.4, 4, 120)))
end

function T.test_quantize_delay_sixteenth_at_120bpm()
  -- 0.20s + 1/16 grid (0.125s) → round(0.20/0.125)=2 → 0.25
  assert(near(pm.quantize_delay(0.20, 2, 120), 0.25),
    'expected ~0.25 got ' .. tostring(pm.quantize_delay(0.20, 2, 120)))
end

function T.test_quantize_delay_thirty_second_snap()
  -- 0.10s + 1/32 grid (0.0625s) → round(0.10/0.0625)=2 → 0.125
  assert(near(pm.quantize_delay(0.10, 1, 120), 0.125),
    'expected ~0.125 got ' .. tostring(pm.quantize_delay(0.10, 1, 120)))
end

function T.test_quantize_delay_eighth_triplet()
  -- 1/8t grid at BPM=120: 0.25 / 1.5 ≈ 0.16667
  local q = pm.quantize_delay(0.30, 6, 120)
  assert(near(q, 0.33333) or near(q, 0.16667),
    'expected ~0.16667 or ~0.33333, got ' .. tostring(q))
end

function T.test_quantize_delay_grid_scales_with_bpm()
  -- 60 BPM: beat_sec = 1.0; 1/8 grid = 0.5s. 0.4s snaps to 0.5.
  assert(near(pm.quantize_delay(0.4, 3, 60), 0.5),
    'expected ~0.5 at 60bpm, got ' .. tostring(pm.quantize_delay(0.4, 3, 60)))
  -- 240 BPM: beat_sec = 0.25; 1/8 grid = 0.125s. 0.4s rounds to 0.375.
  assert(near(pm.quantize_delay(0.4, 3, 240), 0.375),
    'expected ~0.375 at 240bpm, got ' .. tostring(pm.quantize_delay(0.4, 3, 240)))
end

-- ─── plan_strum integration ──────────────────────────────────────────

function T.test_strum_quantized_off_matches_pre_tier_a()
  local notes = { 60, 64, 67, 72 }
  local ev = pm.planEvents(notes, pm.PERF_MODES.STRUM,
    { strum_speed = 30, quantization = 0, bpm = 120 })
  -- 30ms stagger: 0, 0.03, 0.06, 0.09
  assert(near(ev[1].t_offset_sec, 0.00))
  assert(near(ev[2].t_offset_sec, 0.03))
  assert(near(ev[3].t_offset_sec, 0.06))
  assert(near(ev[4].t_offset_sec, 0.09))
end

function T.test_strum_quantized_to_sixteenth_collapses_to_grid()
  -- 100ms stagger at BPM=120, snap to 1/16 (0.125s):
  -- t=[0, 0.1, 0.2, 0.3] → [0, 0.125, 0.25, 0.25].
  -- The 4th event also rounds to 0.25 (0.30 / 0.125 = 2.4 → round 2).
  local notes = { 60, 64, 67, 72 }
  local ev = pm.planEvents(notes, pm.PERF_MODES.STRUM,
    { strum_speed = 100, quantization = 2, bpm = 120 })
  assert(near(ev[1].t_offset_sec, 0.000))
  assert(near(ev[2].t_offset_sec, 0.125))
  assert(near(ev[3].t_offset_sec, 0.250))
  -- e4 snaps DOWN to 0.250 (not 0.375) because 0.30 is closer to 0.25.
  assert(near(ev[4].t_offset_sec, 0.250),
    'e4 expected 0.250 got ' .. tostring(ev[4].t_offset_sec))
end

-- ─── plan_slop integration ───────────────────────────────────────────

function T.test_slop_quantized_snaps_post_jitter()
  -- SLOP plans: base_sec=50ms cascade + ±jitter. With quantization, the
  -- post-jitter t_offset is snapped. slop_amount=0 → zero jitter, so the
  -- t values are deterministic [0, 0.05, 0.10, 0.15]; with 1/16 grid
  -- (0.125s at 120bpm) they snap to [0, 0, 0.125, 0.125].
  local notes = { 60, 64, 67, 72 }
  local ev = pm.planEvents(notes, pm.PERF_MODES.SLOP,
    { slop_amount = 0, quantization = 2, bpm = 120 }, 1)
  assert(near(ev[1].t_offset_sec, 0))
  assert(near(ev[2].t_offset_sec, 0),  -- 0.05 rounds DOWN
    'e2 expected 0 got ' .. tostring(ev[2].t_offset_sec))
  assert(near(ev[3].t_offset_sec, 0.125),
    'e3 expected 0.125 got ' .. tostring(ev[3].t_offset_sec))
  assert(near(ev[4].t_offset_sec, 0.125),
    'e4 expected 0.125 got ' .. tostring(ev[4].t_offset_sec))
end

-- ─── plan_harp integration ───────────────────────────────────────────

function T.test_harp_quantized_to_eighth()
  -- HARP: 4N events with strum_speed stagger across 4 octaves of chord
  -- tones. With quantization 1/8 (0.25s at 120bpm), the 30ms-stagger
  -- t-values collapse to grid: [0, 0, 0, 0, ...0.25, 0.25, ...].
  local notes = { 60, 64, 67 }
  local ev = pm.planEvents(notes, pm.PERF_MODES.HARP,
    { strum_speed = 30, quantization = 3, bpm = 120, key_velocity = 100 })
  -- 4 octaves × 3 notes = 12 events.
  assert_eq.eq(#ev, 12, 'harp expands to 4 octaves')
  -- Raw stagger 30ms → t = [0, 0.03, 0.06, ..., 0.33].
  -- 1/8 grid at 120bpm = 0.25s; snap boundary at 0.125.
  --   events 1..5 (t=0..0.12) → 0
  --   events 6..12 (t=0.15..0.33) → 0.25
  for i = 1, 5 do
    assert(near(ev[i].t_offset_sec, 0),
      'e' .. i .. ' expected 0 got ' .. tostring(ev[i].t_offset_sec))
  end
  for i = 6, 12 do
    assert(near(ev[i].t_offset_sec, 0.25),
      'e' .. i .. ' expected 0.25 got ' .. tostring(ev[i].t_offset_sec))
  end
end

-- ─── Quantization labels export ──────────────────────────────────────

function T.test_quantization_labels_export()
  assert_eq.eq(#pm.QUANTIZATION_LABELS, 7, '7 labels (none + 6 divisions)')
  assert_eq.eq(pm.QUANTIZATION_LABELS[1], 'none')
  assert_eq.eq(pm.QUANTIZATION_LABELS[5], '1/4')
  assert_eq.eq(pm.QUANTIZATION_LABELS[6], '1/16t')
  assert_eq.eq(pm.QUANTIZATION_LABELS[7], '1/8t')
end

return T
