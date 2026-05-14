-- scripts/crocus/lib/audio/engine_bridge.lua
-- Pure-logic state-diff dispatcher: turns OrcState transitions into
-- player:note_on / player:note_off calls on a user-selected nb voice.
--
-- This is the post-Phase-7 rework: crocus no longer ships a custom SC engine.
-- Instead the user picks any installed nb-compatible voice (PolyPerc,
-- MollyThePoly, Hieroglyphics, MxSynths, Crow, JF, MIDI, etc.) from the
-- params menu, and this bridge dispatches chord notes to whichever they
-- chose. Architectural inspiration: dreamsequence's chord_voice_raw player
-- routing (library/clones/dreamsequence/dreamsequence.lua line 3972).
--
-- Differences from the previous Engine_Crocus dispatcher:
--   * No engine.setParam — the chosen player owns its own audio params.
--     Crocus's own audio params (filter_cutoff, attack, release, etc.) are
--     retained in param_spec for v1 but are inert (kernel-only metadata).
--   * No engine.noteOn(id, hz, vel) — uses player:note_on(midi, vel) where
--     vel is 0..1 and midi is the integer pitch.
--   * No allocateVoice / no monotonic id counter — nb players key voices
--     by midi pitch internally.
--   * No arpeggiator gating — arp_* params remain kernel-only.
--
-- Phase 10 (VOICE-02): source-keyed refcounted voice stack. Multiple
-- dispatch sources (manual / sequencer / loop / perf-mode) coexist
-- without note leaks: a midi sounds while ANY source owns it; releases
-- only when the union LOSES it (Pitfall 3 mitigation).
--
-- voice_stack shape: { [source_id] = { [midi] = true } }
-- bass_stack shape:  { [source_id] = { midi = N | nil, target = ... } }
-- source_id is a mandatory string. Reserved source_ids: 'manual' (Phase 10),
-- 'perf' (Phase 15 lib/perf/dispatcher). Reserved 'test:*' namespace
-- (CONTEXT D-02) is for the multi-source integration test.
--
-- Caller contract:
--   engine_bridge.apply(prev_state, next_state, voice_stack, player, source_id)
--   engine_bridge.apply_bass(prev_state, next_state, bass_stack, players, source_id)
--   engine_bridge.reset(voice_stack, player)            -- drains EVERY slice
--   engine_bridge.reset_bass(bass_stack, players)        -- drains EVERY slice
--   engine_bridge.reset_drum(drum_held, players)         -- BEAT-2 (UNCHANGED)
--
-- The `player` argument is the nb player object obtained by the caller via
--   params:lookup_param(kernel.param_spec.norns_id("voice_raw")):get_player()
-- (post NS-2, registration ids are namespaced 'crocus_<id>' to avoid
-- colliding with iiitoii / other multi-mod loaders). The bridge does NOT
-- do this lookup itself: that keeps the bridge pure-logic-testable (the
-- test harness mocks a player object directly).
-- A nil player is treated as "no voice selected" — note dispatch is a
-- no-op but voice_stack is still maintained so a later valid player picks
-- up a clean state.
--
-- MV-2 (chord + bass simultaneous voicing): apply_bass diffs the SINGLE
-- midi held in bass_stack[source_id] vs next_state.bass_note. The
-- `players` argument is a table { chord = chord_player_or_nil, bass =
-- bass_player_or_nil }. Routing rule:
--   * players.bass ~= nil → bass note dispatches via players.bass.
--   * players.bass == nil → SHARE: bass note dispatches via players.chord
--     (Orchid manual §10.1 default; the chord player just gets one extra
--     note in its pool). slice.target records which player currently
--     owns the held bass note so a later target swap (e.g. user picks a
--     real bass voice mid-chord) routes the note_off to the right place.
-- The bass-enabled gate is enforced OUTSIDE the bridge (MV-3 in crocus.lua):
-- the caller simply skips apply_bass when bass_enabled == 0, and calls
-- reset_bass to drain any held bass note.
--
-- BEAT-2 (clock-synced Beats engine): drum dispatch is now scheduler-driven
-- (a 16th-note metro walking a pre-programmed pattern). The bridge no
-- longer exposes apply_drum, only reset_drum. reset_drum walks a midi-keyed
-- held-set (flat midi → true) and fires note_off for every key, then
-- clears the set. Drum dispatch is NOT source-keyed in Phase 10 — the
-- BEAT pattern walker conceptually has a single 'beats' source and the
-- existing held-set already accomplishes refcount-like semantics.
--
-- Lua 5.3 target (norns runtime); compatible with 5.4/5.5 for tests.

local M = {}

-- Constant velocity for kernel-driven notes. The kernel does not yet emit
-- per-note velocities, so every voice plays at this level. nb player API
-- expects velocity in 0..1 range.
local DEFAULT_VELOCITY = 0.8

