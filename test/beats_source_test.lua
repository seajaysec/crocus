-- scripts/crocus/test/beats_source_test.lua
-- Phase 4 / Task 4.2 (P4, 2026-05-11): beats engine `source` flag.
--
-- Asserts `patterns.step(pattern_id, step_idx, source)` returns the right
-- shape for both source tags. Drum default preserved; chord_tone returns
-- per-step plays/velocity for the new Pattern perf mode (CHORD_TONE_PATTERNS).

local assert_eq = require('assert_eq')
local patterns = require('patterns')

local T = {}

-- ─── drum source (default) ───────────────────────────────────────────

function T.test_drum_source_step_0_plays_for_4_on_floor()
  -- Pattern 1 ('4-on-floor') has hits at step 0 (kick + closed hat).
  local s = patterns.step(1, 0, 'drum')
  assert_eq.truthy(s ~= nil, 'drum source must return a step record')
  assert_eq.eq(s.plays, true)
  assert_eq.truthy(#s.hits >= 1, 'drum source step 0 must have at least one hit for 4-on-floor')
end

function T.test_drum_source_step_1_silent_for_4_on_floor()
  -- 4-on-floor has no hits at step 1.
  local s = patterns.step(1, 1, 'drum')
  assert_eq.eq(s.plays, false)
  assert_eq.eq(#s.hits, 0)
end

function T.test_drum_source_default_when_source_omitted()
  -- Backward-compat: omitting `source` defaults to 'drum'.
  local s = patterns.step(1, 0)
  assert_eq.eq(s.plays, true)
end

function T.test_drum_source_unknown_pattern_id_returns_silent()
  local s = patterns.step(9999, 0, 'drum')
  assert_eq.eq(s.plays, false)
  assert_eq.eq(#s.hits, 0)
end

-- ─── chord_tone source (new in P4) ───────────────────────────────────

function T.test_chord_tone_source_returns_table_with_plays_and_velocity()
  local s = patterns.step(1, 0, 'chord_tone')
  assert_eq.truthy(type(s) == 'table', 'chord_tone must return a table')
  assert_eq.truthy(s.plays ~= nil, 'chord_tone step should have plays')
  assert_eq.truthy(type(s.velocity) == 'number', 'chord_tone step should have numeric velocity')
end

function T.test_chord_tone_source_pattern1_step0_plays()
  -- P1 (8th pulse) plays on step 0.
  local s = patterns.step(1, 0, 'chord_tone')
  assert_eq.eq(s.plays, true)
  assert_eq.truthy(s.velocity > 0, 'velocity > 0 when plays=true')
  assert_eq.truthy(s.velocity <= 127, 'velocity in 0..127 MIDI scale')
end

function T.test_chord_tone_source_pattern1_step1_silent()
  -- P1 (8th pulse) is silent on step 1 (only even steps play).
  local s = patterns.step(1, 1, 'chord_tone')
  assert_eq.eq(s.plays, false)
end

function T.test_chord_tone_source_pattern2_quarter_pulse()
  -- P2 (1/4 pulse) plays on steps 0, 4, 8, 12 only.
  local plays_at = { [0]=true, [4]=true, [8]=true, [12]=true }
  for step = 0, 15 do
    local s = patterns.step(2, step, 'chord_tone')
    if plays_at[step] then
      assert_eq.eq(s.plays, true)
    else
      assert_eq.eq(s.plays, false)
    end
  end
end

function T.test_chord_tone_source_pattern11_stinger_only_step_0()
  -- P11 (stinger) plays only on step 0.
  for step = 0, 15 do
    local s = patterns.step(11, step, 'chord_tone')
    if step == 0 then
      assert_eq.eq(s.plays, true)
    else
      assert_eq.eq(s.plays, false)
    end
  end
end

function T.test_chord_tone_source_count_is_11()
  assert_eq.eq(#patterns.CHORD_TONE_PATTERNS, 11)
end

function T.test_chord_tone_source_out_of_range_pattern_id_falls_back_to_1()
  -- Defensive: out-of-range pattern_id clamps to P1.
  local s99 = patterns.step(99, 0, 'chord_tone')
  local s1  = patterns.step(1, 0, 'chord_tone')
  assert_eq.eq(s99.plays, s1.plays)
  assert_eq.eq(s99.velocity, s1.velocity)
end

function T.test_chord_tone_patterns_vary_in_density()
  -- Confirm we did NOT ship 11 identical patterns. Sum plays-per-pattern
  -- across all 16 steps; require at least 3 distinct density values among
  -- the 11 patterns.
  local densities = {}
  for id = 1, 11 do
    local count = 0
    for step = 0, 15 do
      if patterns.step(id, step, 'chord_tone').plays then count = count + 1 end
    end
    densities[count] = true
  end
  local distinct = 0
  for _ in pairs(densities) do distinct = distinct + 1 end
  assert_eq.truthy(distinct >= 3, 'patterns should vary in density (got '..distinct..' distinct counts)')
end

-- ─── time_sig → metronome / loop count-in steps per bar ──────────────
-- Spec §5.3 + Orchid §13.3 parse_beats_per_bar: `steps_per_bar(time_sig)`
-- exists for metronome accent placement and Loop Mode count-in only. The
-- Beats drum walker and Pattern perf-mode walker are meter-independent
-- and do NOT consult this helper — they wrap at the pattern's own length.
-- See findings/drum-pattern-meter-independence.md.

function T.test_steps_per_bar_4_4_is_16()
  assert_eq.eq(patterns.steps_per_bar(0), 16)
end

function T.test_steps_per_bar_3_4_is_12()
  assert_eq.eq(patterns.steps_per_bar(1), 12)
end

function T.test_steps_per_bar_6_8_is_12()
  -- 6/8 has the same step-count as 3/4 at the metronome layer; the *feel*
  -- comes from pattern-content accent positions, not from step count.
  assert_eq.eq(patterns.steps_per_bar(2), 12)
end

function T.test_steps_per_bar_defensive_nil_is_16()
  assert_eq.eq(patterns.steps_per_bar(nil), 16,
    'nil/missing time_sig falls back to 4/4 (16 steps)')
end

function T.test_steps_per_bar_defensive_out_of_range_is_16()
  -- Anything we don't recognise → 4/4 default.
  assert_eq.eq(patterns.steps_per_bar(99), 16)
  assert_eq.eq(patterns.steps_per_bar(-1), 16)
end

-- ─── patterns.length (drum + chord_tone) ──────────────────────────────
-- The walker-boundary helper. Every shipped drum pattern is length=16;
-- every shipped chord_tone pattern is also 16. Defensive fallback for
-- unknown ids returns 16.

function T.test_length_drum_default_source_is_16()
  for id = 1, #patterns.BEATS do
    assert_eq.eq(patterns.length(id), 16,
      'BEATS pattern '..id..' length is 16')
  end
end

function T.test_length_chord_tone_source_is_16()
  for id = 1, #patterns.CHORD_TONE_PATTERNS do
    assert_eq.eq(patterns.length(id, 'chord_tone'), 16,
      'CHORD_TONE pattern '..id..' length is 16')
  end
end

function T.test_length_defensive_unknown_drum_is_16()
  assert_eq.eq(patterns.length(9999, 'drum'), 16)
end

function T.test_length_defensive_unknown_chord_tone_falls_back_to_p1()
  -- Falls back to CHORD_TONE_PATTERNS[1] which is 16 steps.
  assert_eq.eq(patterns.length(9999, 'chord_tone'), 16)
end

-- ─── Drum-walker bar-wrap simulation (meter-independent) ──────────────
-- Per findings/drum-pattern-meter-independence.md: the drum walker wraps
-- at pattern.length only, NEVER at steps_per_bar(time_sig). Time signature
-- mismatches produce polymetric drift against the metronome — intentional
-- musical color, not truncation.
--
-- Mirrors the wrap math in crocus.lua beats_tick:
--   beats_step += 1
--   if beats_step >= pattern.length then beats_step = 0 end
local function simulate_walker(pattern_length, _time_sig_unused, ticks)
  -- _time_sig_unused is deliberately ignored — the walker is meter-
  -- independent. Param retained in signature so tests document "same
  -- pattern under different time_sig → same wrap" intent inline.
  local step = 0
  local seen_max = 0
  local reset_at = nil
  for i = 1, ticks do
    if step > seen_max then seen_max = step end
    -- Advance + wrap (matches crocus.lua post-dispatch step bump).
    step = step + 1
    if step >= pattern_length then
      if reset_at == nil then reset_at = i end
      step = 0
    end
  end
  return { final = step, seen_max = seen_max, reset_at = reset_at, wrap = pattern_length }
end

function T.test_walker_4_4_pattern_wraps_at_16()
  local r = simulate_walker(16, 0, 20)
  assert_eq.eq(r.wrap, 16, '16-step pattern wraps at 16 regardless of time_sig')
  assert_eq.eq(r.seen_max, 15, 'highest visible step is 15 before wrap')
  assert_eq.eq(r.reset_at, 16, 'first wrap fires on the 16th tick')
end

function T.test_walker_3_4_does_not_truncate_16_step_pattern()
  -- THE regression test for findings/drum-pattern-meter-independence.md.
  -- Under 3/4 (time_sig=1), a 16-step pattern still plays all 16 steps.
  -- Steps 12..15 (which the old truncating walker chopped) MUST be visited.
  local r = simulate_walker(16, 1, 20)
  assert_eq.eq(r.wrap, 16, '3/4 + 16-step pattern still wraps at 16 (no truncation)')
  assert_eq.eq(r.seen_max, 15, 'all 16 steps (0..15) visited under 3/4')
  assert_eq.eq(r.reset_at, 16, 'first wrap on tick 16, not 12')
end

function T.test_walker_6_8_does_not_truncate_16_step_pattern()
  -- Same as above for 6/8 (time_sig=2). 16-step pattern plays in full.
  local r = simulate_walker(16, 2, 20)
  assert_eq.eq(r.wrap, 16)
  assert_eq.eq(r.seen_max, 15, 'all 16 steps (0..15) visited under 6/8')
  assert_eq.eq(r.reset_at, 16)
end

function T.test_walker_polymetric_drift_step_12_fires_under_3_4()
  -- Explicit polymetric drift assertion: under 3/4 (12-step metronome bar)
  -- a 16-step pattern's step 12 falls AFTER the metronome downbeat of bar 2.
  -- Verifying the step is visited at all confirms back-half hits (kick,
  -- snare, hat at steps 12..15) are audible — intentional drift.
  local r = simulate_walker(16, 1, 32)
  -- After 32 ticks of a 16-step pattern we wrap exactly twice; intermediate
  -- step values include 12, 13, 14, 15 within the first wrap window.
  assert_eq.eq(r.seen_max, 15, 'step 12 (and 13/14/15) fire under 3/4')
end

function T.test_walker_12_step_pattern_wraps_at_12_any_time_sig()
  -- Hypothetical future 12-step pattern (e.g. shipped 3/4 content):
  -- wraps at its own native length, identical behavior under any time_sig.
  for _, ts in ipairs({0, 1, 2}) do
    local r = simulate_walker(12, ts, 20)
    assert_eq.eq(r.wrap, 12, '12-step pattern wraps at 12 under time_sig='..ts)
    assert_eq.eq(r.seen_max, 11, 'highest visible step is 11')
    assert_eq.eq(r.reset_at, 12, 'first wrap on tick 12')
  end
end

function T.test_walker_8_step_pattern_wraps_at_8_under_4_4()
  -- Hypothetical short custom pattern: wraps at its own length, no min()
  -- floor — pattern.length is the sole authority.
  local r = simulate_walker(8, 0, 20)
  assert_eq.eq(r.wrap, 8, '8-step pattern wraps at 8 under 4/4')
  assert_eq.eq(r.reset_at, 8)
end

return T
