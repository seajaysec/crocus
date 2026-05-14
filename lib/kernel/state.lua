-- scripts/crocus/lib/kernel/state.lua
-- Pure reducer: all chord-shape state mutation goes through dispatch.
-- The reducer is PURE — input state is NEVER mutated. Composes harmony +
-- voicing + grid_layout + undo + param_spec. Lua 5.3 (norns matron).

local harmony     = require('harmony')
local voicing     = require('voicing')
local grid_layout = require('grid_layout')
local undo_mod    = require('undo')        -- avoid shadowing local function `undo`
local param_spec  = require('param_spec')
-- Phase 1 (P1 / T1.2-T1.5, 2026-05-11): orchid-alignment trigger pipeline —
-- active-root promotion stack + Add Note ext→midi pairing map.
local active_root  = require('active_root')
local ext_note_map = require('ext_note_map')
-- Phase 14 plan 14-04 (HW-04): per-view E2/E3 routing layer lives at
-- lib/io/encoder_routing.lua. include() doesn't extend package.path, so on
-- norns kernel/init.lua only prepends lib/kernel; lib/io/ is unreachable by
-- short require name unless we add it ourselves. Mirrors the self-bootstrap
-- pattern in lib/io/control_router.lua and lib/kernel/init.lua.
local _src = debug.getinfo(1, 'S').source
local _state_dir = _src:match('^@(.*/)') or './'
local _io_dir = _state_dir:gsub('/kernel/$', '/io/'):gsub('\\kernel\\$', '\\io\\')
if not package.path:find(_io_dir, 1, true) then
  package.path = _io_dir .. '?.lua;' .. package.path
end
local encoder_routing = require('encoder_routing')

local M = {}

-- ─── Lookup Tables ──────────────────────────────────────────────────
-- 0-based index → string key. Matches CHORD_TYPE_INDEX in state.ts exactly.
-- Phase 13 (D-09): widened 4 → 8 entries; sus → sus4 rename + 4 spicy types.
-- 'm#5' uses bracketed key (# is not a valid Lua identifier char).
local CHORD_TYPE_INDEX = { 'dim', 'min', 'maj', 'sus4', 'sus2', 'aug', 'm7b5', 'm#5' }   -- 0..7

-- EXTENSION_INDEX deleted in Phase 13 (D-09): bitfields used directly via
-- extensions_normal / extensions_spicy. The single-extension string-name
-- lookup is no longer needed.

-- crocus-bugs.md C3b (2026-05-11): SET_PARAM allowlist for conditional
-- recompute. Pre-C3b, SET_PARAM did NOT recompute the chord — only
-- GRID_KEY_DOWN and ENCODER_DELTA did. Users adjusting `octave` (or any
-- other voicing-affecting param) from the norns params menu saw no
-- audible change, which the user reported as "Octave in Chord section
-- adjusts bass octave, not chord's" (the apparent BASS shift was a
-- misperception — neither chord nor bass actually changed; the next
-- grid press took effect at the new octave).
--
-- The fix: when SET_PARAM hits a voicing-affecting param AND a chord is
-- currently sounding, run recomputeChord (mirroring the encoder
-- SET_PARAM_DELTA conditional-recompute at the ENCODER_DELTA branch).
-- The allowlist is bounded so UI-only params (view_mode, perf_lock,
-- diatonic_hint, diagnostic_display) don't spuriously retrigger audio.
--
-- Entries kept consistent with encoder_routing OVERRIDES (every param
-- the user can reach via E2/E3 must also retrigger via the menu). Plus
-- the entries that affect voicing/bass but are encoder-unreachable
-- (root, transpose, key_root_pc, scale_mode, key_mode, key_quality,
-- extension_addition, voicing_source, voicing_mode, voicing_split_index,
-- bass_enabled).
local SET_PARAM_RECOMPUTE_IDS = {
  root                  = true,  -- C3a: see hide() in crocus.lua + recompute hook here
  octave                = true,  -- C3b: the user-reported case
  transpose             = true,
  voicing_source        = true,
  voicing_mode          = true,
  voicing_split_index   = true,
  voicing_dial          = true,
  bass_mode             = true,
  bass_dial             = true,
  bass_enabled          = true,
  key_quality           = true,
  scale_mode            = true,
  key_root_pc           = true,
  key_mode              = true,
  extension_addition    = true,
  -- chord_type intentionally NOT in the list: it's grid-driven press-time
  -- state (next chord-type pad press overwrites). Same rationale that
  -- led to params:hide('root') in crocus.lua for C3a. chord_type stays
  -- registered in PARAM_IDS for PSET round-trip but is similarly
  -- press-driven; allowing menu-driven recompute would require holding
  -- the right grid pads simultaneously, which contradicts the press-time
  -- semantics.
  -- play_style intentionally NOT in the list: the SET_PARAM 'play_style'
  -- branch below flushes sounding_notes / bass_note unconditionally, so
  -- adding it here would be redundant (and racy — the flush MUST happen
  -- before any recompute reads the flushed fields).
}

