-- scripts/crocus/test/perf_arp_tightening_test.lua
-- Phase 4 / Task 4.6 (P4, 2026-05-11): arp tightening — restart on chord
-- change, velocity from active_root_velocity, ping-pong endpoint behavior.
--
-- Tests cover both the pure planEvents ARP branch (velocity) and the
-- step_arp_pure ping-pong (endpoint reversal). Dispatcher-level restart on
-- chord change is exercised in perf_pattern_chord_change_test (covers both
-- arp restart + pattern preserve in one harness).

local assert_eq = require('assert_eq')
local pm = require('perf_mode')

local T = {}

-- ─── Velocity from active_root_velocity (Orchid §9.5) ────────────────

function T.test_arp_velocity_from_key_velocity()
  -- planEvents ARP branch reads params.key_velocity and produces vel = key/127.
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.ARP, { arp_mode = 0, key_velocity = 100 })
  assert_eq.eq(#events, 1)
  -- 100/127 ≈ 0.7874
  assert_eq.truthy(math.abs(events[1].vel - (100 / 127)) < 1e-6,
    'vel should equal key_velocity/127; got '..tostring(events[1].vel))
end

function T.test_arp_velocity_full_at_127()
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.ARP, { arp_mode = 0, key_velocity = 127 })
  assert_eq.eq(events[1].vel, 1.0)
end

function T.test_arp_velocity_zero_at_0()
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.ARP, { arp_mode = 0, key_velocity = 0 })
  assert_eq.eq(events[1].vel, 0)
end

function T.test_arp_velocity_clamped_to_0_1_when_oversized()
  -- key_velocity > 127 should clamp.
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.ARP, { arp_mode = 0, key_velocity = 200 })
  assert_eq.eq(events[1].vel, 1)
end

function T.test_arp_velocity_defaults_when_key_velocity_missing()
  -- No params.key_velocity → falls back to DEFAULT_VEL (0.8) for backward
  -- compatibility with older callers.
  local events = pm.planEvents({ 60, 64, 67 }, pm.PERF_MODES.ARP, { arp_mode = 0 })
  assert_eq.eq(events[1].vel, 0.8)
end

-- ─── Up-Down ping-pong endpoint reversal (spec §3.2) ─────────────────
--
-- 4-note chord: notes[1..4]. Ping-pong should visit
--   ..., 3, 4, 3, 2, 1, 2, 3, 4, 3, ...
-- with reversal at endpoints (notes[1] and notes[L]), not at out-of-bound edges.

function T.test_arp_updown_reverses_at_upper_endpoint()
  local notes = { 60, 64, 67, 72 }
  -- State: just visited notes[4]; direction was upward.
  -- Next call should reverse to notes[3] with direction=-1.
  local st = { index = 4, direction = 1, last_index = 4 }
  local next_midi, new_st = pm.step_arp_pure(notes, 2, st)
  assert_eq.eq(next_midi, 67, 'after notes[4] going up, next should be notes[3]')
  assert_eq.eq(new_st.direction, -1, 'direction should flip to -1 at upper endpoint')
  assert_eq.eq(new_st.index, 3)
end

function T.test_arp_updown_reverses_at_lower_endpoint()
  local notes = { 60, 64, 67, 72 }
  -- State: just visited notes[1]; direction was downward.
  -- Next call should reverse to notes[2] with direction=+1.
  local st = { index = 1, direction = -1, last_index = 1 }
  local next_midi, new_st = pm.step_arp_pure(notes, 2, st)
  assert_eq.eq(next_midi, 64, 'after notes[1] going down, next should be notes[2]')
  assert_eq.eq(new_st.direction, 1, 'direction should flip to +1 at lower endpoint')
  assert_eq.eq(new_st.index, 2)
end

function T.test_arp_updown_full_cycle()
  -- 4-note chord: walk a full ping-pong cycle, asserting endpoints are
  -- visited once per peak (not skipped, not doubled).
  local notes = { 60, 64, 67, 72 }
  local st = { index = 1, direction = 1, last_index = 1 }   -- "just played notes[1]"
  local visited = {}
  -- Run 10 ticks and record the sequence.
  for _ = 1, 10 do
    local midi, ns = pm.step_arp_pure(notes, 2, st)
    visited[#visited + 1] = midi
    st = ns
  end
  -- Expected sequence after notes[1] going up: 2, 3, 4, 3, 2, 1, 2, 3, 4, 3
  local expected = { 64, 67, 72, 67, 64, 60, 64, 67, 72, 67 }
  for i = 1, 10 do
    assert_eq.eq(visited[i], expected[i],
      'tick '..i..': expected '..expected[i]..', got '..visited[i])
  end
end

function T.test_arp_updown_single_note_stays_on_note()
  local notes = { 60 }
  local st = { index = 1, direction = 1, last_index = 1 }
  local midi, ns = pm.step_arp_pure(notes, 2, st)
  assert_eq.eq(midi, 60)
  assert_eq.eq(ns.index, 1)
end

function T.test_arp_updown_two_note_chord_pingpongs_correctly()
  -- L=2 boundary case (Open for hardware verification per spec).
  -- Expected: 1, 2, 1, 2, 1, 2, ...
  local notes = { 60, 64 }
  local st = { index = 1, direction = 1, last_index = 1 }
  local seq = {}
  for _ = 1, 6 do
    local m, ns = pm.step_arp_pure(notes, 2, st)
    seq[#seq + 1] = m
    st = ns
  end
  -- After 1 going up: next is 2 (within bounds). After 2: next_i=3 > L → 2-1=1, dir=-1.
  -- After 1 going down: next_i=0 < 1 → 2, dir=+1. Cycle: 2, 1, 2, 1, 2, 1.
  assert_eq.eq(seq[1], 64)
  assert_eq.eq(seq[2], 60)
  assert_eq.eq(seq[3], 64)
  assert_eq.eq(seq[4], 60)
  assert_eq.eq(seq[5], 64)
  assert_eq.eq(seq[6], 60)
end

-- Phase 9-fix (audit 2026-05-11): explicit spec-formula equivalence check.
-- Verify our bounce-based updown matches Orchid spec §9.5's `pos = cycle_len
-- - pos when pos >= L` modulo formula for L in {2..6}. This guards against
-- future regressions where someone touches the bounce branch without
-- realizing it must stay spec-equivalent.
function T.test_arp_updown_matches_spec_modulo_formula()
  local function spec_updown(notes, max_ticks)
    local L = #notes
    local cycle_len = math.max(1, 2 * (L - 1))
    local out = {}
    for index = 0, max_ticks - 1 do
      local pos = index % cycle_len
      if pos >= L then pos = cycle_len - pos end
      out[#out + 1] = notes[pos + 1]
    end
    return out
  end

  for L = 2, 6 do
    local notes = {}
    for i = 1, L do notes[i] = 60 + i end
    local expected = spec_updown(notes, 14)
    local st = { index = 0, direction = 1, last_index = 0 }
    local actual = {}
    for _ = 1, 14 do
      local midi, ns = pm.step_arp_pure(notes, 2, st)
      actual[#actual + 1] = midi
      st = ns
    end
    for i = 1, 14 do
      assert_eq.eq(actual[i], expected[i],
        'L='..L..' tick='..i..': spec='..tostring(expected[i])..' got='..tostring(actual[i]))
    end
  end
end

return T
