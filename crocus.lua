-- crocus
--
-- a chord matrix instrument for
-- norns + 128 grid
--
-- inspired by telepathic
-- instruments orchid (clean room)
--
-- works with PolyPerc, MollyThePoly,
-- Hieroglyphics, MxSynths, Crow, JF,
-- MIDI, and any installed nb voice.
--
-- E2: voicing dial
-- K2: undo  K3: redo
--
-- grid: bottom rows pick root,
-- middle rows pick chord type,
-- upper rows pick extension
--
-- ───────────────────────────────────────
-- Implementation notes:
-- Architecture: norns callbacks dispatch through pure-logic kernel
-- (lib/kernel/) into UI adapters (lib/ui/) and the user-selected nb
-- voice. The audio pipeline is the nb (Nota Bene) framework: users
-- pick any installed nb-compatible player from PARAMS > crocus > voice
-- and crocus dispatches chord notes to whichever they chose. Lua-side
-- dispatch goes through lib/audio/engine_bridge.lua which diffs OrcState
-- transitions into ordered player:note_off / player:note_on calls.
-- nb is vendored at lib/nb/ from sixolet/nb (MIT). Architectural
-- inspiration: dreamsequence's chord_voice_raw routing pattern.

local nb            = include('lib/nb/lib/nb')
local kernel        = include('lib/kernel/init')
local ui_screen     = include('lib/ui/screen')
local ui_grid       = include('lib/ui/grid')
-- Phase 6 (P6 / T6.7, 2026-05-11): Options view exports ENTRY_COUNT +
-- current_param_id for crocus_dispatch's OPTIONS_E*_DELTA enrichment.
-- Top-level so the hot dispatch path doesn't re-include() per action.
local ui_options    = include('lib/ui/views/options')
-- Phase 6 (P6 / T6.6, 2026-05-11): the standalone diagnostic_overlay module
-- has been MIGRATED into the Geek Out view (lib/ui/views/geek_out.lua).
-- When state.params.diagnostic_display = 1 the diagnostic strip renders as
-- the top row of Geek Out instead of as a separate overlay on top of every
-- view. Removes a redundant draw path + a stale tap-overlay that obscured
-- other dedicated screens during diagnostics.
local input         = include('lib/io/input')
local control_router = include('lib/io/control_router')   -- Phase 14 plan 14-03
-- crocus-bugs.md C4 (2026-05-11): UI-side pre-routing of ENCODER_DELTA on
-- the Options view (view_mode=7). The kernel reducer's ENCODER_DELTA branch
-- only handles SET_PARAM_DELTA results; the OPTIONS_*_DELTA results emitted
-- by encoder_routing.route on view 7 were silently dropped. Pre-routing here
-- so the action arrives at crocus_dispatch as OPTIONS_*_DELTA top-level,
-- triggering the existing enrichment block (max + param_id) and the kernel's
-- top-level OPTIONS_E2_DELTA / OPTIONS_E3_DELTA reducers.
local encoder_routing = include('lib/io/encoder_routing')
-- CLEANUP-01 (2026-05-10): grid_long_press include removed; the GRID_KEY_LONG_PRESS
-- subsystem had no consumer in state.lua and the chord-shape sequencer use case
-- is gone. Re-add via include('lib/io/grid_long_press') if a future feature
-- needs 1500ms grid-cell holds.
local engine_bridge = include('lib/audio/engine_bridge')
local beats_patterns = include('lib/beats/patterns')
local engine_names  = include('lib/util/engine_names')
local perf_dispatcher = include('lib/perf/dispatcher')   -- Phase 15 plan 15-01
local perf_lock     = include('lib/io/perf_lock')        -- Phase 15 plan 15-04
-- crocus-bugs.md C6 (2026-05-11): kernel→norns param mirror so row-6 grid
-- presses (play_style_cycle, key_mode_toggle, chord_hold_toggle, voicing±,
-- octave±, perf_mode±, etc.) keep the params menu in sync with kernel state.
-- Without this, the user has no UI handle to inspect/recover broken state
-- and Reset-to-defaults / script-restart UX is opaque.
local param_sync    = include('lib/io/param_sync')       -- crocus-bugs.md C6
-- crocus-bugs.md C6 follow-up (2026-05-11): PSET-persistence axis. The
-- inline `^crocus_schema_version:` regex used to never match the actual
-- (quoted) norns PSET format; every reload mis-classified v5 PSETs as
-- v1 and silently reset to defaults. pset_sniff centralizes the regex
-- (now `^"?crocus_schema_version"?:...`) AND adds the norns→kernel sync
-- needed to make the matrix mod's silent `params:read(nil, true)`
-- post-init hook actually update state.params.
local pset_sniff    = include('lib/io/pset_sniff')
-- crocus-bugs.md C5 (2026-05-11): mirror norns-only param values onto the
-- kernel state before view modules read them. The bpm_beats view reads
-- state.beats_running directly (line 71), but kernel state has no
-- beats_running field — so the on-screen "beats ON / beats off" indicator
-- stayed stuck on "off" even after K2 toggled the param. Mirror populates
-- state.beats_running from the live params:get value before draw.
local view_state_mirror = include('lib/io/view_state_mirror')
-- 2026-05-12 — MIDI Input adapter. Phase 8 spec §22 line 2079 + §3 midi_in_channel.
-- Maps external MIDI note_on/note_off to GRID_KEY_DOWN/UP on the root row
-- (x = pc + 3, y = 7) so MIDI keyboards drive the chord engine with
-- per-note velocity. The kernel reducer at lib/kernel/state.lua:681 already
-- honors action.velocity → active_root_stack.velocity → chord_velocity_for
-- → engine_bridge / arp / pattern walkers (Phase 9-fix plumbing). MIDI
-- input is the only way to exercise variable velocity (grids hardcode 100).
local midi_input    = include('lib/io/midi_input')
-- Tier A (2026-05-13): MIDI clock + transport out. Defaults to OFF so
-- external gear isn't surprised; user enables via PARAMS > MIDI Output.
local midi_clock_out = include('lib/io/midi_clock_out')
-- Tier A (2026-05-13): FX bus — reverb (norns built-in plate),
-- compressor (norns built-in), delay (softcut voice 1). Wires the
-- previously-inert reverb_send/decay/delay_time/feedback params to
-- actual audio. See lib/audio/fx.lua header for design rationale.
local fx             = include('lib/audio/fx')

-- ── Norns-id namespace ─────────────────────────────────────────────
-- Every param crocus registers with norns goes through this prefix
-- helper so generic IDs (key_mode, arp_mode, bpm, octave, scale,
-- attack, release, voice, voice_raw, bass_*, drum_*, voice_enabled_*,
-- voice_refresh) don't collide with iiitoii or other multi-mod
-- loaders. Internal kernel state keys (state.params.root, .key_mode,
-- etc.) stay bare — only the registration boundary is namespaced.
-- See lib/kernel/param_spec.lua NORNS_PREFIX for the rationale.
local norns_id      = kernel.param_spec.norns_id

-- ── State ──────────────────────────────────────────────────────────
local state         -- OrcState (kernel.state.createInitialState())
local undo_ring     -- UndoRing  (kernel.undo.createUndoRing(32))
local g             -- grid device (nil if no grid attached)
local ui_metro      -- 15 Hz redraw metronome
local ui_state      -- UI-only state (selectedEncoder), NOT in OrcState
local clock_ids     -- table of clock.run ids to cancel on cleanup
local router        -- Phase 14 plan 14-03: control_router instance (HW-01..03)
local lp_metro      -- Phase 14 plan 14-03: 50ms long-press polling metro
-- CLEANUP-01 (2026-05-10): glp local removed (grid_long_press deprecated).
-- Audit Item 9 (2026-05-11): split-gesture 3-sec timeout clock id (spec §2.3).
local split_timeout_clock_id
-- Phase 5 (P5 / T5.5, 2026-05-11): Quick-Key Select modal timeout clock id.
-- Mirrors split_timeout_clock_id; armed on quick_key false→true transition,
-- cancelled on consume/exit. Duration from state.params.modal_auto_dismiss_sec
-- (param_spec default 3.0s, range 0.5..10.0).
local quick_key_timeout_clock_id
-- Phase 7 (P7 / T7.3, 2026-05-11): pair-held bass_dial Reset gesture timer.
-- Spec §7.3 — when both bass_dial_minus (R3 col 9) and bass_dial_plus (R3
-- col 10) are held simultaneously for ≥ 2 sec, fire RESET_TO_DEFAULTS.
-- Cancelled if either pad releases before threshold. Same pattern as the
-- split/quick_key timers — clock.run a sleep then re-check the held set
-- before dispatching (race-safe).
local reset_timeout_clock_id

-- 2026-05-13 — forward reference to init()-local handle_norns_press so
-- _crocus_test.inject_grid (defined at module scope) can dispatch the
-- norns-only zones (drum cluster, bass voice picker, beats_running)
-- the same way a physical g.key press would. Assigned inside init().
local _handle_norns_press_ref = nil

-- Phase 4 (2026-05-10): held-set for norns-only ± pair-reset gestures.
-- Keyed by 'x,y' string (1-based norns coords). Maintained by g.key handler.
local g_norns_held = {}

local GRID_COLS = 16
local GRID_ROWS = 8
local METRO_HZ  = 15

-- ── Audio side-effect ──────────────────────────────────────────────
-- Phase 10 (VOICE-02): source-keyed refcount voice stack.
-- Shape: { [source_id] = { [midi] = true } }
-- engine_bridge.apply mutates voice_stack[source_id] in place; the
-- bridge's union() helper computes total-held across sources to drive
-- note_on/note_off. Phase 10 emits only 'manual'. Phase 16 grows this
-- with 'sequencer'; Phase 17 with 'loop'. cleanup() drains every slice
-- via engine_bridge.reset.
local voice_stack = {}

-- ── MV-1/2: bass-voice state ───────────────────────────────────────
-- Phase 10 (VOICE-02): source-keyed bass stack. Mirrors voice_stack
-- shape but with single-note slices:
--   { [source_id] = { midi = N|nil, target = 'bass'|'chord'|nil } }
-- The bridge diffs prev.bass_note vs next.bass_note per source slice
-- and decides which player to dispatch to based on bass_enabled +
-- bass_voice picker. Phase 10 emits only 'manual'.
local bass_stack = {}

-- ── BEAT-2..4: drum held-set ───────────────────────────────────────
-- Midi-keyed set ({ midi → true, ... }) of every drum-pitch the metro
-- walker has fired note_on for and not yet note_off'd. Drum is NOT
-- source-keyed in Phase 10 — pattern walker is single-source. The
-- metro walker in BEAT-4
-- inserts on note_on and removes on the trailing note_off; on stop /
-- voice-swap / cleanup we hand the whole set to engine_bridge.reset_drum
-- which drains every key via player:note_off and clears it. Owned at
-- module scope so cleanup() / voice-swap actions can wipe it without
-- chasing closure state.
local drum_held = {}

-- ── MIDI tap: ring buffer + currently-held set (2026-05-05 round 2) ────
-- The user explicitly asked for a "what's actually playing" display that
-- reflects MIDI traffic, not the kernel's intent (state.sounding_notes).
-- The first iteration in the prior session shipped a kernel-view display
-- by mistake; this is the rebuild.
--
-- engine_bridge.set_tap(midi_tap) installs `midi_tap` as the post-pcall
-- callback for every successful note_on/note_off in the dispatch chain
-- (apply, apply_bass, reset, reset_bass, reset_drum, beats walker, perf
-- dispatcher arp/strum/pattern). midi_tap MUST be tiny + total — it runs
-- on every note delivered to the synth.
--
-- Two views maintained:
--   midi_event_ring : recent (timestamp, kind, midi, channel) events.
--                     Bounded buffer (capacity MIDI_RING_CAP); on overflow
--                     the oldest event is overwritten. Used by the
--                     chord-parity scenario via _crocus_test.dump_midi_events.
--   midi_held_set   : { [midi] = channel }  — the live "what's sounding"
--                     view, derived from on/off events. note_on writes;
--                     note_off clears. A duplicate note_on (same midi)
--                     overwrites the channel field, which is fine — we
--                     don't track refcount here (the voice_stack already
--                     does refcount; the held set is a presence marker).
--                     The chord view reads this directly.
--
-- Channels: 'chord', 'bass', 'drum'. Same set apply_bass.pick_target uses.
local MIDI_RING_CAP = 256
local midi_event_ring = { events = {}, head = 1, count = 0 }
local midi_held_set = {}

-- util.time may not exist in test harness; use os.time as fallback (a
-- coarser tick is fine — the ring is for chronological ordering, not
-- sub-millisecond timing).
local function _midi_tap_now()
  if util and util.time then return util.time() end
  return os.time()
end

local function midi_tap(kind, midi, channel)
  -- Ring buffer push (overwrite-oldest on full).
  local idx = midi_event_ring.head
  midi_event_ring.events[idx] = {
    t = _midi_tap_now(),
    kind = kind,
    midi = midi,
    channel = channel,
  }
  midi_event_ring.head = (idx % MIDI_RING_CAP) + 1
  if midi_event_ring.count < MIDI_RING_CAP then
    midi_event_ring.count = midi_event_ring.count + 1
  end
  -- Held-set update.
  if kind == 'on' then
    midi_held_set[midi] = channel
  elseif kind == 'off' then
    midi_held_set[midi] = nil
  end
end

-- ── Phase 11 (CLOCK-01): master walker state ────────────────────────
-- Single clock.sync(1/4) coroutine that drives all BPM-locked
-- subsystems (arp + beats in v2.0; sequencer + loop + perf-mode in
-- Phases 15/16/17). Replaces v1's independent arp_metro and
-- beats_metro libev timers (Pitfall 15 verbatim — see
-- .planning/research/v2/PITFALLS.md lines 992-1003). Note: 1/4 is
-- 1/4-of-a-beat = a 16th note in music. Pitfall 15's worked example
-- mistakenly used 1/16 (a 64th note); 2026-05-09 hardware test
-- exposed it. See master_walker() body for the full note.
--
-- master_walker_id (D-06): captured from clock.run; cleanup() calls
--   clock.cancel(master_walker_id) exactly once.
-- M_running (D-07): defensive double-gate. cleanup() sets
--   M_running = false so the coroutine self-terminates at next
--   sync return even if clock.cancel races.
-- master_tick_count (D-19): subdivision counter incremented at the
--   top of master_tick. arp_tick is gated by `count % stride` where
--   stride = max(1, floor(16 / ARP_RATE_DIVISORS[rate_idx+1])).
--   Preserves v1's quarter/8th/16th-note arp cadence byte-identically;
--   arp_rate=3 (32nd) clamps stride to 1 (effective 1/16) in Phase 11
--   — Phase 15 restores true 1/32 via one-shot clock.run cascade.
local master_walker_id = nil
local M_running = true
local master_tick_count = 0

-- ── Phase 15 (PERF-02): perf-mode dispatcher ─────────────────────────
-- Replaces v1 arp metro scaffold (arp_held_midi, arp_state, step_arp,
-- arp_tick, reset_arp_state, release_arp_held — all DELETED here per
-- Pitfall E mitigation). The dispatcher (lib/perf/dispatcher.lua) is
-- a pure-Lua adapter wrapping pure-kernel kernel.perf_mode.planEvents:
-- master_walker calls perf_ctx:on_tick on every 1/16 (gated for ARP/
-- ARP2/PATTERN by their respective subdivision strides); apply_audio
-- calls perf_ctx:on_chord_change on chord set changes (cancels pending
-- one-shot cascades + drives engine_bridge.apply with source_id='perf'
-- for source-keyed cleanup). perf_ctx is constructed in init() and
-- drained in cleanup().
local perf_ctx = nil

-- ── BEAT-4: Beats step state (Phase 11 — walker-driven) ────────────
-- 16th-note step counter walking the selected Beats pattern.
-- Tick scheduling is now driven by master_walker (clock.sync(1/4)
-- + master_tick predicate-dispatch — see Phase 11 scaffold). Each
-- master_tick fires beats_tick when are_beats_running() is true:
--   1) drain the previous tick's held drum notes (note_off + clear
--      drum_held) so each hit gets a fixed 16th-note gate length;
--   2) look up hits at the current step on the selected pattern;
--   3) fire note_on(hit.note, hit.vel * beats_volume) on the drum
--      player for each hit, and add midi keys to drum_held;
--   4) advance step = (step + 1) % length.
-- Tempo + arp_rate changes propagate naturally via clock.sync.
-- Param actions on beats_running + beat_pattern still drain or
-- reset state; see beats_stop_state() and the gate action below.
local beats_step = 0   -- 0-based step counter, wraps at pattern.length

-- BEAT-6 (2026-05-10): subdivision counter so beats_tick fires every 4th
-- master_walker tick instead of every tick. User-observed empirically that
-- with walker at clock.sync(1/4) (per norns docs = 16th note rate), the
-- patterns played 4× too fast — kicks at "every 4th step" of a 16-step
-- pattern were landing on 16th notes rather than quarter notes. Math +
-- norns API doc + cyrene precedent all say walker should be at 16th rate
-- and pattern shape should give correct quarter-note kicks; user's ear says
-- otherwise. Trusting the ear: this counter divides the audible drum rate
-- by 4 without disturbing the perf-mode dispatcher's stride math (which
-- still assumes walker = 16th note ticks). If arp also feels 4× too fast
-- after this change, the dispatcher needs a parallel adjustment — see the
-- on_tick stride table in lib/perf/dispatcher.lua line 49-67.
local beats_subdivision_count = 0

local function get_player()
  -- Fetch the currently-selected nb player. Returns nil if params
  -- haven't been built yet (pre-init redraw guard) or if the user
  -- selected "none" — in which case engine_bridge gracefully no-ops.
  --
  -- NOTE: post EP-1/EP-2 the player binding lives on the hidden
  -- `voice_raw` param (nb-managed). The visible `voice` param is a
  -- crocus-owned option whose action writes through to `voice_raw`.
  -- Always look up the player on `voice_raw` — that's where nb's
  -- get_player closure was installed.
  if params == nil or params.lookup == nil then return nil end
  local p = params:lookup_param(norns_id('voice_raw'))
  if p == nil or p.get_player == nil then return nil end
  return p:get_player()
end

-- MV-1/2: bass player accessor. Mirrors get_player() but reads from
-- bass_voice_raw. Returns nil if unbound, never errors. The caller
-- (engine_bridge dual-dispatch) treats nil as "share with chord".
local function get_bass_player()
  if params == nil or params.lookup == nil then return nil end
  local p = params:lookup_param(norns_id('bass_voice_raw'))
  if p == nil or p.get_player == nil then return nil end
  return p:get_player()
end

-- MV-3: read the bass_enabled gate. Returns false until the user opts
-- in (default 0). Pre-init guards mirror is_arp_active.
local function is_bass_enabled()
  if params == nil or params.lookup == nil then return false end
  if params.lookup[norns_id('bass_enabled')] == nil then return false end
  return params:get(norns_id('bass_enabled')) == 1
end

-- DV-1: drum player accessor. Mirrors get_player()/get_bass_player().
-- Returns nil if unbound (drum_voice = 'none' is the default and very
-- common — drums opt-in only). The BEAT-4 metro walker treats nil as
-- "no drum target; skip dispatch and don't touch drum_held".
local function get_drum_player()
  if params == nil or params.lookup == nil then return nil end
  local p = params:lookup_param(norns_id('drum_voice_raw'))
  if p == nil or p.get_player == nil then return nil end
  return p:get_player()
end

-- BEAT-3: read the beats_running gate. Default 0 — beats are silent
-- until the user opts in. Mirrors is_bass_enabled / is_arp_active.
local function are_beats_running()
  if params == nil or params.lookup == nil then return false end
  if params.lookup[norns_id('beats_running')] == nil then return false end
  return params:get(norns_id('beats_running')) == 1
end

-- BEAT-6: read the beat_div control (integer 1..16, default 2). The
-- master_tick gate fires beats_tick on every Nth walker call. Pre-init
-- guard returns 1 (no slowdown) so any pre-init dispatch path doesn't
-- accidentally suppress drums forever.
local function get_beat_div()
  if params == nil or params.lookup == nil then return 1 end
  if params.lookup[norns_id('beat_div')] == nil then return 1 end
  local v = params:get(norns_id('beat_div'))
  if v == nil or v < 1 then return 1 end
  return v
end

-- BEAT-3: read the beats_volume control (0.0..1.0, default 0.8). The
-- metro walker scales each pattern hit's velocity by this value before
-- calling player:note_on. Pre-init guard returns the default.
local function get_beats_volume()
  if params == nil or params.lookup == nil then return 0.8 end
  if params.lookup[norns_id('beats_volume')] == nil then return 0.8 end
  return params:get(norns_id('beats_volume'))
end

-- BEAT-3: read the picker selection (1-based option index). Index 1 is
-- the 'off' sentinel; indices 2..N+1 map to BEATS[1..N]. The metro
-- walker treats 'off' as silent (no hits dispatched). Pre-init guard
-- returns 1 (off).
local function get_beat_pattern_idx()
  if params == nil or params.lookup == nil then return 1 end
  if params.lookup[norns_id('beat_pattern')] == nil then return 1 end
  return params:get(norns_id('beat_pattern'))
end

-- Phase 5 reopen (2026-05-11): read time_sig (kernel param). Spec §5.3:
-- K3-long on BPM+Beats screen cycles 0→1→2→0 (4/4 → 3/4 → 6/8). Pre-init
-- guard returns 0 (4/4) — matches param_spec default.
--
-- Scope per findings/drum-pattern-meter-independence.md: time_sig controls
-- ONLY the metronome accent placement and Loop Mode count-in. The Beats
-- drum walker and Pattern perf-mode walker are meter-independent — both
-- wrap at the pattern's own length, producing polymetric drift on
-- mismatched meters (intentional).
local function get_time_sig()
  if params == nil or params.lookup == nil then return 0 end
  if params.lookup[norns_id('time_sig')] == nil then return 0 end
  return params:get(norns_id('time_sig'))
end

local function is_arp_active()
  if params == nil or params.lookup == nil then return false end
  if params.lookup[norns_id('arp_enabled')] == nil then return false end
  return params:get(norns_id('arp_enabled')) == 1
end

-- Phase 10 (VOICE-01): single arbiter for whether engine_bridge.apply
-- runs (block-dispatch path) or whether a perf-mode metro owns timing
-- (suppressed path). Generalizes v1 is_arp_active() to N perf modes.
-- D-04: predicate is ONE-DIMENSIONAL (perf-mode-vs-block). Manual
-- override is a SEPARATE check at the dispatch site (D-05).
-- Pure-from-state per D-03 — no params globals lookup.
local function perf_mode_owns_dispatch(state)
  if state == nil or state.params == nil then return false end
  -- Phase 15: widened from arp_enabled-only to perf_mode != off (0).
  -- arp_enabled mirror retained for v1 grid row 7 col 8 wire (Pitfall E)
  -- — Phase 16 will retire arp_enabled in favor of perf_mode = ARP (4).
  return (state.params.perf_mode or 0) ~= 0
     or state.params.arp_enabled == 1
end

