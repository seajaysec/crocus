-- scripts/crocus/lib/kernel/harmony.lua
-- Scales, chord-type triads, extension bitfields, and chord-name rendering.
-- Pure data + pure functions; no norns globals. Lua 5.3 (norns matron).
--
-- Provenance (see SOURCES.md):
--   * Scale interval tables adapted from dreamsequence theory.lookup_scales (GPL-3.0, @dstroud).
--   * 4 v1 chord-type triads adapted from dreamsequence theory.chords (GPL-3.0, @dstroud).
--   * 4 new v2 spicy types (sus2/aug/m7b5/m#5) per crocus_spec.md §"Spicy types".
--   * Bitfield interval tables (EXTENSION_NORMAL_INTERVALS, EXTENSION_SPICY_INTERVALS)
--     designed for multi-extension stacking (HARM2-01).
--   * isExtensionCompatible incompatibility table per CONTEXT D-22 (USER-LOCKED).
--   * snapRootToScale per CONTEXT D-26 (GRID2-08 hook).
--
-- Notes:
--   * chordName uses ((n % 12) + 12) % 12 defensively (negative-modulo guard).
--   * 'm#5' in CHORD_TYPES uses bracketed key form ('#' is not a Lua identifier char).
--   * Bitwise ops (`&`, `|`, `<<`, `>>`) are Lua 5.3+ syntax (norns matron supports natively).
--     (Note `~=` is Lua's NOT-EQUAL operator, not XOR.)
--   * buildChord output uses a seen-table to dedupe pitch classes (defense in depth).
--   * Spicy chord-type display uses literal Unicode UTF-8 bytes (♭ U+266D, ♯ U+266F).

local M = {}

-- ─── Root Names ─────────────────────────────────────────────────────
-- Sharps for C#, F#; flats for Eb, Ab, Bb (per common convention).
M.ROOT_NAMES = {
  'C', 'C#', 'D', 'Eb', 'E', 'F', 'F#', 'G', 'Ab', 'A', 'Bb', 'B',
}

-- ─── Scale Families ─────────────────────────────────────────────────
-- Modal-scales refactor (2026-05-11): replaced flat 11-entry M.SCALES with
-- a two-axis lookup keyed on (key_quality, scale_mode). Per
-- reference/orchid-clones/findings/modal-scales-extension.md, modal scales
-- are an extension axis ORTHOGONAL to the major/minor binary that Quick-Key
-- writes. Chromatic is DROPPED — "no scale filtering" is now key_mode=0.
--
-- key_quality = 0 (Major family): scale_mode 0..3 = Natural / Lydian /
--   Mixolydian / Harmonic Major (4 modes total).
-- key_quality = 1 (Minor family): scale_mode 0..5 = Natural / Dorian /
--   Phrygian / Locrian / Harmonic Minor / Melodic Minor (6 modes total).
--
-- Each entry carries name, 3-letter suffix (empty for Natural; rendered in
-- the OLED key indicator per spec §19.2), intervals (semitones from tonic),
-- and diatonic chord-quality per scale degree (1..7).
M.SCALE_FAMILIES = {
  [0] = {  -- Major family
    [0] = { name = 'Natural',    suffix = '',    intervals = { 0, 2, 4, 5, 7, 9, 11 },
            diatonic = { 'maj', 'min', 'min', 'maj', 'maj', 'min', 'dim' } },
    [1] = { name = 'Lydian',     suffix = 'lyd', intervals = { 0, 2, 4, 6, 7, 9, 11 },
            diatonic = { 'maj', 'maj', 'min', 'dim', 'maj', 'min', 'min' } },
    [2] = { name = 'Mixolydian', suffix = 'mix', intervals = { 0, 2, 4, 5, 7, 9, 10 },
            diatonic = { 'maj', 'min', 'dim', 'maj', 'min', 'min', 'maj' } },
    [3] = { name = 'Harmonic',   suffix = 'har', intervals = { 0, 2, 4, 5, 7, 8, 11 },
            diatonic = { 'maj', 'dim', 'min', 'min', 'maj', 'aug', 'dim' } },  -- Harmonic Major
    -- 2026-05-13 (user-requested): Major Pentatonic. 5-note scale; diatonic
    -- chord table extended to 7 slots by repeating the last entry so callers
    -- that iterate 1..7 (getScaleDegrees + grid_layout brightness) don't
    -- index nil. snapRootToScale handles the 5-vs-7 interval count natively.
    [4] = { name = 'Pentatonic', suffix = 'pen', intervals = { 0, 2, 4, 7, 9 },
            diatonic = { 'maj', 'min', 'min', 'maj', 'min', 'maj', 'min' } },
  },
  [1] = {  -- Minor family
    [0] = { name = 'Natural',    suffix = '',    intervals = { 0, 2, 3, 5, 7, 8, 10 },
            diatonic = { 'min', 'dim', 'maj', 'min', 'min', 'maj', 'maj' } },
    [1] = { name = 'Dorian',     suffix = 'dor', intervals = { 0, 2, 3, 5, 7, 9, 10 },
            diatonic = { 'min', 'min', 'maj', 'maj', 'min', 'dim', 'maj' } },
    [2] = { name = 'Phrygian',   suffix = 'phr', intervals = { 0, 1, 3, 5, 7, 8, 10 },
            diatonic = { 'min', 'maj', 'maj', 'min', 'dim', 'maj', 'min' } },
    [3] = { name = 'Locrian',    suffix = 'loc', intervals = { 0, 1, 3, 5, 6, 8, 10 },
            diatonic = { 'dim', 'maj', 'min', 'min', 'maj', 'maj', 'min' } },
    [4] = { name = 'Harmonic',   suffix = 'har', intervals = { 0, 2, 3, 5, 7, 8, 11 },
            diatonic = { 'min', 'dim', 'aug', 'min', 'maj', 'maj', 'dim' } },  -- Harmonic Minor
    [5] = { name = 'Melodic',    suffix = 'mel', intervals = { 0, 2, 3, 5, 7, 9, 11 },
            diatonic = { 'min', 'min', 'aug', 'maj', 'maj', 'dim', 'dim' } },  -- Melodic Minor (ascending)
    -- 2026-05-13 (user-requested): Minor Pentatonic + Blues. Same diatonic
    -- table extension trick as Major Pentatonic above.
    [6] = { name = 'Pentatonic', suffix = 'pen', intervals = { 0, 3, 5, 7, 10 },
            diatonic = { 'min', 'maj', 'min', 'maj', 'min', 'maj', 'min' } },
    [7] = { name = 'Blues',      suffix = 'blu', intervals = { 0, 3, 5, 6, 7, 10 },
            diatonic = { 'min', 'maj', 'dim', 'maj', 'maj', 'min', 'min' } },  -- minor pent + b5
  },
}

--- Resolve the scale entry for a (key_quality, scale_mode) pair.
-- Defensive: invalid mode falls back to the family's Natural (mode 0); an
-- invalid quality returns nil (caller decides whether to fall back).
-- @param key_quality int  0=Major, 1=Minor.
-- @param scale_mode  int  per-family mode index.
-- @return table?         { name, suffix, intervals, diatonic } or nil.
function M.scale(key_quality, scale_mode)
  local family = M.SCALE_FAMILIES[key_quality]
  if not family then return nil end
  return family[scale_mode] or family[0]
end

--- Max valid scale_mode for a quality. Major: 3 (4 modes 0..3). Minor: 5.
function M.max_scale_mode(key_quality)
  -- 2026-05-13: extended Major 3→4 (Pentatonic), Minor 5→7 (Pentatonic, Blues).
  if key_quality == 0 then return 4 end
  if key_quality == 1 then return 7 end
  return 0
end

--- True when scale_mode is in range for the given quality.
function M.is_valid_scale_mode(key_quality, scale_mode)
  if scale_mode == nil then return false end
  if scale_mode < 0 then return false end
  return scale_mode <= M.max_scale_mode(key_quality)
end

-- ─── Chord Types ────────────────────────────────────────────────────
-- 8 entries per HARM2-02 + crocus_spec.md §"Spicy types".
-- 'sus4' replaces v1 'sus' (rename per CONTEXT 'Specifics' clean isolated commit).
-- 'm#5' uses bracketed key (# is not a Lua identifier char).
M.CHORD_TYPES = {
  dim     = { 0, 3, 6 },
  min     = { 0, 3, 7 },
  maj     = { 0, 4, 7 },
  sus4    = { 0, 5, 7 },
  sus2    = { 0, 2, 7 },
  aug     = { 0, 4, 8 },
  m7b5    = { 0, 3, 6, 10 },   -- baked-in m7 (D-22 incompatibility implication)
  ['m#5'] = { 0, 3, 8 },
}

-- ─── Bitfield Extension Intervals (HARM2-01) ───────────────────────
-- All keys are STRINGS (see header note about JSON encoder constraint).
-- bit 0 = m7 (10), bit 1 = M7 (11), bit 2 = 9 (14), bit 3 = 13 (21)
M.EXTENSION_NORMAL_INTERVALS = { m7 = 10, M7 = 11, ['9'] = 14, ['13'] = 21 }
-- S2 (2026-05-11, crocus-spec-alignment.md §S2): swapped natural 11 (interval
-- 17) for #9 (interval 15) so the Hendrix chord 7#9 = [0,4,7,10,15] is
-- reachable per spec §6.3 Secret Chords. Bank now reads as a tidy "altered
-- tensions" cluster: b9 / #9 / #11 / b13 (all alterations of diatonic tones).
-- bit 0 = b9 (13), bit 1 = #9 (15), bit 2 = #11 (18), bit 3 = b13 (20)
M.EXTENSION_SPICY_INTERVALS  = { b9 = 13, ['#9'] = 15, ['#11'] = 18, b13 = 20 }

-- Bit-positional name lookups (ordered iteration for buildChord + chordName).
-- All-string for consistency; iteration via 0-based bit indexing maps to 1-based Lua slot.
local NORMAL_BIT_NAMES = { 'm7', 'M7', '9', '13' }       -- index 1..4 maps to bit 0..3
-- S2 spicy bank: post-swap order (b9, #9, #11, b13).
local SPICY_BIT_NAMES  = { 'b9', '#9', '#11', 'b13' }

-- Phase 1 (P1 / T1.6, 2026-05-11): expose bit-name arrays for Add Note
-- pairing. Callers shouldn't iterate these directly — use extension_interval
-- below — but they're exported as a stable view for tooling / diagnostics.
M.NORMAL_BIT_NAMES = NORMAL_BIT_NAMES
M.SPICY_BIT_NAMES  = SPICY_BIT_NAMES

-- ─── Display name fragments ────────────────────────────────────────
-- Spicy types use literal Unicode UTF-8 bytes (♭ U+266D, ♯ U+266F) per D-21.
local CHORD_TYPE_DISPLAY = {
  dim     = 'dim',
  min     = 'm',
  maj     = '',
  sus4    = 'sus4',
  sus2    = 'sus2',
  aug     = 'aug',
  m7b5    = 'm7♭5',
  ['m#5'] = 'm♯5',
}

-- m7 displays as '7' (so "C7" not "Cm7m7"; same convention as v1).
local EXTENSION_NORMAL_DISPLAY = { m7 = '7', M7 = 'M7', ['9'] = '9', ['13'] = '13' }
-- S2 (2026-05-11): natural-11 entry removed; '#9' added.
local EXTENSION_SPICY_DISPLAY  = { b9 = 'b9', ['#9'] = '#9', ['#11'] = '#11', b13 = 'b13' }

-- ─── isExtensionCompatible (D-22 USER-LOCKED) ──────────────────────
-- Per CONTEXT D-22 verbatim incompatibility table:
--
-- Pitch-class duplicates (DISABLE):
--   m7b5 + m7   — m7b5 has m7 baked in → would double the b♭7 pitch class
--   sus2 + 9    — sus2's 2 = 9 same pitch class
--
-- Enharmonic conflicts (DISABLE):
--   aug + b13   — aug's #5 = b13 same pitch class
--   m#5 + b13   — m#5's #5 = b13 same pitch class
--
-- S2 (2026-05-11, crocus-spec-alignment.md §S2): removed `sus4 + 11` rule
-- (natural 11 no longer in the spicy bank; replaced by #9). Per the spec doc
-- author's audit: no new #9 incompatibility entries needed. #9 (+15) shares
-- pitch class with min/m7b5/m#5's baked m3 (+3), but the spec treats this
-- octave-displaced doubling as legitimate voicing color — the Hendrix chord
-- itself (maj+m7+#9) intentionally stacks M3 (+4) and m3-octave-up (+15).
-- (The spec-author-blocked duplicates above — sus2+9, m7b5+m7 — were
-- judged distinct cases and remain USER-LOCKED.)
--
-- All other pairs return true (even dissonant — user is free to stack).
function M.isExtensionCompatible(chordType, extName)
  if chordType == 'm7b5' and extName == 'm7'  then return false end
  if chordType == 'sus2' and extName == '9'   then return false end
  if chordType == 'aug'  and extName == 'b13' then return false end
  if chordType == 'm#5'  and extName == 'b13' then return false end
  return true
end

-- ─── snapRootToScale (D-26 / GRID2-08 hook) ────────────────────────
-- Returns the nearest in-scale semitone (round-half-down toward keyRootPc).
--
-- Modal-scales refactor (2026-05-11): signature changed from
--   snapRootToScale(rootSemi, scaleIndex, keyRootPc)
-- to
--   snapRootToScale(rootSemi, key_quality, scale_mode, keyRootPc)
-- to consume the two-axis scale lookup. Algorithm body unchanged.
--
-- Phase 5 reopen lineage: `keyRootPc` is OPTIONAL (default 0). It is the
-- pitch class of the scale's tonic — the "Key Root." When set, the snap
-- math interprets the scale as rooted at keyRootPc rather than at C.
-- Example: snapRootToScale(7, 0, 0, 5) snaps G against F-major (intervals
-- { F, G, A, Bb, C, D, E }) → G is already in F-major → returns 7.
--
-- Algorithm: shift the input pc into scale-relative space (subtract keyRootPc
-- mod 12), snap to the scale's intervals (which are relative to tonic 0),
-- then shift back (add keyRootPc mod 12).
function M.snapRootToScale(rootSemi, key_quality, scale_mode, keyRootPc)
  local scale = M.scale(key_quality, scale_mode)
  if scale == nil then return rootSemi end
  local k = ((((keyRootPc or 0) % 12) + 12) % 12)
  local r = ((((rootSemi - k) % 12) + 12) % 12)
  local best = scale.intervals[1]
  local bestDist = math.abs(r - scale.intervals[1])
  for i = 2, #scale.intervals do
    local iv = scale.intervals[i]
    local d = math.abs(r - iv)
    -- Round-half-down toward tonic: strict less-than; equal distances keep
    -- the earlier (lower-pitched) interval.
    if d < bestDist then
      best = iv
      bestDist = d
    end
  end
  return (best + k) % 12
end

-- ─── buildChord (HARM2-01) ─────────────────────────────────────────
-- Builds a chord as relative semitone offsets from root.
--
-- Pipeline ordering inside buildChord (NOT the voicing pipeline):
--   1. start with chord-type triad intervals
--   2. union extensions from EXTENSION_NORMAL_INTERVALS by bit
--   3. union extensions from EXTENSION_SPICY_INTERVALS by bit
--   4. defense-in-depth: drop any bit whose extName fails isExtensionCompatible (D-23)
--   5. apply impliedOmitMask: drop chord-type-aware {root, 3rd, 5th} (D-16)
--   6. add `root` to every interval, dedupe, sort ascending
function M.buildChord(root, chordType, extensionsNormalMask, extensionsSpicyMask, impliedOmitMask)
  -- CLEANUP-02 (2026-05-10): impliedOmitMask is now optional; defaults to 0
  -- (no omits) since the implied_omit kernel param is deprecated. Existing
  -- 5-arg callers continue to work; new callers can drop the arg.
  impliedOmitMask = impliedOmitMask or 0
  local triad = M.CHORD_TYPES[chordType]
  if triad == nil then
    error("Invalid chordType: " .. tostring(chordType))
  end
  local intervals = {}
  for _, iv in ipairs(triad) do intervals[#intervals + 1] = iv end

  -- Stage 2-3: union extensions by bit, drop incompatible (D-23 defense in depth).
  -- S1 refactor (2026-05-11, crocus-spec-alignment.md): route every extension
  -- bit through M.extension_interval so chord-type-specific overrides
  -- (currently the Orchid Dim+m7 = +9 override per spec §6.2) apply uniformly
  -- here AND in the Add Note path. Single source of truth: any future
  -- (chord_type, bank, name)-keyed override added to extension_interval will
  -- automatically take effect in buildChord without parallel edits.
  for bit = 0, 3 do
    if (extensionsNormalMask & (1 << bit)) ~= 0 then
      local iv = M.extension_interval(chordType, 'normal', bit)
      if iv ~= nil then intervals[#intervals + 1] = iv end
    end
  end
  for bit = 0, 3 do
    if (extensionsSpicyMask & (1 << bit)) ~= 0 then
      local iv = M.extension_interval(chordType, 'spicy', bit)
      if iv ~= nil then intervals[#intervals + 1] = iv end
    end
  end

  -- Stage 5: implied-omit (D-16). bit 0=root (triad[1]), bit 1=3rd (triad[2]), bit 2=5th (triad[3]).
  local filtered
  if impliedOmitMask == 0 then
    filtered = intervals
  else
    local omitSet = {}
    if (impliedOmitMask & 1) ~= 0 then omitSet[triad[1]] = true end
    if (impliedOmitMask & 2) ~= 0 and #triad >= 2 then omitSet[triad[2]] = true end
    if (impliedOmitMask & 4) ~= 0 and #triad >= 3 then omitSet[triad[3]] = true end
    filtered = {}
    for _, iv in ipairs(intervals) do
      if not omitSet[iv] then filtered[#filtered + 1] = iv end
    end
  end

  -- Stage 6: add root, dedupe (set semantics — harmless; preserves TS↔Lua parity), sort.
  local seen = {}
  local out = {}
  for _, iv in ipairs(filtered) do
    local n = root + iv
    if not seen[n] then
      seen[n] = true
      out[#out + 1] = n
    end
  end
  table.sort(out)
  return out
end

-- ─── extension_interval (Phase 1 / T1.6 — Add Note) ───────────────
-- Returns the semitone interval added by a given extension bit, given the
-- current chord_type. Respects the isExtensionCompatible incompatibility
-- table (D-22) — incompatible bits return nil so the reducer's Add Note path
-- silently no-ops on disabled extensions (same as buildChord ignoring them).
--
-- This helper is the single source of truth for "what midi offset does
-- extension (bank, bit) contribute right now?" Used by state.lua when
-- extension_addition = Add Note: the reducer emits ONE note at
--   active_root_midi + extension_interval(chord_type, bank, bit) + transpose
-- instead of recomputing the whole chord.
--
-- @param chord_type string  one of CHORD_TYPES keys (dim/min/maj/sus4/sus2/aug/m7b5/m#5)
-- @param bank       string  'normal' or 'spicy'
-- @param bit        number  0..3
-- @return number|nil  semitone offset (e.g. 14 for normal/2 = '9'), or nil if incompatible
function M.extension_interval(chord_type, bank, bit)
  -- Reviewer-fix (M3, 2026-05-11): guard unknown chord types. Without this
  -- check, an unknown chord_type would slip past isExtensionCompatible (which
  -- returns true for unmatched types via its permissive default) and yield a
  -- non-nil interval — a silent fail-open.
  if not M.CHORD_TYPES[chord_type] then return nil end
  if bit < 0 or bit > 3 then return nil end
  local name
  if bank == 'normal' then
    name = NORMAL_BIT_NAMES[bit + 1]
  elseif bank == 'spicy' then
    name = SPICY_BIT_NAMES[bit + 1]
  else
    return nil
  end
  if name == nil then return nil end
  if not M.isExtensionCompatible(chord_type, name) then return nil end
  -- S1 (2026-05-11, crocus-spec-alignment.md / spec §6.2): Orchid Dim+m7
  -- override. The m7 button on a Dim triad produces the fully-diminished
  -- seventh (bb7 = +9), not a half-diminished m7♭5 (+10). Without this
  -- override, Cdim7 = [0, 3, 6, 9] is unreachable: the half-diminished
  -- result [0, 3, 6, 10] is already exposed via the m7b5 chord-type pad,
  -- so the manual-named "Cdim7" sound has no path. The dim triad lacking
  -- a baked-in 7th is what makes this override NECESSARY (not implicit).
  if chord_type == 'dim' and bank == 'normal' and name == 'm7' then
    return 9
  end
  if bank == 'normal' then
    return M.EXTENSION_NORMAL_INTERVALS[name]
  end
  return M.EXTENSION_SPICY_INTERVALS[name]
end

-- ─── chordName (HARM2-07 / D-21 / D-18) ────────────────────────────
-- Render a chord name per crocus_spec.md §6.4.
--
-- Rules per D-21:
--   * popcount(extensionsNormalMask | extensionsSpicyMask) determines the suffix:
--     0 ext: pure chord-type display ('C', 'Cm', 'Csus2', 'Cm7♭5')
--     1-2 ext: superscripted concatenation ('CM7', 'CM79', 'Cm7b9')
--     3 ext:   literal 'JAZZ' suffix
--     4+ ext:  literal 'WTF' suffix (defensive clamp covers >4)
--
-- Rules per D-18 (implied-omit suffix):
--   AFTER ext text, append (no1) / (no3) / (no5); multi: (no1,3) etc.
function M.chordName(root, chordType, extensionsNormalMask, extensionsSpicyMask, impliedOmitMask)
  -- CLEANUP-02 (2026-05-10): impliedOmitMask optional (defaults to 0).
  impliedOmitMask = impliedOmitMask or 0
  local rootIdx = ((root % 12) + 12) % 12
  local rootName = M.ROOT_NAMES[rootIdx + 1]
  local typeStr = CHORD_TYPE_DISPLAY[chordType] or ''

  -- Defense-in-depth: only count compatible bits.
  local compatibleNormal = {}
  for bit = 0, 3 do
    if (extensionsNormalMask & (1 << bit)) ~= 0 then
      local n = NORMAL_BIT_NAMES[bit + 1]
      if M.isExtensionCompatible(chordType, n) then
        compatibleNormal[#compatibleNormal + 1] = n
      end
    end
  end
  local compatibleSpicy = {}
  for bit = 0, 3 do
    if (extensionsSpicyMask & (1 << bit)) ~= 0 then
      local n = SPICY_BIT_NAMES[bit + 1]
      if M.isExtensionCompatible(chordType, n) then
        compatibleSpicy[#compatibleSpicy + 1] = n
      end
    end
  end
  local totalCount = #compatibleNormal + #compatibleSpicy

  local extStr = ''
  if totalCount == 0 then
    extStr = ''
  elseif totalCount <= 2 then
    local parts = {}
    for _, n in ipairs(compatibleNormal) do parts[#parts + 1] = EXTENSION_NORMAL_DISPLAY[n] end
    for _, n in ipairs(compatibleSpicy)  do parts[#parts + 1] = EXTENSION_SPICY_DISPLAY[n]  end
    extStr = table.concat(parts, '')
  elseif totalCount == 3 then
    extStr = 'JAZZ'
  else
    extStr = 'WTF'   -- defensive clamp covers totalCount >= 4
  end

  -- D-18 implied-omit suffix.
  local omitStr = ''
  if impliedOmitMask ~= 0 then
    local omits = {}
    if (impliedOmitMask & 1) ~= 0 then omits[#omits + 1] = '1' end
    if (impliedOmitMask & 2) ~= 0 then omits[#omits + 1] = '3' end
    if (impliedOmitMask & 4) ~= 0 then omits[#omits + 1] = '5' end
    omitStr = '(no' .. table.concat(omits, ',') .. ')'
  end

  return rootName .. typeStr .. extStr .. omitStr
end

--- Get the 7 diatonic chord qualities for a (key_quality, scale_mode) pair.
-- Modal-scales refactor (2026-05-11): signature changed from
--   getScaleDegrees(scaleIndex) → getScaleDegrees(key_quality, scale_mode).
-- The diatonic-quality data is now embedded inside each SCALE_FAMILIES entry
-- (see top of file), so this function reads from there instead of a parallel
-- SCALE_DEGREE_QUALITIES table.
-- @param key_quality int  0=Major, 1=Minor.
-- @param scale_mode  int  per-family mode index.
-- @return table[]  Array of 7 entries, each {degree=1..7, quality=string};
--                  empty when (quality, mode) doesn't resolve.
function M.getScaleDegrees(key_quality, scale_mode)
  local scale = M.scale(key_quality, scale_mode)
  if scale == nil or scale.diatonic == nil then
    return {}
  end
  local out = {}
  for i, q in ipairs(scale.diatonic) do
    out[i] = { degree = i, quality = q }
  end
  return out
end

-- ─── Short extension label (Phase 4 refocus 2026-05-08) ───────────
-- Returns a short '+'-joined extension label suitable for the hybrid
-- chord view's top-bar type+ext field (e.g. 'M7', 'M7+9', '7+b9+11').
-- Distinct from chordName's compact suffix in two ways:
--   1. uses literal ASCII glyphs (M7, b9, #9, #11) — no Unicode flats/sharps,
--      because the chord view's 8-pt font cell renders ASCII only.
--   2. emits a '+' separator between extensions for visual scanability;
--      chordName concatenates with no separator ('CM79').
-- Returns '' when both bitfields are zero so callers can decide whether
-- to emit a leading '+' or the bare type string.
function M.extension_label_short(normalMask, spicyMask)
  normalMask = normalMask or 0
  spicyMask  = spicyMask  or 0
  local SHORT_NORMAL = { 'm7', 'M7', '9', '13' }   -- index = bit+1
  -- S2 (2026-05-11): post-swap order matches SPICY_BIT_NAMES.
  local SHORT_SPICY  = { 'b9', '#9', '#11', 'b13' }
  local parts = {}
  for bit = 0, 3 do
    if (normalMask & (1 << bit)) ~= 0 then parts[#parts + 1] = SHORT_NORMAL[bit + 1] end
  end
  for bit = 0, 3 do
    if (spicyMask  & (1 << bit)) ~= 0 then parts[#parts + 1] = SHORT_SPICY[bit + 1]  end
  end
  return table.concat(parts, '+')
end

return M