-- ─── Helpers ────────────────────────────────────────────────────────

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function getChordType(idx)
  -- idx is 0-based. Lua table is 1-indexed → +1 after clamp.
  local i = clamp(idx, 0, #CHORD_TYPE_INDEX - 1)
  return CHORD_TYPE_INDEX[i + 1]
end

-- getExtension helper deleted in Phase 13 (D-07): bitfields are used directly.

-- Shallow copy of a Lua table. Used as the `{...t}` spread equivalent.
local function shallowCopy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

-- Deep copy used for active_grid_keys (an array of {x,y} tables).
local function copyKeyList(list)
  local out = {}
  for i, k in ipairs(list) do out[i] = { x = k.x, y = k.y } end
  return out
end

-- Reproduce an OrcState with selected fields overridden via shallow copy.
-- Note: fields not overridden share references with the input state. This builds
-- a NEW table — the input `state` is never mutated.
-- The undo ring stores these references, but the reducer always builds NEW params
-- and active_grid_keys tables before calling withFields, so cross-snapshot aliasing
-- on those mutable fields cannot occur.
local function withFields(state, overrides)
  local out = {
    params = state.params,
    sounding_notes = state.sounding_notes,
    bass_note = state.bass_note,
    chord_name = state.chord_name,
    active_grid_keys = state.active_grid_keys,
    voice_source = state.voice_source,    -- Phase 10 (VOICE-01)
    perf_state = state.perf_state,        -- Phase 15 (volatile per-mode UI state)
    anchor = state.anchor,                -- Row-8/anchor spec (2026-05-04)
    root_octave_offset = state.root_octave_offset,  -- Q1-LOCKED (2026-05-05)
    -- Phase 1 (P1 / T1.3, 2026-05-11): orchid-alignment trigger pipeline.
    active_root_stack = state.active_root_stack,    -- promotion stack (strict)
    ext_note_map = state.ext_note_map,              -- Add Note ext→midi map
    -- Phase 2 (P2 / T2.6, 2026-05-11): Split-mode last-root-pad-x tracking
    -- and SET_SPLIT gesture flag.
    last_root_pad_x = state.last_root_pad_x,        -- last root pad x for Split
    set_split_active = state.set_split_active,      -- gesture: next root press sets split
    -- Phase 5 (P5 / T5.3, 2026-05-11): Quick-Key Select modal state.
    -- { active=bool, entered_at=number } when set; nil before first entry.
    -- Carried through withFields so reducers can branch on quick_key.active.
    quick_key = state.quick_key,
    -- Phase 6 (P6 / T6.4, 2026-05-11): Hint view paginator (transient — not
    -- pset-saved). K2-short on the Hint view cycles 1→2→3→4→1 per spec §6.1.
    -- Pages: 1 triads, 2 7th chords, 3 substitutions, 4 modal interchange.
    hint_page = state.hint_page,
    -- Phase 6 (P6 / T6.7, 2026-05-11): Options view cursor (transient — not
    -- pset-saved). E2 on Options view advances; E3 adjusts the selected
    -- entry's value (the entry list lives in views/options.lua).
    options_cursor = state.options_cursor,
  }
  for k, v in pairs(overrides) do out[k] = v end
  return out
end

-- ─── Factory ────────────────────────────────────────────────────────

function M.createInitialState()
  return {
    params = param_spec.createDefaultState(),
    sounding_notes = {},
    bass_note = nil,             -- no bass sounding at start; consumer checks ~= nil
    chord_name = '',
    active_grid_keys = {},
    voice_source = 'manual',     -- Phase 10 (VOICE-01) default per D-06
    -- Anchor (row-8 spec, 2026-05-04): tonal center for row-8 lighting and
    -- chord-type diatonic-hint computation. Defaults to 0 = scale tonic when
    -- params.root=0 (C). Reducer ANCHOR_RESET sets anchor = state.params.root.
    anchor = 0,
    -- Q1-LOCKED (2026-05-05): per-press octave offset for row-8 col 13-16.
    -- params.root stays 0..11 (pitch class only); this field carries the
    -- octave continuation. cell.value is 0..15 across two octaves; offset
    -- = floor(cell.value / 12) → cols 1-12 → 0, cols 13-16 → 1. The chord
    -- builder shifts sounding_notes and bass_note up by 12 * offset.
    root_octave_offset = 0,
    -- Phase 15: per-mode UI state (volatile; not pset-saved). The dispatcher
    -- at lib/perf/dispatcher owns the running counter — this slot is the
    -- kernel-side mirror so views can introspect (Plan 15-04 wires it).
    perf_state = { arp_index = 0, arp_dir = 1, pattern_step = 0 },
    -- Phase 1 (P1 / T1.3, 2026-05-11): orchid-alignment trigger pipeline.
    -- active_root_stack — LIFO of held root entries {pc, octave_offset, velocity}.
    --   In strict (hold_mode=1), each root press pushes; release pops + promotes
    --   the next-most-recent. In latch (hold_mode=0), root press replaces (one
    --   entry max). Free play_style also tracks here so release pairs cleanly.
    -- ext_note_map — keyed by 'bank:bit'. In Add Note mode each extension
    --   press emits ONE note; this map records which midi was played so the
    --   release pops it back off sounding_notes exactly.
    active_root_stack = {},
    ext_note_map = {},
    -- Phase 2 (P2 / T2.6 + T2.8, 2026-05-11): voicing v2.
    -- last_root_pad_x — x-coord of the most recent root-pad press. Used by
    --   the voicing dispatcher (Split mode) to decide whether to shift +12.
    --   Defaults to nil so the first computation before any press leaves the
    --   chord at base octave (Octave mode behavior).
    -- set_split_active — true between a pair-held voicing±-in-Split-mode
    --   gesture and the next root-pad press. When true, the next root press
    --   sets voicing_split_index = action.x and exits the gesture mode.
    last_root_pad_x = nil,
    set_split_active = false,
    -- Phase 5 (P5 / T5.3, 2026-05-11): Quick-Key Select modal state.
    -- nil = not in QUICK_KEY mode. ENTER_QUICK_KEY sets it to
    -- { active=true, entered_at=<now> }; QUICK_KEY_ROOT_TAP and
    -- QUICK_KEY_TIMEOUT clear active=false. Transient (not pset-saved).
    quick_key = nil,
    -- Phase 6 (P6 / T6.4, 2026-05-11): Hint view active page (1..4).
    -- Cycled by CYCLE_HINT_PAGE (router emits on Hint K2-short). Default
    -- page 1 = diatonic triads (parity with pre-Phase-6 hint behavior).
    hint_page = 1,
    -- Phase 6 (P6 / T6.7, 2026-05-11): Options view cursor index (1-based).
    -- E2 on Options moves; E3 adjusts the selected entry's value. The
    -- entries list lives in views/options.lua so the kernel doesn't carry
    -- view-specific labels.
    options_cursor = 1,
  }
end

-- ─── Recompute ──────────────────────────────────────────────────────

-- Recompute sounding_notes, bass_note, chord_name from current params.
--
-- Phase 13 rewire:
--   * voicing.voiceChord is state-shape per Plan 13-02 (7-stage pipeline; voice-lead
--     is internal at stage 6 — no separate applyVoiceLead call here).
--   * harmony.chordName is 5-arg per Plan 13-01 (root, chordType, extensions_normal,
--     extensions_spicy, implied_omit).
--
-- Phase 3 (P3 / T3.2, 2026-05-11): voicing.getBassNote is SUPERSEDED inline
-- here so the bass note can branch on state.params.bass_mode:
--   0 Chords Only — chord_root + 12*octave + 12*oct_offset - 12 + 12*bass_dial
--   1 Unison      — active_root.pc + 12*octave + 12*pad_oct_offset + 12*bass_dial
--   2 Single Notes — same as Chords Only (the bare-root special case lives in
--                    GRID_KEY_DOWN, not here)
--   3 Solo        — same as Chords Only, but newNotes is cleared so only the
--                   bass sounds.
-- bass_enabled gates the entire bass computation (returns nil → engine_bridge
-- treats as release). The voicing.getBassNote helper survives in voicing.lua
-- for non-state-shape callers; this reducer no longer calls it.
local function recomputeChord(state)
  local root = state.params.root
  local chordType = getChordType(state.params.chord_type)
  local transpose = state.params.transpose or 0

  -- Phase 2 (P2 / T2.2, 2026-05-11): route through compute_voiced_notes
  -- dispatcher so the voicing source (Crocus / Orchid) is consulted per call.
  -- The Crocus pipeline is now M.voiceChordCrocus; the dispatcher also applies
  -- Split-mode +12 shift on top (T2.6).
  local newNotes = voicing.compute_voiced_notes(state)

  -- Q1-LOCKED (2026-05-05): apply per-press root octave offset (row-8 col 13-16).
  -- voiceChord builds notes assuming params.root is the played pitch class;
  -- the row-8 octave continuation is a post-voicing shift that preserves all
  -- voice-leading + voicing-dial logic and just transposes the result up by
  -- 12 * offset.
  local oct_offset = state.root_octave_offset or 0
  if oct_offset ~= 0 then
    local shifted = {}
    for i, n in ipairs(newNotes) do shifted[i] = n + 12 * oct_offset end
    newNotes = shifted
  end

  -- Phase 3 (P3 / T3.2, 2026-05-11): bass-mode dispatch.
  local bass_mode    = state.params.bass_mode or 0
  local bass_enabled = (state.params.bass_enabled or 1) == 1

  -- Solo: mute main chord synth entirely; bass below still emits.
  if bass_mode == 3 and bass_enabled then
    newNotes = {}
  end

  local bass = nil
  if bass_enabled then
    local octv      = state.params.octave or 3
    local bass_dial = state.params.bass_dial or 0
    if bass_mode == 1 then
      -- Unison: bass follows the played pad (top of active-root stack). Falls
      -- back to params.root when stack is empty (defensive — recomputeChord
      -- normally runs after a press has happened, so stack is non-empty).
      local active = active_root.active(state.active_root_stack)
      local active_pc         = active and active.pc            or root
      local active_oct_offset = active and active.octave_offset or oct_offset
      bass = active_pc + 12 * octv + 12 * active_oct_offset + 12 * bass_dial
    else
      -- Chords Only / Single Notes / Solo: bass at chord_root - 12.
      bass = root + 12 * octv + 12 * oct_offset - 12 + 12 * bass_dial
    end
    bass = bass + transpose
    -- Clamp to valid MIDI range so extreme bass_dial / transpose combos don't
    -- propagate out-of-range ints to engine_bridge.
    if bass < 0   then bass = 0   end
    if bass > 127 then bass = 127 end
  end

  return withFields(state, {
    sounding_notes = newNotes,
    bass_note = bass,
    -- CLEANUP-02: implied_omit deprecated; chordName defaults to 0.
    chord_name = harmony.chordName(root, chordType,
      state.params.extensions_normal,
      state.params.extensions_spicy),
  })
end

-- ─── Internal Helpers ───────────────────────────────────────────────

-- Seed the undo ring with the current (pre-mutation) state on the first
-- mutation, so undo can return to the initial state. Mirrors state.ts.
local function ensureSeeded(ring, state)
  if ring.cursor == -1 then
    return undo_mod.pushUndo(ring, state)
  end
  return ring
end

-- ─── Reducer ────────────────────────────────────────────────────────

local function _dispatch_inner(state, action, undoRing_)
  local atype = action.type

  if atype == 'SET_PARAM' then
    local spec = param_spec.PARAMS[action.id]
    -- Phase 2 (P2 / T2.4, 2026-05-11): voicing_dial range is source-aware.
    -- Crocus path: -4..+4 (the voiceChordCrocus algorithm's natural bound).
    -- Orchid path: 0..60 (the dial enumerates voicings.compute_voiced_notes'
    -- generate_voicing_sequence output).
    --
    -- Phase 9-fix (audit 2026-05-11): the schema-level voicing_dial range is
    -- now -4..60 (union of both sources). The source-aware clamp here narrows
    -- to the active source's effective range — independent of param_spec
    -- min/max so neither source can drift into the other's range via
    -- SET_PARAM. Defaults match Orchid source.
    local lo, hi = spec.min, spec.max
    if action.id == 'voicing_dial' then
      if (state.params.voicing_source or 0) == 1 then
        lo, hi = 0, 60
      else
        lo, hi = -4, 4
      end
    end
    -- Modal-scales refactor (2026-05-11): scale_mode is clamped to the
    -- current key_quality's max BEFORE the generic clamp. Major-family has
    -- modes 0..3; Minor-family 0..5. The param spec advertises max=5 (the
    -- larger of the two) so the standard clamp doesn't truncate Minor values
    -- — we re-clamp here so an E3 spin in Major can't push scale_mode past 3.
    if action.id == 'scale_mode' then
      local q = state.params.key_quality or 0
      local mode_hi = harmony.max_scale_mode(q)
      if hi > mode_hi then hi = mode_hi end
    end
    local clamped = clamp(action.value, lo, hi)
    local newParams = shallowCopy(state.params)
    newParams[action.id] = clamped
    -- Phase 2 reviewer fix (I-Important, 2026-05-11): voicing_source flip must
    -- re-clamp voicing_dial to the new source's range. Without this, a user
    -- with voicing_source=1 (Orchid) and voicing_dial=30 who flips to source=0
    -- (Crocus, range ±4) keeps dial=30 — the next chord trigger drives
    -- apply_voicing stage 2 into a runaway transpose (semitones=240) that
    -- clamps to MIDI 127, producing silent garbage. We clamp the param value
    -- only (preserves the no-retrigger contract from T2.5 — no recomputeChord
    -- here); the corrected value takes effect on the next chord press.
    if action.id == 'voicing_source' then
      local dial = newParams.voicing_dial or 0
      local dial_lo, dial_hi
      if clamped == 1 then
        dial_lo, dial_hi = 0, 60
      else
        -- Phase 9-fix (audit 2026-05-11): voicing_dial param_spec range was
        -- widened to -4..60 (union of both sources). Source=0 (Crocus)
        -- clamps to the Crocus algorithm's natural ±4 bound here — NOT
        -- the schema-level max (which is the Orchid 60). This mirrors the
        -- source-aware SET_PARAM clamp above.
        dial_lo, dial_hi = -4, 4
      end
      newParams.voicing_dial = clamp(dial, dial_lo, dial_hi)
    end
    -- Modal-scales refactor: when key_quality flips, the current scale_mode
    -- may become invalid for the new family (e.g. Minor + mode=5 Melodic →
    -- Major has only modes 0..3). Reset to 0 (Natural) in that case so the
    -- user lands on a well-defined scale rather than a fall-through. The
    -- same logic runs in the GRID_KEY_DOWN Quick-Key branch.
    if action.id == 'key_quality' then
      local cur_mode = newParams.scale_mode or 0
      if not harmony.is_valid_scale_mode(clamped, cur_mode) then
        newParams.scale_mode = 0
      end
    end
    -- 2026-05-13: same scale-discoverability fix as OPTIONS_E3_DELTA. When
    -- a user picks a scale param via PARAMS menu (or any external SET_PARAM
    -- source — MIDI CC, future automation), enable key_mode so the change
    -- actually filters chord input. Skip if the user is editing key_mode
    -- itself (don't fight an explicit toggle).
    if (action.id == 'scale_mode' or action.id == 'key_root_pc'
        or action.id == 'key_quality') and newParams.key_mode ~= 1 then
      newParams.key_mode = 1
    end
    local newState = withFields(state, { params = newParams })
    -- 2026-05-12 — extension preview. When extensions_normal/spicy change
    -- (MIDI faders 3 & 4 sweep through curated bitmask states), update
    -- chord_name to reflect the new params even though sounding_notes
    -- stays unchanged. This gives the user a live "what chord WOULD play
    -- if I trigger now" indicator without re-firing the audible chord on
    -- every fader tick. Recompute happens only on the next chord trigger.
    if action.id == 'extensions_normal' or action.id == 'extensions_spicy' then
      local cn = harmony.chordName(
        newParams.root or 0,
        getChordType(newParams.chord_type or 0),
        newParams.extensions_normal or 0,
        newParams.extensions_spicy  or 0)
      newState = withFields(newState, { chord_name = cn })
    end
    -- crocus-bugs.md C3b (2026-05-11): SET_PARAM now conditionally
    -- recomputes the chord for voicing-affecting params (see allowlist
    -- SET_PARAM_RECOMPUTE_IDS above). Pre-C3b: SET_PARAM was a pure
    -- params-write with no audible effect, so changing `octave` from
    -- the norns params menu produced no chord shift — the user reported
    -- this as "Octave adjusts bass, not chord."
    --
    -- Mirrors the SET_PARAM_DELTA conditional-recompute at the
    -- ENCODER_DELTA branch (search for "Issue #1 fix"): recompute ONLY
    -- when current or new sounding_notes is non-empty. Empty → empty
    -- means no chord is held; recomputing would synthesize a chord from
    -- thin air on every param write (PSET load, init, sync). With the
    -- guard, PSET load is a no-op even though the action callback fires
    -- SET_PARAM for every changed id.
    --
    -- Phase 1 (P1 / T1.8, 2026-05-11): play_style transition flushes
    -- per-press performance state (sounding, stack, ext map) so the change
    -- in play style takes effect from a clean slate. Bass note explicitly
    -- nil'd post-withFields (pairs() ignores nil overrides). play_style
    -- is intentionally NOT in SET_PARAM_RECOMPUTE_IDS — the flush below
    -- happens BEFORE the recompute gate so a stale chord doesn't get
    -- re-rendered after the flush.
    if action.id == 'play_style' then
      newState = withFields(newState, {
        sounding_notes    = {},
        chord_name        = '',
        active_root_stack = {},
        ext_note_map      = {},
      })
      newState.bass_note = nil
    elseif SET_PARAM_RECOMPUTE_IDS[action.id] then
      -- 2026-05-13: include active_root_stack non-empty so that a chord
      -- which is HELD but currently silent (e.g. bass_mode = Solo cleared
      -- sounding_notes to {}) still recomputes when the user flips a
      -- mode-affecting param. Without this branch, switching FROM Solo
      -- back to Chords Only never re-fires the chord — held count stays
      -- at 1 (just bass) until the user re-presses. See bass-modes
      -- transition probe 2026-05-13.
      local stack = state.active_root_stack
      if #newState.sounding_notes > 0 or #state.sounding_notes > 0
         or (stack and #stack > 0) then
        newState = recomputeChord(newState)
      end
    end
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'GRID_KEY_DOWN' then
    local cell = grid_layout.gridToZone(action.x, action.y, action.cols, action.rows)
    if cell == nil then
      -- Invalid/unmapped position: track the key but no recompute, no undo push.
      local newKeys = copyKeyList(state.active_grid_keys)
      newKeys[#newKeys + 1] = { x = action.x, y = action.y }
      return { state = withFields(state, { active_grid_keys = newKeys }), undoRing = undoRing_ }
    end

    local newParams = shallowCopy(state.params)
    local needRecompute = false
    -- Row-8/anchor (2026-05-04): anchor lives on state, not state.params.
    -- newAnchor stays nil when this press doesn't touch the anchor; the
    -- post-switch state-build keeps state.anchor unchanged in that case.
    local newAnchor = nil
    -- Wave F3 (2026-05-05): latch_stop signals the latch-mode "same root re-
    -- press stops the chord" branch. Set true only when hold_mode=0 and the
    -- press is on row 8 with the same pitch class + octave offset as the
    -- currently-sounding chord. The post-switch state-build clears
    -- sounding_notes / chord_name / bass_note when latch_stop is true.
    local latch_stop = false

    -- Wave E + F2 (2026-05-05): chord-type-pad-held check, computed PRE-press
    -- (state.active_grid_keys does not yet include the new press). Used by:
    --   * root zone (Wave E, hold_mode=1): root press silent unless chord-type held.
    --   * extension zones (F2, hold_mode=1): extension press silent unless
    --     chord-type held; extensions are ephemeral and chord-type is the trigger.
    -- Phase 4: chord-type pads are R1 (y=0) cols 0..3 (spicy) and R2 (y=1)
    -- cols 0..3 (normal). Both rows checked so either bank counts as "held".
    local has_chord_type_held = false
    for _, k in ipairs(state.active_grid_keys) do
      if (k.y == 0 or k.y == 1) and k.x >= 0 and k.x <= 3 then
        has_chord_type_held = true
        break
      end
    end

    -- Wave F3 (2026-05-05): latch-mode trigger predicate. In strict mode the
    -- audio trigger is the chord-type pad (Wave E). In latch mode the audio
    -- trigger is the root pad and the chord persists after release; live
    -- chord-shape edits (chord-type / extension / implied / drop / voicing /
    -- voice-perm) update the sounding chord while a chord is latched.
    local hold_mode = state.params.hold_mode
    if hold_mode == nil then hold_mode = 1 end
    local chord_is_active   -- "currently emitting audio" for chord-shape recompute gating
    if hold_mode == 1 then
      chord_is_active = has_chord_type_held
    else
      chord_is_active = #state.sounding_notes > 0   -- latch: chord is sounding
    end

    -- Phase 4 (2026-05-10) zone vocabulary. 'buffer' falls through; the new
    -- ± clusters all use a `pair_held` reset gesture (both partner cells
    -- depressed at the moment of the second press → reset to param default).
    --
    -- newOctaveOffset captures the R8 octave bump for cells offset >= 12
    -- (cell.value > 11 → +1 octave). Negative cell values (-3..-1) keep the
    -- offset at 0 so the relative-minor anchor plays in the natural octave
    -- rather than dropping an octave below.
    local newOctaveOffset = nil

    -- Phase 1 (P1 / T1.3-T1.8, 2026-05-11): orchid-alignment trigger pipeline
    -- locals. Exactly one of these is set per root press; the post-switch
    -- state build folds them into overrides + (for Free) sounding_notes /
    -- ext_note_map. These exist so the long `if cell.zone == ... elseif ...`
    -- chain can stay flat (each branch sets at most one local; the build
    -- step at the bottom consumes whichever is non-nil).
    local overrides_free_root_push = nil       -- {pc, octave_offset, velocity} — Free play_style
    local overrides_strict_root_push = nil     -- {pc, octave_offset, velocity} — strict push
    local overrides_latch_root_replace = nil   -- {pc, octave_offset, velocity} — latch replace
    -- Phase 1 (P1 / T1.6, 2026-05-11): extension Add Note path locals.
    -- When set, the bottom-of-DOWN build emits a single note + records in
    -- ext_note_map INSTEAD of the standard recomputeChord path.
    local ext_add_note_midi = nil              -- single midi note to append
    local ext_add_note_bank = nil              -- 'normal' | 'spicy'
    local ext_add_note_bit = nil               -- 0..3
    -- Phase 2 (P2 / T2.8, 2026-05-11): set-split gesture flag. When set true
    -- by the voicing± pair-press-in-Split branch, the post-switch state
    -- build folds it into overrides.set_split_active. The next root press
    -- then consumes the flag (see consume_for_split above).
    local overrides_set_split_active = nil
    -- Phase 3 (P3 / T3.3, 2026-05-11): Single Notes bare-root path. When
    -- play_style != Free, bass_mode == 2 (Single Notes), bass_enabled == 1,
    -- AND no chord-type pad is held, a root press emits bass only (no chord
    -- engine). Captured as a midi int here; the post-withFields step applies
    -- it as newState.bass_note. needRecompute stays false so the chord
    -- engine path is suppressed entirely.
    local single_notes_bare_root_bass = nil
    -- Phase 8 (P8 / T8.3, 2026-05-11): grid play_style_cycle flush flag.
    -- Set true by the play_style_cycle branch below; the post-withFields
    -- state build clears sounding_notes / chord_name / active_root_stack /
    -- ext_note_map and nils bass_note — mirrors the SET_PARAM 'play_style'
    -- flush in the SET_PARAM handler (line ~335) so the observable effect
    -- of the grid cycle is identical to a params-menu play_style change.
    local play_style_cycle_flush = false

    -- Generic helper: is this cell's reset_pair partner currently held?
    local function pair_held()
      if cell.reset_pair == nil then return false end
      for _, k in ipairs(state.active_grid_keys) do
        if k.x == cell.reset_pair.x and k.y == cell.reset_pair.y then return true end
      end
      return false
    end

    -- Helper: clamp delta against a kernel param's spec.
    local function clamp_param(name, value)
      local spec = param_spec.PARAMS[name]
      if spec == nil then return value end
      return clamp(value, spec.min, spec.max)
    end

    -- Phase 2 (P2 / T2.8, 2026-05-11): set-split gesture state machine.
    -- When set_split_active is true AND this press is on a root pad, we
    -- consume the press to set voicing_split_index = action.x; do NOT push
    -- to the active-root stack, do NOT trigger audio, do NOT update
    -- last_root_pad_x. The press is purely a configuration gesture.
    -- Flag is captured to a local because the cell.zone == 'root' branch
    -- below would otherwise treat this as a normal root press.
    local consume_for_split = (state.set_split_active and cell.zone == 'root')

    -- Phase 5 (P5 / T5.3, 2026-05-11): Quick-Key Select gesture state machine.
    -- When quick_key.active is true AND this press is on a root pad, we
    -- consume the press to set the key (params.root + params.scale +
    -- params.key_mode=1); do NOT push to the active-root stack, do NOT
    -- trigger a chord. Spec §11 ramification: "the press is consumed by
    -- Quick-Key, NOT added to the active-root stack, AND does not trigger
    -- a chord. The 2 still-held pads remain in the stack with their chord
    -- sounding; after Quick-Key exits, the key change takes effect on the
    -- next regular trigger." Quick-Key takes precedence over consume_for_split
    -- so a user with both flags active (rare; both modals at once) gets the
    -- higher-level key change rather than a split-index toggle.
    local consume_for_quick_key = (
      state.quick_key and state.quick_key.active and cell.zone == 'root'
    )

    if consume_for_quick_key then
      -- Modal key-set: derive pc from cell.value, detect Min held, write
      -- params.key_root_pc + params.key_quality + params.key_mode = 1.
      -- Spec §5.4 step 3: key_quality 'Minor' when Min held, else 'Major'.
      --
      -- Modal-scales refactor (2026-05-11) — see
      -- reference/orchid-clones/findings/modal-scales-extension.md:
      -- Quick-Key writes ONLY root + key_quality; scale_mode is preserved
      -- when valid for the new quality, reset to 0 (Natural) otherwise.
      -- This matches the "Recommended: when Quick-Key writes a new quality
      -- and the current scale_mode isn't valid for that quality, reset
      -- scale_mode to Natural" decision in the findings doc.
      --
      -- Phase 5 reopen lineage: writes `params.key_root_pc`, NOT
      -- `params.root`. Per Orchid §3 + §10.3, `key_root_pc` is the tonic of
      -- the active key mode (distinct from the per-chord played pc in
      -- `params.root`). The next regular root-pad press will update
      -- `params.root` via the snap path above (which reads `key_root_pc` as
      -- the snap reference). Current sounding chord unaffected — per spec
      -- §11 Quick-Key does NOT recompute audio; key change takes effect on
      -- the NEXT trigger.
      local pc = ((cell.value % 12) + 12) % 12
      -- Min chord-type pad lives at R2C1 (y=1, x=1) — see grid_layout.LAYOUT
      -- row [1][1] = chord_type_normal value=1 (Min).
      local min_held = false
      for _, k in ipairs(state.active_grid_keys) do
        if k.y == 1 and k.x == 1 then min_held = true; break end
      end
      local new_quality = min_held and 1 or 0
      newParams.key_root_pc = pc
      newParams.key_quality = new_quality
      -- Preserve scale_mode if valid for new quality; reset to 0 if not.
      local cur_mode = newParams.scale_mode or state.params.scale_mode or 0
      if not harmony.is_valid_scale_mode(new_quality, cur_mode) then
        newParams.scale_mode = 0
      end
      newParams.key_mode = 1
      -- Track the press in active_grid_keys for release-pair symmetry but
      -- skip all chord state updates. Mirrors consume_for_split's pattern.

    elseif consume_for_split then
      -- Configuration-only: set the split index, clear the gesture flag.
      -- Track the cell in active_grid_keys (newKeys path below) so release
      -- behaves normally, but skip all chord state updates.
      newParams.voicing_split_index = action.x
      -- Note: no overrides_*_root_push, no needRecompute. The flag clears
      -- via overrides.set_split_active = false below.

    elseif cell.zone == 'root' then
      -- Phase 4 (FIX 2026-05-11): cell.value is the FIXED pitch class
      -- (after the -3 left-shift), not a per-press relative offset.
      -- C-Root cell (R8C4) has value 0 → pitch class 0 (C). R8C1 has
      -- value -3 → pitch class 9 (A, relative minor of C). Repeated
      -- presses of the same cell always set root to the same pitch
      -- class, so latch-mode same-root re-press triggers latch_stop
      -- (matches pre-Phase-4 row 8 behavior).
      --
      -- The bug this replaces: previously cell.value was added to the
      -- CURRENT root each press, which cascaded (press R8C1 from root=0
      -- → root=9 → press again → root=6 → ...). Each repeated press
      -- played a different note instead of toggling the same root.
      -- Phase 3-fix (2026-05-11, unison-keymode-snap.md): the active_root_stack
      -- stores the PHYSICAL pitch class so Unison Bass can read it un-snapped
      -- (spec §8.1 compute_bass_note signature). The chord engine separately
      -- consumes the snapped value via newParams.root. Snap on-demand only
      -- inside the chord-engine path, never at stack-insertion time.
      --
      -- See reference/orchid-clones/findings/unison-keymode-snap.md for the
      -- full rationale. Short version: Unison Bass + Key Mode + out-of-key
      -- press should sound the PHYSICAL key under a snapped chord (e.g. C#
      -- bass under Csus when C# is pressed in C-major Key Mode). The two-arg
      -- shape of compute_bass_note(keyboard_midi_note, chord_root_midi_note)
      -- exists precisely so the physical value is preserved for Unison.
      local offset = cell.value
      local r_physical = ((offset % 12) + 12) % 12
      local r_snapped = r_physical
      if state.params.key_mode == 1 then
        -- Phase 5 reopen (2026-05-11): snap relative to the active key tonic
        -- (`key_root_pc`) per Orchid §10.3, not relative to C. With
        -- key_root_pc=5 (F major), a press of C# resolves to C (nearest in-
        -- key tone to C# in F major). Default 0 preserves C-rooted snap for
        -- factory-fresh PSETs.
        --
        -- Modal-scales refactor (2026-05-11): snap is two-axis now —
        -- (key_quality, scale_mode) selects the family + mode (e.g. Minor +
        -- Dorian).
        r_snapped = harmony.snapRootToScale(
          r_physical,
          state.params.key_quality or 0,
          state.params.scale_mode  or 0,
          state.params.key_root_pc or 0)
      end
      -- C1 (crocus-bugs.md, 2026-05-11): allow NEGATIVE octave offsets so the
      -- left-anchor cells x=0..2 (offset -3, -2, -1) drop A, A#, B into the
      -- octave BELOW the C anchor at x=3. The previous `math.max(0, ...)`
      -- clamp forced those cells into the same octave as the right-side
      -- A/A#/B cells (x=12..14), which is the user-visible "shared octaves"
      -- bug. Downstream consumers (recomputeChord, voicing, engine_bridge,
      -- Free direct emit, Add Note ext) all clamp final MIDI to 0..127, so
      -- negative offsets are safe as long as the user's octave param keeps
      -- the resulting chord within range (octave=3 + offset=-1 → A2 = MIDI
      -- 45, well within range; octave=1 + offset=-1 would push the bass
      -- below 0 and clamp at the bass-clamp guard at line ~244).
      newOctaveOffset = math.floor(offset / 12)
      newParams.root = r_snapped   -- chord engine consumes snapped
      newAnchor = r_snapped         -- diatonic-hint anchor follows snapped

      -- 2026-05-12 — face-value MIDI octave. lib/io/midi_input.lua attaches
      -- force_octave to GRID_KEY_DOWN actions originating from MIDI keyboard
      -- notes so the MIDI key's actual octave drives the chord octave (not
      -- folded to pc-only). Applied here, atomically with the root push, so
      -- the recompute below reads the new octave in one pass — no separate
      -- SET_PARAM dispatch + double recompute. Clamped to spec range 1..7
      -- on the producer side; defensive clamp here too.
      if action.force_octave ~= nil then
        local fv = action.force_octave
        if fv < 1 then fv = 1 end
        if fv > 7 then fv = 7 end
        newParams.octave = fv
      end

      -- Phase 1 (P1 / T1.3 + T1.8, 2026-05-11): play_style branches.
      -- 0=Simple (strict gates on chord-type pad held; latch triggers on press).
      -- 1=Advanced (root-first allowed in strict; either order triggers).
      -- 2=Free (direct-note path — chord engine bypassed; handled below in the
      --   post-switch state build, NOT via recomputeChord).
      local play_style = state.params.play_style or 0
      -- entry.pc = PHYSICAL (un-snapped) per spec §8.1 / unison-keymode-snap.md.
      local entry = { pc = r_physical, octave_offset = newOctaveOffset, velocity = action.velocity or 100 }

      if play_style == 2 then
        -- Free: bypass chord engine. Direct-note emit is built after the
        -- switch (see "Free direct-note emit" block below). Push to stack so
        -- release pairs cleanly. Free notes use physical pc (no snap).
        overrides_free_root_push = entry
      elseif hold_mode == 1 then
        -- Strict: push to active-root stack. Audio gate depends on play_style.
        --   Simple: trigger only when chord-type pad held (Wave E preserved).
        --   Advanced: trigger if chord-type-held OR chord already sounding —
        --     i.e., root-first-then-chord-type also fires.
        overrides_strict_root_push = entry
        if play_style == 1 then
          if has_chord_type_held or #state.sounding_notes > 0 then needRecompute = true end
        else
          if has_chord_type_held then needRecompute = true end
        end
      else
        -- Latch: replace (single entry max).
        overrides_latch_root_replace = entry
        local prev_offset = state.root_octave_offset or 0
        -- Compare SNAPPED values for same-pad re-press detection: the chord
        -- engine's notion of "same root" is the snapped pc. Pressing C# twice
        -- in C-major Key Mode both resolve to C → latch_stop fires.
        local same_root = (state.params.root == r_snapped) and (prev_offset == newOctaveOffset)
        if #state.sounding_notes > 0 and same_root then
          latch_stop = true
        else
          needRecompute = true
        end
      end

      -- Phase 3 (P3 / T3.3, 2026-05-11): Single Notes bare-root path.
      -- When bass_mode=2 AND bass_enabled AND no chord-type pad held AND
      -- play_style != Free: emit bass only (no chord engine). Suppress
      -- needRecompute so the normal chord path doesn't fire — bass is set
      -- post-withFields. Free is explicitly excluded (Phase 1 spec §1.4:
      -- Free has no bass regardless of bass_enabled or bass_mode).
      --
      -- Bass pc: SNAPPED. Spec §8.1 compute_bass_note non-Unison branch uses
      -- chord_root_midi_note which is the snapped value. Single Notes is a
      -- non-Unison mode → use snapped.
      if play_style ~= 2
         and (state.params.bass_mode or 0) == 2
         and (state.params.bass_enabled or 1) == 1
         and not has_chord_type_held then
        local pc = r_snapped
        local pad_oct = newOctaveOffset or 0
        local octv = state.params.octave or 3
        local bass_dial = state.params.bass_dial or 0
        local trans = state.params.transpose or 0
        local bass = pc + 12 * octv + 12 * pad_oct + 12 * bass_dial + trans
        if bass < 0   then bass = 0   end
        if bass > 127 then bass = 127 end

        -- Audit Item 11 (2026-05-11) — latch contract (spec §1.1: "same-root
        -- re-press stops"). In latch mode with bass currently sounding from a
        -- prior Single Notes bare-root press (no chord — sounding_notes empty),
        -- a same-pad re-press toggles bass off. The signature for "current
        -- bass came from a bare-root Single Notes press" is:
        --   state.bass_note ~= nil AND #state.sounding_notes == 0.
        -- Same-pad detection: snapped pc + octave_offset match the previous
        -- state.params.root + state.root_octave_offset.
        local prev_offset = state.root_octave_offset or 0
        local is_same_pad_repress = (state.params.root == r_snapped)
                                    and (prev_offset == newOctaveOffset)
        local prior_bare_root_bass = state.bass_note ~= nil
                                     and #state.sounding_notes == 0
        if hold_mode == 0 and is_same_pad_repress and prior_bare_root_bass then
          -- Toggle off: clear bass; the post-withFields step nils bass_note.
          single_notes_bare_root_bass = nil
          latch_stop = true
          needRecompute = false
        else
          single_notes_bare_root_bass = bass
          -- Override the normal recompute path: in latch mode + Single Notes,
          -- the bare-root press would otherwise have set needRecompute=true
          -- (chord plays). Single Notes says no chord engine, so override.
          needRecompute = false
          latch_stop = false
        end
      end
    elseif cell.zone == 'chord_type_normal' then
      newParams.chord_type = cell.value          -- 0..3 (dim, min, maj, sus4)
      -- C7 fix (2026-05-13, crocus-bugs.md): Free play_style (=2) bypasses
      -- the chord engine entirely (spec §1.4). Without the play_style==2
      -- guard, pressing a chord-type pad in Free fired recompute against
      -- the last-set root and produced a phantom chord — exposed by P2 QA.
      if (state.params.play_style or 0) ~= 2
         and (hold_mode == 1 or chord_is_active) then needRecompute = true end
    elseif cell.zone == 'chord_type_spicy' then
      newParams.chord_type = cell.value + 4      -- 4..7 (sus2, aug, m7b5, m#5)
      if (state.params.play_style or 0) ~= 2
         and (hold_mode == 1 or chord_is_active) then needRecompute = true end
    elseif cell.zone == 'extension_normal' or cell.zone == 'extension_spicy' then
      -- Phase 1 (P1 / T1.6, 2026-05-11): branch on extension_addition param.
      --   0=Add Note: compute one note (active_root_midi + interval +
      --     transpose) and append to sounding_notes; record in ext_note_map.
      --     No chord recompute (voicing untouched).
      --   1=Play Chord (or no chord sounding): set the bit + recompute.
      local bank = (cell.zone == 'extension_normal') and 'normal' or 'spicy'
      local field = (bank == 'normal') and 'extensions_normal' or 'extensions_spicy'
      newParams[field] = (newParams[field] or 0) | (1 << cell.value)

      local ext_add_mode = state.params.extension_addition or 0
      if chord_is_active and ext_add_mode == 0 then
        -- Add Note path. The extension is a chord-engine event: it must
        -- anchor to the SAME root the chord engine used (state.params.root,
        -- which is the snapped pc when Key Mode is on) so Add Note and
        -- Play Chord agree audibly. The active_root_stack carries the
        -- PHYSICAL pc — that's correct for Unison Bass (per
        -- unison-keymode-snap.md), but wrong for the chord engine.
        --
        -- B1 (2026-05-11, crocus-bugs.md): pc source is state.params.root
        -- (snapped). active_oct_offset still comes from the stack — it's the
        -- per-press octave continuation, unrelated to the snap.
        local ct = getChordType(state.params.chord_type)
        local interval = harmony.extension_interval(ct, bank, cell.value)
        if interval then
          local active = active_root.active(state.active_root_stack)
          local active_oct_offset = active and active.octave_offset or (state.root_octave_offset or 0)
          local octv = state.params.octave or 3
          local trans = state.params.transpose or 0
          local root_midi = state.params.root + 12 * (octv + 1) + 12 * (active_oct_offset or 0)
          local new_note = root_midi + interval + trans
          if new_note < 0 then new_note = 0 end
          if new_note > 127 then new_note = 127 end
          ext_add_note_midi = new_note
          ext_add_note_bank = bank
          ext_add_note_bit  = cell.value
        end
      elseif chord_is_active then
        -- Play Chord: full recompute (preserves pre-Phase-1 behavior).
        needRecompute = true
      end

    -- ± clusters (kernel-state targets). Each pair: minus / plus with
    -- shared reset_pair entries in LAYOUT. Both held → reset to default.
    elseif cell.zone == 'voicing_minus' then
      -- Phase 2 (P2 / T2.8, 2026-05-11): in Split mode, pair-held voicing±
      -- enters SET_SPLIT_MODE — the NEXT root press becomes the gesture
      -- target. Special-case this BEFORE the standard pair-held reset so
      -- Split mode never accidentally resets the dial.
      if pair_held() and (state.params.voicing_mode or 0) == 1 then
        overrides_set_split_active = true
        -- Don't touch voicing_dial; don't recompute (gesture is config-only).
      elseif pair_held() then
        newParams.voicing_dial = param_spec.PARAMS.voicing_dial.default
        needRecompute = true
      else
        newParams.voicing_dial = clamp_param('voicing_dial', (newParams.voicing_dial or 0) - 1)
        needRecompute = true
      end
    elseif cell.zone == 'voicing_plus' then
      if pair_held() and (state.params.voicing_mode or 0) == 1 then
        overrides_set_split_active = true
      elseif pair_held() then
        newParams.voicing_dial = param_spec.PARAMS.voicing_dial.default
        needRecompute = true
      else
        newParams.voicing_dial = clamp_param('voicing_dial', (newParams.voicing_dial or 0) + 1)
        needRecompute = true
      end
    elseif cell.zone == 'octave_minus' then
      if pair_held() then
        newParams.octave = param_spec.PARAMS.octave.default
      else
        newParams.octave = clamp_param('octave', (newParams.octave or 3) - 1)
      end
      needRecompute = true
    elseif cell.zone == 'octave_plus' then
      if pair_held() then
        newParams.octave = param_spec.PARAMS.octave.default
      else
        newParams.octave = clamp_param('octave', (newParams.octave or 3) + 1)
      end
      needRecompute = true
    elseif cell.zone == 'arp_rate_minus' then
      if pair_held() then
        newParams.arp_rate = param_spec.PARAMS.arp_rate.default
      else
        newParams.arp_rate = clamp_param('arp_rate', (newParams.arp_rate or 0) - 1)
      end
    elseif cell.zone == 'arp_rate_plus' then
      if pair_held() then
        newParams.arp_rate = param_spec.PARAMS.arp_rate.default
      else
        newParams.arp_rate = clamp_param('arp_rate', (newParams.arp_rate or 0) + 1)
      end
    elseif cell.zone == 'arp_mode_minus' then
      if pair_held() then
        newParams.arp_mode = param_spec.PARAMS.arp_mode.default
      else
        newParams.arp_mode = clamp_param('arp_mode', (newParams.arp_mode or 0) - 1)
      end
    elseif cell.zone == 'arp_mode_plus' then
      if pair_held() then
        newParams.arp_mode = param_spec.PARAMS.arp_mode.default
      else
        newParams.arp_mode = clamp_param('arp_mode', (newParams.arp_mode or 0) + 1)
      end
    elseif cell.zone == 'perf_mode_minus' then
      if pair_held() then
        newParams.perf_mode = param_spec.PARAMS.perf_mode.default
      else
        newParams.perf_mode = clamp_param('perf_mode', (newParams.perf_mode or 0) - 1)
      end
    elseif cell.zone == 'perf_mode_plus' then
      if pair_held() then
        newParams.perf_mode = param_spec.PARAMS.perf_mode.default
      else
        newParams.perf_mode = clamp_param('perf_mode', (newParams.perf_mode or 0) + 1)
      end
    elseif cell.zone == 'bass_dial_minus' then
      if pair_held() then
        newParams.bass_dial = param_spec.PARAMS.bass_dial.default
      else
        newParams.bass_dial = clamp_param('bass_dial', (newParams.bass_dial or 0) - 1)
      end
      if chord_is_active then needRecompute = true end
    elseif cell.zone == 'bass_dial_plus' then
      if pair_held() then
        newParams.bass_dial = param_spec.PARAMS.bass_dial.default
      else
        newParams.bass_dial = clamp_param('bass_dial', (newParams.bass_dial or 0) + 1)
      end
      if chord_is_active then needRecompute = true end

    -- Toggles
    elseif cell.zone == 'arp_toggle' then
      newParams.arp_enabled = 1 - (newParams.arp_enabled or 0)
    elseif cell.zone == 'bass_toggle' then
      newParams.bass_enabled = 1 - (newParams.bass_enabled or 1)
    elseif cell.zone == 'chord_hold_toggle' then
      newParams.hold_mode = 1 - (newParams.hold_mode or 1)
    -- 2026-05-13 (user-spec reorg): play_style_cycle ± replaces the
    -- single-cell play_style_cycle. Each press cycles 0↔1↔2 with wrap;
    -- pair-held both cells = reset play_style to default (0 = Simple).
    -- All three paths trigger the same flush as the SET_PARAM play_style
    -- branch (drains sounding_notes, active_root_stack, ext_note_map,
    -- bass_note) so the new style takes effect from a clean slate.
    elseif cell.zone == 'play_style_cycle_minus' then
      if pair_held() then
        newParams.play_style = param_spec.PARAMS.play_style.default
      else
        newParams.play_style = ((newParams.play_style or 0) - 1) % 3
        if newParams.play_style < 0 then newParams.play_style = newParams.play_style + 3 end
      end
      play_style_cycle_flush = true
    elseif cell.zone == 'play_style_cycle_plus' then
      if pair_held() then
        newParams.play_style = param_spec.PARAMS.play_style.default
      else
        newParams.play_style = ((newParams.play_style or 0) + 1) % 3
      end
      play_style_cycle_flush = true
    -- key_mode_toggle (R6C8 post-2026-05-13): binary 0/1. Affects only
    -- the next press's snap path; current sounding chord untouched.
    elseif cell.zone == 'key_mode_toggle' then
      newParams.key_mode = 1 - (newParams.key_mode or 0)
    -- voicing_mode_toggle (R6C7 post-2026-05-13): binary Octave/Split.
    -- Affects only the next press's voicing pipeline; sounding chord untouched.
    elseif cell.zone == 'voicing_mode_toggle' then
      newParams.voicing_mode = 1 - (newParams.voicing_mode or 0)
    end
    -- Norns-only cells (beats_running_toggle, beat_div_*, beats_volume_*,
    -- beat_pattern_*, bass_voice_*) fall through: handled in crocus.lua's
    -- g.key callback. The reducer still tracks them in active_grid_keys for
    -- pair-held detection on the norns side and held-overlay rendering.

    local newKeys = copyKeyList(state.active_grid_keys)
    newKeys[#newKeys + 1] = { x = action.x, y = action.y }
    local overrides = { params = newParams, active_grid_keys = newKeys }
    -- Row-8/anchor (2026-05-04): apply newAnchor if this press touched anchor.
    -- Phase 5 (T5.3): consume_for_quick_key suppresses anchor updates (the
    -- press is a key-set gesture, not a sounding root press — though Quick-Key
    -- DOES change params.root, anchor follows separately on regular triggers).
    if newAnchor ~= nil and not consume_for_quick_key then overrides.anchor = newAnchor end
    -- Q1-LOCKED (2026-05-05): apply newOctaveOffset if this press touched root.
    -- Phase 5 (T5.3): consume_for_quick_key skips the octave offset bump for
    -- the same reason — a key-set gesture doesn't drive the playable octave.
    if newOctaveOffset ~= nil and not consume_for_quick_key then overrides.root_octave_offset = newOctaveOffset end
    -- Phase 5 (P5 / T5.3, 2026-05-11): Quick-Key Select consume — clear the
    -- modal flag so the next root press behaves normally.
    if consume_for_quick_key then
      overrides.quick_key = { active = false, entered_at = state.quick_key.entered_at }
    end

    -- Phase 2 (P2 / T2.6 + T2.8, 2026-05-11): voicing v2 state plumbing.
    -- last_root_pad_x — updated only on REGULAR root-pad presses (NOT when
    --   the press was consumed as a split-gesture target). Used by
    --   voicing.compute_voiced_notes' Split-mode +12 wrap.
    -- set_split_active — set true by the voicing± pair-press-in-Split branch;
    --   cleared on consume_for_split (regular root press in the gesture).
    if cell.zone == 'root' and not consume_for_split and not consume_for_quick_key then
      overrides.last_root_pad_x = action.x
    end
    if consume_for_split then
      overrides.set_split_active = false
    elseif overrides_set_split_active then
      overrides.set_split_active = true
    end

    -- Phase 1 (P1 / T1.3 + T1.8, 2026-05-11): apply active_root_stack pushes
    -- before withFields. Free + strict push; latch replaces (single entry).
    if overrides_strict_root_push then
      overrides.active_root_stack = active_root.push(state.active_root_stack, overrides_strict_root_push)
    elseif overrides_latch_root_replace then
      overrides.active_root_stack = { overrides_latch_root_replace }
    elseif overrides_free_root_push then
      overrides.active_root_stack = active_root.push(state.active_root_stack, overrides_free_root_push)
    end

    -- Phase 1 (P1 / T1.8, 2026-05-11): Free play_style direct-note emit.
    -- Build the single midi note from the pad's pitch class + octave +
    -- transpose (no voicing, no chord engine, no bass).
    if overrides_free_root_push then
      local fr = overrides_free_root_push
      local octv = state.params.octave or 3
      local trans = state.params.transpose or 0
      local midi_note = fr.pc + 12 * (octv + 1) + 12 * (fr.octave_offset or 0) + trans
      -- Clamp to valid midi range (0..127); voicing.clampMidi-equivalent inline.
      if midi_note < 0 then midi_note = 0 end
      if midi_note > 127 then midi_note = 127 end
      local new_sounding = {}
      for _, n in ipairs(state.sounding_notes) do new_sounding[#new_sounding + 1] = n end
      new_sounding[#new_sounding + 1] = midi_note
      overrides.sounding_notes = new_sounding
      -- Free does NOT update chord_name (chord engine bypassed).
      -- Bass explicitly nil'd — Free has no bass even when bass_enabled=1
      -- (spec §1.4). Applied via `newState.bass_note = nil` after withFields
      -- below, because pairs() in withFields skips nil overrides.
    end

    -- Phase 1 (P1 / T1.6, 2026-05-11): Add Note extension press emits a
    -- single note and records the pairing in ext_note_map. The note is
    -- pitched relative to the ACTIVE root (top of stack), not the pre-edit
    -- params.root — see ramification test T1.7.
    if ext_add_note_midi then
      local new_sounding = {}
      for _, n in ipairs(state.sounding_notes) do new_sounding[#new_sounding + 1] = n end
      new_sounding[#new_sounding + 1] = ext_add_note_midi
      overrides.sounding_notes = new_sounding
      overrides.ext_note_map = ext_note_map.set(
        state.ext_note_map, ext_add_note_bank, ext_add_note_bit, ext_add_note_midi)
    end

    -- Wave F3 (2026-05-05): latch-mode same-root re-press → stop the chord.
    -- Clear sounding_notes / chord_name / bass_note inline; no recompute.
    --
    -- Production-safe bass clear (2026-05-05 hardware-feedback round 2):
    -- setting `overrides.bass_note = nil` is a no-op because pairs() in
    -- withFields skips nil values, so newState.bass_note would keep the OLD
    -- midi from the previous chord. The MIDI tap probe confirmed bass kept
    -- droning across latch same-root re-press. Fix: clear sounding_notes +
    -- chord_name via overrides (non-nil; pairs handles them), then
    -- explicitly nil bass_note on the post-withFields state. engine_bridge
    -- .apply_bass type-checks `type(bass_note) == 'number'`, so nil drains.
    if latch_stop then
      overrides.sounding_notes = {}
      overrides.chord_name = ''
      -- Latch stop also clears the active-root stack.
      overrides.active_root_stack = {}
    end
    -- Phase 8 (P8 / T8.3, 2026-05-11): play_style_cycle flush — clear the
    -- same transient performance state SET_PARAM 'play_style' clears
    -- (line ~335). overrides values are non-nil (empty table / empty string)
    -- so pairs() in withFields applies them; bass_note is explicitly
    -- nil'd post-withFields below since pairs() skips nil overrides.
    if play_style_cycle_flush then
      overrides.sounding_notes    = {}
      overrides.chord_name        = ''
      overrides.active_root_stack = {}
      overrides.ext_note_map      = {}
    end
    local newState = withFields(state, overrides)
    if latch_stop then
      newState.bass_note = nil   -- engine_bridge.apply_bass treats nil as release
    end
    -- Phase 1 (P1 / T1.8): Free never produces a bass note.
    if overrides_free_root_push then
      newState.bass_note = nil
    end
    -- Phase 8 (P8 / T8.3, 2026-05-11): play_style cycle drains bass — same
    -- as SET_PARAM 'play_style' (newState.bass_note = nil after withFields).
    if play_style_cycle_flush then
      newState.bass_note = nil
    end

    if needRecompute then
      newState = recomputeChord(newState)
    end
    -- Phase 3 (P3 / T3.3, 2026-05-11): Single Notes bare-root bass emit.
    -- Applied AFTER recomputeChord so a future change that makes
    -- recomputeChord run on bare-root presses won't clobber the bass note
    -- we explicitly want here. Note: in Single Notes bare-root needRecompute
    -- is forced false, so recomputeChord above doesn't run — the bass we set
    -- here is the only note emitted (chord engine silent by design).
    if single_notes_bare_root_bass ~= nil then
      newState.bass_note = single_notes_bare_root_bass
    end
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'GRID_KEY_UP' then
    -- Filter active_grid_keys.
    local newKeys = {}
    for _, k in ipairs(state.active_grid_keys) do
      if not (k.x == action.x and k.y == action.y) then
        newKeys[#newKeys + 1] = { x = k.x, y = k.y }
      end
    end
    -- Wave E release-on-lift (row-8/anchor spec, 2026-05-04): in strict mode
    -- the chord-type pad is the play trigger. Sound clears when no chord-type
    -- pad remains held — even if root or other pads are still down. Pre-Wave E
    -- this fired only when active_grid_keys was fully empty.
    -- Wave F3 (2026-05-05): in latch mode the trigger is root-re-press, NOT
    -- key-release. Disable release-on-lift entirely when hold_mode=0.
    local hold_mode_up = state.params.hold_mode
    if hold_mode_up == nil then hold_mode_up = 1 end
    -- Phase 4: chord-type pads are now on R1 (y=0, spicy) + R2 (y=1, normal),
    -- both in cols 0..3. Extensions moved to R4 (y=3, normal) + R5 (y=4, spicy),
    -- both in cols 0..3. We use grid_layout.gridToZone for the release lookup
    -- so the bit mapping per cell follows the LAYOUT (e.g., spicy bit order
    -- is user-reordered as 1,0,2,3 across cols 0..3).
    local has_chord_type_held = false
    for _, k in ipairs(newKeys) do
      if (k.y == 0 or k.y == 1) and k.x >= 0 and k.x <= 3 then
        has_chord_type_held = true
        break
      end
    end

    local chord_active_after_up
    if hold_mode_up == 1 then
      chord_active_after_up = has_chord_type_held
    else
      chord_active_after_up = #state.sounding_notes > 0
    end
    local newParams = state.params
    local needRecomputeOnUp = false
    -- Phase 1 (P1 / T1.6, 2026-05-11): Add Note extension release locals.
    -- When set, the post-switch state build drops the single midi note from
    -- sounding_notes + pops the ext_note_map pairing INSTEAD of recompute.
    local ext_release_drop_midi = nil
    local ext_release_drop_bank = nil
    local ext_release_drop_bit  = nil
    -- Look up the released cell via the LAYOUT to recover its zone + bit.
    local up_cell = grid_layout.gridToZone(action.x, action.y, 16, 8)
    if up_cell ~= nil then
      if up_cell.zone == 'extension_normal' or up_cell.zone == 'extension_spicy' then
        local bank = (up_cell.zone == 'extension_normal') and 'normal' or 'spicy'
        local field = (bank == 'normal') and 'extensions_normal' or 'extensions_spicy'
        newParams = shallowCopy(state.params)
        newParams[field] = (newParams[field] or 0) & ~(1 << up_cell.value)
        local ext_add_mode = state.params.extension_addition or 0
        if chord_active_after_up and ext_add_mode == 0 then
          -- Add Note: pop the pairing; sounding drop happens in the build step.
          local recorded_midi = state.ext_note_map[bank .. ':' .. tostring(up_cell.value)]
          if recorded_midi then
            ext_release_drop_midi = recorded_midi
            ext_release_drop_bank = bank
            ext_release_drop_bit  = up_cell.value
          end
        elseif chord_active_after_up then
          needRecomputeOnUp = true
        end
      end
    end

    -- Phase 1 (P1 / T1.4 + T1.8, 2026-05-11): orchid-alignment root-release.
    -- Branches:
    --   Free (play_style=2): pop the stack and drop the specific note this
    --     pad emitted. No chord engine; no recompute.
    --   Strict + Simple/Advanced: pop the stack. If next active exists →
    --     promote (recompute chord with new root). If stack empty AND no
    --     chord-type pad held → clear sounding + bass. If stack empty BUT
    --     chord-type pad still held → existing release-on-lift (clear).
    --   Latch: stack pop only; chord persists (same-root re-press still stops
    --     via latch_stop in DOWN handler).
    local root_release_handled = false
    local newState

    if up_cell and up_cell.zone == 'root' then
      local play_style_up = state.params.play_style or 0
      local pc = ((up_cell.value % 12) + 12) % 12
      -- C1 (crocus-bugs.md, 2026-05-11): mirror the GRID_KEY_DOWN unclamped
      -- offset (line ~588) so active_root.pop() can find the entry pushed
      -- with octave_offset=-1 for left-anchor cells x=0..2. Without this,
      -- pressing/releasing the relative-minor anchor cells would leak
      -- entries onto the stack (push uses -1, pop would search for 0).
      local oct_offset = math.floor(up_cell.value / 12)

      if play_style_up == 2 then
        -- Free: drop the matching midi note from sounding + pop stack.
        local octv = state.params.octave or 3
        local trans = state.params.transpose or 0
        local midi_to_drop = pc + 12 * (octv + 1) + 12 * oct_offset + trans
        if midi_to_drop < 0 then midi_to_drop = 0 end
        if midi_to_drop > 127 then midi_to_drop = 127 end
        local new_sounding = {}
        local dropped = false
        for _, n in ipairs(state.sounding_notes) do
          if not dropped and n == midi_to_drop then
            dropped = true   -- drop only the FIRST match (LIFO with re-presses)
          else
            new_sounding[#new_sounding + 1] = n
          end
        end
        local new_stack = active_root.pop(state.active_root_stack, pc, oct_offset)
        newState = withFields(state, {
          active_grid_keys = newKeys,
          sounding_notes = new_sounding,
          active_root_stack = new_stack,
        })
        newState.bass_note = nil   -- Free has no bass (spec §1.4)
        root_release_handled = true

      elseif hold_mode_up == 1 then
        -- Strict + Simple/Advanced: pop the stack, then promote or clear.
        local new_stack = active_root.pop(state.active_root_stack, pc, oct_offset)
        local new_active = active_root.active(new_stack)

        if new_active then
          -- Promote next-most-recent root and retrigger chord. If a chord-
          -- type pad is no longer held the new sounding will still recompute
          -- (Wave E release-on-lift previously cleared; the promotion path
          -- means a held root keeps the chord alive across chord-type lifts).
          local promoted_params = shallowCopy(state.params)
          promoted_params.root = new_active.pc
          if state.params.key_mode == 1 then
            -- Phase 5 reopen (2026-05-11): snap relative to active key tonic
            -- (see GRID_KEY_DOWN root branch for full rationale).
            -- Modal-scales refactor (2026-05-11): two-axis (quality, mode).
            promoted_params.root = harmony.snapRootToScale(
              promoted_params.root,
              state.params.key_quality or 0,
              state.params.scale_mode  or 0,
              state.params.key_root_pc or 0)
          end
          -- Apply extension release bit clearing carried from above.
          if up_cell.zone == 'extension_normal' then
            promoted_params.extensions_normal = (state.params.extensions_normal or 0) & ~(1 << up_cell.value)
          elseif up_cell.zone == 'extension_spicy' then
            promoted_params.extensions_spicy = (state.params.extensions_spicy or 0) & ~(1 << up_cell.value)
          end
          newState = withFields(state, {
            params = promoted_params,
            active_grid_keys = newKeys,
            active_root_stack = new_stack,
            root_octave_offset = new_active.octave_offset,
          })
          newState = recomputeChord(newState)
          -- T1.7 ramification: ext notes added under the prior active root
          -- must persist across promotion until their ext button is released.
          -- recomputeChord above replaced sounding_notes with the chord; now
          -- re-append any ext_note_map entries so they keep sounding.
          --
          -- Reviewer-fix (I1, 2026-05-11): dedup against the recomputed chord
          -- before re-appending. If a held ext midi happens to coincide with
          -- a chord tone in the promoted voicing (e.g. an ext "9" added under
          -- E becomes F#, then a C-maj voicing that already contains F#),
          -- emitting two note-ons but only one note-off (on ext release) would
          -- drop the OTHER F# when the chord eventually clears. Mirrors the
          -- seen-set dedup pattern used in harmony.buildChord.
          if next(state.ext_note_map) ~= nil then
            local seen = {}
            local appended = {}
            for _, n in ipairs(newState.sounding_notes) do
              if not seen[n] then
                seen[n] = true
                appended[#appended + 1] = n
              end
            end
            for _, midi in pairs(state.ext_note_map) do
              if not seen[midi] then
                seen[midi] = true
                appended[#appended + 1] = midi
              end
            end
            newState = withFields(newState, { sounding_notes = appended })
          end
          root_release_handled = true
        else
          -- Stack empty → clear sounding + bass; clear chord name.
          newState = withFields(state, {
            params           = newParams,
            active_grid_keys = newKeys,
            sounding_notes   = {},
            chord_name       = '',
            active_root_stack = {},
            ext_note_map     = {},
          })
          newState.bass_note = nil
          root_release_handled = true
        end
      else
        -- Latch: just pop the stack. Chord persists.
        local new_stack = active_root.pop(state.active_root_stack, pc, oct_offset)
        newState = withFields(state, {
          params           = newParams,
          active_grid_keys = newKeys,
          active_root_stack = new_stack,
        })
        if needRecomputeOnUp then
          newState = recomputeChord(newState)
        end
        root_release_handled = true
      end
    end

    if not root_release_handled then
      -- Wave F3: release-on-lift only fires in strict mode. In latch mode the
      -- chord persists across releases; only a same-root re-press stops it.
      local should_clear_sounding = (hold_mode_up == 1)
                                    and (not has_chord_type_held)
                                    and (#state.sounding_notes > 0)
      if should_clear_sounding then
        -- Production-safe bass clear (2026-05-05 hardware-feedback round 2):
        -- same pattern as the latch_stop branch above. Putting bass_note in
        -- the withFields overrides as nil is a no-op (pairs skips nil keys);
        -- the MIDI tap caught the bass slice never getting drained on
        -- chord-type-pad release. Fix: clear non-nil fields via overrides,
        -- then explicitly nil bass_note on the post-withFields state.
        newState = withFields(state, {
          params           = newParams,
          active_grid_keys = newKeys,
          sounding_notes   = {},
          chord_name       = '',
          active_root_stack = {},
          ext_note_map     = {},
        })
        newState.bass_note = nil   -- engine_bridge.apply_bass treats nil as release
      elseif ext_release_drop_midi then
        -- Phase 1 (P1 / T1.6): Add Note ext release — drop the recorded
        -- midi from sounding_notes; pop the ext_note_map pairing. No
        -- recompute (voicing untouched).
        local _, new_map = ext_note_map.pop(state.ext_note_map, ext_release_drop_bank, ext_release_drop_bit)
        local new_sounding = {}
        local dropped = false
        for _, n in ipairs(state.sounding_notes) do
          if not dropped and n == ext_release_drop_midi then
            dropped = true
          else
            new_sounding[#new_sounding + 1] = n
          end
        end
        newState = withFields(state, {
          params           = newParams,
          active_grid_keys = newKeys,
          sounding_notes   = new_sounding,
          ext_note_map     = new_map,
        })
      else
        newState = withFields(state, {
          params           = newParams,
          active_grid_keys = newKeys,
        })
        if needRecomputeOnUp then
          newState = recomputeChord(newState)
        end
      end
    end
    return { state = newState, undoRing = undoRing_ }

  elseif atype == 'ENCODER_DELTA' then
    -- Phase 14 plan 14-04 (HW-04): consult per-view encoder routing BEFORE
    -- applying the increment. Audit Item 16 (2026-05-11): pass state.params
    -- so encoder_routing can do the per-perf_mode E3 dispatch on the Perform
    -- screen (view_mode=3) per design spec §5.3.
    local routed = encoder_routing.route(action, state.params.view_mode or 0, state.params)
    if routed and routed.type == 'SET_PARAM_DELTA' then
      local spec = param_spec.PARAMS[routed.id]
      if spec ~= nil then
        -- Issue #5 fix (parity with v1): bare read; NO `or spec.default or 0`
        -- fallback. v1 (state.lua pre-routing) reads state.params[paramId]
        -- directly. migrate.lua (Phase 9) seeds defaults at pset load so the
        -- fallback is dead code that would silently mask missing-param bugs.
        local current = state.params[routed.id]
        local newValue = clamp(current + routed.delta, spec.min, spec.max)
        local newParams = shallowCopy(state.params)
        newParams[routed.id] = newValue
        local newState = withFields(state, { params = newParams })
        -- Issue #1 fix (BLOCKER): preserve v1 conditional-recompute guard
        -- VERBATIM. Recompute ONLY when EITHER current or new sounding_notes
        -- is non-empty. Unconditional recompute would break state.test.ts
        -- (encoder=99 no-op + clamp-with-empty-sounding_notes path) where
        -- chord_name must NOT change because no chord is sounding.
        -- 2026-05-13: also recompute when a chord is HELD but silent
        -- (Solo bass-mode case — active_root_stack non-empty, sounding empty).
        local stack = state.active_root_stack
        if #newState.sounding_notes > 0 or #state.sounding_notes > 0
           or (stack and #stack > 0) then
          newState = recomputeChord(newState)
        end
        local ring = ensureSeeded(undoRing_, state)
        ring = undo_mod.pushUndo(ring, newState)
        return { state = newState, undoRing = ring }
      end
    end
    -- Routing returned the action unchanged (alt-flagged, E1, or unknown
    -- encoder) — no kernel state mutation. Alt-mode encoder semantics are
    -- consumed at the UI layer; CYCLE_VIEW_MODE for K1+E1 is its own action
    -- type handled above.
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'SET_PARAM_DELTA' then
    -- 2026-05-12 — top-level SET_PARAM_DELTA. Mirrors the routed-from-ENCODER
    -- branch above (line ~1341) but invocable directly: MIDI CC mappings emit
    -- this action from lib/io/midi_input.lua for relative-binary encoders
    -- (e.g. Arturia Minilab main encoder CC 28). Existing encoder_routing
    -- continues to emit it nested inside ENCODER_DELTA — both paths now share
    -- the same value-clamp + conditional-recompute semantics.
    local spec = param_spec.PARAMS[action.id]
    if spec ~= nil then
      local current = state.params[action.id]
      local newValue = clamp(current + action.delta, spec.min, spec.max)
      local newParams = shallowCopy(state.params)
      newParams[action.id] = newValue
      local newState = withFields(state, { params = newParams })
      -- Conditional recompute: only when a chord is currently sounding or
      -- the param change might affect future sounding (e.g. octave change
      -- while chord-type pad still held). Matches the encoder branch.
      -- 2026-05-13: also recompute when a chord is HELD but silent
      -- (Solo bass-mode case — active_root_stack non-empty, sounding empty).
      local stack = state.active_root_stack
      if #newState.sounding_notes > 0 or #state.sounding_notes > 0
         or (stack and #stack > 0) then
        newState = recomputeChord(newState)
      end
      local ring = ensureSeeded(undoRing_, state)
      ring = undo_mod.pushUndo(ring, newState)
      return { state = newState, undoRing = ring }
    end
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'TAP_TEMPO' then
    -- Pure no-op: tap timing is handled by the audio adapter. The kernel
    -- deliberately stores no tap state — keeps the reducer free of
    -- wall-clock dependencies.
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'KEY_LONG_PRESS' then
    -- Only K3-long has a consumer post-CLEANUP-01: toggle perf_lock.
    -- (K1 + K2 long-press scaffolding deleted alongside the deprecated
    -- K1 alt-modifier and K2/K3 short-press UNDO/REDO paths.)
    if action.key == 3 then
      local newParams = shallowCopy(state.params)
      newParams.perf_lock = (state.params.perf_lock == 1) and 0 or 1
      local newState = withFields(state, { params = newParams })
      local ring = ensureSeeded(undoRing_, state)
      ring = undo_mod.pushUndo(ring, newState)
      return { state = newState, undoRing = ring }
    end
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'TOGGLE_PARAM' then
    -- Audit Item 12 (2026-05-11) — Design spec §5.3 per-screen K2 bindings.
    -- Toggle a 0/1 param. Clamps + persists via the standard SET_PARAM path.
    -- The control_router emits TOGGLE_PARAM{id} on K2-short when the active
    -- view has a toggle binding. Currently used for:
    --   * bass_enabled (Bass view, view_mode=4)
    --   * key_mode     (Key view,  view_mode=5)
    --   * beats_running (BPM+Beats view, view_mode=6)
    local spec = param_spec.PARAMS[action.id]
    if spec == nil then return { state = state, undoRing = undoRing_ } end
    local current = state.params[action.id]
    if current == nil then current = spec.default or 0 end
    local newParams = shallowCopy(state.params)
    newParams[action.id] = (current == 1) and 0 or 1
    local newState = withFields(state, { params = newParams })
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'PLAY_HINT_CHORD' then
    -- Phase 6 (2026-05-10): K2/K3 trigger from the diatonic hint view.
    -- Sets root + chord_type + voicing_dial in one shot and forces a
    -- recompute (chord plays via downstream apply_audio dispatch). Bypasses
    -- the strict-mode "chord-type pad must be held" gate since the hint
    -- view doesn't have a pad-press metaphor — this IS the trigger.
    local newParams = shallowCopy(state.params)
    if action.root ~= nil then newParams.root = action.root end
    if action.chord_type ~= nil then newParams.chord_type = action.chord_type end
    if action.voicing_dial ~= nil then
      newParams.voicing_dial = clamp(action.voicing_dial,
        param_spec.PARAMS.voicing_dial.min,
        param_spec.PARAMS.voicing_dial.max)
    end
    -- Clear extension bits so the suggestion plays as a clean triad
    -- (caller can extension-press afterward if desired).
    newParams.extensions_normal = 0
    newParams.extensions_spicy = 0
    local newState = withFields(state, {
      params = newParams,
      anchor = newParams.root,
    })
    newState = recomputeChord(newState)
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'CYCLE_PARAM' then
    -- 2026-05-13 — generic cycle action. Reads param spec, advances by
    -- delta=1 (default), wraps at max+1 → min. Used by the Minilab Shift
    -- + pad combos for "cycle to next perf_mode / next play_style / etc."
    -- Mirrors CYCLE_VIEW_MODE's wrap semantics but parameterized.
    local id = action.id
    if id ~= nil and param_spec.PARAMS[id] ~= nil then
      local spec = param_spec.PARAMS[id]
      local mod = (spec.max - spec.min + 1)
      local current = state.params[id] or spec.default or spec.min
      local d = action.delta or 1
      local next_val = ((current - spec.min + d) % mod) + spec.min
      local newParams = shallowCopy(state.params)
      newParams[id] = next_val
      local newState = withFields(state, { params = newParams })
      -- Cycle params that affect chord shape (perf_mode, etc.) follow the
      -- same conditional-recompute rule as SET_PARAM_DELTA — only fire
      -- when a chord is actually held / sounding.
      if SET_PARAM_RECOMPUTE_IDS[id]
         and (#newState.sounding_notes > 0 or #state.sounding_notes > 0) then
        newState = recomputeChord(newState)
      end
      local ring = ensureSeeded(undoRing_, state)
      ring = undo_mod.pushUndo(ring, newState)
      return { state = newState, undoRing = ring }
    end
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'CYCLE_VIEW_MODE' then
    -- E1 alone cycles view_mode (post-CLEANUP-01: K1+E1 alt-path removed).
    local mod = (param_spec.PARAMS.view_mode.max + 1)   -- Phase 6: max=7 → 0..7 wrap (8 views)
    local current = state.params.view_mode or 0
    local d = action.delta or 0
    -- Defensive negative-modulo: Lua's % with negatives may yield negative
    -- (e.g. (-1) % 6 == -1 on some impls); the +mod%mod fold normalizes.
    local nextVm = ((current + d) % mod + mod) % mod
    local newParams = shallowCopy(state.params)
    newParams.view_mode = nextVm
    local newState = withFields(state, { params = newParams })
    -- view_mode is a pure-display param — no recomputeChord.
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'SPLIT_GESTURE_TIMEOUT' then
    -- Audit Item 9 (2026-05-11) — Design spec §2.3: SET_SPLIT_MODE has a
    -- 3-sec idle timeout. Fired by the timer in crocus.lua when no root
    -- press arrives to consume the set_split_active flag. Pure reducer:
    -- clears the flag, no chord recompute, no audio side effect.
    if state.set_split_active then
      return { state = withFields(state, { set_split_active = false }), undoRing = undoRing_ }
    end
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'ENTER_QUICK_KEY' then
    -- Phase 5 (P5 / T5.3, 2026-05-11): Design spec §5.4 step 2 — K2-long on
    -- Home OR Key screen enters QUICK_KEY mode. The control_router emits
    -- ENTER_QUICK_KEY via the K2_LONG_BY_VIEW table (T5.4). action.now
    -- carries the wall-clock seconds for timeout comparison (T5.5 timer
    -- arms a clock.sleep using state.params.modal_auto_dismiss_sec).
    local newState = withFields(state, {
      quick_key = { active = true, entered_at = action.now or 0 },
    })
    -- No recomputeChord — QUICK_KEY is a UI-modal state.
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'QUICK_KEY_TIMEOUT' then
    -- Phase 5 (P5 / T5.3 + T5.5, 2026-05-11): Design spec §5.4 step 4 —
    -- idle timeout after `modal_auto_dismiss_sec` clears QUICK_KEY without
    -- changes. Fired by the timer in crocus.lua. Pure reducer: clears the
    -- active flag, no other state mutation, no chord recompute.
    if state.quick_key and state.quick_key.active then
      return {
        state = withFields(state, {
          quick_key = { active = false, entered_at = state.quick_key.entered_at },
        }),
        undoRing = undoRing_,
      }
    end
    return { state = state, undoRing = undoRing_ }

  elseif atype == 'CYCLE_HINT_PAGE' then
    -- Phase 6 (P6 / T6.4, 2026-05-11): Spec §6.1 — K2-short on Hint view
    -- cycles pages 1→2→3→4→1 (triads / 7th chords / subs / modal interchange).
    -- Emitted by control_router K2_SHORT_ACTION_BY_VIEW[2]. Pure: no chord
    -- recompute. hint_page is transient (not pset-saved).
    local current = state.hint_page or 1
    local next_page = current + 1
    if next_page > 4 then next_page = 1 end
    return {
      state = withFields(state, { hint_page = next_page }),
      undoRing = undoRing_,
    }

  elseif atype == 'OPTIONS_E2_DELTA' then
    -- Phase 6 (P6 / T6.7, 2026-05-11): Spec §5.3 Options — E2 scrolls cursor.
    -- options_cursor is 1..OPTIONS_ENTRIES (the view holds the entries list;
    -- the kernel just bumps the index and clamps to [1, action.max] where
    -- the router/view supplies action.max). Pure: no chord recompute.
    local cursor = state.options_cursor or 1
    -- Modal-scales refactor (2026-05-11): Options gained a scale_mode entry,
    -- now 11 entries total. The router/view supplies action.max; default
    -- bumped to 11 so a caller that forgets it doesn't truncate at the
    -- pre-refactor 10.
    local max = action.max or 11
    cursor = cursor + (action.delta or 0)
    if cursor < 1 then cursor = 1 end
    if cursor > max then cursor = max end
    return {
      state = withFields(state, { options_cursor = cursor }),
      undoRing = undoRing_,
    }

  elseif atype == 'OPTIONS_E3_DELTA' then
    -- Phase 6 (P6 / T6.7, 2026-05-11): Spec §5.3 Options — E3 adjusts the
    -- selected entry's value. The view supplies action.param_id at dispatch
    -- time (looked up from options_cursor → entries[cursor].param_id). The
    -- reducer applies a clamped delta to that param using the standard
    -- SET_PARAM_DELTA logic (without the conditional-recompute guard since
    -- Options edits are surface-only — voicing-affecting changes still
    -- recompute via the existing ENCODER_DELTA path when leaving Options).
    if action.param_id == nil then
      return { state = state, undoRing = undoRing_ }
    end
    local spec = param_spec.PARAMS[action.param_id]
    if spec == nil then return { state = state, undoRing = undoRing_ } end
    local current = state.params[action.param_id]
    if current == nil then current = spec.default or 0 end
    -- Modal-scales refactor (2026-05-11): scale_mode clamps family-aware
    -- (Major caps at 3; Minor at 5) — mirrors SET_PARAM scale_mode handler.
    local lo, hi = spec.min, spec.max
    if action.param_id == 'scale_mode' then
      local q = state.params.key_quality or 0
      local mode_hi = harmony.max_scale_mode(q)
      if hi > mode_hi then hi = mode_hi end
    end
    local newValue = clamp(current + (action.delta or 0), lo, hi)
    local newParams = shallowCopy(state.params)
    newParams[action.param_id] = newValue
    -- Modal-scales refactor: a key_quality edit via Options must also
    -- reset scale_mode if invalid for the new family.
    if action.param_id == 'key_quality' then
      local cur_mode = newParams.scale_mode or 0
      if not harmony.is_valid_scale_mode(newValue, cur_mode) then
        newParams.scale_mode = 0
      end
    end
    -- 2026-05-13 (user-reported scale-discoverability bug): auto-enable
    -- key_mode when the user explicitly edits any scale-related param via
    -- Options. Without this, changing scale_mode to "Lydian" produced no
    -- audible effect because the snap gate (key_mode) was off. Quick-Key
    -- already does this; making Options match avoids the trap. The user
    -- can still flip key_mode off explicitly via the new Options entry
    -- (the auto-enable only fires on scale-VALUE edits, not key_mode itself).
    local SCALE_AUTO_ENABLE = {
      scale_mode = true, key_root_pc = true, key_quality = true,
    }
    if SCALE_AUTO_ENABLE[action.param_id] and newParams.key_mode ~= 1 then
      newParams.key_mode = 1
    end
    local newState = withFields(state, { params = newParams })
    -- Preserve v1 conditional-recompute semantics: only recompute when chord
    -- is already sounding (matches ENCODER_DELTA handler).
    if #newState.sounding_notes > 0 or #state.sounding_notes > 0 then
      newState = recomputeChord(newState)
    end
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'CYCLE_TIME_SIG' then
    -- Phase 5 (P5 / T5.4, 2026-05-11): Design spec §5.3 BPM+Beats screen —
    -- "K3 long: cycle time_sig (4/4 → 3/4 → 6/8)". Emitted by control_router
    -- via K3_LONG_BY_VIEW[6]. Bumps state.params.time_sig by 1 mod 3
    -- (param_spec.PARAMS.time_sig.max = 2 → wrap 0..2). Pure: no recompute.
    local mod = param_spec.PARAMS.time_sig.max + 1   -- 3
    local current = state.params.time_sig or 0
    local newParams = shallowCopy(state.params)
    newParams.time_sig = ((current + 1) % mod + mod) % mod
    local newState = withFields(state, { params = newParams })
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, newState)
    return { state = newState, undoRing = ring }

  elseif atype == 'RESET_TO_DEFAULTS' then
    -- Phase 7 (P7 / T7.2, 2026-05-11): clean-break Reset gesture.
    -- Spec §7.3 (Reset-to-Orchid-defaults gesture) + §8.3 (Clean break: v2
    -- PSETs not v1-compatible). Emitted by:
    --   * crocus.lua arm_reset_timeout (R3 col 9 + R3 col 10 held ≥2s).
    --   * crocus.lua options K2-confirm dispatch (Options view "Reset to
    --     defaults" entry — see Phase 6 / T6.7 view_options + Phase 7 / T7.4).
    --
    -- Behavior:
    --   * params := param_spec.createDefaultState() (all params snap to defaults).
    --   * Transient performance fields cleared: active_root_stack, ext_note_map,
    --     quick_key, set_split_active, last_root_pad_x, sounding_notes,
    --     chord_name, bass_note, active_grid_keys.
    --   * Default UI cursors restored: hint_page=1, options_cursor=1.
    --   * Anchor + root_octave_offset reset to defaults (0 / 0).
    --   * perf_state reset (arp_index/dir/pattern_step).
    --   * voice_source reset to 'manual'.
    --   * Undo ring: the pre-reset state is pushed onto the ring so K2-undo
    --     (where wired) can return to the prior state — design decision per
    --     P7 plan ("a stray reset gesture should be recoverable").
    --   * NO chord recompute (sounding cleared; the engine_bridge consumer
    --     in crocus.lua observes the empty sounding_notes / nil bass_note
    --     and emits the necessary note_off envelope).
    local fresh = M.createInitialState()
    -- Stamp the fresh params with v6 explicitly (createDefaultState already
    -- does this via the schema_version=6 default, but be defensive — the
    -- caller may stamp newer/older if the param spec drifts).
    -- S3 (2026-05-11): bumped 5 → 6 alongside the perf_mode enum REORDER.
    fresh.params.schema_version = 6
    local ring = ensureSeeded(undoRing_, state)
    ring = undo_mod.pushUndo(ring, fresh)
    return { state = fresh, undoRing = ring }

  -- CLEANUP-02 (2026-05-10): ANCHOR_RESET and TOGGLE_DIATONIC_HINT actions
  -- removed (anchor_reset cell deprecated; diatonic_hint becomes a view).
  end

  -- Unknown action type: fall through; preserve state and ring.
  return { state = state, undoRing = undoRing_ }
end

-- Public dispatch wrapper.
function M.dispatch(state, action, undoRing_)
  return _dispatch_inner(state, action, undoRing_)
end

return M