-- Phase 9-fix (audit 2026-05-11): extract the active-root velocity from
-- state and normalize to 0..1 for engine_bridge.apply. The active_root_stack
-- top entry carries the press velocity (defaults to 100/127 for norns grid
-- keys which lack velocity sensitivity); when the stack is empty (e.g.
-- post-release), return DEFAULT_VEL (0.8) so an empty stack doesn't silence
-- the chord. Spec §11.2 / §12: chord notes inherit keyboard press velocity.
local DEFAULT_CHORD_VEL = 0.8
local function chord_velocity_for(state)
  if state == nil or state.active_root_stack == nil then return DEFAULT_CHORD_VEL end
  local top = state.active_root_stack[#state.active_root_stack]
  if top == nil or top.velocity == nil then return DEFAULT_CHORD_VEL end
  local v = top.velocity / 127
  if v < 0 then v = 0 elseif v > 1 then v = 1 end
  return v
end

-- Sorted-ascending copy of state.sounding_notes (kernel guarantees
-- ascending after voice-leading; defensive copy + sort anyway).
local function sorted_notes(notes)
  local out = {}
  for i, n in ipairs(notes) do out[i] = n end
  table.sort(out)
  return out
end

-- BL-01 (Phase 15 gap-closure): content-equality on sounding_notes.
-- recomputeChord (state.lua) creates a fresh table on every reducer call,
-- so table-identity (~=) over-fires the perf-gate on same-chord re-press.
-- This helper does deep equality on flat arrays of MIDI integers (the
-- shape of state.sounding_notes); used at the apply_audio perf-gate to
-- detect *content* changes only.
local function notes_equal(a, b)
  if a == b then return true end                      -- same ref or both nil
  if a == nil or b == nil then return false end
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

-- Phase 15 (Pitfall E): v1 arp scaffold DELETED.
--   * step_arp moved to kernel.perf_mode.step_arp_pure (with math.random
--     swapped for an injected seeded_rng — Pattern-Mapper Risk #1 fix).
--   * reset_arp_state + release_arp_held + arp_tick absorbed by
--     lib/perf/dispatcher.lua's on_tick + on_chord_change + cleanup.
-- The dispatcher is the only adapter that handles per-chord arp note
-- ownership now; master_tick calls perf_ctx:on_tick which gates by
-- perf_mode and fires step_arp_pure under the same 1/4..1/16 stride.

-- ── Phase 11: beats_tick_interval() deleted ────────────────────────
-- Was used to compute libev metro tick rate (60/bpm)/4 seconds. Under
-- master_walker (clock.sync(1/4)), the rate is implicit. D-05.

-- BEAT-4: drain every held drum pitch via reset_drum and reset
-- drum_held. Used by stop, voice-swap, BPM restart, and pattern swap
-- so we never strand a sustained synth-drum envelope on the previous
-- player. Idempotent on empty drum_held.
local function beats_drain_held()
  pcall(engine_bridge.reset_drum, drum_held,
        { drum = get_drum_player() })
end

-- BEAT-4: metro tick. Walks the selected pattern one 16th-note step
-- per call. Reads pattern + volume + player live each tick so changes
-- mid-loop take effect at the next tick boundary (matches the abrupt
-- swap behaviour Orchid exhibits when changing Beats mid-flight). All
-- player calls go through pcall to survive a partial-method nb player
-- (mirrors engine_bridge.apply behaviour).
local function beats_tick()
  if not are_beats_running() then return end
  local pattern_idx = get_beat_pattern_idx()  -- 1=off, 2..N+1 = BEATS[1..N]
  if pattern_idx <= 1 then
    -- 'off' selected: tick walker still runs (so step counter stays
    -- monotonic if the user picks a pattern mid-stream the loop
    -- continues mid-bar) but no hits are dispatched. Drain any
    -- previously-held notes so a swap from a hat-heavy pattern to
    -- 'off' silences cleanly.
    beats_drain_held()
    return
  end
  local pattern = beats_patterns.BEATS[pattern_idx - 1]
  if pattern == nil then return end  -- defensive: out-of-range index

  -- Step 1: drain the previous tick. Each hit gets a 16th-note gate.
  beats_drain_held()

  -- Step 2 + 3: dispatch hits at the current step.
  local player = get_drum_player()
  local volume = get_beats_volume()
  if player ~= nil and player.note_on ~= nil then
    for _, hit in ipairs(pattern.hits) do
      if hit.step == beats_step then
        local vel = hit.vel * volume
        if vel < 0 then vel = 0 elseif vel > 1 then vel = 1 end
        pcall(player.note_on, player, hit.note, vel)
        engine_bridge.fire_tap('on', hit.note, 'drum')
        drum_held[hit.note] = true
      end
    end
  end

  -- Step 4: advance step, wrap at pattern.length.
  --
  -- Per findings/drum-pattern-meter-independence.md: the drum walker is
  -- meter-independent. It always wraps at the pattern's own step count;
  -- time_sig is NOT consulted here. A 16-step 4/4 pattern playing under
  -- a 3/4 metronome plays all 16 of its steps and drifts against the
  -- 12-step metronome bar — intentional polymetric color. Users who want
  -- alignment pick a pattern whose native length matches their time_sig
  -- (per-meter pattern variants are future content work).
  beats_step = beats_step + 1
  if beats_step >= pattern.length then beats_step = 0 end
end

-- ── Phase 11 (CLOCK-01): master tick + walker ───────────────────────
-- D-02 + D-19: flat predicate-dispatch tick body with arp-rate gating.
-- Phase 11 ships two branches (beats + arp); Phase 15/16/17 append
-- more. Each subsystem owns its own subdivision counter (D-03) — the
-- walker is dumb except for the arp_rate gate, which is logically
-- "the arp's subdivision counter" but lives at the call site (D-17:
-- arp_tick body unchanged).
--
-- Walker fires at 1/16. Beats is natively 1/16 (16 steps per pattern,
-- one step per walker tick). Arp's v1 metro period was
-- `beat_sec * (4 / divisor)` where divisor ∈ {4,8,16,32} per
-- ARP_RATE_DIVISORS[rate_idx+1]. The walker-tick equivalent stride is
-- `16 / divisor`:
--   quarter (divisor=4):  stride=4  → arp at 1/4
--   8th     (divisor=8):  stride=2  → arp at 1/8
--   16th    (divisor=16): stride=1  → arp at 1/16
--   32nd    (divisor=32): stride=0.5 → clamped to 1 → arp at 1/16
--                                       (true 1/32 in Phase 15)
-- Body must complete in <15ms at 240 BPM (D-16); 3 cheap ops
-- (params:get + table lookup + modulo) keep us comfortably under.
local function master_tick()
  master_tick_count = master_tick_count + 1
  -- Beats: gated to every Nth master_tick (BEAT-6) where N = beat_div
  -- param (default 2; user-tunable 1..16). Counter advances only when
  -- beats are running so the first beats_tick after a START fires
  -- immediately (count starts 0 → goes to 1 → (1-1)%N = 0 fires).
  -- Reading N each tick lets mid-pattern division changes take effect
  -- at the next walker boundary without any restart logic. Note: the
  -- `(count - 1) % div == 0` form is required (not `count % div == 1`)
  -- so the div=1 case fires on every tick (1%1 == 0, never == 1).
  if are_beats_running() then
    beats_subdivision_count = beats_subdivision_count + 1
    if ((beats_subdivision_count - 1) % get_beat_div()) == 0 then beats_tick() end
  end
  -- Phase 15: perf-mode dispatcher hook. Gated by perf_mode_owns_dispatch.
  --   Mode 0 (off):           no-op (engine_bridge.apply runs in apply_audio).
  --   Modes 1,2,3,7 (one-shot): no per-tick work; cascade scheduled in
  --                             apply_audio via perf_ctx:on_chord_change.
  --   Modes 4,5,6 (tick-driven): dispatcher.on_tick handles the subdivision
  --                             gate (ARP/ARP2/PATTERN). Preserves v1 ARP
  --                             1/4..1/16 byte-identically (PERF-06 contract;
  --                             stride math now lives inside dispatcher.on_tick).
  if perf_ctx and perf_mode_owns_dispatch(state) then
    perf_ctx:on_tick(state, { player = get_player(), voice_stack = voice_stack }, master_tick_count)
  end
end

-- D-01: single clock.run + while-loop walker (PITFALLS 15 verbatim
-- shape, adapted to crocus predicates). M_running is the defensive
-- double-gate (D-07): cleanup sets it false so the coroutine
-- self-terminates at next sync return.
-- ⚠ clock.sync(beats) measures `beats` in QUARTER NOTES (norns clock-module
-- convention; cf. lattice.lua: ppqn=96 + clock.sync(1/ppqn) + comment "in
-- music a 'quarter note' == '1/4'"). To fire one walker tick per 16th note
-- (matching v1's `(60/bpm)/4` interval and the dispatcher stride table
-- below which assumes 16 walker ticks per measure), pass 1/4 — i.e. 1/4 of
-- a beat. Phase 11 originally wrote 1/16 here, treating it as "16th note"
-- — that produced 64th-note ticks (4× too fast: insanely fast drums + arp
-- at 32 notes/sec at 120 BPM). Hardware-confirmed 2026-05-09. Do not
-- change without re-reading every "1/16" comment in this file.
local function master_walker()
  while M_running do
    clock.sync(1/4)
    master_tick()
  end
end

-- ── Phase 11: beats_metro_restart() deleted ────────────────────────
-- Was: stop-then-start the libev metro at the BPM-driven 16th-note
-- interval. Under master_walker (clock.sync(1/4)), tempo changes
-- propagate at next sync — no restart needed. D-04.

-- BEAT-4: drain held drums and reset the step counter to top-of-bar.
-- Called when beats_running flips off, on cleanup, and on any other
-- "stop and restart from the top" gesture (Orchid manual §11.4 —
-- "Press the BPM Dial to start or stop a Beat" semantics).
-- Idempotent on already-empty drum_held + already-zero beats_step.
local function beats_stop_state()
  beats_drain_held()
  beats_step = 0
  beats_subdivision_count = 0   -- BEAT-6: next start fires immediately
end

-- ── Phase 11: arp_metro_restart() deleted (Wave 1) ─────────────────
-- Replaced by master_walker (clock.sync(1/4)) + the master_tick
-- arp-rate gate (D-19). Tempo and arp_rate changes propagate naturally
-- at next sync — no restart needed (D-04). The arp's per-tick
-- subdivision is computed inline in master_tick using
-- arp_rate / ARP_RATE_DIVISORS (D-03 + D-19 — per-subsystem counter).

local function apply_audio(prev_state, next_state, action)
  -- ── Phase 4 refocus: flash_amount drive ────────────────────────
  -- Whenever the rendered chord name changes (root + type + extensions
  -- combination), flash the big chord-name glyph at full brightness
  -- and let the view's per-frame decay (-0.08 / redraw) bring it back
  -- down. The diff is on chord_name (a derived string) rather than on
  -- sounding_notes — sounding_notes can change for the same chord
  -- (voicing dial, octave, bass) and we don't want spurious flashes.
  -- ui_state may be nil during script-load races (init() runs after the
  -- first dispatch can fire if the user reloads with a held grid pad);
  -- nil-guard the assignment.
  if ui_state ~= nil
     and prev_state ~= nil and next_state ~= nil
     and prev_state.chord_name ~= next_state.chord_name then
    ui_state.flash_amount = 1.0
  end

  -- 2026-05-13 — LIFO promote re-attack suppression.
  -- When a root-pad release pops the TOP of active_root_stack and the
  -- stack still has entries, the kernel "promotes" the next-most-recent
  -- root to active and recomputes the chord. Without this gate, the audio
  -- dispatch below diffs the old chord vs the promoted chord and emits
  -- note_off + note_on cycles for any notes that differ — producing a
  -- jarring re-attack of the earlier chord on every multi-press release.
  -- User report (2026-05-13) during MIDI legato play: press A then B,
  -- release B → chord A re-attacks audibly. Fix: skip audio dispatch on
  -- LIFO promote — the previously-emitted notes keep ringing until the
  -- next chord-causing event (new press) or full release (stack empties,
  -- which is the not-skipped path that drains everything cleanly).
  --
  -- This suppression is safe because:
  --   * State (params.root, chord_name) still updates correctly — the
  --     display reflects the promoted chord. Only the audio engine
  --     stays "behind" until the next real chord change.
  --   * Stack-empty case (last root released) does NOT skip — the
  --     standard drain path fires via the existing engine_bridge.apply.
  --   * Non-root GRID_KEY_UP (chord-type pad release, extension release)
  --     does NOT skip — release-on-lift / extension semantics work as
  --     before.
  --   * Subsequent chord-causing events diff against the still-ringing
  --     notes correctly because voice_stack reflects what's actually
  --     held on the player; the new diff will note_off any stale notes
  --     that don't fit the new chord and note_on any new ones.
  local lifo_promote = false
  if action ~= nil and action.type == 'GRID_KEY_UP'
     and next_state ~= nil and next_state.active_root_stack ~= nil
     and #next_state.active_root_stack > 0 then
    local up_cell = kernel.grid_layout.gridToZone(
      action.x, action.y, GRID_COLS, GRID_ROWS)
    if up_cell and up_cell.zone == 'root' then
      lifo_promote = true
    end
  end

  -- ── Bass dispatch (MV-3) ────────────────────────────────────────
  -- Bass dispatch is independent of chord dispatch and runs even when
  -- arp is active (bass is a sustained pad voice; the arp owns chord
  -- notes only). Gated by bass_enabled — when off, drain any held bass
  -- note via reset_bass and skip apply_bass entirely.
  -- Phase 10: bass_stack is source-keyed; emit only 'manual' for now.
  -- 2026-05-13 — also gated by lifo_promote (see comment above): the
  -- promoted-chord case keeps the old bass ringing too. The next chord
  -- event will refresh bass via apply_bass's prev/next diff.
  local players = { chord = get_player(), bass = get_bass_player() }
  if is_bass_enabled() and not lifo_promote then
    engine_bridge.apply_bass(prev_state, next_state, bass_stack, players, 'manual')
  elseif not is_bass_enabled() then
    -- Gate is off: drain any held bass note. Idempotent on empty stack.
    -- Phase 10: bass_stack['manual'] is the only slice we emit; if absent
    -- or empty there is nothing to drain.
    if bass_stack['manual'] ~= nil and bass_stack['manual'].midi ~= nil then
      engine_bridge.reset_bass(bass_stack, players)
    end
  end

  -- ── Chord dispatch (Phase 10 VOICE-01 + Phase 15 PERF-02) ──────
  -- perf_mode_owns_dispatch is the single arbiter (D-04). Manual
  -- override (D-05) ALWAYS wins; Phase 16 wires this branch by reading
  -- state.active_grid_keys before deciding source_id.
  --
  -- Phase 6 fix (2026-05-11): hint-view K2/K3 (PLAY_HINT_CHORD action)
  -- always block-dispatches the chord regardless of arp_enabled /
  -- perf_mode. The hint view is a chord-PREVIEW tool — the user wants
  -- to hear the harmony directly, not arpeggiated. Arp/perf state is
  -- preserved (PLAY_HINT_CHORD reducer doesn't touch those params);
  -- only this dispatch decision is bypassed.
  local force_block = action ~= nil and action.type == 'PLAY_HINT_CHORD'
  -- 2026-05-13 — LIFO promote suppression also wraps chord dispatch.
  -- Same rationale as the bass branch above: don't fire note_off / note_on
  -- cycles when the active root just got promoted via stack pop. The
  -- previously-emitted chord notes keep ringing through the player's
  -- envelope; the next chord-causing event refreshes via the standard
  -- apply diff. perf cascades (STRUM/HARP/SLOP/etc.) and tick-driven
  -- modes (ARP/PATTERN) also skip — same reasoning.
  if not lifo_promote then
    if (not force_block) and perf_mode_owns_dispatch(next_state) then
      -- Phase 15: unified perf dispatcher owns chord-change-during-perf.
      -- It cancels pending one-shot cascades, drives engine_bridge.apply
      -- with source_id='perf' for source-keyed cleanup (Pitfall F), and
      -- — for one-shot modes — schedules a fresh cascade via clock.run.
      -- Tick-driven modes (ARP/ARP2/PATTERN) get their per-note dispatch
      -- through perf_ctx:on_tick from master_tick.
      if perf_ctx and prev_state ~= nil and next_state ~= nil
         and not notes_equal(prev_state.sounding_notes, next_state.sounding_notes) then
        perf_ctx:on_chord_change(prev_state, next_state,
                                  { player = get_player(), voice_stack = voice_stack })
      end
    else
      -- Block dispatch path. Phase 10 always uses source_id='manual'.
      -- Phase 16 will branch here on state.active_grid_keys / sequencer
      -- run-state to pick 'manual' vs 'sequencer'. The refcount stack
      -- handles overlap correctly (Pitfall 3 verify gate, Plan 10-02
      -- voice_source_integration.test.ts).
      -- Phase 9-fix (audit 2026-05-11): pass keyboard press velocity through
      -- so chord notes honor the active_root_stack velocity (spec §11.2/§12).
      engine_bridge.apply(prev_state, next_state, voice_stack, get_player(),
                          'manual', chord_velocity_for(next_state))
    end
  end

  -- ── Drum dispatch (BEAT-2..4) ───────────────────────────────────
  -- The previous DV-2 chord-onset drum trigger has been removed.
  -- Drum dispatch is now scheduler-driven by a 16th-note metro
  -- walking a pre-programmed Beats pattern (see lib/beats/patterns.lua
  -- and the beats_metro callback below). Drums no longer follow
  -- chord transitions; they follow the master BPM. The metro callback
  -- handles its own held-set bookkeeping and drains via
  -- engine_bridge.reset_drum on stop / voice-swap / cleanup.
end

-- Audit Item 9 (2026-05-11) — Design spec §2.3: SET_SPLIT_MODE has a
-- 3-second idle timeout. Armed whenever set_split_active transitions from
-- false → true. If a root press consumes the flag before the timer fires,
-- the flag flips to false in the reducer and the timer body's noop-on-clear
-- check handles the race. Re-arming on consecutive sets cancels the prior
-- timer first.
--
-- TODO (Phase 6): also wire row-8 flash + split-pad bright blink per spec §2.3.
-- The LED arbitration lives in lib/kernel/grid_layout.lua + brightness.lua;
-- when Phase 6 adds the row-8 overlay it should branch on set_split_active
-- so the user sees the gesture is armed.
local SPLIT_TIMEOUT_SEC = 3.0
local function arm_split_timeout()
  if split_timeout_clock_id ~= nil then
    pcall(clock.cancel, split_timeout_clock_id)
    split_timeout_clock_id = nil
  end
  split_timeout_clock_id = clock.run(function()
    clock.sleep(SPLIT_TIMEOUT_SEC)
    split_timeout_clock_id = nil
    if state ~= nil and state.set_split_active then
      local result = kernel.state.dispatch(state,
        { type = 'SPLIT_GESTURE_TIMEOUT' }, undo_ring)
      state = result.state
      undo_ring = result.undoRing
    end
  end)
end

-- Phase 5 (P5 / T5.5, 2026-05-11) — Design spec §5.4 step 4: Quick-Key Select
-- has an idle timeout (default 3s via param_spec.modal_auto_dismiss_sec, range
-- 0.5..10s). Armed whenever quick_key.active transitions false → true (set in
-- crocus_dispatch). If a root press consumes the modal before the timer fires,
-- the reducer flips quick_key.active to false and the timer body's noop-on-
-- clear check handles the race. Re-arming on consecutive ENTER_QUICK_KEY
-- cancels the prior timer first.
--
-- The modal hint ("Pick key") is drawn from the Home/Key views by reading
-- state.quick_key.active — this timer only manages the kernel-state side.
local function arm_quick_key_timeout()
  if quick_key_timeout_clock_id ~= nil then
    pcall(clock.cancel, quick_key_timeout_clock_id)
    quick_key_timeout_clock_id = nil
  end
  -- Read the configured timeout from kernel params; defensive fallback to 3.0
  -- matches the param_spec default if state hasn't been seeded yet.
  local timeout = (state and state.params and state.params.modal_auto_dismiss_sec) or 3.0
  quick_key_timeout_clock_id = clock.run(function()
    clock.sleep(timeout)
    quick_key_timeout_clock_id = nil
    if state ~= nil and state.quick_key and state.quick_key.active then
      local result = kernel.state.dispatch(state,
        { type = 'QUICK_KEY_TIMEOUT' }, undo_ring)
      state = result.state
      undo_ring = result.undoRing
    end
  end)
end

-- Phase 7 (P7 / T7.3, 2026-05-11) — Spec §7.3: pair-held bass_dial Reset.
-- When the user holds R3 col 9 (bass_dial_minus) AND R3 col 10 (bass_dial_plus)
-- simultaneously for ≥ 2 sec, fire RESET_TO_DEFAULTS. The 2-sec dwell is
-- intentionally long — the pair-hold is also the "reset to default value
-- of bass_dial" gesture (already wired in the reducer via pair_held()), and
-- a quick double-press should land on bass_dial=0 without triggering the
-- global reset. 2 sec lets the user see the bass_dial=0 reset happen and
-- THEN keep holding to escalate to a global reset.
--
-- Arming: called from crocus_dispatch on a GRID_KEY_DOWN for either pad
-- when the partner is currently held in state.active_grid_keys.
-- Cancellation: called on any GRID_KEY_UP touching either pad, and from
-- cleanup().
local RESET_DWELL_SEC = 2.0
local BASS_DIAL_MINUS = { x = 9,  y = 2 }
local BASS_DIAL_PLUS  = { x = 10, y = 2 }

local function bass_dial_pair_held()
  if state == nil or state.active_grid_keys == nil then return false end
  local has_minus, has_plus = false, false
  for _, k in ipairs(state.active_grid_keys) do
    if k.y == 2 then
      if     k.x == 9  then has_minus = true
      elseif k.x == 10 then has_plus  = true
      end
    end
  end
  return has_minus and has_plus
end

local function arm_reset_timeout()
  -- Cancel any prior arm — partner re-press inside the dwell window restarts
  -- the dwell from zero (consistent with split/quick_key behavior).
  if reset_timeout_clock_id ~= nil then
    pcall(clock.cancel, reset_timeout_clock_id)
    reset_timeout_clock_id = nil
  end
  reset_timeout_clock_id = clock.run(function()
    clock.sleep(RESET_DWELL_SEC)
    reset_timeout_clock_id = nil
    -- Re-check held set inside the timer body. If either pad released
    -- during the dwell, the cancel path nilled the clock id but the body
    -- may have already entered sleep — defensive check.
    if bass_dial_pair_held() then
      print('crocus: reset to defaults via pair-held bass_dial')
      -- crocus-bugs.md C6: bypass crocus_dispatch (declared LATER in this
      -- file as a local; the closure here can't see it via lexical scope)
      -- and inline the kernel dispatch + param_sync mirror. Same end-state
      -- as routing through crocus_dispatch but without the forward-ref.
      local prev = state
      local result = kernel.state.dispatch(state,
        { type = 'RESET_TO_DEFAULTS' }, undo_ring)
      state = result.state
      undo_ring = result.undoRing
      if params ~= nil then
        pcall(param_sync.sync, params, prev, state)
      end
    end
  end)
end

local function cancel_reset_timeout()
  if reset_timeout_clock_id ~= nil then
    pcall(clock.cancel, reset_timeout_clock_id)
    reset_timeout_clock_id = nil
  end
end

-- ── Dispatch helper ────────────────────────────────────────────────
-- Single mutation site. Every callback funnels here.
-- crocus_dispatch threads `action` through to apply_audio so PLAY_HINT_CHORD
-- can force block-dispatch (bypass arp/perf), per the user's "only affecting
-- notes" rule for hint-view chord trigger.
-- 2026-05-13 — Tap-tempo state. Each TAP_TEMPO action records a timestamp
-- and computes BPM from rolling-window interval averaging (4 most recent).
-- Reset when intervals fall outside the reasonable range (e.g. user
-- starts a new tap sequence) so the first valid pair anchors the new tempo.
local tap_tempo_state = { last = nil, intervals = {} }

local function handle_tap_tempo()
  local now = util.time()
  if tap_tempo_state.last ~= nil then
    local interval = now - tap_tempo_state.last
    -- Reasonable range: 0.2..3.0 sec → 20..300 BPM. Outside this means
    -- the user paused — restart the window with a fresh anchor.
    if interval >= 0.2 and interval <= 3.0 then
      table.insert(tap_tempo_state.intervals, interval)
      while #tap_tempo_state.intervals > 4 do
        table.remove(tap_tempo_state.intervals, 1)
      end
      local sum = 0
      for _, i in ipairs(tap_tempo_state.intervals) do sum = sum + i end
      local avg = sum / #tap_tempo_state.intervals
      local bpm = math.floor(60 / avg + 0.5)
      if bpm < 40 then bpm = 40 end
      if bpm > 240 then bpm = 240 end
      if params ~= nil and params.lookup and params.lookup[norns_id('bpm')] ~= nil then
        pcall(params.set, params, norns_id('bpm'), bpm)
      end
    else
      tap_tempo_state.intervals = {}
    end
  end
  tap_tempo_state.last = now
end

local function crocus_dispatch(action)
  if action == nil then return end
  -- 2026-05-13 — TAP_TEMPO is an audio-side-effect action (kernel reducer
  -- treats it as no-op per state.lua comment at the TAP_TEMPO branch).
  -- Handled here in the dispatch layer: derive BPM from inter-tap interval
  -- and drive the bpm param.
  if action.type == 'TAP_TEMPO' then
    handle_tap_tempo()
    return
  end
  -- Audit Item 12 (2026-05-11) — Design spec §5.3 per-screen K2 bindings.
  -- TOGGLE_PARAM is emitted by control_router on K2-short for the wired
  -- dedicated views (Bass/Key/BPM+Beats). When the target param is registered
  -- on the norns side (e.g. bass_enabled, beats_running), drive it via
  -- params:set so the stack_action chain (drain/fire side effects) fires
  -- correctly. The kernel reducer's TOGGLE_PARAM branch runs ANYWAY via the
  -- dispatch below — so state.params stays in sync. For params with no
  -- norns side, the kernel reducer alone is enough.
  if action.type == 'TOGGLE_PARAM' and norns_id ~= nil then
    local nid = norns_id(action.id)
    if params ~= nil and params.lookup and params.lookup[nid] ~= nil then
      local cur = params:get(nid) or 0
      params:set(nid, (cur == 1) and 0 or 1)
      -- params:set triggers params.action_write which feeds state via the
      -- normal pipeline. No further dispatch needed here.
      return
    end
  end
  -- Phase 6 (P6 / T6.7, 2026-05-11): Options view E2/E3 dispatch.
  -- encoder_routing emits OPTIONS_E2_DELTA / OPTIONS_E3_DELTA without
  -- view-specific context. Here we attach: (a) the entry-count max for E2
  -- cursor clamp, (b) the cursor-selected param_id for E3 value-edit. The
  -- view module (lib/ui/views/options) is the single source of truth for
  -- the entry list.
  if action.type == 'OPTIONS_E2_DELTA' then
    if action.max == nil then
      action.max = ui_options.ENTRY_COUNT
    end
  elseif action.type == 'OPTIONS_E3_DELTA' then
    if action.param_id == nil then
      action.param_id = ui_options.current_param_id(state)
    end
  elseif action.type == 'OPTIONS_K2_CONFIRM' then
    -- Phase 7 (P7 / T7.4, 2026-05-11): resolve K2 confirm to the entry's
    -- action id. Currently only RESET_TO_DEFAULTS is wired. Value-only
    -- rows (param_id present, no action) → K2 is a no-op (return early
    -- so we don't dispatch a stray OPTIONS_K2_CONFIRM to the reducer).
    local entry_action = ui_options.current_action(state)
    if entry_action == 'RESET_TO_DEFAULTS' then
      action = { type = 'RESET_TO_DEFAULTS' }
    else
      return    -- non-action row: K2 confirm has no effect
    end
  end
  local prev_state = state
  local result = kernel.state.dispatch(state, action, undo_ring)
  state = result.state
  undo_ring = result.undoRing
  -- crocus-bugs.md C6: mirror any kernel state.params changes back into
  -- the norns params store so the params menu stays in sync with what the
  -- grid (row-6 toggles, ± clusters, play_style_cycle) actually did. The
  -- register_kernel_param action short-circuits the feedback loop (it
  -- skips re-dispatch when state.params[id] already matches), so this
  -- never triggers a re-entrant SET_PARAM. Pure pcall-safe; pre-init
  -- races (params not yet registered) are a no-op via lookup miss.
  if params ~= nil then
    pcall(param_sync.sync, params, prev_state, state)
  end
  apply_audio(prev_state, state, action)
  -- Audit Item 9 (2026-05-11): arm the 3-sec split-gesture timeout on the
  -- false → true transition of set_split_active. Cancel an existing timer
  -- on any clearing transition so reuse-of-flag stays well-defined.
  local was_active = prev_state and prev_state.set_split_active or false
  local is_active  = state and state.set_split_active or false
  if not was_active and is_active then
    arm_split_timeout()
  elseif was_active and not is_active and split_timeout_clock_id ~= nil then
    pcall(clock.cancel, split_timeout_clock_id)
    split_timeout_clock_id = nil
  end
  -- Phase 5 (P5 / T5.5, 2026-05-11) — Design spec §5.4 step 4: arm the
  -- Quick-Key idle timeout on the false → true transition of quick_key.active.
  -- Cancel on any clearing transition (consume-via-root-tap, programmatic
  -- exit) so the timer doesn't fire stale dispatches. Same race-handling
  -- as the split timer (the timer body checks quick_key.active before
  -- dispatching, so a quick consume-then-fire window is safely a no-op).
  local qk_was = prev_state and prev_state.quick_key and prev_state.quick_key.active or false
  local qk_now = state and state.quick_key and state.quick_key.active or false
  if not qk_was and qk_now then
    arm_quick_key_timeout()
  elseif qk_was and not qk_now and quick_key_timeout_clock_id ~= nil then
    pcall(clock.cancel, quick_key_timeout_clock_id)
    quick_key_timeout_clock_id = nil
  end
  -- Phase 7 (P7 / T7.3, 2026-05-11) — Spec §7.3: arm the 2-sec Reset
  -- dwell timer on the false → true transition of "bass_dial pair held".
  -- The check inspects active_grid_keys directly (the kernel maintains it
  -- across GRID_KEY_DOWN/UP). Cancel on any other transition (release of
  -- either pad, RESET_TO_DEFAULTS dispatch from the timer body, or the
  -- reducer clearing active_grid_keys on reset).
  local function pair_held_in(s)
    if s == nil or s.active_grid_keys == nil then return false end
    local has_minus, has_plus = false, false
    for _, k in ipairs(s.active_grid_keys) do
      if k.y == 2 then
        if     k.x == 9  then has_minus = true
        elseif k.x == 10 then has_plus  = true
        end
      end
    end
    return has_minus and has_plus
  end
  local rs_was = pair_held_in(prev_state)
  local rs_now = pair_held_in(state)
  if not rs_was and rs_now then
    arm_reset_timeout()
  elseif rs_was and not rs_now then
    cancel_reset_timeout()
  end
end

-- ── Norns callbacks ────────────────────────────────────────────────

function init()
  -- norns.script.load does NOT invalidate package.loaded, so when the
  -- user reloads after we've added a new export to a kernel module
  -- (e.g. param_spec.norns_id post NS-1), require() returns the stale
  -- cached version and that export is nil. Clearing the cache here
  -- + re-including guarantees init() always sees the freshly-rsynced
  -- code. Cheap (small dofile), safe (kernel modules are pure Lua,
  -- no side effects on load).
  -- Clear cached modules so script reload picks up source changes. State
  -- modules + lib/io modules captured by reducers must all be invalidated;
  -- otherwise a state.lua reload would re-require() and get the cached
  -- (stale) encoder_routing / input / control_router / etc.
  --
  -- Audit Item 15 (2026-05-11): added 'patterns', 'voicing_orchid',
  -- 'active_root', 'ext_note_map', 'perf_lock'. ANY new require() in
  -- lib/kernel/, lib/io/, lib/perf/, lib/beats/, lib/audio/, or lib/ui/
  -- needs its short module name added here, or it will silently cache
  -- stale versions across script reload. Kernel module edits still require
  -- full norns reboot per CLAUDE.md (lua/package.path quirks across
  -- norns service restart); non-kernel modules here reload cleanly.
  for _, k in ipairs({
    -- kernel
    'param_spec', 'state', 'voicing', 'voicing_orchid', 'harmony',
    'grid_layout', 'undo', 'brightness', 'perf_mode', 'active_root',
    'ext_note_map', 'chord_suggestions', 'migrate',
    -- io
    'encoder_routing', 'input', 'control_router', 'perf_lock', 'param_sync',
    'pset_sniff', 'view_state_mirror', 'midi_input',
    -- beats
    'patterns',
    -- ui (Phase 5: quick_key state-machine module; key + bpm_beats views
    -- inherit kernel modules so adding them isn't necessary for reload, but
    -- the quick_key helper is its own short-name require target)
    'quick_key',
    -- util
    'engine_names',
  }) do
    package.loaded[k] = nil
  end
  kernel   = include('lib/kernel/init')
  norns_id = kernel.param_spec.norns_id

  state     = kernel.state.createInitialState()
  undo_ring = kernel.undo.createUndoRing(32)
  -- Phase 4 refocus 2026-05-08: hybrid chord view consumes flash_amount
  -- (chord-name brightness decay), selected_encoder ('E2'|'E3' for the
  -- top-bar encoder badge), and opxy_present (XY indicator). selectedEncoder
  -- (legacy int 2|3) is kept for any other consumer that may still read it.
  ui_state  = {
    selectedEncoder  = 2,
    flash_amount     = 0,
    selected_encoder = 'E2',
    opxy_present     = false,
    -- Phase 6: hint view cursor (suggestion picked) + inversion (voicing
    -- offset for K3 trigger). Both pure UI state, not persisted in psets.
    hint_cursor      = 1,
    hint_inversion   = 0,
  }
  clock_ids = {}

  -- 2026-05-05 hardware-feedback round 2: install MIDI tap BEFORE any
  -- dispatch can fire so the ring buffer captures the very first note_on
  -- of the session. Reset both the buffer and the held-set so a script
  -- reload starts clean. Idempotent.
  midi_event_ring = { events = {}, head = 1, count = 0 }
  midi_held_set = {}
  engine_bridge.set_tap(midi_tap)

  -- 2026-05-13 — Panic-drain on init. Prior-session leftover state
  -- (e.g. a chord ringing forever from C8 cascade leak before the fix
  -- landed, OR cleanup() failed to run because matron crashed) can
  -- survive into the new session because module-scope tables are NOT
  -- reset across script reload. Belt-and-suspenders: explicitly clear
  -- voice_stack / bass_stack / drum_held + nb:stop_all so the new
  -- session starts truly silent. Cheap; runs once per script load.
  for k in pairs(voice_stack) do voice_stack[k] = nil end
  for k in pairs(bass_stack)  do bass_stack[k]  = nil end
  for k in pairs(drum_held)   do drum_held[k]   = nil end
  pcall(function() nb:stop_all() end)

  -- nb framework bootstrap. Order matters:
  --   1) set voice_count BEFORE nb:init() (some mods use it to spawn slots)
  --   2) nb:init() collects all installed nb players (MIDI vports + mods)
  --   3) crocus's own params get added (separator + audio params)
  --   4) nb:add_param('voice_raw', ...) — hidden raw picker (nb-managed)
  --   5) Visible 'voice' picker + 'refresh engines' trigger + per-engine
  --      'voice_enabled_*' toggle group (EP-1..3); user curates which
  --      engines appear in the visible picker via the toggles.
  --   6) nb:add_player_params() expands every player's own params
  nb.voice_count = 1
  nb:init()

  -- ── Phase 4 (2026-05-10): norns-only grid cell handler ────────────
  -- The kernel reducer owns every cell whose state lives on state.params
  -- (chord_type, extensions, voicing/octave/perf/arp_rate/arp_mode/bass_dial
  -- ± clusters, the four toggles). Drum cluster + bass voice picker live
  -- on norns-only params, so they're handled here BEFORE crocus_dispatch.
  --
  -- pair_held_norns checks g_norns_held (0-based key) for the partner cell.
  -- Reset gestures fire when the partner is currently held — this mirrors
  -- the kernel reducer's pair_held() check, but against the norns-side
  -- held set (since the kernel doesn't know about norns-only ± targets).
  local function pair_held_norns(cell)
    if cell == nil or cell.reset_pair == nil then return false end
    return g_norns_held[cell.reset_pair.x .. ',' .. cell.reset_pair.y] == true
  end

  local function pm_norns(param_id, default_value, delta_amount, cell)
    if pair_held_norns(cell) then
      params:set(norns_id(param_id), default_value)
    else
      -- 2026-05-13 — bugfix: params:delta(name, n) advances by n * spec.step,
      -- which for control params with small step (e.g. beats_volume step=0.01)
      -- makes a passed delta of 0.05 produce only +0.0005 — imperceptible.
      -- Switched to current+delta via params:set, which honors delta_amount
      -- as an absolute value. params:set still clamps to spec.min/max, so
      -- no over/under-flow risk. Equivalent behavior for integer params
      -- (beat_div delta=±1) and correct behavior for floats (beats_volume
      -- delta=±0.05 now actually moves +/-0.05 per press).
      local current = params:get(norns_id(param_id)) or default_value
      params:set(norns_id(param_id), current + delta_amount)
    end
  end

  -- Defaults for norns-only ± targets. beat_pattern's reset target is the
  -- 'kick + crash' index (computed defensively to survive pattern-roster
  -- reordering); other defaults match each param's add_* default value.
  local function beat_pattern_default_idx()
    local pattern_names = beats_patterns.names_with_off()
    for i, name in ipairs(pattern_names) do
      if name == 'kick + crash' then return i end
    end
    return 1
  end

  local function handle_norns_press(x0, y0)
    local cell = kernel.grid_layout.gridToZone(x0, y0, GRID_COLS, GRID_ROWS)
    if cell == nil then return end
    local zone = cell.zone

    if zone == 'beats_running_toggle' then
      local cur = params:get(norns_id('beats_running')) or 0
      params:set(norns_id('beats_running'), 1 - cur)

    elseif zone == 'beat_div_minus' then
      pm_norns('beat_div', 2, -1, cell)
    elseif zone == 'beat_div_plus' then
      pm_norns('beat_div', 2, 1, cell)

    elseif zone == 'beats_volume_minus' then
      pm_norns('beats_volume', 0.8, -0.05, cell)
    elseif zone == 'beats_volume_plus' then
      pm_norns('beats_volume', 0.8, 0.05, cell)

    elseif zone == 'beat_pattern_minus' then
      if pair_held_norns(cell) then
        params:set(norns_id('beat_pattern'), beat_pattern_default_idx())
      else
        params:delta(norns_id('beat_pattern'), -1)
      end
    elseif zone == 'beat_pattern_plus' then
      if pair_held_norns(cell) then
        params:set(norns_id('beat_pattern'), beat_pattern_default_idx())
      else
        params:delta(norns_id('beat_pattern'), 1)
      end

    elseif zone == 'bass_voice_minus' then
      if pair_held_norns(cell) then
        params:set(norns_id('bass_voice'), 1)   -- 'none' / share
      else
        params:delta(norns_id('bass_voice'), -1)
      end
    elseif zone == 'bass_voice_plus' then
      if pair_held_norns(cell) then
        params:set(norns_id('bass_voice'), 1)
      else
        params:delta(norns_id('bass_voice'), 1)
      end
    end
    -- Other zones fall through (kernel reducer handles them).
  end

  -- 2026-05-13 — expose handle_norns_press to module-level _crocus_test
  -- hook so test injection can exercise norns-only cluster cells.
  _handle_norns_press_ref = handle_norns_press

  -- Connect grid; enforce 128 (16x8) per NORNS-03.
  -- nil-safe per NORNS-06: g.device may be nil if no grid is attached
  -- and may also become nil mid-runtime on hot-unplug.
  g = grid.connect()
  if g == nil or g.device == nil then
    print('crocus: no grid connected — params menu still works')
  elseif g.device.cols < GRID_COLS then
    print('crocus: requires a 128 (16x8) grid; got cols=' .. tostring(g.device.cols) ..
          '. Grid input disabled.')
    -- Don't wire g.key. Refuse-to-init means refuse-to-bind-grid here,
    -- not error-exit; the screen + params menu remain usable.
  else
    g.key = function(x, y, z)
      -- Re-check device on every event: hot-unplug between events leaves
      -- a stale callback bound. nil device → skip.
      if g and g.device then
        -- Phase 4 (2026-05-10): track held set + dispatch norns-only
        -- cells before crocus_dispatch. Kernel reducer handles all
        -- state.params zones; norns-only zones (drum cluster, bass voice
        -- picker, beats_running toggle) are owned here.
        -- 2026-05-13 bugfix: use 0-based keys (x-1, y-1) so they match
        -- the 0-based reset_pair coords from grid_layout.lua. Before this
        -- fix, pair-held resets on norns-only clusters (drum cluster,
        -- beats_volume±, beat_pattern±, bass_voice±) never fired — the
        -- pair_held_norns check used 0-based lookup against 1-based held
        -- keys. Caught by P2E exhaustive QA.
        local key = (x - 1) .. ',' .. (y - 1)
        if z == 1 then g_norns_held[key] = true else g_norns_held[key] = nil end
        if z == 1 then handle_norns_press(x - 1, y - 1) end

        local action = input.gridKeyAction(x, y, z, g.device.cols, g.device.rows)
        if action and action.type == 'GRID_KEY_DOWN' then
          action.t_sec = util.time()
        end
        crocus_dispatch(action)
      end
    end
  end

  -- Phase 8 (P8 / T8.2, 2026-05-11): organize the norns params menu into
  -- spec §8.5 sections (Chord / Voicing / Trigger / Performance / Bass /
  -- Beats / Display / Audio / System). Replaces the pre-Phase-8 flat
  -- registration that dumped every kernel param in PARAM_IDS declaration
  -- order under one 'crocus' separator.
  --
  -- Each entry below is a kernel-param id that gets registered as a
  -- params:add{type='control', ...} with the SET_PARAM dispatch wired.
  -- A `false` entry is a separator placeholder. Hidden params
  -- (schema_version, extensions_normal, extensions_spicy) are still
  -- registered here so PSET round-trip works (params:read/write only sees
  -- registered ids); they're hidden after the main loop below.
  --
  -- Section design notes (decisions surfaced):
  --   * arp_enabled is grouped under Performance alongside arp_mode /
  --     arp_rate — spec §8.5 lists it neither under Performance nor under
  --     a dedicated section, but functionally it's the Arp toggle and
  --     belongs with the other Arp controls. (Spec §3.1 explicitly
  --     classes Arp as a Performance Mode.)
  --   * beat_pattern / beats_running / beats_volume / beat_div were
  --     previously registered ~line 1737 (after voice pickers); moved
  --     into the Beats section here so they appear in the right group.
  --     Their consumers (master_tick / metro callback) read them via
  --     params:get(norns_id(...)) regardless of registration order.
  --   * diagnostic_display (option-style, off/on) is registered inline
  --     under Display rather than as a separate "DIAGNOSTICS" trailing
  --     separator. The kernel-side control-style registration is
  --     skipped (see the `id == 'diagnostic_display'` check inside the
  --     loop) to avoid id collision; the option-style add comes after.
  --   * pattern_id (kernel) appears under Beats per spec §8.5 even
  --     though perf_mode.lua / dispatcher.lua use pattern_id_perf —
  --     this is the legacy drum-pattern selector kept for PSET
  --     compatibility.
  --
  -- Audio params (filter, attack, release, reverb, delay) are inert at
  -- the bridge post-Phase-7-rework (the chosen nb player owns its own
  -- audio). They remain in the menu as kernel-level metadata for preset
  -- persistence and future v2 modulation routing.
  local SECTIONS = {
    { label = 'Chord', ids = {
      'root', 'chord_type', 'extensions_normal', 'extensions_spicy',
      'octave', 'transpose',
      'key_quality', 'scale_mode', 'key_root_pc', 'key_mode',
    }},
    { label = 'Voicing', ids = {
      'voicing_source', 'voicing_mode', 'voicing_split_index', 'voicing_dial',
    }},
    { label = 'Trigger', ids = {
      'play_style', 'hold_mode', 'extension_addition',
    }},
    { label = 'Performance', ids = {
      'perf_mode', 'strum_speed', 'slop_amount',
      'arp_enabled', 'arp_mode', 'arp_rate',
      'pattern_id_perf', 'perf_lock',
      -- Tier A (2026-05-13): quantization for Strum/Slop/Harp per-note
      -- delays. Pattern + Arp already BPM-locked, untouched.
      'quantization',
    }},
    { label = 'Bass', ids = {
      'bass_mode', 'bass_enabled', 'bass_dial',
    }},
    { label = 'Beats', ids = {
      'bpm', 'time_sig', 'pattern_id',
      -- beats_running / beats_volume / beat_div / beat_pattern are
      -- registered explicitly after the main loop (norns-only param
      -- shapes: binary, control 0..1, number, option). They appear
      -- under this Beats separator because they're declared after the
      -- separator add_separator call.
    }},
    { label = 'Display', ids = {
      'view_mode', 'diatonic_hint',
      -- diagnostic_display registered explicitly below as add_option.
      'modal_auto_dismiss_sec',
    }},
    { label = 'MIDI Input', ids = {
      -- bespoke registrations: device picker + channel filter. No kernel
      -- params live in this section — see the `section.label == 'MIDI Input'`
      -- branch inside the section loop for the actual params:add calls.
    }},
    { label = 'MIDI Output', ids = {
      -- Tier A (2026-05-13): MIDI clock + transport out. Defaults to
      -- OFF so external gear isn't surprised on boot. See the
      -- `section.label == 'MIDI Output'` branch below for registrations.
    }},
    { label = 'Audio', ids = {
      'filter_cutoff', 'filter_resonance', 'attack', 'release', 'detune',
      -- Tier A (2026-05-13): reverb_send / reverb_decay / delay_time /
      -- delay_feedback are now LIVE — wired in init() to lib/audio/fx.lua.
      'reverb_send', 'reverb_decay', 'delay_time', 'delay_feedback',
      'compressor_mix',
    }},
    { label = 'System', ids = {
      'schema_version',
      -- reset_to_defaults trigger registered explicitly after the loop.
    }},
  }

  -- Helper: register a kernel-param id as a control-style param with the
  -- SET_PARAM dispatch wired. Used by the section loop and by the inline
  -- registrations for params that need post-loop tweaks.
  local function register_kernel_param(id)
    local spec = kernel.param_spec.PARAMS[id]
    if spec == nil then
      print('crocus: WARNING — unknown kernel param id ' .. tostring(id))
      return
    end
    local cs = controlspec.new(spec.min, spec.max, 'lin', spec.step, spec.default, '')
    local n_id = norns_id(id)
    params:add{
      type        = 'control',
      id          = n_id,
      name        = spec.label,
      controlspec = cs,
      action      = function(value)
        -- Avoid feedback loops: only dispatch if the kernel state value
        -- actually differs from the incoming norns-side value.
        if state and state.params and state.params[id] ~= value then
          crocus_dispatch({ type = 'SET_PARAM', id = id, value = value })
        end
      end,
    }
  end

  -- Walk SECTIONS: emit a separator per section, then each id under it.
  -- Each id is registered via register_kernel_param above. Special-case
  -- handlers inline:
  --   * diagnostic_display is registered as an add_option (off/on) AT
  --     its position in the Display section, not as a control.
  --   * beats_running / beats_volume / beat_div / beat_pattern register
  --     as their bespoke norns shapes (binary / control / number /
  --     option) inside the Beats section block below.
  --
  -- The legacy 'crocus' single-separator header is dropped — the per-
  -- section labels are more navigable. (User feedback memo: don't
  -- preserve legacy framing when the spec calls for replacement.)
  local registered_ids = {}
  for _, section in ipairs(SECTIONS) do
    params:add_separator(section.label)
    for _, id in ipairs(section.ids) do
      register_kernel_param(id)
      registered_ids[id] = true
    end
    -- Phase 8: inline section-specific bespoke registrations.
    if section.label == 'Beats' then
      -- beats_running gate (binary toggle, default 0 / stopped). When 1,
      -- the metro walker ticks 16th-notes at master BPM and walks the
      -- selected pattern. See lib/beats/patterns.lua + master_tick.
      params:add_binary(norns_id('beats_running'), 'beats on', 'toggle', 0)
      -- beats_volume (control 0..1, default 0.8). Multiplies pattern-hit
      -- velocity before player:note_on (nb voice API clamps 0..127).
      params:add_control(norns_id('beats_volume'), 'beats volume',
                         controlspec.new(0, 1, 'lin', 0.01, 0.8, ''))
      -- beat_div (number 1..16, default 2). Divisor for the drum walker
      -- rate — `beat_div = N` means beats_tick fires every N master ticks.
      params:add_number(norns_id('beat_div'), 'beat division', 1, 16, 2)
      -- beat_pattern (option). Visible drum-pattern picker. Entries are
      -- 'off' followed by the names from beats_patterns.names_with_off().
      -- Default points at 'kick + crash' (sparse, layers easily under
      -- chords). Defensive lookup so renaming patterns doesn't silently
      -- shift the default to an arbitrary index.
      do
        local pattern_names = beats_patterns.names_with_off()
        local default_idx = 1
        for i, name in ipairs(pattern_names) do
          if name == 'kick + crash' then default_idx = i; break end
        end
        params:add_option(norns_id('beat_pattern'), 'beat pattern',
                          pattern_names, default_idx)
      end
    elseif section.label == 'Display' then
      -- diagnostic_display (option off/on). When 'on', the Geek Out view
      -- (Phase 6) renders the kernel-intent vs MIDI-tap divergence line.
      -- The kernel-side control registration was skipped via SECTIONS
      -- omission above; this option-style add IS the user-facing UI.
      params:add_option(norns_id('diagnostic_display'),
                        'diagnostic display', {'off', 'on'}, 1)
      params:set_action(norns_id('diagnostic_display'), function(v)
        -- v is 1-based ('off'=1, 'on'=2); kernel state expects 0/1.
        if state and state.params and state.params.diagnostic_display ~= (v - 1) then
          crocus_dispatch({ type = 'SET_PARAM', id = 'diagnostic_display', value = v - 1 })
        end
      end)
      registered_ids.diagnostic_display = true
    elseif section.label == 'MIDI Input' then
      -- 2026-05-12 — MIDI Input. Spec §3 line 269 (midi_in_channel: "omni")
      -- + Phase 8 plan §5 MIDI Input handling. External MIDI keyboard
      -- drives the chord engine via the root row; per-note velocity flows
      -- through to active_root_stack → chord_velocity_for → nb player.
      --
      -- Vport pattern (vs midi.devices) is the standard norns idiom: vport
      -- indices 1..16 are stable across hot-plug; midi.devices reorders on
      -- disconnect. midi.connect(N) takes a vport index. Each menu entry
      -- shows the vport's currently-connected device name (or 'none').
      do
        local vport_options = {}
        for i = 1, 16 do
          local name = (midi.vports[i] and midi.vports[i].name) or 'none'
          vport_options[i] = i .. ': ' .. name
        end
        params:add_option(norns_id('midi_in_device'), 'MIDI In Device',
                          vport_options, 1)
        params:set_action(norns_id('midi_in_device'), function(v)
          midi_input.connect(v)
        end)
        -- Channel filter: index 1 = omni (accept all 16), index 2..17 = ch 1..16.
        local ch_options = { 'omni' }
        for i = 1, 16 do ch_options[i + 1] = tostring(i) end
        params:add_option(norns_id('midi_in_channel'), 'MIDI In Channel',
                          ch_options, 1)
        params:set_action(norns_id('midi_in_channel'), function(v)
          midi_input.set_channel_filter(v - 1)   -- 1→0 (omni), 2..17 → 1..16
        end)
        -- 2026-05-12 — Minilab 3 pad routing (ChordLab brief: notes 36..43
        -- on channel 10 → crocus chord-type cells). Channel is user-tunable
        -- in case the device is in a non-factory config.
        local pad_ch_options = {}
        for i = 1, 16 do pad_ch_options[i] = tostring(i) end
        params:add_option(norns_id('midi_pad_channel'), 'Pad Channel',
                          pad_ch_options, midi_input.DEFAULT_PAD_CHANNEL)
        params:set_action(norns_id('midi_pad_channel'), function(v)
          midi_input.set_pad_channel(v)
        end)
        params:add_option(norns_id('midi_pad_enabled'), 'Pads → Chord Types',
                          {'off', 'on'}, 2)
        params:set_action(norns_id('midi_pad_enabled'), function(v)
          midi_input.set_pad_enabled(v == 2)
        end)
        params:add_option(norns_id('midi_cc_enabled'), 'CC → Params',
                          {'off', 'on'}, 2)
        params:set_action(norns_id('midi_cc_enabled'), function(v)
          midi_input.set_cc_enabled(v == 2)
        end)
        -- Diagnostic toggle: prints every received MIDI event to maiden REPL.
        -- Use to capture real-device event streams when reproducing bugs
        -- (e.g. burst behavior or kernel-state discrepancies).
        params:add_option(norns_id('midi_diagnostic_log'), 'MIDI Diagnostic Log',
                          {'off', 'on'}, 1)
        params:set_action(norns_id('midi_diagnostic_log'), function(v)
          midi_input.set_diagnostic_log(v == 2)
        end)
      end
    elseif section.label == 'MIDI Output' then
      -- Tier A (2026-05-13): MIDI clock + transport out. Bespoke
      -- registrations — no kernel params live in this section because
      -- the clock-out module owns its own state (clock.run coroutine +
      -- midi handle) rather than living in state.params.
      --
      -- Enable defaults to OFF (index 1 = 'off') so a freshly-loaded
      -- crocus doesn't start spamming 0xF8 to whatever MIDI device
      -- happens to be plugged in. The Device picker defaults to vport 1.
      do
        local vport_options = {}
        for i = 1, 16 do
          local name = (midi.vports[i] and midi.vports[i].name) or 'none'
          vport_options[i] = i .. ': ' .. name
        end
        params:add_option(norns_id('midi_clock_out_enabled'), 'Clock Out',
                          {'off', 'on'}, 1)
        params:set_action(norns_id('midi_clock_out_enabled'), function(v)
          midi_clock_out.set_enabled(v == 2)
        end)
        params:add_option(norns_id('midi_clock_out_device'), 'Clock Out Device',
                          vport_options, 1)
        params:set_action(norns_id('midi_clock_out_device'), function(v)
          midi_clock_out.set_device(v)
        end)
        params:add_option(norns_id('midi_clock_out_start_stop'),
                          'Send Start/Stop', {'off', 'on'}, 2)
        params:set_action(norns_id('midi_clock_out_start_stop'), function(v)
          midi_clock_out.set_start_stop(v == 2)
        end)
      end
    elseif section.label == 'System' then
      -- Reset to defaults action (spec §7.3 / §8.2). Dispatches
      -- RESET_TO_DEFAULTS via the kernel reducer; the standard dispatch
      -- pipeline (state.lua RESET_TO_DEFAULTS handler) snaps every param
      -- to its param_spec default and clears transient performance state.
      -- A subsequent params:bang() resyncs the norns-side stored values
      -- so the menu reflects the new kernel state.
      params:add_trigger(norns_id('reset_to_defaults'), 'Reset to defaults')
      params:set_action(norns_id('reset_to_defaults'), function()
        print('crocus: reset to defaults via params menu')
        -- Route through crocus_dispatch so the C6 sync layer (param_sync)
        -- mirrors the post-reset kernel defaults back into the norns store
        -- in one place — same path every other dispatch takes. Avoids the
        -- pre-C6-fix duplication where RESET hand-rolled its own per-param
        -- write loop. The sync layer's per-id diff naturally writes only
        -- the params that actually changed (reset from default state →
        -- zero writes, idempotent).
        crocus_dispatch({ type = 'RESET_TO_DEFAULTS' })
      end)
    end
  end

  -- Sanity check: every kernel PARAM_ID should have been registered
  -- (either by the section loop or as a bespoke option for
  -- diagnostic_display). A miss means SECTIONS is out of sync with
  -- PARAM_IDS and the PSET round-trip would lose data. We print a
  -- warning + register the orphan under a fallback separator rather
  -- than fail init.
  local orphans = {}
  for _, id in ipairs(kernel.param_spec.PARAM_IDS) do
    if not registered_ids[id] then orphans[#orphans + 1] = id end
  end
  if #orphans > 0 then
    print('crocus: WARNING — unsectioned kernel params: ' .. table.concat(orphans, ', '))
    params:add_separator('Unsectioned')
    for _, id in ipairs(orphans) do
      register_kernel_param(id)
      registered_ids[id] = true
    end
  end

  -- Schema-versioning + v2 bitfield placeholders. These three live in
  -- PARAM_IDS so they round-trip via PSETs, but per CONTEXT.md D-06 they
  -- are system metadata, not musical knobs — hide them from the params
  -- menu so the user never sees inert numeric fields. extensions_normal
  -- and extensions_spicy were wired into harmony in Phase 13 (HARM2-01)
  -- but are still hidden because the grid pads drive them.
  params:hide(norns_id('schema_version'))
  params:hide(norns_id('extensions_normal'))
  params:hide(norns_id('extensions_spicy'))
  -- crocus-bugs.md C3a (2026-05-11): hide `root` from the params menu.
  -- Root is grid-driven press-time state — every grid root-pad press
  -- writes state.params.root from the cell's pc, so any value the user
  -- sets via the menu is overwritten by the next press. Exposing a
  -- control that can never persist is misleading. The kernel param
  -- stays registered (PSET round-trip preservation + the SET_PARAM
  -- root path is still reachable from internal callers like
  -- PLAY_HINT_CHORD), but the menu entry is hidden.
  params:hide(norns_id('root'))

  -- params.action_read: schema-migration shim (Phase 9, plan 09-03).
  -- Per CONTEXT.md D-08, D-09: thin adapter (~40 lines, no business logic).
  -- The pure migration rules live in kernel.migrate (lib/kernel/migrate.lua).
  --
  -- norns calls this AFTER params:read has applied per-param values from the
  -- pset file. CRITICAL: norns `params:read` only calls `params:set` for IDs
  -- PRESENT in the file. v1 psets pre-date `crocus_schema_version` and won't
  -- write it — so after params:read the param keeps its registered default
  -- of 2. We cannot rely on `params:get(norns_id('schema_version'))` to tell
  -- us the pset's actual version; it returns 2 for v1 psets and would silently
  -- skip the migrator. Per D-07, "absent equivalent v1" — and the only
  -- deterministic way to detect absence is to sniff the pset file directly
  -- for the `crocus_schema_version` sentinel line. This pattern is used by
  -- community scripts (e.g. cheat_codes_2) for the same reason.
  --
  -- norns pset file format: one `<param_id>: <value>` line per param. We
  -- match the schema-version line via line:match('^crocus_schema_version:%s*(%d+)').
  -- Absent means v1.
  --
  -- Forward-compat: when from_version > kernel.migrate.CURRENT_SCHEMA_VERSION
  -- the migrator returns identity + emits a one-time print() warning per
  -- D-04/D-05. We never refuse the load. The v2-on-v2 case is the ONLY
  -- branch that short-circuits without calling migrateToCurrent (true no-op).
  --
  -- Hand-edited / corrupt payload: the migrator's safety counter (>32 hops)
  -- throws an error. We pcall the migrator so a malformed pset doesn't kill
  -- the script load — fall back to whatever values norns already applied
  -- (best-effort load, matches the spirit of D-04).
  params.action_read = function(filename, silent, number)
    -- Phase 15 plan 15-04 (PERF-09 / Pitfall D): capture lock-protected
    -- param values BEFORE migrate runs (when perf_lock=1), then restore
    -- them AFTER. The capture reads the in-memory current values from
    -- norns params (norns has already applied the pset's per-line values
    -- before action_read runs — but the migrate body below may rewrite
    -- them via params:set, AND the captured values are the pre-pset
    -- live performance settings the user wants preserved). The pure
    -- helper at lib/io/perf_lock.lua handles capture/restore semantics
    -- (Pattern-Mapper Risk #3 — unit-tested without norns globals).
    --
    -- Note: at action_read entry, norns has ALREADY mutated the params
    -- store with the pset values; we read the CURRENT live state from
    -- the in-memory `state.params.perf_lock` (the kernel state is the
    -- source of truth for "is the lock active right now"). When the
    -- lock was on before the pset load, we want the locked params to
    -- snap back to their pre-load values — which we capture from
    -- params:get below before migrate has any chance to further mutate.
    -- Since norns just applied the pset, params:get returns the pset's
    -- values, NOT the pre-pset live values; on hardware, the
    -- "pre-pset live values" are no longer accessible. The semantic
    -- below: when locked, we restore to the kernel state.params live
    -- values (which the kernel reducer kept stable through the K3-long
    -- toggle path) — matching what the user expects: "lock pinned my
    -- perf knobs in place; pset load won't change them".
    local lock_active = (state ~= nil and state.params ~= nil
                         and state.params.perf_lock == 1) or false
    -- captured = { perf_mode = state.params.perf_mode, strum_speed = ..., ... }
    -- We pull from kernel state (the lock-pinned values), NOT params:get
    -- (which already reflects the pset load).
    local captured = nil
    if lock_active and state and state.params then
      captured = perf_lock.capture(state.params, perf_lock.LOCKED_PARAM_IDS, true)
    end

    -- (a) Sniff the pset file for the schema_version sentinel.
    -- Absent equivalent v1 (D-07).
    --
    -- crocus-bugs.md C6 follow-up (2026-05-11): the previous inline regex
    -- here was `^crocus_schema_version:%s*(%d+)` which never matched the
    -- live PSET format — norns ParamSet:write produces `"<id>": <val>`
    -- with QUOTED ids. Every reload thus took the from_version=1 path,
    -- the migrator's hard-reset branch fired, and user PSETs were
    -- silently discarded — including any row-6-driven changes. The fix
    -- moved the regex into pset_sniff.lua and accepts both quoted and
    -- unquoted forms (`^"?crocus_schema_version"?:...`).
    local from_version = 1
    local f = io.open(filename, 'r')
    if f then
      from_version = pset_sniff.scan_schema(f:lines())
      f:close()
    end

    -- (b) v2-on-v2 short-circuit: true no-op. No migrator call, no warnings.
    -- Phase 15: even on the no-migrate path, restore captured locked
    -- params if perf_lock was active — pset load mutated norns params
    -- and we need to snap them back.
    --
    -- C6 follow-up (2026-05-11): even on the no-migrate path, the matrix
    -- mod's `params:read(nil, true)` post-init hook applied the PSET to
    -- norns SILENTLY — so the per-param action callbacks NEVER fired,
    -- which means state.params is still at createInitialState() defaults
    -- while norns store reflects the saved PSET. Walk every kernel
    -- PARAM_ID and dispatch SET_PARAM for any id where the norns store
    -- value differs from kernel state. This makes state.params converge
    -- with the post-PSET-load norns store and closes the persistence axis
    -- of the C6 user report ("script restart doesn't recover broken state"
    -- ↔ flipping it: now script restart correctly RESTORES saved state).
    if from_version == kernel.migrate.CURRENT_SCHEMA_VERSION then
      if captured ~= nil then
        for id, val in pairs(captured) do
          pcall(params.set, params, norns_id(id), val)
        end
      end
      if state and state.params then
        pset_sniff.sync_norns_to_kernel(params, crocus_dispatch, state.params)
      end
      return
    end

    -- (c) Build payload from currently-set params (norns already applied them).
    local payload = {}
    for _, id in ipairs(kernel.param_spec.PARAM_IDS) do
      payload[id] = params:get(norns_id(id))
    end
    -- Seed the sniffed schema_version so the migrator dispatches correctly.
    -- For from_version < CURRENT (v1 path) this overrides the registered
    -- default of 2. For from_version > CURRENT (forward-compat path) this
    -- routes the migrator to the identity-with-warning branch in migrate.lua.
    payload.schema_version = from_version

    -- (d) Run the migrator (pcall-guarded against malformed psets).
    -- Phase 7 (P7 / T7.1, 2026-05-11) clean break: migrateToCurrent now
    -- returns (payload, was_reset). When was_reset=true the pre-alignment
    -- PSET was discarded and `migrated` is a fresh defaults payload —
    -- surface a maiden-REPL log line so the user knows what happened.
    -- migrate.lua also writes the same line to stderr (captured by systemd
    -- journal) for diagnostic continuity; the print() here surfaces it in
    -- the matron REPL where users actually read messages.
    local ok, migrated, was_reset = pcall(kernel.migrate.migrateToCurrent, payload)
    if not ok then
      print('[crocus] migrate failed: ' .. tostring(migrated) .. ' — keeping pset values as-loaded')
      -- Even on migrate failure, restore the captured lock-protected values.
      if captured ~= nil then
        for id, val in pairs(captured) do
          pcall(params.set, params, norns_id(id), val)
        end
      end
      return
    end
    if was_reset then
      print('crocus: pre-v2 PSET reset to defaults (schema_version < 5)')
    end

    -- (e) Write back changed fields (skip schema_version; we set it last).
    for _, id in ipairs(kernel.param_spec.PARAM_IDS) do
      if id ~= 'schema_version' and migrated[id] ~= nil and migrated[id] ~= payload[id] then
        params:set(norns_id(id), migrated[id])
      end
    end

    -- (f) Mark this pset v2-going-forward. Only do this when the migrator
    -- actually advanced the version (from_version < CURRENT). For
    -- forward-compat (from_version > CURRENT) we leave schema_version alone
    -- so re-saving doesn't downgrade a future-version pset.
    if from_version < kernel.migrate.CURRENT_SCHEMA_VERSION then
      params:set(norns_id('schema_version'), kernel.migrate.CURRENT_SCHEMA_VERSION)
    end

    -- (g) Phase 15 PERF-09 / Pitfall D: restore lock-protected param values
    -- AFTER migrate has completed. Mirrors the captured values back into
    -- both the kernel state.params (via perf_lock.restore) AND the norns
    -- params system (via params:set) so the picker UI reflects the locked
    -- value. When lock_active=false, captured is nil — restore is a no-op.
    if captured ~= nil then
      perf_lock.restore(state.params, captured, true)
      for id, val in pairs(captured) do
        pcall(params.set, params, norns_id(id), val)
      end
    end
  end

  -- ── EP-1: hidden raw voice picker (nb-managed) ────────────────────
  -- Use dreamsequence's voice_raw indirection pattern (see
  -- library/clones/dreamsequence/dreamsequence.lua lines 562–570).
  -- Reason: nb:add_param closes over `names`/`names_inverted` (nb.lua
  -- line 134) by reference. Mutating `vp.options` post-add desyncs the
  -- inverted-index map and breaks get_player() lookups. Don't fight it
  -- — let nb own the full roster behind a hidden raw param, then build
  -- our own visible picker (EP-2) whose action writes the picked name
  -- into voice_raw. nb's get_player() resolves from the string side, so
  -- any visible picker shape we want is fine.
  nb:add_param(norns_id('voice_raw'), 'voice raw')
  params:hide(norns_id('voice_raw'))

  -- ── MV-1: hidden raw bass-voice picker (nb-managed) ───────────────
  -- Same indirection pattern as voice_raw. Each visible picker has its
  -- own raw nb param so nb tracks per-player refcounts correctly when
  -- the chord and bass voices differ.
  nb:add_param(norns_id('bass_voice_raw'), 'bass voice raw')
  params:hide(norns_id('bass_voice_raw'))

  -- ── DV-1: hidden raw drum-voice picker (nb-managed) ───────────────
  -- Third instance of the voice_raw indirection. Drums are an
  -- independent player picked from the same engine-toggle allowlist
  -- as chord/bass — no "share with chord" sentinel because routing
  -- drums to the chord player would re-trigger chord-pitch hits.
  nb:add_param(norns_id('drum_voice_raw'), 'drum voice raw')
  params:hide(norns_id('drum_voice_raw'))

  -- ── EP-1/EP-2: voice picker — visible picker + per-engine toggles ─
  -- Replace the regex denylist (EP-4) with user-curated visibility.
  -- Every detected nb player gets a binary toggle; default on. The
  -- visible `voice` picker is rebuilt from these toggle states so the
  -- user can hide drum-flavored / otherwise-unwanted voices without
  -- code edits. This block also installs the visible picker itself
  -- and a one-shot stuck-note flush wrapper around its action.
  --
  -- Param ID sanitisation: player names contain spaces, parens, colons,
  -- digits. params:add_binary expects a valid Lua identifier-ish id;
  -- replace anything outside [%w_] with '_'. The toggle id is also
  -- namespaced via norns_id() so it reads e.g.
  -- 'crocus_voice_enabled_polyperc_1' in matron.
  local voice_toggle_ids = {}    -- player_name -> namespaced toggle id
  local voice_toggle_names = {}  -- namespaced toggle id -> player_name
  local function sanitize_voice_id(name)
    return (name:gsub('[^%w]', '_'))
  end
  local function voice_toggle_id(raw_name)
    return norns_id('voice_enabled_' .. sanitize_voice_id(raw_name))
  end

  -- Source-info inference (EP-2 v2 + NB-08 owner extension).
  -- Reads the file path of the player's note_on closure via debug.getinfo
  -- — works for any nb-compatible mod regardless of name. Returns the
  -- mod-package directory name (e.g. 'nb_polyperc' for the canonical
  -- polyperc, 'nb_plyprc' for sonoCircuit's fork) AND the absolute path
  -- to that directory (so read_owner can find <mod_path>/.git/config).
  -- Falls back to nil when introspection fails (e.g. C-implemented
  -- closures); caller suppresses the suffix in that case.
  local function source_info(player)
    if type(player) ~= 'table' then return nil, nil end
    local fn = player.note_on or player.add_params or player.describe
    if type(fn) ~= 'function' then return nil, nil end
    local ok, info = pcall(debug.getinfo, fn, 'S')
    if not ok or info == nil or info.source == nil then return nil, nil end
    -- info.source typically '@/home/we/dust/code/<mod>/lib/<file>.lua'
    -- (user-installed nb mods) or '@/home/we/.../mods/<mod>/...' (system
    -- mods). Strip leading '@' that debug.getinfo prepends.
    local source = info.source
    if source:sub(1, 1) == '@' then source = source:sub(2) end
    -- Try /code/<mod>/lib/ form (the norns nb-mod install path).
    local mod_path = source:match('^(.-/code/[^/]+)/lib/')
    local mod = source:match('/code/([^/]+)/lib/')
    if mod == nil then
      -- /mods/<mod>/ fallback for system-mods or non-standard layouts.
      mod_path = source:match('^(.-/mods/[^/]+)/')
      mod = source:match('/mods/([^/]+)/')
    end
    if mod == nil then return nil, nil end
    return mod, mod_path
  end

  -- Back-compat shim: callers that only care about the mod_dir name
  -- still read first-tuple. Existing callsites are unchanged.
  local function source_mod(player)
    local mod, _ = source_info(player)
    return mod
  end

  -- NB-08 owner extension: read the GitHub-style owner from
  -- <mod_path>/.git/config so the picker can render
  -- 'polyperc 1 (dstroud)' / 'plyprc 1 (sonocircuit)' — semantic
  -- disambiguation by maintainer identity, the original NB-08 spec
  -- intent. Returns nil when the mod was tarball-installed (no .git/),
  -- when the remote URL is missing or doesn't match the OWNER/repo
  -- shape, or when reading fails (sandboxed envs / permission errors).
  -- The display_name fallback chain handles nil cleanly (drops back
  -- to mod_dir-prefix form).
  --
  -- pcall wraps io.open + reads so a permission glitch can't take
  -- down init. The .git/config file is small (≤2 KB typically) so we
  -- read it whole rather than line-streaming.
  local function read_owner(mod_path)
    if type(mod_path) ~= 'string' or mod_path == '' then return nil end
    local config_path = mod_path .. '/.git/config'
    local ok, owner = pcall(function()
      local f = io.open(config_path, 'r')
      if f == nil then return nil end
      local content = f:read('*all')
      f:close()
      if content == nil then return nil end
      -- Find a `url = ...` line. Prefer the [remote "origin"] section
      -- if present (multi-remote repos may declare other remotes
      -- first); fall back to the first url= we see.
      local origin_url = content:match(
        '%[remote%s+"origin"%][^%[]-url%s*=%s*([^\r\n]+)')
      local url = origin_url or content:match('url%s*=%s*([^\r\n]+)')
      return engine_names.parse_owner_from_remote(url)
    end)
    if ok then return owner end
    return nil
  end

  -- NM-3 + NB-08: Display string = '<raw> (<owner>)' when the GitHub
  -- owner is recoverable from <mod>/.git/config; otherwise fall back
  -- to the mod-package-dir-prefix form (rules 3/4/5 in
  -- lib/util/engine_names.lua). The rule lives in engine_names so
  -- adding a fourth picker can't drift the display logic.
  -- mod_dir_for + owner_for are populated in the dedup pass below so
  -- we don't pay debug.getinfo + filesystem-read on every rebuild
  -- — three pickers × N players × every toggle flip.
  local mod_dir_for = {}
  local owner_for = {}
  local function maybe_disambiguate(raw_name)
    return engine_names.display_name(
      raw_name, mod_dir_for[raw_name], owner_for[raw_name])
  end

  -- voice_raw → name index lookup. Built once after nb:add_param —
  -- voice_raw.options is the closed-over `names` array (nb.lua line
  -- 134), immutable after add_param. The visible action writes
  -- voice_raw by INDEX, so we cache the name → index map up front.
  local voice_raw_name_to_idx = {}
  do
    local vrp = params:lookup_param(norns_id('voice_raw'))
    if vrp ~= nil and vrp.options ~= nil then
      for i, name in ipairs(vrp.options) do
        voice_raw_name_to_idx[name] = i
      end
    end
  end
  -- MV-1: same lookup for bass_voice_raw. Each nb hidden param closes
  -- over its own names array, so the lookup is per-param.
  local bass_voice_raw_name_to_idx = {}
  do
    local brp = params:lookup_param(norns_id('bass_voice_raw'))
    if brp ~= nil and brp.options ~= nil then
      for i, name in ipairs(brp.options) do
        bass_voice_raw_name_to_idx[name] = i
      end
    end
  end
  -- DV-1: same lookup for drum_voice_raw.
  local drum_voice_raw_name_to_idx = {}
  do
    local drp = params:lookup_param(norns_id('drum_voice_raw'))
    if drp ~= nil and drp.options ~= nil then
      for i, name in ipairs(drp.options) do
        drum_voice_raw_name_to_idx[name] = i
      end
    end
  end

  -- Visible picker state: parallel arrays mapping the visible option
  -- index to its display string and back to the raw player name.
  -- Captured here so rebuild and the action can mutate them.
  local visible_display = { 'none' }
  local visible_to_raw  = { 'none' }

  -- MV-1: parallel state for the bass picker. The first non-"none"
  -- option is "— share with chord —" (a sentinel) which means "no
  -- second player; bass_note dispatches through the chord player". When
  -- the user selects share, visible_bass_to_raw maps to the sentinel
  -- string '__share__' and the bridge routes bass to the chord player.
  local visible_bass_display = { 'none', '— share with chord —' }
  local visible_bass_to_raw  = { 'none', '__share__' }

  -- DV-1: parallel state for the drum picker. No share-with-chord
  -- sentinel — drums are always an independent target (sharing would
  -- re-trigger the chord player on its own held chord pitches and is
  -- not musically useful). 'none' is the default; user opts in by
  -- picking a real player.
  local visible_drum_display = { 'none' }
  local visible_drum_to_raw  = { 'none' }

  -- Forward-declare; assigned just below. Forward-decl pattern keeps
  -- the toggle actions (declared in the toggle loop) able to call it
  -- before its body is defined.
  local rebuild_visible_voice_options
  local rebuild_visible_bass_options
  local rebuild_visible_drum_options

  -- Build the toggle list. Source: voice_raw.options minus "none"
  -- (the canonical post-nb roster). Same content as note_players keys
  -- but already sorted/normalised by nb.
  --
  -- Two dedup passes against matron-state pollution:
  --
  -- 1) Reference dedup. Older crocus versions assigned aliases via
  --    note_players['x (canonical)'] = note_players['x']. Same table
  --    under two keys — collapse via rawequal.
  --
  -- 2) Source-path dedup. Some pollution (e.g. previous deep-copy
  --    aliasing, or a mod's own re-registration on script reload)
  --    leaves note_players['x'] and note_players['x (canonical)'] as
  --    DIFFERENT tables but loaded from the same mod file. We detect
  --    this by inferring source via debug.getinfo on note_on — if a
  --    parenthesised name shares its mod path with an unsuffixed
  --    namesake, the parenthesised one is a ghost, skip it. Genuine
  --    forks (different source path) are kept and disambiguated by
  --    maybe_disambiguate.
  local toggle_player_names = {}
  local function strip_trailing_paren(s)
    return s:match('^(.-)%s*%b()$')
  end
  do
    local vrp = params:lookup_param(norns_id('voice_raw'))
    local seen_tables = {}
    if vrp ~= nil and vrp.options ~= nil then
      for _, name in ipairs(vrp.options) do
        if name ~= 'none' then
          local player = (note_players ~= nil) and note_players[name] or nil
          local skip = false

          -- (1) reference dedup
          if type(player) == 'table' then
            for _, prev in ipairs(seen_tables) do
              if rawequal(prev, player) then skip = true; break end
            end
          end

          -- (2) source-path dedup
          if not skip then
            local base = strip_trailing_paren(name)
            if base ~= nil and base ~= name and note_players ~= nil
                and note_players[base] ~= nil then
              local s_self = source_mod(player)
              local s_base = source_mod(note_players[base])
              if s_self ~= nil and s_self == s_base then
                skip = true
              end
            end
          end

          if not skip then
            if type(player) == 'table' then
              table.insert(seen_tables, player)
            end
            table.insert(toggle_player_names, name)
            -- Cache the mod_dir AND the GitHub owner for display_name
            -- lookups. Both may be nil when the player's note_on
            -- closure isn't introspectable (rare; falls through to
            -- raw name in display_name). Owner additionally goes nil
            -- for tarball-installed mods or mods without a remote in
            -- their .git/config — display_name falls back to mod_dir
            -- prefix form when owner is nil but mod_dir is known.
            local mod, mod_path = source_info(player)
            mod_dir_for[name] = mod
            owner_for[name]   = read_owner(mod_path)
          end
        end
      end
    end
  end

  -- ── NM-3: stem aggregation + role-based instance allocation ───────
  -- nb mods register N voice instances of one engine (polyperc 1..6,
  -- jf n 1..6, drumcrow 1..4, etc.) so users can assign different
  -- patches to different roles. Pre-NM-3 the picker exposed every
  -- instance individually, leading to ~40-entry pickers cluttered with
  -- "polyperc 1, polyperc 2, ..., polyperc 6" repeats. Best-in-class
  -- UX (per llllllll forum convention; cf. Dreamsequence): show one
  -- entry per ENGINE STEM ('polyperc', 'mxsynths', 'sidFM') and let
  -- crocus auto-allocate instance numbers per role.
  --
  -- Allocation policy (chord priority > bass > drum):
  --   chord picks polyperc → polyperc 1
  --   bass picks polyperc  → polyperc 2 (chord has 1)
  --   drum picks polyperc  → polyperc 3 (chord/bass have 1/2)
  --   If insufficient instances enabled: lower-priority roles fall back
  --   to the chord's instance ("share with chord" implicit). Maiden
  --   log warns so the user knows to bump that mod's voice count in
  --   SYSTEM > MODS > <name> > E3 to free up independent params.
  --
  -- Disambiguation rule: include `(owner)` in the visible stem ONLY
  -- when multiple owners share the stem (e.g., dstroud's polyperc +
  -- a hypothetical fork). Single-owner stems get clean names — the
  -- owner suffix is pure noise repeated across N instances otherwise.
  local stem_info = {}   -- stem → { raws = {...}, owners = { set } }
  local function rebuild_stem_info()
    stem_info = {}
    for _, raw_name in ipairs(toggle_player_names) do
      local stem = engine_names.engine_stem(raw_name)
      if stem_info[stem] == nil then
        stem_info[stem] = { raws = {}, owners = {} }
      end
      table.insert(stem_info[stem].raws, raw_name)
      local owner = owner_for[raw_name]
      if owner ~= nil and owner ~= '' then
        stem_info[stem].owners[owner] = true
      end
    end
  end
  rebuild_stem_info()

  -- Visible display string for a stem-display-key (per fork-disambig
  -- rule above).
  local function display_key_for(raw_name)
    local stem = engine_names.engine_stem(raw_name)
    local info = stem_info[stem]
    if info == nil then return stem end
    local owner_count = 0
    for _ in pairs(info.owners) do owner_count = owner_count + 1 end
    if owner_count > 1 then
      local owner = owner_for[raw_name]
      return stem .. '|' .. (owner or '')
    end
    return stem
  end

  local function display_string_for(raw_name)
    local stem = engine_names.engine_stem(raw_name)
    local info = stem_info[stem]
    if info == nil then return stem end
    local owner_count = 0
    for _ in pairs(info.owners) do owner_count = owner_count + 1 end
    if owner_count > 1 then
      local owner = owner_for[raw_name]
      if owner ~= nil and owner ~= '' then
        return stem .. ' (' .. owner .. ')'
      end
    end
    return stem
  end

  -- Role priority for instance allocation (lower number = first dibs).
  local ROLE_PRIORITY = { chord = 1, bass = 2, drum = 3 }

  -- Map role → norns hidden_string param id holding the bound raw_name.
  local ROLE_HIDDEN_STRING = {
    chord = norns_id('voice_raw')      .. '_hidden_string',
    bass  = norns_id('bass_voice_raw') .. '_hidden_string',
    drum  = norns_id('drum_voice_raw') .. '_hidden_string',
  }

  -- Read the currently-bound raw_name for a role (or nil if unbound).
  local function current_raw_for_role(role)
    local hs_id = ROLE_HIDDEN_STRING[role]
    if hs_id == nil then return nil end
    if params == nil or params.lookup == nil then return nil end
    if params.lookup[hs_id] == nil then return nil end
    local v = params:get(hs_id)
    if v == nil or v == '' or v == 'none' then return nil end
    return v
  end

  -- Whether a raw_name's per-engine toggle is currently on. Defaults
  -- to true if the toggle hasn't been registered yet (bootstrap path).
  local function raw_is_enabled(raw_name)
    local id = voice_toggle_ids[raw_name]
    if id == nil then return true end
    if params == nil or params.lookup == nil then return true end
    if params.lookup[id] == nil then return true end
    return params:get(id) == 1
  end

  -- Allocate a raw_name instance for `role` picking display key `key`.
  -- Returns raw_name + a `shared` flag (true if forced to share an
  -- instance with a higher-priority role due to insufficient instances).
  -- Caller decides whether to surface a warning — rebuilds suppress it
  -- (preemptive allocations would spam the log), actions print it.
  local function allocate_instance(key, role)
    local matching = {}
    for _, raw in ipairs(toggle_player_names) do
      if display_key_for(raw) == key then
        table.insert(matching, raw)
      end
    end
    if #matching == 0 then return nil, false end

    local taken = {}
    local my_priority = ROLE_PRIORITY[role] or 99
    for r, p in pairs(ROLE_PRIORITY) do
      if p < my_priority then
        local r_raw = current_raw_for_role(r)
        if r_raw ~= nil then taken[r_raw] = true end
      end
    end

    -- Lowest-numbered enabled instance not already taken.
    for _, raw in ipairs(matching) do
      if not taken[raw] and raw_is_enabled(raw) then return raw, false end
    end
    -- Fallback: share with higher-priority role.
    for _, raw in ipairs(matching) do
      if raw_is_enabled(raw) then return raw, true end
    end
    return nil, false
  end

  -- Helper used by visible-picker actions: allocate + log if shared.
  local function allocate_for_pick(key, role)
    local raw, shared = allocate_instance(key, role)
    if shared and raw ~= nil then
      print(string.format(
        'crocus: %s sharing %s with higher-priority role (bump that mod in SYSTEM > MODS > E3 to free an independent instance)',
        role, raw))
    end
    return raw
  end

  -- ── EP-2: visible voice picker ────────────────────────────────────
  -- The user-facing picker. Initialised with just "none"; rebuild
  -- populates the real options after all toggles are added below.
  -- Declared before the engines group so it sits at the top of the
  -- voice section (engines toggles collapse into a sub-group below).
  -- Action writes the picked name through to voice_raw, which is
  -- where nb's get_player closure resolves the player.
  params:add_option(norns_id('voice'), 'voice', visible_display, 1)

  -- ── MV-1: visible bass-voice picker ───────────────────────────────
  -- Same shape as the voice picker but with an additional sentinel
  -- option "— share with chord —" at index 2. Default selection is
  -- index 1 ('none') paired with bass_enabled=0 below — bass is silent
  -- on first run until the user opts in.
  params:add_option(norns_id('bass_voice'), 'bass voice', visible_bass_display, 1)

  -- ── MV-3: bass_enabled gate ───────────────────────────────────────
  -- Binary gate (registered as control via the PARAM_IDS loop above with
  -- min=0 max=1 step=1 default=1 from kernel.param_spec.PARAMS.bass_enabled).
  -- The PARAM_IDS loop wires the SET_PARAM dispatch action; the
  -- stack_action below (line ~1693) layers drain/fire side-effects on
  -- top via stack_action(). Do NOT re-register here as add_binary —
  -- that clobbers the registration, fires a "parameter ID collision:
  -- crocus_bass_enabled" warning, AND silently strips the SET_PARAM
  -- action so kernel state stops syncing to the param.

  -- ── DV-1: visible drum-voice picker ───────────────────────────────
  -- Third visible picker. Same engine-toggle allowlist as voice and
  -- bass_voice (one set of `voice_enabled_*` toggles drives all three
  -- pickers). Default index 1 ('none') paired with beats_running=0
  -- below — drums are silent on first run until the user opts in.
  params:add_option(norns_id('drum_voice'), 'drum voice', visible_drum_display, 1)

  -- Phase 8 (P8 / T8.2, 2026-05-11): beat_pattern / beats_running /
  -- beats_volume / beat_div previously registered HERE (after voice
  -- pickers) so they appeared at the bottom of the params menu. Moved
  -- up into the Beats section of the SECTIONS loop above so they group
  -- with bpm / time_sig / pattern_id under one "Beats" separator per
  -- spec §8.5. Consumers (master_tick / metro walker / nb voice action)
  -- read them via params:get(norns_id(...)) — registration order doesn't
  -- affect read access.

  -- ── EP-3: refresh-engines trigger ─────────────────────────────────
  -- One-shot trigger that re-scans voice_raw.options for any nb
  -- player not yet covered by a voice_enabled_* toggle and adds one
  -- (default on), then rebuilds the visible picker.
  --
  -- Caveat: nb closes over the names array at add_param time
  -- (nb.lua line 134), so voice_raw.options is FIXED for the life
  -- of this script load. Players added to note_players after init
  -- (e.g. a mod installed mid-session via maiden) will NOT be in
  -- voice_raw.options and therefore can't be bound — the user must
  -- restart the script to surface them. This trigger's real value is
  -- defensive: ensure every voice_raw entry has a toggle even after
  -- pset shenanigans, and let the user re-sync the visible picker
  -- without leaving the params menu.
  params:add_trigger(norns_id('voice_refresh'), 'refresh engines')
  params:set_action(norns_id('voice_refresh'), function()
    local vrp = params:lookup_param(norns_id('voice_raw'))
    if vrp == nil or vrp.options == nil then return end
    -- Add a toggle for any voice_raw entry without one yet. New
    -- toggles land outside the engines group (at the end of params)
    -- because norns groups are fixed-size at declaration; user is
    -- told to restart for a clean grouped layout if anything new
    -- shows up.
    local added = 0
    for _, raw_name in ipairs(vrp.options) do
      if raw_name ~= 'none' and voice_toggle_ids[raw_name] == nil then
        local id = voice_toggle_id(raw_name)
        voice_toggle_ids[raw_name] = id
        voice_toggle_names[id] = raw_name
        table.insert(toggle_player_names, raw_name)
        -- NM-3 + NB-08: cache mod_dir AND GitHub owner for the new
        -- player so the rebuild below sees its display string.
        -- note_players may not have the entry if the user hasn't
        -- installed the mod (defensive nil — display_name falls
        -- through to raw).
        if note_players ~= nil and note_players[raw_name] ~= nil then
          local mod, mod_path = source_info(note_players[raw_name])
          mod_dir_for[raw_name] = mod
          owner_for[raw_name]   = read_owner(mod_path)
        else
          mod_dir_for[raw_name] = nil
          owner_for[raw_name]   = nil
        end
        -- Toggle's display label uses the friendly name so the
        -- engines group reads consistently with the picker.
        params:add_binary(id, maybe_disambiguate(raw_name), 'toggle', 1)
        params:set_action(id, function(_)
          if rebuild_visible_voice_options then
            rebuild_visible_voice_options()
          end
          if rebuild_visible_bass_options then
            rebuild_visible_bass_options()
          end
          if rebuild_visible_drum_options then
            rebuild_visible_drum_options()
          end
        end)
        added = added + 1
        print('crocus: refresh added toggle for ' .. raw_name)
      end
    end
    if added > 0 then
      print('crocus: refresh added ' .. added .. ' new toggle(s) ' ..
            '— restart script for clean engines-group layout')
    else
      print('crocus: refresh found no new players (restart required ' ..
            'to surface mods installed since script load)')
    end
    if rebuild_visible_voice_options then
      rebuild_visible_voice_options()
    end
    if rebuild_visible_bass_options then
      rebuild_visible_bass_options()
    end
    if rebuild_visible_drum_options then
      rebuild_visible_drum_options()
    end
  end)

  -- Engines group with one toggle per player. Declared after the
  -- visible picker so the picker appears first in the menu. The
  -- toggles are shared by both pickers (chord `voice` and `bass_voice`)
  -- — they describe which engines are *available*, both pickers filter
  -- from the same allowlist (MV-1 design decision).
  if #toggle_player_names > 0 then
    -- 'crocus_engines' is already namespaced (group ids surface in the
    -- maiden menu but don't collide via params:add* since groups have
    -- their own keyspace; we keep the prefix for visual consistency).
    params:add_group('crocus_engines', 'engines', #toggle_player_names)
    for _, name in ipairs(toggle_player_names) do
      local id = voice_toggle_id(name)
      voice_toggle_ids[name] = id
      voice_toggle_names[id] = name
      -- NM-3: toggle label uses the friendly display name so the
      -- engines group reads as 'nb_polyperc 1', 'nb_mxsynths', etc.
      -- — same identity the user sees in the visible picker.
      params:add_binary(id, maybe_disambiguate(name), 'toggle', 1)
      params:set_action(id, function(_)
        if rebuild_visible_voice_options then
          rebuild_visible_voice_options()
        end
        if rebuild_visible_bass_options then
          rebuild_visible_bass_options()
        end
        if rebuild_visible_drum_options then
          rebuild_visible_drum_options()
        end
      end)
    end
  end

  -- NM-3: stem-collapsed visible picker. Each unique engine stem appears
  -- ONCE (e.g. 'polyperc', not 'polyperc 1' through 'polyperc 6'). The
  -- to_raw map holds chord's allocated instance per stem so the action
  -- can write through to voice_raw without re-running allocation logic.
  rebuild_visible_voice_options = function()
    local vp = params:lookup_param(norns_id('voice'))
    if vp == nil then return end -- pre-init guard

    local prev_display = nil
    if vp.selected ~= nil and visible_display[vp.selected] ~= nil then
      prev_display = visible_display[vp.selected]
    end

    -- Walk toggle_player_names in order; emit one display entry per
    -- unique display key (stem or stem|owner per fork-disambig rule).
    -- For each emitted stem, the to_raw entry is chord's allocated raw
    -- (chord = priority 1, never blocked by other roles).
    local new_display = { 'none' }
    local new_raw     = { 'none' }
    local seen_keys = {}
    for _, raw_name in ipairs(toggle_player_names) do
      if raw_is_enabled(raw_name) then
        local key = display_key_for(raw_name)
        if not seen_keys[key] then
          seen_keys[key] = true
          local allocated = allocate_instance(key, 'chord') or raw_name
          table.insert(new_display, display_string_for(raw_name))
          table.insert(new_raw, allocated)
        end
      end
    end

    visible_display = new_display
    visible_to_raw  = new_raw
    vp.options = new_display
    vp.count = #new_display

    -- Restore selection. Two-pass:
    --   1) Match prior display string exactly.
    --   2) Match the stem of the currently-bound raw_name (catches
    --      pset load and the post-allocation rebuild).
    local restore_idx = 1
    if prev_display ~= nil then
      for i, d in ipairs(new_display) do
        if d == prev_display then restore_idx = i; break end
      end
    end
    if restore_idx == 1 then
      local bound_raw = current_raw_for_role('chord')
      if bound_raw ~= nil then
        local bound_display = display_string_for(bound_raw)
        for i, d in ipairs(new_display) do
          if d == bound_display then restore_idx = i; break end
        end
      end
    end
    -- Silent set so we don't re-fire the action chain on rebuild.
    params:set(norns_id('voice'), restore_idx, true)
  end

  -- Visible-picker action: pick → write through to voice_raw. Apply
  -- the EP-1 stuck-note flush BEFORE the swap so held notes drain on
  -- the still-current player (nb's count_down → inactive() does NOT
  -- contractually note_off held pitches — third-party players may
  -- hang. Hardware-confirmed 2026-04-30.)
  -- NM-3: after chord binding lands, rebuild bass+drum pickers so their
  -- stem→instance allocations re-evaluate against the new chord raw.
  params:set_action(norns_id('voice'), function(idx)
    local raw_name = visible_to_raw[idx]
    if raw_name == nil then return end
    -- Flush stuck notes on the still-current player BEFORE swapping.
    local prev_player = get_player()
    pcall(engine_bridge.reset, voice_stack, prev_player)
    -- Write through to voice_raw by index. nb's set_action on the
    -- option then copies names[i] into voice_raw_hidden_string,
    -- which fires get_player() and binds the new player.
    local raw_idx = voice_raw_name_to_idx[raw_name]
    if raw_idx ~= nil then
      params:set(norns_id('voice_raw'), raw_idx)
    end
    -- Phase 4 refocus: surface OP-XY presence on the chord screen.
    -- Heuristic: the visible voice name contains 'op-xy' or 'op_xy'
    -- (case-insensitive). Wired here rather than init-time because the
    -- user may swap voices at runtime; the indicator must follow.
    if ui_state ~= nil then
      local lower = (raw_name or ''):lower()
      ui_state.opxy_present = (lower:find('op[-_]?xy') ~= nil)
    end
    -- NM-3: chord binding changed → re-allocate bass+drum (they may
    -- have been sharing chord's instance; now chord owns it explicitly,
    -- bass/drum should shift to the next free instance if available).
    if rebuild_visible_bass_options then rebuild_visible_bass_options() end
    if rebuild_visible_drum_options then rebuild_visible_drum_options() end
  end)

  -- ── MV-1: bass-picker rebuild + action ────────────────────────────
  -- Rebuild populates the visible bass options from the SAME shared
  -- toggle list (voice_enabled_*). The user-facing semantic is "show
  -- engines I've enabled in the engines group, plus 'none' and 'share
  -- with chord voice'." Selection is preserved by display string across
  -- rebuilds (matching the chord picker's pattern). The bass picker
  -- always has at least 2 options ('none' + 'share') even with all
  -- toggles off.
  -- NM-3: stem-collapsed bass picker (mirrors voice rebuild). Each
  -- to_raw entry is bass's allocated instance for that stem (skipping
  -- chord's binding to land on a separate instance when possible).
  -- Rebuild also re-syncs bass_voice_raw if the prior selection's
  -- allocation changed underneath us (e.g., chord just took the
  -- instance bass was using).
  rebuild_visible_bass_options = function()
    local bvp = params:lookup_param(norns_id('bass_voice'))
    if bvp == nil then return end -- pre-init guard

    local prev_display = nil
    if bvp.selected ~= nil and visible_bass_display[bvp.selected] ~= nil then
      prev_display = visible_bass_display[bvp.selected]
    end

    local new_display = { 'none', '— share with chord —' }
    local new_raw     = { 'none', '__share__' }
    local seen_keys = {}
    for _, raw_name in ipairs(toggle_player_names) do
      if raw_is_enabled(raw_name) then
        local key = display_key_for(raw_name)
        if not seen_keys[key] then
          seen_keys[key] = true
          local allocated = allocate_instance(key, 'bass') or raw_name
          table.insert(new_display, display_string_for(raw_name))
          table.insert(new_raw, allocated)
        end
      end
    end

    visible_bass_display = new_display
    visible_bass_to_raw  = new_raw
    bvp.options = new_display
    bvp.count = #new_display

    local restore_idx = 1
    if prev_display ~= nil then
      for i, d in ipairs(new_display) do
        if d == prev_display then restore_idx = i; break end
      end
    end
    if restore_idx == 1 then
      local bound_raw = current_raw_for_role('bass')
      if bound_raw ~= nil then
        local bound_display = display_string_for(bound_raw)
        for i, d in ipairs(new_display) do
          if d == bound_display then restore_idx = i; break end
        end
      end
    end
    params:set(norns_id('bass_voice'), restore_idx, true)

    -- NM-3: re-sync bass_voice_raw if the allocated instance for the
    -- restored selection differs from what's currently bound. Without
    -- this, chord taking bass's instance leaves bass on a stale raw.
    if restore_idx > 2 then
      local should_be = visible_bass_to_raw[restore_idx]
      local currently = current_raw_for_role('bass')
      if should_be ~= nil and should_be ~= currently then
        local raw_idx = bass_voice_raw_name_to_idx[should_be]
        if raw_idx ~= nil then
          params:set(norns_id('bass_voice_raw'), raw_idx)
        end
      end
    end
  end

  -- Bass picker action: write through to bass_voice_raw when a real
  -- player is picked. For 'none' or '__share__' (sentinel), explicitly
  -- bind bass_voice_raw to "none" so nb releases any previously-held
  -- bass player ref. Stuck-note flush mirrors the chord-side pattern,
  -- targeted at the bass map and the current bass player.
  -- NM-3: visible_bass_to_raw already holds the bass-allocated instance
  -- (computed in rebuild). After bass binding lands, rebuild drum
  -- picker so drum's allocation re-evaluates.
  params:set_action(norns_id('bass_voice'), function(idx)
    local raw_name = visible_bass_to_raw[idx]
    if raw_name == nil then return end
    -- Flush any held bass note on the still-current bass player BEFORE
    -- swapping. The bridge's reset_bass routes note_off to whichever
    -- player owns the held midi (chord in share mode, dedicated bass
    -- otherwise). This prevents stuck notes on the outgoing player.
    pcall(engine_bridge.reset_bass, bass_stack,
          { chord = get_player(), bass = get_bass_player() })

    if raw_name == 'none' or raw_name == '__share__' then
      -- Explicit unbind: write 'none' so nb releases the previous
      -- bass-player refcount. The bridge's bass_enabled gate + share
      -- semantics handle dispatch routing from here.
      local none_idx = bass_voice_raw_name_to_idx['none']
      if none_idx ~= nil then
        params:set(norns_id('bass_voice_raw'), none_idx)
      end
    else
      -- Surface "sharing with chord" warning if applicable. visible_bass_to_raw
      -- already holds the right raw (rebuild-time allocation); allocate_for_pick
      -- here re-checks just so the maiden log records the share.
      allocate_for_pick(display_key_for(raw_name), 'bass')
      local raw_idx = bass_voice_raw_name_to_idx[raw_name]
      if raw_idx ~= nil then
        params:set(norns_id('bass_voice_raw'), raw_idx)
      end
    end
    -- NM-3: bass binding changed → drum may need to shift instance.
    if rebuild_visible_drum_options then rebuild_visible_drum_options() end
  end)

  -- ── DV-1: drum-picker rebuild + action ────────────────────────────
  -- Rebuild populates the visible drum options from the SAME shared
  -- toggle list (voice_enabled_*). No share-with-chord sentinel; the
  -- only non-player option is 'none'. Selection is preserved by
  -- display string across rebuilds (matches the chord/bass picker
  -- pattern).
  -- NM-3: stem-collapsed drum picker (mirrors voice/bass rebuild).
  rebuild_visible_drum_options = function()
    local dvp = params:lookup_param(norns_id('drum_voice'))
    if dvp == nil then return end -- pre-init guard

    local prev_display = nil
    if dvp.selected ~= nil and visible_drum_display[dvp.selected] ~= nil then
      prev_display = visible_drum_display[dvp.selected]
    end

    local new_display = { 'none' }
    local new_raw     = { 'none' }
    local seen_keys = {}
    for _, raw_name in ipairs(toggle_player_names) do
      if raw_is_enabled(raw_name) then
        local key = display_key_for(raw_name)
        if not seen_keys[key] then
          seen_keys[key] = true
          local allocated = allocate_instance(key, 'drum') or raw_name
          table.insert(new_display, display_string_for(raw_name))
          table.insert(new_raw, allocated)
        end
      end
    end

    visible_drum_display = new_display
    visible_drum_to_raw  = new_raw
    dvp.options = new_display
    dvp.count = #new_display

    local restore_idx = 1
    if prev_display ~= nil then
      for i, d in ipairs(new_display) do
        if d == prev_display then restore_idx = i; break end
      end
    end
    if restore_idx == 1 then
      local bound_raw = current_raw_for_role('drum')
      if bound_raw ~= nil then
        local bound_display = display_string_for(bound_raw)
        for i, d in ipairs(new_display) do
          if d == bound_display then restore_idx = i; break end
        end
      end
    end
    params:set(norns_id('drum_voice'), restore_idx, true)

    -- NM-3: re-sync drum_voice_raw when stem allocation drifted.
    if restore_idx > 1 then
      local should_be = visible_drum_to_raw[restore_idx]
      local currently = current_raw_for_role('drum')
      if should_be ~= nil and should_be ~= currently then
        local raw_idx = drum_voice_raw_name_to_idx[should_be]
        if raw_idx ~= nil then
          params:set(norns_id('drum_voice_raw'), raw_idx)
        end
      end
    end
  end

  -- Drum picker action: write through to drum_voice_raw. Stuck-note
  -- flush via reset_drum BEFORE swapping. The metro walker may have
  -- outstanding sustained note_on calls on the outgoing player
  -- (synth-style drum players keep their envelope going until
  -- note_off); reset_drum drains every key in drum_held so the
  -- swap doesn't strand notes on the old player. Idempotent on
  -- empty drum_held.
  params:set_action(norns_id('drum_voice'), function(idx)
    local raw_name = visible_drum_to_raw[idx]
    if raw_name == nil then return end
    -- Flush any held drum hits on the still-current drum player.
    pcall(engine_bridge.reset_drum, drum_held,
          { drum = get_drum_player() })

    if raw_name == 'none' then
      local none_idx = drum_voice_raw_name_to_idx['none']
      if none_idx ~= nil then
        params:set(norns_id('drum_voice_raw'), none_idx)
      end
      return
    end
    -- NM-3: warn if drum is sharing a contended stem with chord/bass.
    allocate_for_pick(display_key_for(raw_name), 'drum')
    local raw_idx = drum_voice_raw_name_to_idx[raw_name]
    if raw_idx ~= nil then
      params:set(norns_id('drum_voice_raw'), raw_idx)
    end
  end)

  -- nb's per-player param expansion. After this, every player's own
  -- params (envelope shape, polyphony, MIDI channel, etc.) appear in
  -- their respective groups underneath the engines toggles.
  -- Phase 8 (P8 / T8.2, 2026-05-11): the dedicated DIAGNOSTICS separator
  -- + diagnostic_display option-style picker previously lived HERE
  -- (post-init nb wiring tail). Moved into the Display section in the
  -- SECTIONS loop above. The kernel state.params.diagnostic_display
  -- field is still the source of truth (Phase 6 Geek Out view renders
  -- the kernel-intent vs MIDI-tap divergence line when it's set to 1).
  nb:add_player_params()

  -- First populate of visible options from current toggles. Safe to
  -- call now that voice_raw + toggles + visible voice all exist.
  rebuild_visible_voice_options()
  rebuild_visible_bass_options()
  rebuild_visible_drum_options()

  -- ── Default-voice on first run (was Fix 2 rev2; EP-2 update) ──────
  -- When no pset is loaded, the visible voice picker starts at index 1
  -- ("none") which is silent and confusing. Defer past nb's
  -- clock.sleep(1) barrier (nb.lua line 163-167 — until then, the
  -- option-index set_action is gated by `initialized=false`), then
  -- pick a polyphonic-by-default voice from the priority list and set
  -- the visible voice index. The visible action propagates to
  -- voice_raw, which fires nb's get_player() bind.
  do
    local vp = params:lookup_param(norns_id('voice'))
    if vp ~= nil then
      local PREFERRED = {
        'molly_the_poly',
        'molly the poly',
        'polyperc',  -- matches 'polyperc 1' AND 'polyperc 1 (canonical)'
        'plyprc',    -- matches 'plyprc 1 (sonoCircuit)'
        'mxsynths',
        'wsyn',
        'jf',
      }
      local function find_in_visible(needle)
        for i, display_name in ipairs(visible_display) do
          if string.find(string.lower(display_name), needle, 1, true) then
            return i, display_name
          end
        end
        return nil, nil
      end
      -- Chord deferred default fix (2026-05-11): same outer-gate removal
      -- as DV-2 / MV-2 below — outer `if current == 1` ran before pset
      -- replay so a pset restoring voice to 'none' would silently leave
      -- chord unbound. Inner post-sleep check still skips when voice was
      -- set to a real player by pset.
      local id = clock.run(function()
        clock.sleep(1.2)
        if params:get(norns_id('voice')) ~= 1 then
          print('crocus: voice already set, skipping default-voice fix')
          return
        end
        local target_idx, target_display = nil, nil
        for _, needle in ipairs(PREFERRED) do
          target_idx, target_display = find_in_visible(needle)
          if target_idx ~= nil then break end
        end
        if target_idx == nil then
          for i = 2, #visible_display do
            if not string.find(visible_display[i], '^midi:') then
              target_idx, target_display = i, visible_display[i]
              break
            end
          end
        end
        if target_idx ~= nil and target_idx > 1 then
          -- Set visible voice; its action writes through to
          -- voice_raw → nb hidden_string → get_player binds.
          params:set(norns_id('voice'), target_idx)
          -- Belt-and-suspenders: in case the action raced or the
          -- visible action skipped (no raw mapping), force-bind by
          -- writing voice_raw_hidden_string directly with the raw
          -- name (display sans disambig suffix).
          local raw_name = visible_to_raw[target_idx]
          local hs_id = norns_id('voice_raw') .. '_hidden_string'
          if raw_name ~= nil then
            params:set(hs_id, raw_name)
          end
          local p = params:lookup_param(norns_id('voice_raw'))
          if p and p.get_player then pcall(function() p:get_player() end) end
          print('crocus: defaulted voice to ' .. target_display ..
                ' (visible idx=' .. target_idx .. ')')
          local bound = params:get(hs_id)
          print('crocus: post-default ' .. hs_id .. '=' .. tostring(bound))
        end
      end)
      if id then table.insert(clock_ids, id) end
    end
  end

  -- ── DV-2: drum-voice first-run default ─────────────────────────────
  -- Mirrors the chord-voice default block above (same nb-barrier defer,
  -- same priority-list-then-fallback shape). Picks 'oilcan' if the user
  -- has it installed (the project's chosen default drum voice — pairs
  -- well with the BEAT pattern roster's GM drum mapping in
  -- lib/beats/patterns.lua), with conventional drum-player fallbacks.
  -- Skips if a pset has already restored a non-'none' selection.
  do
    local dvp = params:lookup_param(norns_id('drum_voice'))
    if dvp ~= nil then
      -- Priority: sidFM (sonoCircuit) is the project's chosen default —
      -- the previous run's 'oilcan' priority didn't land for the user
      -- (likely not installed on their norns). sonoCircuit is known to
      -- be present (cf. chord PREFERRED list 'plyprc' which matches
      -- 'plyprc 1 (sonoCircuit)' from the same pack). Conventional
      -- drum-player names follow as fallback.
      local PREFERRED = { 'sidfm', 'oilcan', 'drumcrow', 'rudiments', 'smpkit', 'ack' }
      local function find_in_visible_drum(needle)
        for i, display_name in ipairs(visible_drum_display) do
          if i > 1   -- skip 'none' at index 1
             and string.find(string.lower(display_name), needle, 1, true) then
            return i, display_name
          end
        end
        return nil, nil
      end
      -- DV-2 fix (2026-05-11): drop the outer `if current == 1` gate.
      -- The outer check captured drum_voice's REGISTERED DEFAULT (1) at
      -- init-time, BEFORE pset replay. If a pset later restored
      -- drum_voice to anything (including 1 = none), the outer gate had
      -- already decided. Net effect: when a pset restored drum_voice
      -- back to 'none', the deferred default never fired and the user
      -- ended up with no drum voice on script reload. The inner
      -- post-sleep check still respects user-set values (returns early
      -- if drum_voice ≠ 1 after pset replay completes).
      local id = clock.run(function()
        -- 1.4s > chord-default's 1.2s so this lands AFTER chord. Both
        -- still well past nb's clock.sleep(1) initialised barrier.
        clock.sleep(1.4)
        if params:get(norns_id('drum_voice')) ~= 1 then
          print('crocus: drum_voice already set, skipping default')
          return
        end
        local target_idx, target_display = nil, nil
        for _, needle in ipairs(PREFERRED) do
          target_idx, target_display = find_in_visible_drum(needle)
          if target_idx ~= nil then break end
        end
        if target_idx ~= nil and target_idx > 1 then
          params:set(norns_id('drum_voice'), target_idx)
          print('crocus: defaulted drum_voice to ' .. target_display ..
                ' (visible idx=' .. target_idx .. ')')
        else
          print('crocus: no preferred drum player found; drum_voice stays at none')
        end
      end)
      if id then table.insert(clock_ids, id) end
    end
  end

  -- ── MV-2: bass-voice first-run default ─────────────────────────────
  -- Picks a voice DELIBERATELY DIFFERENT from the chord pick so the
  -- user hears layered timbres on first run (Orchid §11 "bass dial
  -- sounds an octave below the chord on a contrasting voice"). The
  -- priority list intentionally does NOT start with molly_the_poly
  -- (the chord's typical pick) — bass-friendly mono/physical voices
  -- come first. Final guard: if priority lookup happens to land on the
  -- chord's currently-selected display name, skip and try the next
  -- candidate. visible_bass_display indices: 1='none', 2='— share with
  -- chord —', 3+ real voices. Skips when current selection isn't 1.
  do
    local bvp = params:lookup_param(norns_id('bass_voice'))
    if bvp ~= nil then
      local PREFERRED = { 'mxsynths', 'jf', 'wsyn', 'polyperc',
                          'plyprc', 'molly_the_poly' }
      local function find_in_visible_bass(needle, skip_display)
        for i, display_name in ipairs(visible_bass_display) do
          if i > 2   -- skip 'none' (1) and 'share with chord' (2)
             and (skip_display == nil or display_name ~= skip_display)
             and string.find(string.lower(display_name), needle, 1, true) then
            return i, display_name
          end
        end
        return nil, nil
      end
      -- MV-2 fix (2026-05-11): same outer-gate removal as DV-2 above —
      -- the outer `if current == 1` captured the register-time default
      -- before pset replay, so a pset restoring bass_voice to 'none'
      -- would silently leave bass unbound. Inner post-sleep check still
      -- skips when bass_voice was set to a real player by pset.
      local id = clock.run(function()
          -- 1.6s > drum-default's 1.4s > chord-default's 1.2s so the
          -- chord's display name is already settled when we read it
          -- below for the "must differ from chord" guard.
          clock.sleep(1.6)
          if params:get(norns_id('bass_voice')) ~= 1 then
            print('crocus: bass_voice already set, skipping default')
            return
          end
          local chord_display = nil
          local chord_idx = params:get(norns_id('voice'))
          if chord_idx and visible_display and visible_display[chord_idx] then
            chord_display = visible_display[chord_idx]
          end
          local target_idx, target_display = nil, nil
          for _, needle in ipairs(PREFERRED) do
            target_idx, target_display = find_in_visible_bass(needle, chord_display)
            if target_idx ~= nil then break end
          end
          if target_idx ~= nil and target_idx > 2 then
            params:set(norns_id('bass_voice'), target_idx)
            print('crocus: defaulted bass_voice to ' .. target_display ..
                  ' (visible idx=' .. target_idx .. ', chord=' ..
                  tostring(chord_display) .. ')')
          else
            print('crocus: no distinct bass player found; bass_voice stays at none')
          end
        end)
      if id then table.insert(clock_ids, id) end
    end
  end

  -- ── BEAT-7: deferred beat_pattern rescue ──────────────────────────
  -- The visible default (set in params:add_option above) is 'kick + crash',
  -- but a stale pset from before this default landed would have saved
  -- `crocus_beat_pattern: 1` (off) and norns auto-loads pset 01 on
  -- script start — overwriting the registered default with the pset's
  -- value before the user ever sees it. Rescue path: 1.8s after init
  -- (past pset replay + chord/drum/bass deferred defaults), if the
  -- picker is still at index 1 ('off' sentinel) AND beats_running is 0
  -- (so nobody is listening yet), bump to 'kick + crash'. The
  -- beats_running check protects users who explicitly chose 'off' WHILE
  -- having beats_running enabled — that's a real "I want silence"
  -- workflow we shouldn't overwrite. Also safe for fresh installs (no
  -- pset): the registered default already lands at kick + crash, so
  -- this rescue no-ops (params:get != 1).
  do
    local bpp = params:lookup_param(norns_id('beat_pattern'))
    if bpp ~= nil then
      local id = clock.run(function()
        clock.sleep(1.8)
        if params:get(norns_id('beat_pattern')) ~= 1 then return end  -- already non-off
        if (params:get(norns_id('beats_running')) or 0) == 1 then
          print('crocus: beat_pattern at off + beats_running on; respecting user choice')
          return
        end
        local pattern_names = beats_patterns.names_with_off()
        local target_idx = 1
        for i, name in ipairs(pattern_names) do
          if name == 'kick + crash' then target_idx = i; break end
        end
        if target_idx > 1 then
          params:set(norns_id('beat_pattern'), target_idx)
          print('crocus: rescued beat_pattern from off → kick + crash (idx=' .. target_idx .. ')')
        end
      end)
      if id then table.insert(clock_ids, id) end
    end
  end

  -- ── Fix 3: heuristic polyphony-on for nb player params ─────────────
  -- Many nb players ship with a "voices" / "poly" / "polyphony" param
  -- that defaults to 1 (mono) for CPU-frugality reasons. crocus plays
  -- chords (3-7 notes), so mono mode produces note-stealing chaos.
  -- Sweep the param table for ID matches and bump them to the max.
  --
  -- HEURISTIC — not a curated list. Different mods name their poly
  -- knob differently:
  --   * polyperc:    "polyperc_polyphony" (number 1..16)
  --   * molly:       "mollyVoices" or "molly_polyphony" depending on fork
  --   * mxsynths:    "mx_polyphony"
  --   * wsyn:        no poly param (modular voice — already poly)
  -- We match `*_poly*`, `*_voice*`, `*_voices*`, `*polyphony*` against
  -- the param id. Type-gate to numeric/control/option/binary so we
  -- don't accidentally clobber an unrelated text param. Per-player
  -- overrides are the user's call: they can re-set in params menu.
  do
    local POLY_PATTERN = '[Pp]oly|[Vv]oices?$|[Pp]olyphony'
    -- Skip these IDs — they're crocus's own or nb framework internals
    -- that happen to match but aren't player-poly settings. Crocus
    -- ids carry the namespace prefix (norns_id 'crocus_'); nb's own
    -- internal ids do not.
    local SKIP = {
      [norns_id('voice')] = true,
      [norns_id('voice') .. '_hidden_string'] = true,
      [norns_id('voice_raw')] = true,
      [norns_id('voice_raw') .. '_hidden_string'] = true,
      [norns_id('voice_refresh')] = true,
      [norns_id('bass_voice')] = true,
      [norns_id('bass_voice_raw')] = true,
      [norns_id('bass_voice_raw') .. '_hidden_string'] = true,
      [norns_id('drum_voice')] = true,
      [norns_id('drum_voice_raw')] = true,
      [norns_id('drum_voice_raw') .. '_hidden_string'] = true,
      [norns_id('beat_pattern')] = true,
      [norns_id('beats_running')] = true,
      [norns_id('beats_volume')] = true,
      voice_instances = true,
      nb_sentinel_param = true,
    }
    -- params.params is the underlying array (1-indexed). Iterate by
    -- numeric index because params.count is the canonical length.
    for i = 1, params.count do
      local p = params:lookup_param(i)
      if p ~= nil and p.id ~= nil and not SKIP[p.id] then
        if string.find(p.id, POLY_PATTERN) then
          -- p.t: 1=number, 2=option, 3=control, 5=taper, 9=binary
          if p.t == 1 then
            -- number: max field
            if p.max ~= nil then
              params:set(p.id, p.max)
            end
          elseif p.t == 3 or p.t == 5 then
            -- control / taper: controlspec.maxval
            if p.controlspec and p.controlspec.maxval then
              params:set(p.id, p.controlspec.maxval)
            end
          elseif p.t == 9 then
            -- binary: on
            params:set(p.id, 1)
          end
          -- option type left alone — too risky to guess "on" vs index.
          print('crocus: bumped polyphony for ' .. p.id)
        end
      end
    end
  end

  -- ── FX-1: heuristic reverb/delay-off for nb player params ─────────
  -- Sibling to the polyphony bump above. Reverb / delay defaults vary
  -- wildly across nb players (some ship dry, some at 0.3 send, some at
  -- 0.5+). For a chord instrument layered with bass + drums, wet
  -- defaults stack into mud. User-requested off-by-default — they can
  -- dial each player's send back up in PARAMS > <player> as desired.
  --
  -- We zero numeric / control / taper / binary param types whose id
  -- contains "reverb" or "delay" (case-insensitive). Skips crocus's
  -- own kernel-PARAM_IDS entries (filter_*, attack, release, reverb_*,
  -- delay_* — those are inert at the bridge per the Phase 7 refocus
  -- comment, so zeroing them is purely cosmetic and we leave them at
  -- their kernel-spec defaults to avoid confusing pset diffs). nb
  -- player params are the only audible source.
  --
  -- HEURISTIC — same caveats as polyphony: a player might name a
  -- non-effect param like "reverb_type" or "delay_quant_mode". Numeric
  -- types get min; option type left alone (too risky to guess "off").
  do
    local FX_PATTERN = '[Rr]everb|[Dd]elay'
    local SKIP = {
      [norns_id('reverb_send')]    = true,
      [norns_id('reverb_decay')]   = true,
      [norns_id('delay_time')]     = true,
      [norns_id('delay_feedback')] = true,
    }
    for i = 1, params.count do
      local p = params:lookup_param(i)
      if p ~= nil and p.id ~= nil and not SKIP[p.id] then
        if string.find(p.id, FX_PATTERN) then
          if p.t == 1 then
            if p.min ~= nil then
              params:set(p.id, p.min)
            end
          elseif p.t == 3 or p.t == 5 then
            if p.controlspec and p.controlspec.minval then
              params:set(p.id, p.controlspec.minval)
            end
          elseif p.t == 9 then
            params:set(p.id, 0)
          end
          print('crocus: zeroed fx for ' .. p.id)
        end
      end
    end
  end

  -- ── Bug 4: arp param actions ────────────────────────────────────
  -- Add side-effect actions on top of the kernel's SET_PARAM dispatch
  -- (which only updates state.params). When arp_enabled toggles off,
  -- we need to release the currently-held arp note and re-fire the
  -- chord dispatch so the user hears the chord again. When arp_rate
  -- changes, restart the metro at the new interval.
  do
    local function stack_action(id, extra)
      local p = params:lookup_param(id)
      if p == nil then return end
      local original = p.action
      p.action = function(value)
        if original ~= nil then original(value) end
        extra(value)
      end
    end
    stack_action(norns_id('arp_enabled'), function(value)
      if value == 0 then
        -- Arp turning off: drain perf-source via dispatcher cleanup
        -- (releases held arp note + drives engine_bridge with empty
        -- next_state for source-keyed drain), then re-dispatch the
        -- current chord through the manual source so user hears it.
        if perf_ctx then pcall(function() perf_ctx:cleanup() end) end
        if state ~= nil then
          -- Force a fresh chord dispatch by passing nil prev — every
          -- midi in next.sounding_notes will note_on on the player.
          -- Phase 9-fix (audit 2026-05-11): pass press velocity through.
          engine_bridge.apply(nil, state, voice_stack, get_player(),
                              'manual', chord_velocity_for(state))
        end
      else
        -- Arp turning on: silence any manual-source chord notes so we
        -- don't get stacked chord + arp drone. The dispatcher's per-tick
        -- arp loop owns chord notes from here.
        engine_bridge.reset(voice_stack, get_player())
      end
    end)

    -- ── Audit Item 14 (2026-05-11): perf_mode change drain/retrigger ──
    -- Design spec §3.3 / Orchid spec §22:
    --   "When perf_mode changes while a chord is sounding:
    --     1. Stop active perf events (cancel scheduled notes, emit perf-
    --        channel note-offs).
    --     2. Retrigger active chord with new perf_mode."
    -- Without this hook, switching ARP→OFF or PATTERN→OFF mid-play leaves
    -- the last-fired note hanging audibly until the next chord change.
    -- Hook lives in crocus.lua (not the pure reducer in state.lua) because
    -- it has audio side effects.
    --
    -- perf_lock interaction (spec §3.3):
    -- "When perf_lock = 1, the change is staged for the next press."
    -- When unlocked: drain held perf notes + retrigger active chord under the
    --   new mode (audible immediately).
    -- When LOCKED: still drain held notes (prevent stuck-note from a tick-
    --   driven mode that just lost its tick driver), but DO NOT retrigger.
    --   The new perf_mode value sits in state.params; the next chord press
    --   (a new trigger) will pick it up naturally — that's what "staged for
    --   the next press" means per spec.
    if params.lookup[norns_id('perf_mode')] ~= nil then
      stack_action(norns_id('perf_mode'), function(_)
        -- Always drain perf-source. With perf_lock=1, this prevents stuck
        -- ARP/PATTERN notes when the user flips OUT of a tick-driven mode;
        -- with perf_lock=0, this clears the slate before the retrigger.
        if perf_ctx then pcall(function() perf_ctx:cleanup() end) end

        -- Locked: stage. Skip retrigger. state.params.perf_mode is already
        -- the new value (kernel reducer ran before this hook); the next
        -- chord press will use it via on_chord_change → perf_dispatcher.
        if state ~= nil and state.params.perf_lock == 1 then
          return
        end

        -- Unlocked: retrigger active chord under the new mode.
        if state ~= nil then
          local mode_id = state.params.perf_mode or 0
          local PM = require('perf_mode').PERF_MODES
          if mode_id == PM.OFF then
            -- OFF: chord plays as sustained pad via engine_bridge.apply.
            -- Phase 9-fix (audit 2026-05-11): pass press velocity through.
            engine_bridge.apply(nil, state, voice_stack, get_player(),
                                'manual', chord_velocity_for(state))
          elseif mode_id == PM.ARP or mode_id == PM.ARP_2OCT
              or mode_id == PM.PATTERN then
            -- ARP / ARP_2OCT / PATTERN: tick-driven. Don't re-fire on manual
            -- channel (the master_walker will start firing through
            -- perf_ctx:on_tick). engine_bridge cleanup ran above;
            -- manual-channel chord notes (if any from prior OFF mode) are
            -- already drained.
            -- S3 (2026-05-11): ARP_2OCT joins this branch — same tick-driven
            -- contract, only the note pool differs.
            engine_bridge.reset(voice_stack, get_player())
          else
            -- One-shot (STRUM/STRUM_2OCT/SLOP/HARP): fire a fresh cascade now
            -- via on_chord_change. Pass prev=nil so the dispatcher treats it
            -- as a fresh trigger and re-fires the cascade for the current chord.
            -- S3 (2026-05-11): STRUM_2OCT joins this branch as a one-shot.
            if perf_ctx then
              perf_ctx:on_chord_change(nil, state,
                { player = get_player(), voice_stack = voice_stack })
            end
          end
        end
      end)
    end

    -- ── Phase 11: arp_rate stack_action deleted (Wave 1) ─────────────
    -- Was: arp_metro_restart() on arp_rate change. Under master_walker
    -- (clock.sync(1/4)) + D-19 stride gate, arp_rate is re-read every
    -- walker tick — changes propagate at next 1/16 sync. D-04.
    --
    -- ── BPM bridge: crocus_bpm → norns clock_tempo ──────────────────
    -- The user-facing tempo knob is `crocus_bpm` (kernel param, 40..240).
    -- The master_walker uses clock.sync(1/4), which follows norns' GLOBAL
    -- clock_tempo — not crocus_bpm. Without this write-through, turning
    -- the BPM dial only updates kernel state; drum + arp tick rates
    -- never change. Phase 11's "bpm stack_action deleted" comment
    -- assumed clock_tempo was already being driven; nothing drives it.
    -- Restored here as a thin write-through (no metro restarts needed —
    -- clock.sync re-locks at the next 1/4-of-a-beat boundary).
    if params.lookup[norns_id('bpm')] ~= nil then
      stack_action(norns_id('bpm'), function(value)
        params:set('clock_tempo', value)
      end)
      -- Initial sync: any pset-restored bpm value (or the default 120)
      -- needs to land on clock_tempo before the master_walker fires its
      -- first sync, otherwise the walker starts at whatever clock_tempo
      -- happened to be (typically 120 from norns' own default — silently
      -- correct at the default but wrong for any other restored bpm).
      params:set('clock_tempo', params:get(norns_id('bpm')))
    end

    -- ── MV-3: bass_enabled gate action ────────────────────────────
    -- When the gate flips off, drain any held bass note. When it
    -- flips on, fire the current bass note immediately by calling
    -- apply_bass with prev=nil (treats current state as initial sync
    -- on the bass channel). This mirrors arp_enabled's on-toggle
    -- behaviour: turning the feature on shouldn't require a chord
    -- change to produce sound.
    if params.lookup[norns_id('bass_enabled')] ~= nil then
      stack_action(norns_id('bass_enabled'), function(value)
        local players = { chord = get_player(), bass = get_bass_player() }
        if value == 0 then
          -- Drain any held bass note on its recorded target.
          -- Phase 10: bass_stack['manual'] is the only slice we emit.
          if bass_stack['manual'] ~= nil and bass_stack['manual'].midi ~= nil then
            engine_bridge.reset_bass(bass_stack, players)
          end
        else
          -- Fire current bass note (if any) on the appropriate target.
          if state ~= nil then
            engine_bridge.apply_bass(nil, state, bass_stack, players, 'manual')
          end
        end
      end)
    end

    -- ── BEAT-4 / Phase 11: beats_running gate action ─────────────────
    -- Flip-on resets step counter to top-of-bar (Orchid restart-from-top
    -- semantics); the master_walker's per-tick are_beats_running()
    -- predicate handles dispatch gating, so no metro start is needed.
    -- Flip-off drains held drum notes + resets step (beats_stop_state).
    if params.lookup[norns_id('beats_running')] ~= nil then
      stack_action(norns_id('beats_running'), function(value)
        if value == 1 then
          beats_step = 0
          beats_subdivision_count = 0   -- BEAT-6: next master_tick fires beats_tick immediately
        else
          beats_stop_state()
        end
      end)
    end

    -- ── BEAT-4: beat_pattern swap action ──────────────────────────
    -- When the user picks a different pattern mid-loop, drain the
    -- previous tick's held notes immediately so the outgoing
    -- pattern's hat-tail / synth envelope doesn't bleed into the
    -- new pattern's first hit. The next metro tick walks the new
    -- pattern's step list. Step counter is preserved across the
    -- swap (the loop continues mid-bar) — Orchid behaviour. If the
    -- user picks 'off', the next tick is silent (the walker checks
    -- pattern_idx <= 1 and drains).
    if params.lookup[norns_id('beat_pattern')] ~= nil then
      stack_action(norns_id('beat_pattern'), function(_)
        if are_beats_running() then beats_drain_held() end
      end)
    end
  end

  -- ── Phase 11 (CLOCK-01): start the master walker ──────────────────
  -- Single clock.sync(1/4) coroutine drives all BPM-locked subsystems.
  -- Reset M_running=true and master_tick_count=0 in init(); these
  -- handle the script-reload-without-exit path where cleanup() ran
  -- first but the module didn't unload (defensive — flags / counter
  -- are at module scope, so a stale `false` from a prior cleanup
  -- could survive into the new init if the runtime reused the same
  -- Lua state). D-06 + D-07 + D-19 lifecycle.
  M_running = true
  master_tick_count = 0
  master_walker_id = clock.run(master_walker)

  -- ── Phase 15 (PERF-02): construct perf-mode dispatcher ────────────
  -- Pure-Lua adapter wrapping kernel.perf_mode.planEvents. Constructor
  -- pulls clock.run/cancel/sleep from the global on first use; tests
  -- inject fakes. engine_bridge_apply is wired explicitly so the
  -- dispatcher module's own require()-chain stays cycle-free.
  perf_ctx = perf_dispatcher.new({
    engine_bridge_apply    = engine_bridge.apply,
    -- 2026-05-05 hardware-feedback round 2: wire MIDI tap so arp/strum/
    -- pattern note_on/off events appear in the diagnostic ring buffer +
    -- held-set alongside chord/bass channel events.
    engine_bridge_fire_tap = engine_bridge.fire_tap,
  })

  -- ── Phase 11: defensive beats_step reset ─────────────────────────
  -- The master_walker is already ticking; the per-tick
  -- are_beats_running() predicate gates dispatch. Reset the step
  -- counter to top-of-bar on init regardless of pset state — so a
  -- pset-restored beats_running=1 starts at step 0. The gate-action
  -- callback also resets on flip-on, but pset replay may not always
  -- fire that path; defensive reset here is cheap and idempotent.
  beats_step = 0
  beats_subdivision_count = 0   -- BEAT-6: matches pset-restored beats_step=0

  -- 15 Hz redraw metro. Track for cleanup so reload doesn't leak.
  ui_metro = metro.init()
  ui_metro.event = function() redraw() end
  ui_metro:start(1 / METRO_HZ)

  -- ── control_router + long-press metro (post-CLEANUP-01) ───────────
  -- Router owns K3 long-press detection only (K3-long → perf_lock toggle).
  -- K1 alt-modifier + K2 short-press scaffolding deleted alongside the
  -- deprecated UNDO/REDO and K1+E1 arp_rate paths.
  router = control_router.new({
    now = function() return util.time() end,
    long_press_ms = 500,
  })

  -- 50ms long-press polling metro (20 Hz; well below 500ms threshold so
  -- worst-case timing jitter stays within ±2.5%). Cancelled in cleanup().
  lp_metro = metro.init()
  lp_metro.event = function()
    if router == nil then return end   -- defensive: cleanup() race
    local now_s = util.time()
    for _, a in ipairs(router:tick(now_s)) do crocus_dispatch(a) end
  end
  lp_metro:start(0.05)

  -- 2026-05-12 — MIDI Input bring-up. Order matters: the params menu
  -- registered crocus_midi_in_device with action=midi_input.connect, and
  -- params:bang (later in nb post-init) will fire that action — but the
  -- module needs the dispatch sink + time source BEFORE the first event
  -- can arrive. Install them here so even a hot-unplugged-and-reattached
  -- Minilab can't race the wiring.
  midi_input.set_dispatch(crocus_dispatch)
  midi_input.set_time_fn(util.time)
  -- Trigger an initial connect for the currently-selected device. If the
  -- user has a PSET with a chosen vport, params:bang will overwrite this
  -- shortly; harmless because connect() is idempotent.
  midi_input.set_pad_channel(params:get(norns_id('midi_pad_channel')) or midi_input.DEFAULT_PAD_CHANNEL)
  midi_input.set_pad_enabled((params:get(norns_id('midi_pad_enabled')) or 2) == 2)
  midi_input.set_cc_enabled((params:get(norns_id('midi_cc_enabled')) or 2) == 2)
  midi_input.set_diagnostic_log((params:get(norns_id('midi_diagnostic_log')) or 1) == 2)
  midi_input.connect(params:get(norns_id('midi_in_device')) or 1)
  midi_input.set_channel_filter(((params:get(norns_id('midi_in_channel')) or 1)) - 1)

  -- Tier A (2026-05-13): MIDI clock out bring-up. Module is allocated but
  -- inert until set_enabled(true). Params:bang propagates the user's
  -- saved enable/device choices through the param actions.
  midi_clock_out.init()
  midi_clock_out.set_device(params:get(norns_id('midi_clock_out_device')) or 1)
  midi_clock_out.set_start_stop((params:get(norns_id('midi_clock_out_start_stop')) or 2) == 2)
  midi_clock_out.set_enabled((params:get(norns_id('midi_clock_out_enabled')) or 1) == 2)

  -- Tier A (2026-05-13): FX bus bring-up. The params were registered with
  -- the standard SET_PARAM-only action by the section loop; here we
  -- OVERWRITE those actions to do BOTH the kernel dispatch (so PSETs +
  -- diagnostic_display still see the value) AND the FX module apply.
  -- The order is: kernel dispatch first (keeps state.params authoritative),
  -- then fx.apply_*. This way an apply call always reflects the value
  -- the kernel has just accepted.
  fx.init()
  do
    local function wrap_fx(id, fx_apply)
      local n = norns_id(id)
      params:set_action(n, function(value)
        if state and state.params and state.params[id] ~= value then
          crocus_dispatch({ type = 'SET_PARAM', id = id, value = value })
        end
        pcall(fx_apply, value)
      end)
    end
    wrap_fx('reverb_send',     fx.apply_reverb_send)
    wrap_fx('reverb_decay',    fx.apply_reverb_decay)
    wrap_fx('delay_time',      fx.apply_delay_time)
    wrap_fx('delay_feedback',  fx.apply_delay_feedback)
    wrap_fx('compressor_mix',  fx.apply_comp_mix)
    -- Apply current values so a saved PSET's FX settings take effect on load.
    fx.apply_reverb_send(params:get(norns_id('reverb_send')) or 0)
    fx.apply_reverb_decay(params:get(norns_id('reverb_decay')) or 2.5)
    fx.apply_delay_time(params:get(norns_id('delay_time')) or 0.375)
    fx.apply_delay_feedback(params:get(norns_id('delay_feedback')) or 0)
    fx.apply_comp_mix(params:get(norns_id('compressor_mix')) or 0)
  end

  -- Initial paint.
  redraw()
end

-- Encoder + key dispatch (post-CLEANUP-01 + Phase 5/6 layers).
-- E1 alone → CYCLE_VIEW_MODE; E2/E3 → ENCODER_DELTA → per-view routing.
-- K3+E3 → SET_PARAM_DELTA{arp_rate} via control_router alt-flag.
-- K1 norns default; K2 / K3 short generally unused; K3 long → perf_lock.
--
-- Phase 6 (P6 / T6.4, 2026-05-11): orchid-alignment hint view rewiring.
--   Spec §6.1: K2-short cycles hint pages 1→2→3→4→1 (router-emitted
--     CYCLE_HINT_PAGE → reducer).
--   Spec §5.3 / §6.1: K2-long enters Quick-Key Select (existing
--     K2_LONG_BY_VIEW[2] → ENTER_QUICK_KEY).
--   Spec §6.1: E2 scrolls within the active page (hint_cursor).
--   Spec §6.1: E3 transposes hint scope ±12 — for now bound to hint_inversion
--     UI-state (voicing-dial offset for the K3-short trigger below). The
--     "scope transpose" semantic is a future evolution; the inversion knob
--     is the closest existing affordance.
--   K3 short: trigger the cursor-selected hint chord at the current
--     inversion. NOT in the spec but preserved as a useful Crocus-only
--     affordance — the spec doesn't define K3-short and the router default
--     is no-op, so this is additive, not conflicting.
--   K3 long: perf_lock toggle (default across all screens; preserved via
--     the router's default KEY_LONG_PRESS fall-through).

local VIEW_HINT = 2     -- view_mode index for the hint view

local QUALITY_TO_CHORD_TYPE = {
  dim = 0, min = 1, maj = 2, sus4 = 3,
  sus2 = 4, aug = 5, m7b5 = 6, ['m#5'] = 7,
}

-- Inversion range for hint K3 trigger. Voicing_dial spec is ±4 but
-- inversions beyond ±2 sound thin/octave-stacked, so cap tighter here.
local HINT_INVERSION_MIN = -3
local HINT_INVERSION_MAX = 3

local function hint_suggestions()
  if state == nil then return {} end
  return kernel.chord_suggestions.next_chords(state) or {}
end

local function hint_play(inversion)
  local sugs = hint_suggestions()
  if #sugs == 0 then return end
  local idx = (ui_state and ui_state.hint_cursor) or 1
  if idx < 1 then idx = 1 end
  if idx > #sugs then idx = #sugs end
  local s = sugs[idx]
  local ct = QUALITY_TO_CHORD_TYPE[s.quality]
  if ct == nil then return end
  crocus_dispatch({
    type         = 'PLAY_HINT_CHORD',
    root         = s.root_pc,
    chord_type   = ct,
    voicing_dial = inversion,
  })
end

local function clamp_int(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

function enc(n, d)
  -- Track which encoder the user last touched so the hybrid chord view's
  -- top-bar badge ('E2:V' / 'E3:O') reflects the active control. E1 is
  -- the view selector — leave the badge alone.
  if ui_state ~= nil and (n == 2 or n == 3) then
    ui_state.selected_encoder = (n == 3) and 'E3' or 'E2'
  end
  local vm = state and state.params and state.params.view_mode or 0

  -- Phase 6 (P6 / T6.4): hint view UI-state overrides for E2/E3.
  -- E2 scrolls hint_cursor through the current page's rows.
  -- E3 nudges hint_inversion (used by the K3-short trigger below).
  if vm == VIEW_HINT and (n == 2 or n == 3) then
    if ui_state == nil then return end
    if n == 2 then
      local sugs = hint_suggestions()
      local maxc = math.max(1, #sugs)
      ui_state.hint_cursor = clamp_int((ui_state.hint_cursor or 1) + d, 1, maxc)
    else
      ui_state.hint_inversion = clamp_int((ui_state.hint_inversion or 0) + d,
        HINT_INVERSION_MIN, HINT_INVERSION_MAX)
    end
    return
  end

  local action = router:on_enc(n, d, vm)
  -- crocus-bugs.md C4 (2026-05-11): Options view pre-routing. The kernel
  -- ENCODER_DELTA branch only handles routed SET_PARAM_DELTA; the routed
  -- OPTIONS_*_DELTA results on view 7 were silently dropped. Pre-route here
  -- so OPTIONS_E2_DELTA / OPTIONS_E3_DELTA arrive at crocus_dispatch
  -- top-level, hit the enrichment block (lines 837-855), then dispatch as
  -- top-level actions which the kernel's dedicated OPTIONS_*_DELTA reducer
  -- branches handle. Other views (Geek Out / Bass / Key / Perform / BPM+Beats)
  -- continue through the existing kernel-side ENCODER_DELTA → routing path.
  if action ~= nil and action.type == 'ENCODER_DELTA' and vm == 7 then
    action = encoder_routing.route(action, vm, state and state.params)
  end
  if action ~= nil then crocus_dispatch(action) end
end

function key(n, z)
  local vm = state and state.params and state.params.view_mode or 0

  -- Phase 6 (P6 / T6.4): hint view K3-PRESS = trigger cursor-selected
  -- suggestion at current inversion (additive — not in spec but useful
  -- Crocus affordance; doesn't conflict with K3-long = perf_lock since
  -- the trigger fires on press and the long-press timer continues
  -- running on the router until release or threshold). K2 short routes
  -- via the router so CYCLE_HINT_PAGE fires per spec §6.1 (K2 short =
  -- page cycle). K2 long → ENTER_QUICK_KEY via K2_LONG_BY_VIEW.
  if vm == VIEW_HINT and z == 1 and n == 3 then
    hint_play((ui_state and ui_state.hint_inversion) or 0)
    -- Fall through to router so K3 long-press tracking still arms.
  end

  -- Router tracks K3 press timing for long-press; emits nothing on press
  -- or release directly (long-press fires from the polling tick).
  local action = router:on_key(n, z, vm)
  if action ~= nil then crocus_dispatch(action) end
end

function redraw()
  -- Guard against pre-init redraw.
  if state == nil then return end
  -- 2026-05-05 hardware-feedback round 2: pass the live MIDI held-set to
  -- the chord view so the "actually playing" line reflects engine_bridge
  -- delivery, not state.sounding_notes (kernel intent). Stashed on
  -- ui_state because that's the existing UI-only side-channel; views
  -- read it as ui_state.midi_held.
  ui_state.midi_held = midi_held_set
  -- crocus-bugs.md C5 (2026-05-11): enrich kernel state with norns-only
  -- params before passing to the screen view dispatcher. The bpm_beats
  -- view reads state.beats_running directly (per its docstring contract)
  -- but kernel state never carried that field — leaving the on-screen
  -- "beats ON / beats off" indicator stuck on "off" even after K2 toggled
  -- the param. The mirror returns a shallow copy with beats_running
  -- populated from the live params:get value; the kernel state passed to
  -- non-screen consumers (apply_audio, dispatch loops) is unchanged.
  local view_state = state
  if params ~= nil and params.lookup ~= nil
      and params.lookup[norns_id('beats_running')] ~= nil then
    view_state = view_state_mirror.enrich(state, {
      beats_running = params:get(norns_id('beats_running')) or 0,
    })
  end
  ui_screen.draw(view_state, ui_state)
  -- Phase 6 (P6 / T6.6, 2026-05-11): the standalone diagnostic_overlay draw
  -- call has been folded into the Geek Out view. When state.params
  -- .diagnostic_display = 1, switch to Geek Out (view_mode = 1) and the
  -- kernel-intent vs MIDI-tap divergence row renders at the top of that
  -- view. No more "overlay on top of every view" double-render.
  -- BEAT-5: pass beats_running as an extra so grid_layout's
  -- beats_running_toggle brightness rule (r1c16) reflects the live param.
  -- Defensive `or 0` handles the brief pre-init window where the metro
  -- could fire before params:add_binary has registered the toggle.
  -- Phase 4 (2026-05-10): thread norns-only param values + their ranges so
  -- grid_layout's ± brightness rules can render at-limit FLOOR correctly.
  -- Defensive lookups guard against pre-init redraws.
  local function p_get(id, fallback)
    if params == nil or params.lookup == nil then return fallback end
    if params.lookup[norns_id(id)] == nil then return fallback end
    return params:get(norns_id(id))
  end
  local function p_range(id, lo, hi)
    if params == nil or params.lookup == nil then return lo, hi end
    local p = params:lookup_param(norns_id(id))
    if p == nil then return lo, hi end
    if p.controlspec ~= nil then
      return p.controlspec.minval or lo, p.controlspec.maxval or hi
    end
    return p.min or lo, p.max or hi
  end
  local bp_min, bp_max = p_range('beat_pattern', 1, 1)
  local bv_min, bv_max = p_range('bass_voice', 1, 1)
  ui_grid.redraw(g, state, GRID_COLS, GRID_ROWS, {
    beats_running    = p_get('beats_running', 0),
    beat_div         = p_get('beat_div', 2),
    beat_div_min     = 1,
    beat_div_max     = 16,
    beats_volume     = p_get('beats_volume', 0.8),
    beats_volume_min = 0,
    beats_volume_max = 1,
    beat_pattern     = p_get('beat_pattern', 1),
    beat_pattern_min = bp_min,
    beat_pattern_max = bp_max,
    bass_voice       = p_get('bass_voice', 1),
    bass_voice_min   = bv_min,
    bass_voice_max   = bv_max,
  })
end

function cleanup()
  -- Stop the redraw metro first so no further redraws fire mid-teardown.
  if ui_metro then
    ui_metro:stop()
    ui_metro = nil
  end

  -- Phase 14 plan 14-03 (HW-02): stop long-press polling metro before
  -- the redraw drain so no in-flight tick fires mid-teardown.
  if lp_metro then
    lp_metro:stop()
    lp_metro = nil
  end

  -- ── Phase 11 (CLOCK-01 / CLOCK-02): cancel the master walker ───────
  -- D-06: single clock.cancel for the unified walker.
  -- D-07: M_running = false closes the race window where cancel
  --       fires after a tick body started but before next sync.
  --       The coroutine self-terminates at next clock.sync(1/4) return.
  -- D-19: master_tick_count = 0 zeroes the subdivision counter
  --       defensively (mirrors M_running = false; handles the
  --       script-reload-without-exit path where module state survives
  --       across init/cleanup cycles).
  M_running = false
  if master_walker_id then
    pcall(clock.cancel, master_walker_id)
    master_walker_id = nil
  end
  master_tick_count = 0

  -- D-08: held-note drains run AFTER cancel + flag so any in-flight
  -- beats_tick / perf_ctx:on_tick finishes before we drain.
  -- reset_drum drains via the player; reset / reset_bass drain via
  -- engine_bridge.
  --
  -- Phase 15 (PERF-02): drain perf dispatcher (cancel pending one-shot
  -- cascades + drop perf-source held notes via engine_bridge.apply with
  -- empty next_state). Replaces v1's release_arp_held() call here. The
  -- dispatcher handles arp_held_midi internally — its cleanup releases
  -- the last fired arp note via the cached player ref.
  if perf_ctx then
    pcall(function() perf_ctx:cleanup() end)
    perf_ctx = nil
  end

  -- Cancel any tracked clock.run ids (clock_ids only contains ids
  -- explicitly inserted via table.insert at line ~1374; the line-1334
  -- default-voice promise captures into a local `id` and is NOT in
  -- this table, but that promise is fire-once + self-terminates after
  -- clock.sleep(1.2) so it's not a leak. Out of Phase 11 scope).
  if clock_ids then
    for _, id in ipairs(clock_ids) do
      pcall(clock.cancel, id)
    end
    clock_ids = nil
  end

  -- Audit Item 9 (2026-05-11): cancel the split-gesture timeout if armed.
  if split_timeout_clock_id ~= nil then
    pcall(clock.cancel, split_timeout_clock_id)
    split_timeout_clock_id = nil
  end

  -- Phase 5 (P5 / T5.5, 2026-05-11): cancel the Quick-Key modal timeout.
  if quick_key_timeout_clock_id ~= nil then
    pcall(clock.cancel, quick_key_timeout_clock_id)
    quick_key_timeout_clock_id = nil
  end

  -- Phase 7 (P7 / T7.3, 2026-05-11): cancel the Reset-gesture dwell timer.
  if reset_timeout_clock_id ~= nil then
    pcall(clock.cancel, reset_timeout_clock_id)
    reset_timeout_clock_id = nil
  end

  -- Tier A (2026-05-13): stop MIDI clock pulse loop + send 0xFC to
  -- external gear so it doesn't keep ghost-running its sequencer.
  pcall(function() midi_clock_out.cleanup() end)
  -- Tier A (2026-05-13): mute the FX bus + clear softcut buffer so
  -- a script reload doesn't leave the delay tail ringing.
  pcall(function() fx.cleanup() end)

  -- Release grid LEDs. nil-safe per NORNS-06.
  if g and g.device then
    pcall(function() g:all(0); g:refresh() end)
  end

  -- Per-note note_off through the currently-selected player BEFORE
  -- nb:stop_all (the selected player may not implement stop_all, and we
  -- want guaranteed release for every held midi the kernel knows about).
  pcall(engine_bridge.reset, voice_stack, get_player())

  -- MV-2: flush any held bass note via reset_bass. The bridge routes
  -- the note_off to whichever player owns the held midi (chord in
  -- share mode, dedicated bass otherwise) and clears every slice of
  -- the bass_stack.
  pcall(engine_bridge.reset_bass, bass_stack,
        { chord = get_player(), bass = get_bass_player() })

  -- BEAT-2..4: drain every held drum pitch via reset_drum. The walker
  -- may have been mid-pattern with sustained note_ons on synth-style
  -- drum players when cleanup runs (or on script reload). reset_drum
  -- walks drum_held and fires note_off on every key, then clears the
  -- set. Phase 11: walker is already cancelled; this drain handles any
  -- last-tick residue.
  pcall(engine_bridge.reset_drum, drum_held,
        { drum = get_drum_player() })

  -- nb's panic: every player gets stop_all. Belt-and-suspenders for
  -- voices not currently selected but whose state we may have polluted
  -- on a previous selection.
  pcall(function() nb:stop_all() end)

  -- Phase 9 plan 09-03: reset the migrator's one-time-warning table so the
  -- next script-load sees a clean slate. resetWarnings is a no-op if no
  -- warnings have fired this session. pcall'd because cleanup may run mid-
  -- init failure when `kernel` is unavailable.
  pcall(function() kernel.migrate.resetWarnings() end)

  -- 2026-05-12 — MIDI Input adapter teardown. Drops the device .event hook
  -- so a script reload doesn't double-fire (matron retains the prior
  -- midi.connect handle across reload).
  pcall(function() midi_input.cleanup() end)

  -- Drop state references so a stale closure can't survive into the next load.
  state = nil
  undo_ring = nil
  ui_state = nil
  g = nil
  router = nil   -- drop control_router instance
end

-- ── Remote test hook ───────────────────────────────────────────────
-- Exposed for tools/remote-test/ — drives crocus from maiden websocket
-- without physical grid hardware.
_G._crocus_test = {
  inject_grid = function(x, y, z)
    -- 2026-05-13 — mirror the physical g.key handler so test injection
    -- exercises BOTH the kernel dispatch path AND the norns-only handler
    -- (drum cluster, bass voice picker, beats_running toggle live there).
    -- Previously only dispatched to kernel → drum/bass cluster cells
    -- were invisible to the test harness.
    if state == nil then return false end
    -- 2026-05-13 — mirror the g.key 0-based key fix so pair_held_norns
    -- lookups (which use 0-based reset_pair coords) actually work for
    -- norns-only clusters.
    local key = (x - 1) .. ',' .. (y - 1)
    if z == 1 then g_norns_held[key] = true else g_norns_held[key] = nil end
    if z == 1 and _handle_norns_press_ref ~= nil then
      _handle_norns_press_ref(x - 1, y - 1)
    end
    crocus_dispatch(input.gridKeyAction(x, y, z, GRID_COLS, GRID_ROWS))
    return true
  end,
  -- 2026-05-12 — MIDI Input verification hook. Drives the midi_input
  -- translate→dispatch path without requiring a physical MIDI controller.
  -- Mirrors what midi_input's connected device.event callback would do for
  -- a single message. Returns the produced action (or nil) for inspection.
  inject_midi_event = function(msg_type, note, vel, ch)
    if state == nil then return nil end
    local msg = { type = msg_type, note = note, vel = vel, ch = ch }
    -- channel_filter=0 means omni; pull live filter from norns param so the
    -- hook honors the user's runtime configuration during interactive tests.
    local filter = (params:get(norns_id('midi_in_channel')) or 1) - 1
    local action = midi_input.translate_event(msg, filter, util.time())
    if action ~= nil then crocus_dispatch(action) end
    return action
  end,
  -- 2026-05-13 — generic msg-table injector. Drives the SAME midi_input
  -- instance crocus uses (so module-local state like shift_held persists
  -- correctly across calls). Accepts ANY translate_event_many input shape:
  -- notes (type/note/vel/ch), CCs (type/cc/val/ch), pitchbend, etc.
  -- Returns the list of actions emitted (after dispatch). Use this hook
  -- for compound gestures (Shift+pad, multi-action paths) and CC events.
  inject_midi_msg = function(msg)
    if state == nil then return nil end
    local filter = (params:get(norns_id('midi_in_channel')) or 1) - 1
    local r = midi_input.translate_event_many(msg, filter, {
      pad_channel = params:get(norns_id('midi_pad_channel')) or midi_input.DEFAULT_PAD_CHANNEL,
      pad_enabled = (params:get(norns_id('midi_pad_enabled')) or 2) == 2,
      cc_enabled  = (params:get(norns_id('midi_cc_enabled'))  or 2) == 2,
      t_sec       = util.time(),
    })
    for _, action in ipairs(r.actions) do crocus_dispatch(action) end
    return r.actions
  end,
  -- 2026-05-12 — generic action injector. Used when a test needs to dispatch
  -- an arbitrary, non-grid action shape directly through crocus_dispatch.
  -- Caller is responsible for action well-formedness.
  inject_action = function(action)
    if state == nil or action == nil then return false end
    crocus_dispatch(action)
    return true
  end,
  -- 2026-05-12 — state probe for ad-hoc REPL inspection. The kernel state is
  -- local to init(); the REPL can't reach it via global `state`. Returns a
  -- shallow snapshot of the bits commonly inspected during MIDI / velocity /
  -- voicing verification: top of active_root_stack, sounding_notes count,
  -- bass_note, and selected params.
  probe_state = function()
    if state == nil then return nil end
    local top = state.active_root_stack and state.active_root_stack[#state.active_root_stack]
    local sounding_str = ''
    if state.sounding_notes then
      local parts = {}
      for i, v in ipairs(state.sounding_notes) do parts[i] = tostring(v) end
      sounding_str = table.concat(parts, ',')
    end
    local stack_pcs = ''
    if state.active_root_stack then
      local parts = {}
      for i, e in ipairs(state.active_root_stack) do parts[i] = tostring(e.pc) end
      stack_pcs = table.concat(parts, ',')
    end
    return {
      stack_size       = state.active_root_stack and #state.active_root_stack or 0,
      stack_pcs        = stack_pcs,
      top_pc           = top and top.pc,
      top_octave_off   = top and top.octave_offset,
      top_velocity     = top and top.velocity,
      sounding_count   = state.sounding_notes and #state.sounding_notes or 0,
      sounding_first   = state.sounding_notes and state.sounding_notes[1],
      sounding         = sounding_str,
      bass_note        = state.bass_note,
      root             = state.params and state.params.root,
      chord_type       = state.params and state.params.chord_type,
      play_style       = state.params and state.params.play_style,
      hold_mode        = state.params and state.params.hold_mode,
    }
  end,
  inject_enc = function(n, d)
    -- Phase 6 (2026-05-10): route through the GLOBAL enc(n, d) handler so
    -- view-mode-aware logic (hint-view E2/E3 cursor + inversion) fires
    -- identically to hardware. Pre-Phase-6 this called router:on_enc
    -- directly; that bypassed the hint-view branch in enc().
    if state == nil or router == nil then return false end
    enc(n, d)
    return true
  end,
  inject_key = function(n, z)
    -- Phase 6: route through GLOBAL key(n, z) so the hint-view K2/K3
    -- chord-trigger fires the same way it does on hardware.
    if state == nil or router == nil then return false end
    key(n, z)
    return true
  end,
  -- Phase 14 plan 14-03 (HW-02): advance the router's injected clock to
  -- now_s and fire any KEY_LONG_PRESS actions that crossed threshold.
  -- Lets remote tests verify long-press behavior without real wall-clock
  -- waiting (the production lp_metro polls util.time() every 50ms; this
  -- hook bypasses that for deterministic tests).
  inject_tick = function(now_s)
    if state == nil or router == nil then return false end
    router:_test_set_now(now_s)
    for _, a in ipairs(router:tick(now_s)) do crocus_dispatch(a) end
    return true
  end,
  get_chord_name = function() return state and state.chord_name or '' end,
  get_root = function() return state and state.params.root or -1 end,
  get_voicing_dial = function() return state and state.params.voicing_dial or 0 end,
  -- Test-infra (2026-05-05 hardware-feedback round 2): the chord-parity
  -- scenario was reading `state.params.<X>` via maiden REPL — but `state`
  -- is a local in this chunk, so REPL got nil. Expose the params used by
  -- chord-parity through the existing `_crocus_test.*` accessor namespace.
  -- Returns -1 sentinel when state is unset (mirrors get_root).
  get_hold_mode    = function() return (state and state.params and state.params.hold_mode)    or -1 end,
  get_view_mode    = function() return (state and state.params and state.params.view_mode)    or -1 end,
  get_arp_enabled  = function() return (state and state.params and state.params.arp_enabled)  or -1 end,
  -- crocus-bugs.md C6 follow-up (2026-05-11): play_style / key_mode kernel
  -- accessors so the e2e PSET-persistence verifier can confirm state.params
  -- mirrors the post-reload norns store (i.e. the sync_norns_to_kernel path
  -- in pset_sniff.lua actually fired).
  get_play_style   = function() return (state and state.params and state.params.play_style)   or -1 end,
  get_key_mode     = function() return (state and state.params and state.params.key_mode)     or -1 end,
  -- Phase 7 (refocus, 2026-05-08): bass_dial param REMOVED; bass at fixed root-12.
  get_arp_rate     = function() return (state and state.params and state.params.arp_rate)     or -1 end,
  get_root_octave_offset = function() return state and state.root_octave_offset or 0 end,
  -- Phase 4-6 restructure (2026-05-10) test accessors. Mirror the get_*
  -- pattern above; -1 sentinel for nil. Plus ui_state accessors for the
  -- Phase 6 hint cursor / inversion (UI-only, not in state.params).
  get_chord_type        = function() return (state and state.params and state.params.chord_type)        or -1 end,
  get_extensions_normal = function() return (state and state.params and state.params.extensions_normal) or -1 end,
  get_extensions_spicy  = function() return (state and state.params and state.params.extensions_spicy)  or -1 end,
  get_octave            = function() return (state and state.params and state.params.octave)            or -1 end,
  get_bass_enabled      = function() return (state and state.params and state.params.bass_enabled)      or -1 end,
  get_bass_dial         = function() return (state and state.params and state.params.bass_dial)         or 0  end,
  get_arp_mode          = function() return (state and state.params and state.params.arp_mode)          or -1 end,
  get_perf_mode         = function() return (state and state.params and state.params.perf_mode)         or -1 end,
  get_perf_lock         = function() return (state and state.params and state.params.perf_lock)         or -1 end,
  get_hint_cursor       = function() return (ui_state and ui_state.hint_cursor)    or -1 end,
  get_hint_inversion    = function() return (ui_state and ui_state.hint_inversion) or 0  end,
  -- Test-only param-existence probe (lookup_param throws on missing; pcall it).
  has_param = function(id)
    local ok = pcall(params.lookup_param, params, id)
    return ok
  end,
  -- 2026-05-05 hardware-feedback round 2: MIDI tap accessors.
  --
  -- dump_midi_events() returns events in chronological order (oldest-first),
  -- ready for serialization to maiden REPL. Up to MIDI_RING_CAP entries.
  -- Each entry: { t = timestamp, kind = 'on'|'off', midi = N, channel = 'chord'|'bass'|'drum' }.
  -- Used by chord-parity remote-test scenario to assert real MIDI delivery
  -- on latch / bass / chord-mode-bass paths (the kernel state passes those
  -- tests today; the tap proves whether the audio actually fires).
  --
  -- midi_held_set() returns the live held-set { [midi] = channel } — the
  -- truth for the chord view's "actually playing" display.
  --
  -- clear_midi_events() resets the ring buffer (NOT the held-set, which
  -- stays consistent with whatever's actually sounding). Useful between
  -- test phases to scope assertions.
  dump_midi_events = function()
    local out = {}
    if midi_event_ring.count == 0 then return out end
    -- Read in chronological order: ring head points to the next slot to
    -- write; oldest entry is at head when buffer is full, else at index 1.
    local first
    local n = midi_event_ring.count
    if n < MIDI_RING_CAP then
      first = 1
    else
      first = midi_event_ring.head    -- buffer wrapped; head is the oldest
    end
    for i = 0, n - 1 do
      local idx = ((first - 1 + i) % MIDI_RING_CAP) + 1
      out[#out + 1] = midi_event_ring.events[idx]
    end
    return out
  end,
  midi_held_set = function()
    -- Copy so the test side can't mutate the live set.
    local out = {}
    for midi, ch in pairs(midi_held_set) do out[midi] = ch end
    return out
  end,
  midi_held_count = function()
    local n = 0
    for _ in pairs(midi_held_set) do n = n + 1 end
    return n
  end,
  clear_midi_events = function()
    midi_event_ring = { events = {}, head = 1, count = 0 }
  end,
  get_sounding_count = function()
    return state and state.sounding_notes and #state.sounding_notes or 0
  end,
  get_voice_stack_size = function()
    -- Phase 10: count every midi across every source slice. A midi
    -- held by 2 sources counts as 2 (multiplicity); use union for
    -- single-pitch counting if needed. Phase 10 only emits 'manual'
    -- so multiplicity == cardinality in practice.
    --
    -- crocus-bugs.md C2 (2026-05-11) — IMPORTANT CAVEAT:
    -- This is the engine_bridge's tracked held-set on the manual + perf
    -- source-keyed slices. It is NOT the same as "what audio is actually
    -- sounding right now":
    --   * When perf_mode != 0 (ARP / PATTERN / STRUM / SLOP / HARP) or
    --     arp_enabled == 1, the per-tick perf dispatcher fires note_on /
    --     note_off DIRECTLY on the player without populating any
    --     voice_stack slice (perf_dispatcher.lua:308-343 for ARP). The
    --     voice_stack['perf'] slice is touched only by perf_ctx:
    --     on_chord_change (i.e. on chord-changes / fresh trigger), so a
    --     steady chord under arp may show voice_stack=0 even while audio
    --     is firing. Additionally, the arp-on stack_action explicitly
    --     drains voice_stack via engine_bridge.reset (crocus.lua:2814)
    --     when arp transitions off→on mid-hold so manual-source notes
    --     don't drone alongside the arp.
    --   * Free play_style emits direct grid-press notes that do route
    --     through engine_bridge.apply with source_id='manual', so they
    --     ARE visible here.
    -- For a "what is currently being heard from the player" measurement,
    -- use _crocus_test.midi_held_count() — that's the live MIDI tap set,
    -- updated on every pcall(player.note_on/off) regardless of source.
    local n = 0
    for _, slice in pairs(voice_stack) do
      if type(slice) == 'table' then
        for _ in pairs(slice) do n = n + 1 end
      end
    end
    return n
  end,
  -- MV-1..3: bass-state diagnostic. Returns the held bass midi (or
  -- 'nil' string) and target ('bass' / 'chord' / 'nil'). Used by the
  -- NB-10 hardware verification procedure to confirm reset_bass
  -- drained the bass channel after a gate toggle or voice swap.
  -- Phase 10: read from bass_stack['manual'] (the only slice emitted).
  get_bass_state = function()
    local slice = bass_stack['manual']
    return {
      midi   = (slice and slice.midi)   or 'nil',
      target = (slice and slice.target) or 'nil',
    }
  end,
  -- BEAT-2..4: drum-state diagnostic. Returns the count of currently
  -- held drum pitches (the metro walker's outstanding note_on calls
  -- that haven't note_off'd yet) plus the running gate. NB-11 (Beats)
  -- uses this to confirm the metro is actually walking and that
  -- reset_drum drains the held-set on stop / voice-swap / cleanup.
  get_drum_state = function()
    local n = 0
    for _ in pairs(drum_held) do n = n + 1 end
    return {
      drum_held_size = n,
      beats_running  = are_beats_running() and 1 or 0,
      beat_pattern   = get_beat_pattern_idx(),
    }
  end,
  -- Phase 11 (CLOCK-02): metro-table inspection for the 10-reload
  -- scenario. Counts allocated metro slots so the reload scenario can
  -- assert no drift across 10 cycles. Walks the norns metro slot table
  -- defensively — works on any firmware that exposes metro.metros (the
  -- internal array of metro instances). Returns -1 as a sentinel when
  -- the firmware lacks introspection; the scenario interprets this and
  -- routes the user to HARDWARE_VERIFICATION.md CLOCK-11 for manual
  -- verification (W4 fix per revision).
  get_metro_count = function()
    if metro == nil or metro.metros == nil then return -1 end
    local count = 0
    for i = 1, #metro.metros do
      if metro.metros[i] ~= nil then
        count = count + 1
      end
    end
    return count
  end,
}
