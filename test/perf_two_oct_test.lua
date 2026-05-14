-- scripts/crocus/test/perf_two_oct_test.lua
-- S3 (crocus-spec-alignment.md, 2026-05-11): Strum 2 Oct / Arp 2 Oct variants.
--
-- The Orchid spec/manual exposes seven Performance Modes:
--   Direct, Strum, Strum 2 Octaves, Slop, Arpeggiate, Arpeggiator 2 Octaves,
--   Pattern, Harp.
-- Crocus pre-S3 had only six (off, strum, slop, arp, harp, pattern).
-- This test pins the new STRUM_2OCT (=2) and ARP_2OCT (=5) enum values plus
-- the doubled-note-pool semantics described in spec §S3 and Orchid §9.3 / §9.5.
--
-- Enum order after S3: OFF=0, STRUM=1, STRUM_2OCT=2, SLOP=3, ARP=4,
-- ARP_2OCT=5, HARP=6, PATTERN=7. The 2-Oct variants slot directly after their
-- base modes so the perf_mode_minus/plus cycle order is musically intuitive.

local assert_eq = require('assert_eq')
local pm = require('perf_mode')

local T = {}

-- ─── Enum membership + ordering ──────────────────────────────────────

function T.test_strum_2oct_enum_is_2()
  assert_eq.eq(pm.PERF_MODES.STRUM_2OCT, 2,
    'STRUM_2OCT slots immediately after STRUM=1')
end

function T.test_arp_2oct_enum_is_5()
  assert_eq.eq(pm.PERF_MODES.ARP_2OCT, 5,
    'ARP_2OCT slots immediately after ARP=4')
end

function T.test_full_enum_order_after_s3()
  assert_eq.eq(pm.PERF_MODES.OFF, 0)
  assert_eq.eq(pm.PERF_MODES.STRUM, 1)
  assert_eq.eq(pm.PERF_MODES.STRUM_2OCT, 2)
  assert_eq.eq(pm.PERF_MODES.SLOP, 3)
  assert_eq.eq(pm.PERF_MODES.ARP, 4)
  assert_eq.eq(pm.PERF_MODES.ARP_2OCT, 5)
  assert_eq.eq(pm.PERF_MODES.HARP, 6)
  assert_eq.eq(pm.PERF_MODES.PATTERN, 7)
end

-- ─── STRUM_2OCT: doubles the note pool across two octaves ───────────

function T.test_strum_2oct_doubles_note_count()
  -- C major triad → 6 events (3 notes × 2 octaves).
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.STRUM_2OCT,
    { strum_speed = 30 })
  assert_eq.eq(#events, 6,
    'STRUM_2OCT should fire 2× the input count; got '..tostring(#events))
end

function T.test_strum_2oct_octave_up_pitches_appear_in_second_half()
  -- Spec §S3 (and the doc's expand_notes_two_oct helper): the first N events
  -- carry the original notes; the next N carry note + 12. Cascade ordering
  -- is preserved within each half (low→high).
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.STRUM_2OCT,
    { strum_speed = 30 })
  -- First half: original triad
  assert_eq.eq(events[1].midi, 60)
  assert_eq.eq(events[2].midi, 64)
  assert_eq.eq(events[3].midi, 67)
  -- Second half: octave-up
  assert_eq.eq(events[4].midi, 72)
  assert_eq.eq(events[5].midi, 76)
  assert_eq.eq(events[6].midi, 79)
end

function T.test_strum_2oct_t_offsets_extend_strum_cascade()
  -- All 6 events use the same per-note stride as STRUM (strum_speed/1000s).
  -- t_offset[i] = (i-1) * 0.030 at strum_speed=30.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.STRUM_2OCT,
    { strum_speed = 30 })
  for i, ev in ipairs(events) do
    local expected = ((i - 1) * 30) / 1000
    assert_eq.truthy(math.abs(ev.t_offset_sec - expected) < 1e-9,
      'STRUM_2OCT event '..i..' t_offset='..tostring(ev.t_offset_sec)..
      ' expected '..tostring(expected))
  end
end

function T.test_strum_2oct_empty_chord_returns_empty()
  local events = pm.planEvents({}, pm.PERF_MODES.STRUM_2OCT,
    { strum_speed = 30 })
  assert_eq.eq(#events, 0)
end

-- ─── ARP_2OCT: doubled note pool walked one-step-per-call ────────────

function T.test_arp_2oct_returns_one_event_per_call()
  -- ARP one-step-per-call contract carries to ARP_2OCT.
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.ARP_2OCT,
    { arp_mode = 0, key_velocity = 100 })
  assert_eq.eq(#events, 1,
    'ARP_2OCT should emit exactly one event per planEvents call (mirror ARP)')
end

function T.test_arp_2oct_first_step_up_picks_lowest_of_doubled_pool()
  -- UP mode (arp_mode=0), fresh state: first emitted note is notes[1] of the
  -- 2× expanded pool, i.e. the original lowest note (60).
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.ARP_2OCT,
    { arp_mode = 0, key_velocity = 100 })
  assert_eq.eq(events[1].midi, 60,
    'ARP_2OCT UP first step should be notes[1] of the doubled pool')