-- ─── MIDI tap hook (2026-05-05 hardware-feedback round 2) ──────────
-- Optional callback fired AFTER each successful pcall(player.note_on) /
-- pcall(player.note_off). Lets crocus.lua maintain a ring buffer of every
-- MIDI event delivered to the nb player, plus a "currently held" set keyed
-- by midi-pitch — both for diagnostic readout (chord-parity scenario,
-- _crocus_test.dump_midi_events) AND for the chord view's "actually playing"
-- display. The tap is OFF by default (engine_bridge stays a pure dispatcher
-- with zero side effects until the host installs a tap fn at script init).
--
-- Signature: tap_fn(kind, midi, channel)
--   kind     : 'on' | 'off'
--   midi     : integer MIDI note number 0..127
--   channel  : 'chord' | 'bass' | 'drum'  (which audio sink the call landed on)
--
-- Notes:
-- * The tap fires INSIDE the existing `if player ~= nil and player.note_X ~= nil`
--   guard — i.e. it represents *actual delivery to a player*, not intent.
--   Absence of a tap event for a midi means: the player slot was nil, OR the
--   pcall threw (rare; nb players guard internally). The bass-broken-in-chord-
--   mode investigation specifically uses this fact: if `apply_bass` fires no
--   tap for the bass midi, the bass player binding is the bug.
-- * pcall isolates errors in the tap fn from the dispatch path — a buggy
--   tap can never break audio.
-- * Multiple taps not supported. Last installer wins. Fine for our use case
--   (single in-process diagnostic ring buffer).
local _tap_fn = nil

local function tap(kind, midi, channel)
  if _tap_fn then pcall(_tap_fn, kind, midi, channel) end
end

--- Install a MIDI tap callback (or remove with nil).
-- @param fn function(kind, midi, channel) | nil
function M.set_tap(fn)
  _tap_fn = fn
end

--- Diagnostic accessor — true iff a tap is currently installed. Used by
-- tests verifying the tap is wired before invoking a dispatch chain.
function M.has_tap()
  return _tap_fn ~= nil
end

--- Expose the tap from external dispatch sites (beats walker in crocus.lua,
--- perf dispatcher's arp/strum/pattern paths in lib/perf/dispatcher.lua).
--- Call this AFTER each pcall(player.note_on/off, ...) at sites that don't
--- route through M.apply / M.apply_bass / M.reset*. Matches the same kind /
--- midi / channel signature; pcall isolation lives in the local `tap` helper.
function M.fire_tap(kind, midi, channel)
  tap(kind, midi, channel)
end

-- Compute the union of held midis across every source slice. Returns
-- a flat { [midi] = true } set. Pure helper.
local function union_held(stack)
  local total = {}
  if stack ~= nil then
    for _, slice in pairs(stack) do
      if type(slice) == 'table' then
        for midi, v in pairs(slice) do
          if v then total[midi] = true end
        end
      end
    end
  end
  return total
end

--- Apply state diff via player API. Mutates voice_stack[source_id] in
--- place; computes total-held union before/after to drive note_on/note_off.
---
--- @param prev       OrcState | nil   nil on first call after init.
--- @param next_st    OrcState         next state from kernel.state.dispatch.
--- @param voice_stack table            { [source_id] = { [midi] = true } }
--- @param player     table | nil      nb player with note_on / note_off,
---                                    or nil to no-op note dispatch.
--- @param source_id  string           mandatory; identifies the dispatching source.
--- @param velocity   number | nil     0..1 velocity for new note_on events.
---                                    Defaults to DEFAULT_VELOCITY (0.8) when
---                                    nil. Phase 9-fix (audit 2026-05-11):
---                                    accept caller-supplied velocity so chord
---                                    notes on the manual source channel can
---                                    inherit the keyboard/active_root press
---                                    velocity (spec §11.2 / §12). norns grid
---                                    keys lack velocity sensitivity (always
---                                    default 100/127), but MIDI-input
---                                    integration (future work) and per-pad
---                                    velocity hooks can now flow through.
---
--- NOTE: `prev` is retained for caller-shape consistency with v1 callers
--- (the existing 28 engine_bridge.test.ts cases pass `prev`). The new
--- implementation derives prev_total from `union_held(voice_stack)` rather
--- than from `prev.sounding_notes`, so the `prev` arg is effectively unused
--- in the new body. Callers MAY pass prev=nil; the union-of-stack
--- derivation supersedes prev.sounding_notes for refcount semantics.
function M.apply(prev, next_st, voice_stack, player, source_id, velocity)  -- luacheck: ignore prev
  -- `prev` is unused — kept for caller-shape compat (see docstring above).
  -- Defensive: source_id is mandatory. nil or non-string is a caller bug.
  if type(source_id) ~= 'string' or source_id == '' then
    -- Don't throw — silent no-op preserves existing pcall-tolerance
    -- pattern. The static-grep invariant in crocus_lua_invariants gates
    -- the call-site quality (every site passes a string literal or var).
    return
  end

  -- Phase 9-fix (audit 2026-05-11): velocity defaults to DEFAULT_VELOCITY
  -- when caller omits it. Clamp to [0,1] for player API contract.
  local vel = velocity
  if vel == nil then
    vel = DEFAULT_VELOCITY
  elseif type(vel) ~= 'number' then
    vel = DEFAULT_VELOCITY
  else
    if vel < 0 then vel = 0 elseif vel > 1 then vel = 1 end
  end

  -- 1) Compute prev_total = union BEFORE mutating this source's slice.
  local prev_total = union_held(voice_stack)

  -- 2) Build the new slice for source_id from next_st.sounding_notes.
  --    sounding_notes is the kernel-computed chord set (from voiceChord).
  local new_slice = {}
  if next_st ~= nil and next_st.sounding_notes ~= nil then
    for _, m in ipairs(next_st.sounding_notes) do
      new_slice[m] = true
    end
  end

  -- 3) Replace this source's slice. Other sources untouched.
  voice_stack[source_id] = new_slice

  -- 4) Compute next_total = union AFTER mutation.
  local next_total = union_held(voice_stack)

  -- 5a) note_off first (same-tick re-trigger ordering). For every midi
  --     in prev_total but NOT in next_total → release.
  for midi, _ in pairs(prev_total) do
    if not next_total[midi] then
      if player ~= nil and player.note_off ~= nil then
        pcall(player.note_off, player, midi)
        tap('off', midi, 'chord')
      end
    end
  end

  -- 5b) note_on for every midi in next_total but NOT in prev_total.
  for midi, _ in pairs(next_total) do
    if not prev_total[midi] then
      if player ~= nil and player.note_on ~= nil then
        pcall(player.note_on, player, midi, vel)
        tap('on', midi, 'chord')
      end
    end
  end
