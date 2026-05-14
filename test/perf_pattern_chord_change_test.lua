-- scripts/crocus/test/perf_pattern_chord_change_test.lua
-- Phase 4 / Tasks 4.4 + 4.5 (P4, 2026-05-11):
--   * Pattern + chord change preserves _pattern_chord_index (ramification).
--   * Arp + chord change resets arp_state (restart on chord change).
--   * Arp + Pattern both emit note_off-before-note_on (legato).
-- S3 (2026-05-11): mk_state literals updated for the perf_mode enum REORDER —
-- ARP shifts 3 → 4 and PATTERN shifts 5 → 7 (STRUM_2OCT/ARP_2OCT inserted).
--
-- Tests build the dispatcher with injected fakes:
--   * fake clock_run runs the body immediately (no scheduling indirection).
--   * fake clock_cancel + clock_sleep are no-ops.
--   * fake player records every note_on / note_off in `calls`.
--   * engine_bridge_apply is left nil (existing on_chord_change branch
--     pcalls it; nil is tolerated).
--
-- The dispatcher's on_tick is called directly with a synthetic state and
-- master_tick_count. on_chord_change is called to drive chord transitions.

local assert_eq = require('assert_eq')
local Dispatcher = require('dispatcher')

local T = {}

-- Build a fake player that records all method calls in order.
-- Returns: { player, calls }
local function mk_player()
  local calls = {}
  local player = {
    note_on  = function(self, midi, vel)
      calls[#calls + 1] = { kind = 'on',  midi = midi, vel = vel }
    end,
    note_off = function(self, midi)
      calls[#calls + 1] = { kind = 'off', midi = midi }
    end,
  }
  return player, calls
end

-- Default ctx for on_tick / on_chord_change.
local function mk_ctx(player)
  return { player = player, voice_stack = {} }
end

-- Build a state with one root in active_root_stack so active_root_velocity
-- returns a real value (not the default 100).
local function mk_state(perf_mode_id, sounding_notes, opts)
  opts = opts or {}
  return {
    params = {
      perf_mode       = perf_mode_id,
      arp_mode        = opts.arp_mode or 0,        -- up
      arp_rate        = opts.arp_rate or 2,        -- 1/16, stride=1 (every tick)
      pattern_id_perf = opts.pattern_id_perf or 1, -- 8th pulse
    },
    sounding_notes      = sounding_notes,
    active_root_stack   = {
      { pc = 0, octave_offset = 0, velocity = opts.key_velocity or 100 },
    },
  }
end

local function new_dispatcher()
  return Dispatcher.new({
    clock_run     = function(fn) fn(); return 1 end,
    clock_cancel  = function() end,
    clock_sleep   = function() end,
  })
end

-- ─── T4.4: Pattern + chord change preserves chord_index ──────────────

function T.test_pattern_chord_index_preserved_across_chord_change()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)

  local s1 = mk_state(7, { 60, 64, 67 })
  -- Tick 0 (step 0, P1 plays): emits notes[0+1] = 60. chord_index advances to 1.
  d:on_tick(s1, ctx, 0)
  assert_eq.eq(d._pattern_chord_index, 1, 'after tick 0 plays, chord_index = 1')
  -- Tick 2 (step 2, P1 plays): emits notes[1+1] = 64. chord_index advances to 2.
  d:on_tick(s1, ctx, 2)
  assert_eq.eq(d._pattern_chord_index, 2)

  -- Chord change: new 3-note chord, transposed.
  local s2 = mk_state(7, { 62, 65, 69 })
  d:on_chord_change(s1, s2, ctx)
  -- chord_index MUST NOT reset (P4 / T4.4 ramification).
  assert_eq.eq(d._pattern_chord_index, 2,
    'pattern chord_index should survive chord change (got '..d._pattern_chord_index..')')

  -- Next tick at step 4 (plays): emits notes[2+1] = 69 (chord_index=2 from before).
  d:on_tick(s2, ctx, 4)
  -- Find the most recent note_on event.
  local last_on
  for _, c in ipairs(calls) do
    if c.kind == 'on' then last_on = c end
  end
  assert_eq.eq(last_on.midi, 69,
    'after chord change, pattern picks notes[chord_index%3+1] = notes[3] = 69')
  assert_eq.eq(d._pattern_chord_index, 3, 'chord_index advanced after this tick')
end

-- ─── T4.6: ARP restarts on chord change ──────────────────────────────

function T.test_arp_state_resets_on_chord_change()
  local d = new_dispatcher()
  local player, _ = mk_player()
  local ctx = mk_ctx(player)
  local s1 = mk_state(4, { 60, 64, 67 })

  -- Drive a couple ticks; arp_state.index moves away from the fresh value.
  d:on_tick(s1, ctx, 1)
  d:on_tick(s1, ctx, 2)
  -- Some non-fresh state should be present (>= 2 after two ticks at arp_mode 0).
  assert_eq.truthy(d._arp_state.index >= 2,
    'arp_state.index should have advanced (got '..tostring(d._arp_state.index)..')')

  -- Chord change.
  local s2 = mk_state(4, { 62, 65, 69 })
  d:on_chord_change(s1, s2, ctx)

  -- Per spec §3.2 + Orchid §9.5: arp index resets to 0 on chord change.
  -- Audit Item 26 (2026-05-11): index=0 (NOT -1) so the first tick after
  -- chord_change yields notes[1] in UP mode, matching Orchid behavior.
  assert_eq.eq(d._arp_state.index, 0, 'arp_state.index should reset to 0 on chord change')
  assert_eq.eq(d._arp_state.direction, 1)
  assert_eq.eq(d._arp_state.last_index, 0)
end

-- ─── T4.5: Legato note-off-before-note-on (arp) ──────────────────────

function T.test_arp_emits_note_off_before_note_on_on_subsequent_ticks()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local state = mk_state(4, { 60, 64, 67 })

  -- Tick 1: no prior held arp note. Should emit a single note_on.
  d:on_tick(state, ctx, 1)
  -- Tick 2: should emit note_off for prior, then note_on for next.
  d:on_tick(state, ctx, 2)

  -- Find the call sequence after the first note_on.
  -- Expected: [on, off, on] (first tick has nothing to release).
  local kinds = {}
  for _, c in ipairs(calls) do kinds[#kinds + 1] = c.kind end
  assert_eq.eq(kinds[1], 'on', 'tick 1 first event: note_on')
  assert_eq.eq(kinds[2], 'off', 'tick 2 must release prior held note first')
  assert_eq.eq(kinds[3], 'on', 'tick 2 then emits next note_on')
end

-- ─── T4.5: Legato note-off-before-note-on (pattern) ──────────────────

function T.test_pattern_emits_note_off_before_note_on_on_subsequent_plays_ticks()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local state = mk_state(7, { 60, 64, 67 })   -- P1: plays on even 16th steps

  -- Tick 0 (step 0, plays): note_on only (no prior held).
  d:on_tick(state, ctx, 0)
  -- Tick 1 (step 1, silent): Audit Item 20 (2026-05-11) — silent step
  -- releases the held note per Orchid §9.6 fire_pattern_step semantics.
  d:on_tick(state, ctx, 1)
  -- Tick 2 (step 2, plays): nothing held (released in tick 1), so note_on only.
  d:on_tick(state, ctx, 2)

  local kinds = {}
  for _, c in ipairs(calls) do kinds[#kinds + 1] = c.kind end
  -- Expected sequence: on (tick 0), off (tick 1 silent release), on (tick 2).
  assert_eq.eq(#calls, 3, 'tick0 plays + tick1 silent-release + tick2 plays = 3 calls')
  assert_eq.eq(kinds[1], 'on')
  assert_eq.eq(kinds[2], 'off')
  assert_eq.eq(kinds[3], 'on')
end

-- ─── T4.4 sanity: chord_index advances only on plays-true ticks ──────

function T.test_pattern_chord_index_only_advances_on_play_steps()
  local d = new_dispatcher()
  local player, _ = mk_player()
  local ctx = mk_ctx(player)
  local state = mk_state(7, { 60, 64, 67 })

  -- Tick 0 (plays): index 0 → 1
  d:on_tick(state, ctx, 0)
  assert_eq.eq(d._pattern_chord_index, 1)
  -- Tick 1 (silent): index unchanged
  d:on_tick(state, ctx, 1)
  assert_eq.eq(d._pattern_chord_index, 1)
  -- Tick 2 (plays): index 1 → 2
  d:on_tick(state, ctx, 2)
  assert_eq.eq(d._pattern_chord_index, 2)
end

-- ─── Empty-chord guard: pattern releases held note on empty ───────────

function T.test_pattern_releases_held_on_empty_chord()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)

  -- Fire tick 0 with a chord — pattern emits note_on.
  d:on_tick(mk_state(7, { 60, 64, 67 }), ctx, 0)
  assert_eq.eq(d._pattern_held_midi, 60)

  -- Chord goes empty (all releases): on_tick should release held.
  d:on_tick(mk_state(7, {}), ctx, 1)
  assert_eq.eq(d._pattern_held_midi, nil)

  -- Last recorded call should be note_off for 60.
  local last = calls[#calls]
  assert_eq.eq(last.kind, 'off')
  assert_eq.eq(last.midi, 60)
end

return T
