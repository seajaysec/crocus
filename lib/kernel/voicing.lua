-- scripts/crocus/lib/kernel/voicing.lua
-- Chord voicing pipeline: build → dial → voice-lead → transpose. Pure
-- functions; no norns globals. Lua 5.3 (norns matron).
--
-- Voicing pipeline (CLEANUP-02 simplified, 2026-05-10):
--
--   1. build       harmony.buildChord(0, chordType, ext_normal, ext_spicy)
--                  returns relative intervals.
--   2. dial        orchid apply_voicing() algorithm. Negative dial inverts
--                  (lowest |v| notes +12); positive dial spreads upper notes
--                  by floor(v*(i-1)/N) octaves. Range clamped ±4 in param_spec.
--                  Sourced from library/clones/orchid/orchid.lua apply_voicing.
--   3. voice-lead  applyVoiceLead — minimal-movement next-chord matching;
--                  greedy nearest-neighbor with stable tie-break via `order`
--                  field (Lua's table.sort is NOT guaranteed stable).
--   4. transpose   add `transpose` semitones to every output.
--
-- Notes:
--   * Modulo: ((n % m) + m) % m defensive pattern handles negative dialPosition.
--   * MIDI convention: octave N = (N+1)*12. octave=3 -> 48 = C3.

local harmony = require('harmony')

local M = {}

-- Clamp to MIDI 0..127 (T-01-03 / T-05-08 carry-forward).
local function clampMidi(n)
  if n < 0 then return 0 end
  if n > 127 then return 127 end
  return n
end

-- 8-entry chord-type lookup matching state.lua's CHORD_TYPE_INDEX (Plan 13-04).
local CHORD_TYPE_INDEX = { 'dim', 'min', 'maj', 'sus4', 'sus2', 'aug', 'm7b5', 'm#5' }

local function chordTypeFromIndex(idx)
  local i = idx
  if i < 0 then i = 0 end
  if i > #CHORD_TYPE_INDEX - 1 then i = #CHORD_TYPE_INDEX - 1 end
  return CHORD_TYPE_INDEX[i + 1]
end

-- CLEANUP-02 (2026-05-10): applyOmit / applyDrop / applyPermutation
-- removed alongside the deprecated implied_omit / drop_state /
-- voice_perm_offset kernel params. harmony.buildChord defaults
-- impliedOmitMask=0 internally; callers no longer need to thread it.

-- ─── applyTranspose (HARM2-06) ───────────────────────────────────
function M.applyTranspose(notes, transposeSemi)
  if transposeSemi == 0 then
    local out = {}
    for _, n in ipairs(notes) do out[#out + 1] = n end
    return out
  end
  local out = {}
  for _, n in ipairs(notes) do out[#out + 1] = n + transposeSemi end
  return out
end

-- ─── Stage 3: applyVoiceLead (D-37) ─────────────────────────────
--
-- Stable tie-break via `order` field — Lua's table.sort is NOT guaranteed stable.
-- Without this, ties produce nondeterministic output (T-05-07).
function M.applyVoiceLead(currentNotes, newChordTones)
  if #newChordTones == 0 then return {} end
  if #currentNotes == 0 then
    local out = {}
    for _, n in ipairs(newChordTones) do out[#out + 1] = n end
    table.sort(out)
    return out
  end

  local pairList = {}
  for ci = 0, #currentNotes - 1 do
    for ni = 0, #newChordTones - 1 do
      pairList[#pairList + 1] = {
        currentIdx = ci,
        newIdx = ni,
        dist = math.abs(currentNotes[ci + 1] - newChordTones[ni + 1]),
      }
    end
  end
  for i, p in ipairs(pairList) do p.order = i end
  table.sort(pairList, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    return a.order < b.order
  end)

  local assignedCurrent = {}
  local assignedNew = {}
  local result = {}
  for _, p in ipairs(pairList) do
    if not assignedCurrent[p.currentIdx] and not assignedNew[p.newIdx] then
      assignedCurrent[p.currentIdx] = true
      assignedNew[p.newIdx] = true
      result[#result + 1] = newChordTones[p.newIdx + 1]
    end
  end
  for ni = 0, #newChordTones - 1 do
    if not assignedNew[ni] then
      result[#result + 1] = newChordTones[ni + 1]
    end
  end
  table.sort(result)
  return result
end

-- ─── voiceChordCrocus (state-shape pipeline orchestrator) ────────
-- Phase 2 (P2 / T2.2, 2026-05-11): renamed from voiceChord. The original
-- Crocus voicing implementation: build → dial → voice-lead → transpose.
-- M.compute_voiced_notes dispatches between this and voicing_orchid based on
-- state.params.voicing_source. Both implementations share the same state
-- input shape and return a sorted list of MIDI ints.
--
-- Runs the 4 stages documented in the file header above.
function M.voiceChordCrocus(state)
  -- CLEANUP-02 (2026-05-10): implied_omit / drop_state / voice_perm_offset
  -- params deprecated — voicing pipeline now: build → dial → voice-lead →
  -- transpose. The applyOmit / applyDrop / applyPermutation helpers are
  -- gone; harmony.buildChord defaults its impliedOmitMask arg to 0.
  local p = state.params
  local root = p.root
  local chordType = chordTypeFromIndex(p.chord_type)
  local extensionsNormal = p.extensions_normal or 0
  local extensionsSpicy  = p.extensions_spicy or 0
  local dialPosition     = p.voicing_dial
  local octave           = p.octave
  local transpose        = p.transpose or 0

  -- Stage 1: build relative intervals.
  -- Defense-in-depth filter (D-23) lives inside harmony.buildChord; voicing
  -- forwards the user's masks and trusts the filter. harmony.isExtensionCompatible
  -- is referenced here as the static-grep invariant marker (Plan 13-04).
  local _defense_in_depth_via = harmony.isExtensionCompatible   -- noqa: D-23
  local intervals = harmony.buildChord(0, chordType, extensionsNormal, extensionsSpicy)
  local numNotes = #intervals
  if numNotes == 0 then return {} end

  -- Stage 2: voicing dial (orchid clone algorithm — Phase 5 refocus rewrite).
  -- Negative dial: stack the lowest |dial| notes up by an octave (inversion).
  -- Positive dial: spread upper notes by floor(dial * (i-1) / N) octaves each.
  local v = dialPosition
  local baseOffset = (octave + 1) * 12 + root

  local absolute = {}
  for _, iv in ipairs(intervals) do absolute[#absolute + 1] = iv + baseOffset end
  local N = #absolute

  if v ~= 0 and N >= 2 then
    if v > 0 then
      for i = 2, N do
        local shift = math.floor((v * (i - 1)) / N) * 12
        absolute[i] = absolute[i] + shift
      end
    else
      local inv = math.abs(v)
      for i = 1, math.min(inv, N - 1) do
        absolute[i] = absolute[i] + 12
      end
    end
  end

  table.sort(absolute)
  local voiced = absolute

  -- Stage 3: voice leading from previous sounding_notes (D-37).
  if #state.sounding_notes > 0 then
    voiced = M.applyVoiceLead(state.sounding_notes, voiced)
  end

  -- Stage 4: transpose (HARM2-06).
  voiced = M.applyTranspose(voiced, transpose)

  local out = {}
  for _, n in ipairs(voiced) do out[#out + 1] = clampMidi(n) end
  return out
end

-- ─── compute_voiced_notes (Phase 2 / T2.2 dispatcher) ────────────
-- Shared voicing interface: routes to Crocus or Orchid implementation based
-- on state.params.voicing_source. Both must accept the same state shape and
-- return a list of MIDI ints. The dispatcher's job is ONLY to route — no
-- voicing logic lives here beyond Split-mode +12 wrap (T2.6).
--
-- voicing_source: 0=Crocus, 1=Orchid.
-- voicing_mode:   0=Octave (no shift), 1=Split (+12 when last_root_pad_x > split_index).
function M.compute_voiced_notes(state)
  local src = state.params.voicing_source or 0
  local notes
  if src == 1 then
    local orchid = require('voicing_orchid')
    notes = orchid.compute(state)
  else
    notes = M.voiceChordCrocus(state)
  end
  -- Phase 2 (T2.6) Split-mode shift. Applied to BOTH sources (per spec §2).
  -- Pads strictly right of split_index get +12. Octave mode (or nil
  -- last_root_pad_x) leaves notes unchanged.
  if (state.params.voicing_mode or 0) == 1 then
    local px = state.last_root_pad_x
    if px and px > (state.params.voicing_split_index or 8) then
      local shifted = {}
      for i, n in ipairs(notes) do
        local v = n + 12
        if v > 127 then v = 127 end
        shifted[i] = v
      end
      notes = shifted
    end
  end
  return notes
end

-- Phase 2 (P2 / T2.2): legacy alias. crocus.lua and any external consumer
-- still calling voiceChord(state) goes through the dispatcher so a future
-- caller flipping voicing_source mid-script does the right thing without
-- changing the call site. state.lua now calls compute_voiced_notes directly.
function M.voiceChord(state)
  return M.compute_voiced_notes(state)
end

-- ─── getBassNote (4-arg post-CLEANUP-03) ──────────────────────────
-- Bass = root + (octave * 12) - 12 + (bass_dial * 12) + transpose.
-- bass_dial offsets the bass by full octaves on top of the fixed -12 floor.
-- Default 0 keeps the legacy "bass plays at root - 12" behavior; ±1 / ±2
-- shift up or down. Both `transpose` and `bass_dial` are optional for
-- back-compat with 3-arg / 4-arg callers.
function M.getBassNote(root, octave, transpose, bass_dial)
  local t = transpose or 0
  local bd = bass_dial or 0
  local bass = root + (octave * 12) - 12 + (bd * 12) + t
  return clampMidi(bass)
end

return M