end

--- Hard reset: silence every voice held by every source and clear every
--- slice. Called on cleanup, hot-reload, voice-swap, or panic flows.
---
--- @param voice_stack table  mutated in place — every slice cleared.
--- @param player      table | nil  nb player (note_off called per held midi).
function M.reset(voice_stack, player)
  if voice_stack == nil then return end
  local total = union_held(voice_stack)
  if player ~= nil and player.note_off ~= nil then
    for midi, _ in pairs(total) do
      pcall(player.note_off, player, midi)
      tap('off', midi, 'chord')
    end
  end
  -- Clear every slice. Walking pairs() then niling keys is the standard
  -- Lua "empty all sub-tables" idiom.
  for source_id, slice in pairs(voice_stack) do
    if type(slice) == 'table' then
      for k, _ in pairs(slice) do slice[k] = nil end
    end
    voice_stack[source_id] = nil
  end
end

-- MV-2: bass dispatch. Diffs prev.bass_note vs next.bass_note as a
-- single-note state machine PER SOURCE. Routes to players.bass when
-- present, else shares with players.chord. Tracks slice.midi (currently
-- held midi or nil) and slice.target ('bass' | 'chord' | nil) so a
-- subsequent change can route note_off to the correct player even if
-- routing changed mid-flight.
--
-- Phase 10: bass_stack shape `{ [source_id] = { midi = N|nil, target = ... } }`.
-- Multi-source overlap on bass is rare (bass is monophonic) but the
-- shape mirrors voice_stack for consistency. Phase 10 emits only 'manual'
-- from crocus.lua; Phase 18 grows this with sequencer/loop bass sources.
--
-- NOTE: `prev` is retained for caller-shape consistency. The held-state
-- record (slice.midi/slice.target) is the truth, NOT prev.bass_note —
-- prev.bass_note is the KERNEL value but the actually-held midi may
-- differ (caller may have toggled bass_enabled off between dispatches
-- and reset cleared the slice).
--
-- @param prev       OrcState | nil
-- @param next_st    OrcState
-- @param bass_stack table  { [source_id] = { midi = N|nil, target = 'bass'|'chord'|nil } }
-- @param players    table  { chord = player|nil, bass = player|nil }
-- @param source_id  string mandatory
function M.apply_bass(prev, next_st, bass_stack, players, source_id)  -- luacheck: ignore prev
  -- Defensive: source_id is mandatory. nil or non-string = caller bug → no-op.
  if type(source_id) ~= 'string' or source_id == '' then return end
  if players == nil then players = {} end

  -- Per-source slice: { midi = N | nil, target = 'bass'|'chord'|nil }.
  -- Initialize on first call.
  if bass_stack[source_id] == nil then
    bass_stack[source_id] = { midi = nil, target = nil }
  end
  local slice = bass_stack[source_id]

  -- Use the held-state record over prev.bass_note: prev.bass_note is the
  -- KERNEL value, but the actually-held midi may differ (e.g. caller
  -- toggled bass_enabled off between dispatches and reset cleared the
  -- slice). slice.midi is the truth.
  local held_midi   = slice.midi
  local held_target = slice.target

  local next_midi = nil
  if next_st ~= nil and next_st.bass_note ~= nil and type(next_st.bass_note) == 'number' then
    next_midi = next_st.bass_note
  end

  -- Decide the target player for the NEW dispatch. nil bass player =
  -- share with chord. nil chord player when sharing = silent (player
  -- argument simply is nil and the note_on call gets skipped).
  local function pick_target()
    if players.bass ~= nil then
      return players.bass, 'bass'
    end
    return players.chord, 'chord'
  end

  -- Case 1: same midi held & next is the same value & target hasn't
  -- changed → no-op. (When players.bass changes between calls, target
  -- changes too, which forces a re-route below.)
  local _, next_target = pick_target()
  if held_midi ~= nil and next_midi == held_midi and held_target == next_target then
    return
  end

  -- Case 2: release held note (if any) on its previous target.
  if held_midi ~= nil then
    local off_player = nil
    if held_target == 'bass' then
      off_player = players.bass
    elseif held_target == 'chord' then
      off_player = players.chord
    end
    if off_player ~= nil and off_player.note_off ~= nil then
      pcall(off_player.note_off, off_player, held_midi)
      tap('off', held_midi, held_target)
    end
    slice.midi = nil
    slice.target = nil
  end

  -- Case 3: fire next note (if any) on its target. Skip the dispatch
  -- when the target player is nil but still record the intended midi
  -- so a later target binding can release it cleanly.
  if next_midi ~= nil then
    local on_player, on_target = pick_target()
    if on_player ~= nil and on_player.note_on ~= nil then
      pcall(on_player.note_on, on_player, next_midi, DEFAULT_VELOCITY)
      tap('on', next_midi, on_target)
    end
    slice.midi = next_midi
    slice.target = on_target
  end
