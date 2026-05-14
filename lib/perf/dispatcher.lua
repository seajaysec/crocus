-- scripts/crocus/lib/perf/dispatcher.lua
-- Phase 15 (PERF-02) adapter between master_walker tick + chord-change
-- events and the pure-kernel perf_mode.planEvents. Owns:
--   * latest_cascade_id abort-guard for Strum chord-change interrupt
--     (newer cascades inherit a higher id; older cascade bodies check
--     `self._latest_cascade_id ~= my_id` and return early).
--   * per-instance _pending list of clock.run ids for cancel_pending().
--   * source-keyed cleanup via engine_bridge.apply with source_id='perf'.
--
-- Pattern citation: library/clones/dreamsequence/dreamsequence.lua:3994-4023
-- uses a `latest_strum_coroutine = coroutine.running()` abort-guard.
-- Adapted here to a monotonic counter (easier to test deterministically
-- than coroutine identities).
--
-- INVARIANT: the dispatcher must NOT spawn a parallel `clock.run(while ...
-- clock.sync ...)` walker — master_walker is the single clock.sync callsite.
-- The dispatcher consumes existing master_walker ticks via the perf branch
-- hook in master_tick.
--
-- Pure Lua adapter; zero norns globals at module-load time. clock.run /
-- clock.cancel / clock.sleep are injected via opts (defaults to global
-- clock; tests inject fakes). Lua 5.3 (norns matron).

local perf_mode = require('perf_mode')

local M = {}
M.__index = M

local DEFAULT_VEL = 0.8

-- S3 (crocus-spec-alignment.md, 2026-05-11): the perf_mode enum REORDERED
-- with STRUM_2OCT (=2) and ARP_2OCT (=5) inserted after their base modes.
-- Mode classification:
--   One-shot: STRUM (1), STRUM_2OCT (2), SLOP (3), HARP (6).
--   Tick-driven: ARP (4), ARP_2OCT (5), PATTERN (7).
-- All references look up enum members by NAME from perf_mode.PERF_MODES so
-- a future renumber doesn't require touching the dispatcher.
local PM = perf_mode.PERF_MODES
local function is_one_shot_mode(mode_id)
  return mode_id == PM.STRUM
      or mode_id == PM.STRUM_2OCT
      or mode_id == PM.SLOP
      or mode_id == PM.HARP
end
local function is_tick_driven_mode(mode_id)
  return mode_id == PM.ARP
      or mode_id == PM.ARP_2OCT
      or mode_id == PM.PATTERN
end

-- ARP_RATE_DIVISORS — walker-tick stride is `floor(16 / divisor)`
-- (master_walker fires once per 16th note: clock.sync(1/4) where 1/4
-- is 1/4 of a beat = a 16th note). Mirrors crocus.lua:132 + the
-- master_tick gate; replicated locally so dispatcher is self-contained.
--
-- Index → musical pacing → divisor → stride (master ticks per arp note):
--   0 = 1/4         → 4      → 4         (v1)
--   1 = 1/8         → 8      → 2         (v1)
--   2 = 1/16        → 16     → 1         (v1, default)
--   3 = 1/32        → 32     → 1 (clamp) (v1; effectively 1/16)
--   4 = 1/2         → 2      → 8
--   5 = whole       → 1      → 16        (one note per bar at 32-step setup)
--   6 = 2-bar       → 0.5    → 32
--   7 = 4-bar       → 0.25   → 64
--   8 = 8-bar       → 0.125  → 128       (one arp note every 8 bars)
--
-- 2026-05-05 hardware-feedback round 2: appended slow rates 1/2..8-bar
-- per user request "i'd like to go a LOT slower, not just 1/2 the current
-- lowest." Floats are fine here — the stride formula is `math.floor(...)`,
-- which truncates the fractional divisor result to an integer master-tick
-- count. Slow options are appended at the END (not the front) so existing
-- PSET indices keep their v1 musical meaning. Mirrors arp_rate spec.max
-- in lib/kernel/param_spec.lua (max widened 3 → 8).
local ARP_RATE_DIVISORS = { 4, 8, 16, 32, 2, 1, 0.5, 0.25, 0.125 }

