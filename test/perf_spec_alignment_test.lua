-- scripts/crocus/test/perf_spec_alignment_test.lua
-- Phase 9-fix (audit 2026-05-11): cover the spec-alignment fixes to Slop and
-- Harp planEvents branches. Verifies the spec §9.4 (Slop) and §9.7 (Harp)
-- contracts beyond the existing transition/parametric coverage.

local assert_eq = require('assert_eq')
local pm = require('perf_mode')

local T = {}

-- ─── Slop: spec §9.4 base-cascade + ±jitter ────────────────────────

function T.test_slop_zero_jitter_produces_50ms_per_note_cascade()
  -- At slop_amount=0, jitter_max=0 → all notes stagger purely on base_sec.
  -- Spec: t_offset[i] = (i-1) * 0.050. Deterministic regardless of rand_seed.
  local notes = { 60, 64, 67, 72 }
  local events = pm.planEvents(notes, pm.PERF_MODES.SLOP,
    { slop_amount = 0 }, 12345)
  assert_eq.eq(#events, 4)
  assert_eq.truthy(math.abs(events[1].t_offset_sec - 0.000) < 1e-9,
    'note 1 should fire at t=0; got '..tostring(events[1].t_offset_sec))
  assert_eq.truthy(math.abs(events[2].t_offset_sec - 0.050) < 1e-9,
    'note 2 should fire at t=50ms; got '..tostring(events[2].t_offset_sec))
  assert_eq.truthy(math.abs(events[3].t_offset_sec - 0.100) < 1e-9,
    'note 3 should fire at t=100ms; got '..tostring(events[3].t_offset_sec))
  assert_eq.truthy(math.abs(events[4].t_offset_sec - 0.150) < 1e-9,
    'note 4 should fire at t=150ms; got '..tostring(events[4].t_offset_sec))
end

function T.test_slop_midi_values_unchanged()
  -- PERF-05 + spec §9.4: SLOP never mutates midi; only timing jitters.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.SLOP,
    { slop_amount = 1.0 }, 99)
  assert_eq.eq(events[1].midi, 60)
  assert_eq.eq(events[2].midi, 64)
  assert_eq.eq(events[3].midi, 67)
end

function T.test_slop_max_jitter_within_50ms_window()
  -- At slop_amount=1.0, jitter range is ±0.050s. The total offset for note i
  -- must be within [(i-1)*0.050 - 0.050, (i-1)*0.050 + 0.050], clamped at 0.
  local notes = { 60, 64, 67, 72 }
  for seed = 1, 8 do
    local events = pm.planEvents(notes, pm.PERF_MODES.SLOP,
      { slop_amount = 1.0 }, seed)
    for i, ev in ipairs(events) do
      local lo = math.max(0, (i - 1) * 0.050 - 0.050)
      local hi = (i - 1) * 0.050 + 0.050
      assert_eq.truthy(ev.t_offset_sec >= lo and ev.t_offset_sec <= hi,
        'seed='..seed..' note='..i..' offset='..tostring(ev.t_offset_sec)..
        ' out of ['..tostring(lo)..', '..tostring(hi)..']')
    end
  end
end

function T.test_slop_deterministic_for_same_seed()
  -- Pitfall B determinism preserved: same seed + same notes → same offsets.
  local notes = { 60, 64, 67 }
  local a = pm.planEvents(notes, pm.PERF_MODES.SLOP,
    { slop_amount = 0.5 }, 12345)
  local b = pm.planEvents(notes, pm.PERF_MODES.SLOP,
    { slop_amount = 0.5 }, 12345)
  for i = 1, #a do
    assert_eq.eq(a[i].t_offset_sec, b[i].t_offset_sec,
      'note '..i..' must be deterministic for same seed')
  end
end

-- ─── Harp: spec §9.7 (4 octaves + velocity × 0.7) ──────────────────

function T.test_harp_emits_4_octaves_of_chord_tones()
  -- Spec §9.7: octaves = 4. For a 3-note chord we should get 12 events.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.HARP,
    { strum_speed = 30, key_velocity = 100 })
  assert_eq.eq(#events, 12, 'HARP should emit notes × 4 octaves')
end

function T.test_harp_octave_stack_pitches()
  -- 4 octaves of {60} should be {60, 72, 84, 96}.
  local notes = { 60 }
  local events = pm.planEvents(notes, pm.PERF_MODES.HARP,
    { strum_speed = 30, key_velocity = 100 })
  assert_eq.eq(#events, 4)
  assert_eq.eq(events[1].midi, 60)
  assert_eq.eq(events[2].midi, 72)
  assert_eq.eq(events[3].midi, 84)
  assert_eq.eq(events[4].midi, 96)
end

function T.test_harp_velocity_scales_by_0_7_from_key_velocity()
  -- Spec §9.7: `harp_vel = round(velocity * 0.7)`. In our normalized 0..1
  -- units: harp_vel = (key_velocity/127) * 0.7.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.HARP,
    { strum_speed = 30, key_velocity = 100 })
  local expected = (100 / 127) * 0.7
  for i, ev in ipairs(events) do
    assert_eq.truthy(math.abs(ev.vel - expected) < 1e-9,
      'HARP event '..i..' vel='..tostring(ev.vel)..' should be '..tostring(expected))
  end
end

function T.test_harp_velocity_at_full_key_velocity()
  -- key_velocity=127 → harp_vel = 1.0 * 0.7 = 0.7.
  local notes = { 60 }
  local events = pm.planEvents(notes, pm.PERF_MODES.HARP,
    { strum_speed = 30, key_velocity = 127 })
  for _, ev in ipairs(events) do
    assert_eq.truthy(math.abs(ev.vel - 0.7) < 1e-9, 'vel should be 0.7 at full key vel')
  end
end

function T.test_harp_velocity_default_when_missing()
  -- Legacy callers without params.key_velocity: fall back to DEFAULT_VEL * 0.7.
  local notes = { 60 }
  local events = pm.planEvents(notes, pm.PERF_MODES.HARP, { strum_speed = 30 })
  for _, ev in ipairs(events) do
    assert_eq.truthy(math.abs(ev.vel - (0.8 * 0.7)) < 1e-9,
      'missing key_velocity → vel = DEFAULT_VEL * 0.7 = 0.56')
  end
end

return T