end

-- MV-2: bass reset. Releases every held bass note (across every source
-- slice) on its recorded target and clears every slice. Mirrors M.reset
-- for the bass single-note multi-source stack.
--
-- @param bass_stack table   mutated in place — every slice drained + removed.
-- @param players    table   { chord = player | nil, bass = player | nil }
function M.reset_bass(bass_stack, players)
  if bass_stack == nil then return end
  if players == nil then players = {} end
  for source_id, slice in pairs(bass_stack) do
    if type(slice) == 'table' and slice.midi ~= nil then
      local off_player = nil
      if slice.target == 'bass' then
        off_player = players.bass
      elseif slice.target == 'chord' then
        off_player = players.chord
      end
      if off_player ~= nil and off_player.note_off ~= nil then
        pcall(off_player.note_off, off_player, slice.midi)
        tap('off', slice.midi, slice.target)
      end
    end
    if type(slice) == 'table' then
      slice.midi = nil
      slice.target = nil
    end
    bass_stack[source_id] = nil
  end
end

--- Drum reset (BEAT-2 shape). Drains every midi key from the caller-owned
--- held-set, firing note_off on the drum player for each, then clears the
--- set. Drum is NOT source-keyed in Phase 10 — the held-set is a flat
--- midi → true marker map (BEAT pattern walker is a single conceptual
--- source; existing held-set already accomplishes refcount-like semantics).
---
--- The held-set's lifecycle is owned by crocus.lua's beats metro callback:
---   * walker.note_on(player, midi, vel) sets drum_held[midi] = true
---   * pattern wrap / voice-swap / stop calls reset_drum(drum_held, players)
--- This separation keeps the bridge pure-logic-testable (no clock, no
--- pattern data) while still owning the contract for "drain everything we
--- told the player to play".
---
--- Idempotent on empty drum_held. Safe to call with players.drum == nil
--- (held-set is cleared either way — defensive when the user toggled the
--- voice off mid-pattern and we still need to wipe state).
--
-- @param drum_held table | nil   midi (number) → true marker set; mutated
--                                in place. nil is treated as no-op.
-- @param players   table         { drum = player | nil }
function M.reset_drum(drum_held, players)
  if drum_held == nil then return end
  if players == nil then players = {} end
  local p = players.drum
  if p ~= nil and p.note_off ~= nil then
    for midi, _ in pairs(drum_held) do
      pcall(p.note_off, p, midi)
      tap('off', midi, 'drum')
    end
  end
  for k, _ in pairs(drum_held) do
    drum_held[k] = nil
  end
end

return M