--- Constructor.
-- @param opts table?
--   opts.now: function returning monotonic seconds (defaults to a local
--             monotonic counter starting at 0; production wire-up passes a
--             closure over the norns wall-clock helper).
--   opts.clock_run: optional injected fake of clock.run for tests
--             (defaults to the norns global clock.run).
--   opts.clock_cancel: same, defaults to global clock.cancel.
--   opts.clock_sleep: same, defaults to global clock.sleep (used inside
--             scheduled cascade body to space events by t_offset_sec deltas).
--   opts.engine_bridge_apply: optional injected fake of
--             engine_bridge.apply(prev, next, voice_stack, player, source_id)
--             (defaults to nil; production wires it explicitly via opts so
--             the dispatcher does not require() engine_bridge — tests can
--             inject a recording fake).
function M.new(opts)
  opts = opts or {}
  local self = {
    _now                  = opts.now or function() return 0 end,
    _clock_run            = opts.clock_run
                              or (rawget(_G, 'clock') and _G.clock.run),
    _clock_cancel         = opts.clock_cancel
                              or (rawget(_G, 'clock') and _G.clock.cancel),
    _clock_sleep          = opts.clock_sleep
                              or (rawget(_G, 'clock') and _G.clock.sleep),
    _engine_bridge_apply  = opts.engine_bridge_apply,    -- may be nil; production wires explicitly
    -- 2026-05-05 hardware-feedback round 2: MIDI tap hook for diagnostic
    -- ring buffer. Injected (not require'd) so tests can run without an
    -- engine_bridge dependency. Defaults to a no-op so existing tests
    -- needn't pass it. Production wires: opts.engine_bridge_fire_tap =
    -- engine_bridge.fire_tap.
    _fire_tap             = opts.engine_bridge_fire_tap or function() end,
    _pending              = {},                          -- list of clock.run ids
    _latest_cascade_id    = 0,                           -- monotonic abort-guard counter
    -- Audit Item 26 (2026-05-11): index=0 is the spec-correct initial state
    -- (Orchid §9.5). With Lua's mathematical modulo, the previous index=-1
    -- sentinel produced notes[L] (HIGHEST) on the first UP tick because
    -- (-1 % L) + 1 = L. index=0 gives (0 % L) + 1 = 1 → notes[1] (lowest).
    _arp_state            = { index = 0, direction = 1, last_index = 0 },
    _pattern_step         = 0,
    -- Phase 4 (P4 / T4.4, 2026-05-11): Pattern's chord_index counter. Walks
    -- through the active chord-note pool, advancing on every `plays=true`
    -- step. Survives chord changes (spec §11 ramification) — contrast with
    -- _arp_state which resets to fresh on chord change.
    _pattern_chord_index  = 0,
    -- Phase 4 (P4 / T4.5, 2026-05-11): the last note emitted by Pattern
    -- (legato note-off before next note-on; same shape as _arp_held_midi).
    _pattern_held_midi    = nil,
    _arp_held_midi        = nil,                         -- last fired arp note (so on_tick can drop it before firing the next)
    _chord_change_count   = 0,                           -- monotonic; seeds Slop deterministically per chord
    _last_voice_stack     = nil,                         -- last ctx.voice_stack reference for cleanup
    _last_player          = nil,                         -- last ctx.player reference for cleanup
    _last_sounding_notes  = {},                          -- mirror of next_state.sounding_notes for cleanup drain
  }
  return setmetatable(self, M)
end

--- Cancel every pending clock.run id and reset the pending list.
-- Idempotent on empty pending. pcall'd around clock_cancel to survive a
-- partial-method clock fake (mirrors engine_bridge.apply's pcall pattern).
function M:cancel_pending()
  if self._clock_cancel ~= nil then
    for _, id in ipairs(self._pending) do
      pcall(self._clock_cancel, id)
    end
  end
  self._pending = {}
end

--- Schedule a one-shot cascade (STRUM, SLOP, HARP).
-- Each event in `events` fires after `events[i].t_offset_sec` seconds from
-- cascade start. Abort-guard: if a NEWER cascade started while this one was
-- pending, `self._latest_cascade_id ~= my_cascade_id` short-circuits — no
-- further notes fire. Wave 1 ships the scheduling shape; planEvents returns
-- empty for all one-shot modes, so this body is exercised but emits no
-- player calls until Wave 2/3 plans fill in planEvents.
function M:_schedule_cascade(events, my_cascade_id, ctx)
  if self._clock_run == nil or events == nil or #events == 0 then return end
  local id = self._clock_run(function()
    for i, ev in ipairs(events) do
      if self._latest_cascade_id ~= my_cascade_id then return end
      if i > 1 and self._clock_sleep then
        local prev_off = events[i - 1].t_offset_sec or 0
        local this_off = ev.t_offset_sec or 0
        local delta = this_off - prev_off
        if delta > 0 then pcall(self._clock_sleep, delta) end
      end
      if ctx and ctx.player and ctx.player.note_on then
        local vel = (ev.vel or DEFAULT_VEL)
        pcall(ctx.player.note_on, ctx.player, ev.midi, vel)
        self._fire_tap('on', ev.midi, 'chord')
        -- C8 fix (2026-05-13, crocus-bugs.md): record the fired midi in
        -- voice_stack['perf'] so engine_bridge.apply's diff (driven by the
        -- NEXT chord change via on_chord_change → engine_bridge.apply) sees
        -- the cascade-fired notes as "currently held" and emits note_off
        -- for any that aren't in the new next_state.sounding_notes. Without
        -- this, cascade modes (STRUM/STRUM_2OCT/SLOP/HARP) leak notes
        -- forever — the player's release envelope never fires because no
        -- note_off ever reaches it. User reported this as "playing a chord
        -- from grid rang the chord out infinitely."
        if ctx.voice_stack ~= nil then
          if ctx.voice_stack['perf'] == nil then
            ctx.voice_stack['perf'] = {}
          end
          ctx.voice_stack['perf'][ev.midi] = true
        end
      end
    end
  end)
  if id ~= nil then table.insert(self._pending, id) end
end

--- Driven by crocus.lua apply_audio when the chord set changes AND
--- perf_mode_owns_dispatch(state) is true. Bumps cascade id, cancels
--- pending, drives engine_bridge.apply for source-keyed cleanup, then
--- (for one-shot modes) schedules a new cascade via clock.run.
-- @param prev_state table  the kernel state BEFORE the change
-- @param next_state table  the kernel state AFTER the change
-- @param ctx        table  { player, voice_stack }
function M:on_chord_change(prev_state, next_state, ctx)
  ctx = ctx or {}
  self._chord_change_count = self._chord_change_count + 1
  -- Bump cascade id BEFORE cancel + reschedule so any in-flight older
  -- cascade body sees the new id and aborts on its next iteration.
  self._latest_cascade_id = self._latest_cascade_id + 1
  local my_cascade = self._latest_cascade_id

  -- Cache cleanup references so cleanup() can drive engine_bridge with the
  -- last-known voice_stack/player even after the dispatcher's owner has
  -- detached the ctx (e.g. crocus.lua cleanup() drops `state` to nil).
  self._last_voice_stack = ctx.voice_stack
  self._last_player = ctx.player

  -- Cancel any pending one-shot cascades from the prior chord. Their bodies
  -- will also self-abort via the cascade-id check, but cancel_pending
  -- releases the clock.run ids so the runtime can reclaim them.
  self:cancel_pending()

  -- BL-03 fix (Phase 15 gap-closure): release held arp note synchronously
  -- BEFORE bridge.apply. ARP fires note_on/note_off directly on the
  -- player (on_tick:244-248) outside engine_bridge.apply, so voice_stack
  -- ['perf'] never knows about the held arp pitch — bridge.apply can't
  -- drain it. v1's release_arp_held() ran synchronously on chord change;
  -- this restores that behavior. Mirror the empty-chord branch at
  -- on_tick:228-231 (same shape).
  if self._arp_held_midi and ctx.player and ctx.player.note_off then
    pcall(ctx.player.note_off, ctx.player, self._arp_held_midi)
    self._fire_tap('off', self._arp_held_midi, 'chord')
    self._arp_held_midi = nil
  end
  -- Phase 4 (P4 / T4.4-4.5, 2026-05-11): same release behavior for Pattern's
  -- held note. Pattern (PERF_MODE=5) fires note_on/note_off directly on the
  -- player in on_tick — voice_stack['perf'] is unaware of the pitch.
  if self._pattern_held_midi and ctx.player and ctx.player.note_off then
    pcall(ctx.player.note_off, ctx.player, self._pattern_held_midi)
    self._fire_tap('off', self._pattern_held_midi, 'chord')
    self._pattern_held_midi = nil
  end

  -- Drive source-keyed cleanup via engine_bridge.apply with source_id='perf'.
  -- This releases held perf-source notes that aren't in next_state.sounding_notes
  -- (Phase 10 union semantics) and acquires the new ones at the bridge level.
  -- For tick-driven mode (ARP), the per-note dispatch happens in on_tick;
  -- but the cleanup drain still fires here so old held notes don't strand.
  if self._engine_bridge_apply then
    pcall(self._engine_bridge_apply,
          prev_state, next_state, ctx.voice_stack, ctx.player, 'perf')
  end

  -- Track sounding_notes for cleanup() drain.
  self._last_sounding_notes = (next_state and next_state.sounding_notes) or {}

  -- Reset per-mode UI state on chord change.
  -- ARP: rewind the running arp_state so the new chord starts fresh
  --      (Phase 4 / T4.6: arp restarts on chord change per Orchid §9.5).
  --      Audit Item 26 (2026-05-11): index=0 (spec-correct initial state per
  --      Orchid §9.5) so the first tick after chord_change yields notes[1]
  --      in UP mode, notes[L] in DOWN mode, notes[1] in UP-DOWN.
  -- One-shot (STRUM/SLOP/HARP): _arp_held release handled above.
  -- PATTERN (Phase 4 / T4.4): chord_index is preserved across chord change
  --      per spec §11 ramification — contrast with arp's index=0 reset.
  --      Only the chord_notes slice updates (driven naturally by next_state).
  self._arp_state = { index = 0, direction = 1, last_index = 0 }
  self._pattern_step = 0
  -- _pattern_chord_index intentionally NOT reset (P4 / T4.4 ramification).

  -- Plan events for one-shot modes (STRUM, SLOP, HARP). Wave 1
  -- planEvents returns empty for these; the cascade scheduling shape is
  -- exercised via the abort-guard test gates.
  local mode_id = (next_state and next_state.params and next_state.params.perf_mode) or 0
  if is_one_shot_mode(mode_id) then
    -- Slop deterministic-seed: derive from chord_change_count so each
    -- chord change uses a fresh seed (Pitfall B).
    local seed = self._chord_change_count
    local notes = (next_state and next_state.sounding_notes) or {}
    local params = (next_state and next_state.params) or {}
    local events = perf_mode.planEvents(notes, mode_id, params, seed)
    self:_schedule_cascade(events, my_cascade, ctx)
  end
  -- ARP is tick-driven — on_tick handles it.
end

-- Phase 4 (P4 / T4.6, 2026-05-11): pull the active-root velocity for arp /
-- pattern note-on. Spec §3.2: arp velocity = state.active_root_velocity
-- (passed through planEvents `params.key_velocity`). Pattern uses the same
-- value as the second factor in `step_vel × key_vel` (spec §3.1, Orchid §9.6).
--
-- The active root stack stores entries as
-- `{ pc, octave_offset, velocity }` (lib/kernel/active_root.lua:12). Top of
-- stack = currently-active root, so its velocity is the one we want.
-- Returns 100 (mid-velocity) if no entry is present — matches the existing
-- default in lib/kernel/state.lua:451.
local function active_root_velocity(state)
  if state == nil then return 100 end
  local stack = state.active_root_stack
  if stack == nil then return 100 end
  local top = stack[#stack]
  if top == nil then return 100 end
  return top.velocity or 100
end

--- Driven by crocus.lua master_tick when perf_mode_owns_dispatch(state) is
--- true. Tick-driven modes only (ARP=3, PATTERN=5).
-- @param state              table  current kernel state
-- @param ctx                table  { player, voice_stack }
-- @param master_tick_count  number monotonic 1/16-tick counter
function M:on_tick(state, ctx, master_tick_count)
  if state == nil or state.params == nil then return end
  local mode_id = state.params.perf_mode or 0
  -- Wave F7 (2026-05-05): legacy arp_enabled=1 (row 7 col 8 grid toggle)
  -- maps to ARP when perf_mode is otherwise off. Phase 16's
  -- "retire arp_enabled in favor of perf_mode=ARP" rewire never landed; this
  -- bridge keeps the v1 grid wire functional without coupling the
  -- arp_toggle reducer to perf_mode. When perf_mode is set explicitly to a
  -- different mode (Strum / Slop / Harp), that wins.
  if mode_id == PM.OFF and (state.params.arp_enabled or 0) == 1 then
    mode_id = PM.ARP
  end
  if not is_tick_driven_mode(mode_id) then return end
  ctx = ctx or {}

  -- Cache cleanup references for cleanup() drain.
  self._last_voice_stack = ctx.voice_stack
  self._last_player = ctx.player

  -- S3 (2026-05-11): both ARP and ARP_2OCT use the SAME tick-driven branch.
  -- The 2-Oct variant differs only in the note pool (doubled across two
  -- octaves before step_arp_pure walks it) — one-step-per-call shape, the
  -- arp_state, the rate divisor, the random seed, and the velocity all match.
  if mode_id == PM.ARP or mode_id == PM.ARP_2OCT then
    -- ARP (PERF-06; mode_id=ARP). Also ARP_2OCT (S3) which expands `notes`
    -- across two octaves before stepping.
    -- Subdivision gate: stride = max(1, floor(16/divisor)) where
    -- divisor = ARP_RATE_DIVISORS[arp_rate+1]. Preserves v1 1/4..1/16
    -- pacing identically (32nd clamps to 1/16 — Phase 11 stride).
    local rate_idx = state.params.arp_rate or 0
    local divisor = ARP_RATE_DIVISORS[rate_idx + 1] or 16
    local stride = math.max(1, math.floor(16 / divisor))
    if (master_tick_count % stride) ~= 0 then return end

    local notes = state.sounding_notes or {}
    if #notes == 0 then
      -- Empty chord: drop any held arp note and idle.
      if self._arp_held_midi and ctx.player and ctx.player.note_off then
        pcall(ctx.player.note_off, ctx.player, self._arp_held_midi)
        self._fire_tap('off', self._arp_held_midi, 'chord')
      end
      self._arp_held_midi = nil
      return
    end

    -- S3 (2026-05-11): ARP_2OCT walks a doubled note pool. Build once per tick
    -- (cheap; chord size is bounded). The arp_state tracks position in the
    -- expanded pool so a triad becomes a 6-note pattern.
    if mode_id == PM.ARP_2OCT then
      local expanded = {}
      for _, n in ipairs(notes) do expanded[#expanded + 1] = n end
      for _, n in ipairs(notes) do expanded[#expanded + 1] = n + 12 end
      notes = expanded
    end

    local arp_mode = state.params.arp_mode or 0
    -- Deterministic per-chord-and-tick seed for the random arp branch.
    local seed = (self._chord_change_count * 1000) + master_tick_count
    local rng = perf_mode.seeded_rng(seed)
    local next_midi
    next_midi, self._arp_state =
      perf_mode.step_arp_pure(notes, arp_mode, self._arp_state, rng)
    if next_midi == nil then return end
    -- Phase 4 (P4 / T4.6, 2026-05-11): velocity = active_root_velocity / 127
    -- (spec §3.2; Orchid §9.5). Replaces constant DEFAULT_VEL.
    local key_vel = active_root_velocity(state)
    local vel = key_vel / 127
    if vel < 0 then vel = 0 elseif vel > 1 then vel = 1 end
    if ctx.player then
      -- Phase 4 (P4 / T4.5, 2026-05-11): legato — note_off the previously-
      -- held arp note BEFORE the next note_on, unconditionally. Existing
      -- code already had this shape; the unconditional contract is now
      -- documented (test asserts the call sequence per call to on_tick).
      if self._arp_held_midi and ctx.player.note_off then
        pcall(ctx.player.note_off, ctx.player, self._arp_held_midi)
        self._fire_tap('off', self._arp_held_midi, 'chord')
      end
      if ctx.player.note_on then
        pcall(ctx.player.note_on, ctx.player, next_midi, vel)
        self._fire_tap('on', next_midi, 'chord')
      end
    end
    self._arp_held_midi = next_midi
    return
  end

  if mode_id == PM.PATTERN then
    -- PATTERN (PM.PATTERN).
    -- Pattern walks at its own intrinsic step count per
    -- findings/drum-pattern-meter-independence.md. Each tick = one step in
    -- the chord-tone pattern's native length (currently 16 for every
    -- shipped pattern, but the wrap is no longer hardcoded so future
    -- non-16-step content drops in cleanly). The walker is meter-
    -- independent — time_sig does NOT change the step count here; mismatched
    -- meters drift against the metronome as intentional polymetric color.
    local notes = state.sounding_notes or {}
    if #notes == 0 then
      -- Empty chord: drop any held pattern note and idle. Mirror the arp
      -- empty-chord branch.
      if self._pattern_held_midi and ctx.player and ctx.player.note_off then
        pcall(ctx.player.note_off, ctx.player, self._pattern_held_midi)
        self._fire_tap('off', self._pattern_held_midi, 'chord')
      end
      self._pattern_held_midi = nil
      return
    end

    -- Resolve pattern length from the beats module so step_index wraps at
    -- the pattern's own length, not a hardcoded 16. Lazy-require mirrors
    -- perf_mode.lua's same isolation rationale (keeps dispatcher loadable
    -- without `patterns` on package.path in pure-kernel test contexts).
    local patterns = require('patterns')
    local pattern_id = state.params.pattern_id_perf or 1
    local pattern_length = patterns.length(pattern_id, 'chord_tone')
    local step_index = master_tick_count % pattern_length
    local params_for_plan = {
      pattern_id_perf = pattern_id,
      step_index      = step_index,
      chord_index     = self._pattern_chord_index,
      key_velocity    = active_root_velocity(state),
    }
    local events = perf_mode.planEvents(notes, PM.PATTERN, params_for_plan, nil)
    if #events == 0 then
      -- Audit Item 20 (2026-05-11) — Orchid §9.6 fire_pattern_step semantics:
      -- note-off the previously-held note ALWAYS, then conditionally fire on
      -- plays=true. Silent steps therefore release the held note (audible
      -- rest between plays-true steps is the canonical rhythmic feel). The
      -- previous "sustain across silent steps" behavior diverged from Orchid.
      if self._pattern_held_midi and ctx.player and ctx.player.note_off then
        pcall(ctx.player.note_off, ctx.player, self._pattern_held_midi)
        self._fire_tap('off', self._pattern_held_midi, 'chord')
        self._pattern_held_midi = nil
      end
      return
    end
    local ev = events[1]
    if ctx.player then
      -- Phase 4 (P4 / T4.5, 2026-05-11): legato — release prior pattern
      -- note BEFORE the next note_on. Same shape as ARP.
      if self._pattern_held_midi and ctx.player.note_off then
        pcall(ctx.player.note_off, ctx.player, self._pattern_held_midi)
        self._fire_tap('off', self._pattern_held_midi, 'chord')
      end
      if ctx.player.note_on then
        pcall(ctx.player.note_on, ctx.player, ev.midi, ev.vel or DEFAULT_VEL)
        self._fire_tap('on', ev.midi, 'chord')
      end
    end
    self._pattern_held_midi = ev.midi
    -- Advance chord_index on plays=true; survives chord changes (T4.4 ramification).
    self._pattern_chord_index = self._pattern_chord_index + 1
    return
  end
end

--- Drain held perf-source state. Called from crocus.lua cleanup() (and
--- by tests). Cancel pending, release any held arp note via the player,
--- and drive engine_bridge.apply with empty next_state to drain the
--- 'perf' source_id slice.
function M:cleanup()
  self:cancel_pending()
  -- Release any held arp note via the cached player.
  if self._arp_held_midi and self._last_player and self._last_player.note_off then
    pcall(self._last_player.note_off, self._last_player, self._arp_held_midi)
    self._fire_tap('off', self._arp_held_midi, 'chord')
  end
  -- Phase 4 (P4 / T4.5): same drain for Pattern's held note.
  if self._pattern_held_midi and self._last_player and self._last_player.note_off then
    pcall(self._last_player.note_off, self._last_player, self._pattern_held_midi)
    self._fire_tap('off', self._pattern_held_midi, 'chord')
  end
  -- Drive empty next_state through engine_bridge.apply for source-keyed drain.
  if self._engine_bridge_apply then
    local prev_st = { sounding_notes = self._last_sounding_notes or {} }
    local next_st = { sounding_notes = {} }
    pcall(self._engine_bridge_apply,
          prev_st, next_st, self._last_voice_stack, self._last_player, 'perf')
  end
  self._arp_held_midi = nil
  self._pattern_held_midi = nil
  self._last_sounding_notes = {}
end

return M
