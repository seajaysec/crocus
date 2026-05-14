-- scripts/crocus/test/perf_arp_first_note_test.lua
-- Audit Item 26 (2026-05-11): the ARP `index` sentinel must produce the
-- spec-correct first note after chord_change.
--
-- Spec: Orchid §9.5 + design spec §3.2. With index=0:
--   * UP mode: first tick → notes[1] (LOWEST chord tone).
--   * DOWN mode: first tick → notes[L] (HIGHEST chord tone).
--   * UP-DOWN mode: first tick → notes[1] (LOWEST chord tone).
--
-- These tests FAIL under the previous index=-1 sentinel because Lua's
-- mathematical modulo gives (-1 % L) = L-1; (L-1 % L) + 1 = L → UP would
-- return notes[L] (wrong) on the first fire. UP-DOWN's `next_i = -1 + 1 = 0`
-- would then hit `next_i < 1 → next_i = 2` → notes[2] (also wrong).

local assert_eq = require('assert_eq')
local Dispatcher = require('dispatcher')

local T = {}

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

local function mk_ctx(player) return { player = player, voice_stack = {} } end

local function mk_state(arp_mode, sounding_notes)
  return {
    params = {
      perf_mode = 4,        -- ARP (post-S3 enum: STRUM_2OCT/ARP_2OCT inserted)
      arp_mode  = arp_mode, -- 0=up, 1=down, 2=up-down, 3=random
      arp_rate  = 2,        -- 1/16, stride=1 (every tick)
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

-- ─── First-note correctness in UP mode ───────────────────────────────

function T.test_arp_up_first_tick_after_chord_change_plays_lowest()
  -- Spec §3.2 / Orchid §9.5: UP mode first fire = notes[1].
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(0, { 60, 64, 67 })

  -- Drive a chord change so _arp_state is freshly reset.
  d:on_chord_change(nil, s, ctx)
  -- First post-reset tick.
  d:on_tick(s, ctx, 0)

  -- Find the first note_on.
  local first_on
  for _, c in ipairs(calls) do
    if c.kind == 'on' then first_on = c; break end
  end
  assert_eq.truthy(first_on ~= nil, 'expected at least one note_on')
  assert_eq.eq(first_on.midi, 60, 'UP mode first tick should play notes[1] (lowest)')
end

function T.test_arp_up_first_tick_from_constructor_plays_lowest()
  -- New dispatcher (no chord_change yet) should also have index=0 in initializer.
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(0, { 60, 64, 67 })
  d:on_tick(s, ctx, 0)
  local first_on
  for _, c in ipairs(calls) do
    if c.kind == 'on' then first_on = c; break end
  end
  assert_eq.truthy(first_on ~= nil)
  assert_eq.eq(first_on.midi, 60, 'fresh dispatcher UP mode first tick = notes[1]')
end

-- ─── First-note correctness in DOWN mode ─────────────────────────────

function T.test_arp_down_first_tick_after_chord_change_plays_highest()
  -- Spec §3.2 / Orchid §9.5: DOWN mode first fire = notes[L].
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(1, { 60, 64, 67 })

  d:on_chord_change(nil, s, ctx)
  d:on_tick(s, ctx, 0)

  local first_on
  for _, c in ipairs(calls) do
    if c.kind == 'on' then first_on = c; break end
  end
  assert_eq.truthy(first_on ~= nil)
  assert_eq.eq(first_on.midi, 67, 'DOWN mode first tick should play notes[L] (highest)')
end

-- ─── First-note correctness in UP-DOWN mode ──────────────────────────

function T.test_arp_updown_first_tick_after_chord_change_plays_lowest()
  -- Spec §3.2: ping-pong starts at the bottom. Previous index=-1 sentinel
  -- would produce notes[2] here (next_i = -1+1 = 0; 0<1 → next_i=2).
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(2, { 60, 64, 67 })

  d:on_chord_change(nil, s, ctx)
  d:on_tick(s, ctx, 0)

  local first_on
  for _, c in ipairs(calls) do
    if c.kind == 'on' then first_on = c; break end
  end
  assert_eq.truthy(first_on ~= nil)
  assert_eq.eq(first_on.midi, 60, 'UP-DOWN mode first tick should play notes[1] (lowest)')
end

-- ─── Per-mode sequence sanity after fresh reset ──────────────────────

function T.test_arp_up_sequence_after_reset()
  -- After reset: UP mode should walk notes[1] → notes[2] → notes[3] → notes[1] ...
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(0, { 60, 64, 67 })

  d:on_chord_change(nil, s, ctx)
  for tick = 0, 5 do
    d:on_tick(s, ctx, tick)
  end

  local notes_played = {}
  for _, c in ipairs(calls) do
    if c.kind == 'on' then notes_played[#notes_played + 1] = c.midi end
  end
  -- Expected: 60, 64, 67, 60, 64, 67
  assert_eq.eq(notes_played[1], 60)
  assert_eq.eq(notes_played[2], 64)
  assert_eq.eq(notes_played[3], 67)
  assert_eq.eq(notes_played[4], 60)
  assert_eq.eq(notes_played[5], 64)
  assert_eq.eq(notes_played[6], 67)
end

function T.test_arp_down_sequence_after_reset()
  -- After reset: DOWN mode should walk notes[3] → notes[2] → notes[1] → notes[3] ...
  local d = new_dispatcher()
  local player, calls = mk_player()
  local ctx = mk_ctx(player)
  local s = mk_state(1, { 60, 64, 67 })

  d:on_chord_change(nil, s, ctx)
  for tick = 0, 5 do
    d:on_tick(s, ctx, tick)
  end

  local notes_played = {}
  for _, c in ipairs(calls) do
    if c.kind == 'on' then notes_played[#notes_played + 1] = c.midi end
  end
  assert_eq.eq(notes_played[1], 67)
  assert_eq.eq(notes_played[2], 64)
  assert_eq.eq(notes_played[3], 60)
  assert_eq.eq(notes_played[4], 67)
  assert_eq.eq(notes_played[5], 64)
  assert_eq.eq(notes_played[6], 60)
end

return T