end

function T.test_arp_2oct_pool_size_is_double()
  -- step_arp_pure on the same expanded pool should walk through all 2N
  -- positions before wrapping. Verify by checking the pool the planner
  -- exposes via expand helper (if any) — or by walking step_arp_pure
  -- directly with the expanded pool.
  local base_notes = { 60, 64, 67 }
  local expanded = {}
  for _, n in ipairs(base_notes) do expanded[#expanded + 1] = n end
  for _, n in ipairs(base_notes) do expanded[#expanded + 1] = n + 12 end

  -- After 6 UP steps we should hit notes[1..6] of the expanded pool.
  local st = { index = 0, direction = 1, last_index = 0 }
  local seq = {}
  for _ = 1, 6 do
    local m, ns = pm.step_arp_pure(expanded, 0, st)
    seq[#seq + 1] = m
    st = ns
  end
  -- Expected: 60, 64, 67, 72, 76, 79
  assert_eq.eq(seq[1], 60)
  assert_eq.eq(seq[2], 64)
  assert_eq.eq(seq[3], 67)
  assert_eq.eq(seq[4], 72)
  assert_eq.eq(seq[5], 76)
  assert_eq.eq(seq[6], 79)
end

function T.test_arp_2oct_velocity_from_key_velocity()
  -- ARP_2OCT inherits ARP's velocity semantics (vel = key_velocity / 127).
  local notes = { 60, 64, 67 }
  local events = pm.planEvents(notes, pm.PERF_MODES.ARP_2OCT,
    { arp_mode = 0, key_velocity = 100 })
  assert_eq.truthy(math.abs(events[1].vel - (100 / 127)) < 1e-6,
    'ARP_2OCT vel should be key_velocity/127; got '..tostring(events[1].vel))
end

function T.test_arp_2oct_empty_chord_returns_empty()
  local events = pm.planEvents({}, pm.PERF_MODES.ARP_2OCT,
    { arp_mode = 0, key_velocity = 100 })
  assert_eq.eq(#events, 0)
end

-- ─── param_spec.PARAMS.perf_mode.max widens to 7 ─────────────────────

function T.test_perf_mode_max_widens_to_7()
  -- PERF_MODES enum now has 8 entries (OFF=0..PATTERN=7), so the param
  -- spec's max must widen accordingly.
  local ps = require('param_spec')
  assert_eq.eq(ps.PARAMS.perf_mode.max, 7,
    'perf_mode.max must accommodate the new STRUM_2OCT + ARP_2OCT entries')
end

-- ─── encoder_routing PERFORM_E3_BY_MODE entries ──────────────────────

function T.test_encoder_routing_perform_e3_strum_2oct()
  -- STRUM_2OCT (mode=2) E3 should bind to strum_speed (same control surface
  -- as base STRUM).
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 2 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA',
    'STRUM_2OCT E3 must route to a parameter')
  assert_eq.eq(out.id, 'strum_speed',
    'STRUM_2OCT E3 → strum_speed (same as STRUM)')
end

function T.test_encoder_routing_perform_e3_arp_2oct()
  -- ARP_2OCT (mode=5) E3 should bind to arp_rate (same control surface as ARP).
  local er = require('encoder_routing')
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = 1 }, 3,
    { perf_mode = 5 })
  assert_eq.eq(out.type, 'SET_PARAM_DELTA')
  assert_eq.eq(out.id, 'arp_rate',
    'ARP_2OCT E3 → arp_rate (same as ARP)')
end

function T.test_encoder_routing_binding_diagnostic_for_2oct_modes()
  local er = require('encoder_routing')
  assert_eq.eq(er.binding(3, 3, 2), 'strum_speed', 'STRUM_2OCT E3 → strum_speed')
  assert_eq.eq(er.binding(3, 3, 5), 'arp_rate',    'ARP_2OCT E3 → arp_rate')
end

-- ─── perform view labels ─────────────────────────────────────────────

function T.test_perform_view_label_for_strum_2oct()
  local perform = require('perform')
  local lines = perform.render_lines({
    params = { perf_mode = 2, strum_speed = 30 }
  })
  -- Label must call out the 2-octave variant explicitly (not just 'strum').
  assert_eq.eq(lines[2], 'strum 2oct',
    'perform view should label STRUM_2OCT distinctly')
end

function T.test_perform_view_label_for_arp_2oct()
  local perform = require('perform')
  local lines = perform.render_lines({
    params = { perf_mode = 5, arp_rate = 2, arp_mode = 0 }
  })
  assert_eq.eq(lines[2], 'arp 2oct',
    'perform view should label ARP_2OCT distinctly')
end

return T
