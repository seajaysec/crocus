-- scripts/crocus/test/perf_mode_transition_test.lua
-- Audit Item 14 (2026-05-11): perf_mode change mid-play must drain held
-- ARP / PATTERN notes (design spec §3.3 / Orchid §22).
--
-- The full audio retrigger path runs in crocus.lua's stack_action hook
-- (requires engine_bridge / players, which are hardware-bound). These tests
-- cover the dispatcher-side contract that the hook depends on:
--   * perf_ctx:cleanup() must clear _arp_held_midi, _pattern_held_midi, and
--     emit corresponding note_off calls via the player.
--   * After cleanup, on_tick at a new perf_mode must not surface stale state.
--
-- This is the unit-testable slice of Item 14. The audible "actually emits
-- note-off and re-fires under new mode" is a hardware-test concern.

local assert_eq = require('assert_eq')
local Dispatcher = require('dispatcher')

local T = {}

local function mk_player()
  local calls = {}
  local player = {
    note_on  = function(self, midi, vel)
      calls[#calls + 1] = { kind = 'on', midi = midi, vel = vel }
    end,
    note_off = function(self, midi)
      calls[#calls + 1] = { kind = 'off', midi = midi }
    end,
  }
  return player, calls
end

local function mk_ctx(player) return { player = player, voice_stack = {} } end

local function mk_state(perf_mode_id, sounding_notes, opts)
  opts = opts or {}
  return {
    params = {
      perf_mode       = perf_mode_id,
      arp_mode        = opts.arp_mode or 0,
      arp_rate        = opts.arp_rate or 2,
      pattern_id_perf = opts.pattern_id_perf or 1,
    },
    sounding_notes    = sounding_notes,
    active_root_stack = {
      { pc = 0, octave_offset = 0, velocity = 100 },
    },
  }
end

local function new_dispatcher()
  return Dispatcher.new({
    clock_run    = function(fn) fn(); return 1 end,
    clock_cancel = function() end,
    clock_sleep  = function() end,
  })
end

-- ─── ARP → OFF: cleanup clears _arp_held_midi ────────────────────────

function T.test_arp_to_off_cleanup_clears_arp_held_midi()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  -- post-S3: ARP=4 (was 3 pre-S3 enum reorder).
  local arp_state = mk_state(4, { 60, 64, 67 })

  d:on_tick(arp_state, ctx, 0)
  assert_eq.truthy(d._arp_held_midi ~= nil, 'arp tick should set _arp_held_midi')

  -- Simulate the stack_action: perf_ctx:cleanup() called on perf_mode change.
  d:cleanup()
  assert_eq.eq(d._arp_held_midi, nil, 'cleanup should clear _arp_held_midi')

  -- Note_off must have been emitted on the prior held arp note.
  local last_off
  for _, c in ipairs(calls) do
    if c.kind == 'off' then last_off = c end
  end
  assert_eq.truthy(last_off ~= nil, 'cleanup must emit note_off for held arp note')
end

-- ─── PATTERN → OFF: cleanup clears _pattern_held_midi ────────────────

function T.test_pattern_to_off_cleanup_clears_pattern_held_midi()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  -- post-S3: PATTERN=7 (was 5 pre-S3 enum reorder).
  local pat_state = mk_state(7, { 60, 64, 67 })

  d:on_tick(pat_state, ctx, 0)  -- plays
  assert_eq.eq(d._pattern_held_midi, 60, 'pattern tick should set _pattern_held_midi')

  d:cleanup()
  assert_eq.eq(d._pattern_held_midi, nil, 'cleanup should clear _pattern_held_midi')

  local last_off
  for _, c in ipairs(calls) do
    if c.kind == 'off' then last_off = c end
  end
  assert_eq.truthy(last_off ~= nil, 'cleanup must emit note_off for held pattern note')
  assert_eq.eq(last_off.midi, 60)
end

-- ─── ARP → PATTERN: drain arp before pattern takes over ──────────────

function T.test_arp_to_pattern_drain_clears_arp_held()
  -- A perf_mode change ARP → PATTERN should drain the arp held note.
  -- post-S3: ARP=4, PATTERN=7 (was 3 / 5 pre-S3 enum reorder).
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local arp_state = mk_state(4, { 60, 64, 67 })

  d:on_tick(arp_state, ctx, 0)
  assert_eq.truthy(d._arp_held_midi ~= nil)

  -- Mode change → cleanup. (In production, stack_action invokes this.)
  d:cleanup()

  -- Now PATTERN takes over. Switch state, drive a tick.
  local pat_state = mk_state(7, { 60, 64, 67 })
  d:on_tick(pat_state, ctx, 0)

  -- _arp_held_midi must remain nil (no zombie from prior mode).
  assert_eq.eq(d._arp_held_midi, nil, 'arp held must not resurrect after mode change')
  -- _pattern_held_midi is now set by the pattern tick.
  assert_eq.eq(d._pattern_held_midi, 60)
end

-- ─── PATTERN → ARP: drain pattern before arp takes over ──────────────

function T.test_pattern_to_arp_drain_clears_pattern_held()
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)

  -- post-S3: PATTERN=7, ARP=4.
  d:on_tick(mk_state(7, { 60, 64, 67 }), ctx, 0)
  assert_eq.eq(d._pattern_held_midi, 60)

  d:cleanup()

  d:on_tick(mk_state(4, { 60, 64, 67 }), ctx, 0)
  assert_eq.eq(d._pattern_held_midi, nil)
  assert_eq.truthy(d._arp_held_midi ~= nil)
end

-- ─── Cleanup is idempotent (defensive against double-fire) ───────────

function T.test_cleanup_is_idempotent()
  local d = new_dispatcher()
  local player, _ = mk_player()
  local ctx = mk_ctx(player)

  -- post-S3: ARP=4.
  d:on_tick(mk_state(4, { 60, 64, 67 }), ctx, 0)
  d:cleanup()
  -- Second cleanup should not crash or emit anything wrong.
  d:cleanup()
  assert_eq.eq(d._arp_held_midi, nil)
  assert_eq.eq(d._pattern_held_midi, nil)
end

return T
