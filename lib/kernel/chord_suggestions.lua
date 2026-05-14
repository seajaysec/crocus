-- scripts/crocus/lib/kernel/chord_suggestions.lua
--
-- Pure helper for the hint screen view: suggests musically sensible chord
-- moves based on the current anchor + active (key_quality, scale_mode).
-- NO grid-LED work — this module's only consumer is lib/ui/views/hint.lua,
-- which renders the ranked suggestions on the 128x64 screen.
--
-- History:
--   * Originally diatonic_hint (Wave F6, 2026-05-05) — shared a name with
--     the still-existing PSET key `params.diatonic_hint`.
--   * Refocus 2026-05-08 (Phase 8.2): MODULE renamed to chord_suggestions.
--     PSET param name preserved (migration safety).
--   * Modal-scales refactor (2026-05-11): all public helpers now take
--     (key_quality, scale_mode) instead of a single scale index. The
--     refactor REPLACES the previous single-axis scale enum per
--     reference/orchid-clones/findings/modal-scales-extension.md — no
--     legacy preservation. Substitutions and modal-interchange tables
--     gained entries for the new modes; entries whose musical content is
--     genuinely ambiguous are flagged in the table as "experimental" and
--     could be revised per user feedback.
--
-- Algorithm (MVP):
--   1. Resolve anchor's pitch class relative to the active scale → a
--      diatonic degree (1..7). If anchor is off-scale → return empty.
--   2. Look up the suggestion table by current degree (functional moves:
--      I → V, IV, vi; V → I, vi, IV; etc.).
--   3. For each suggested degree, build:
--        roman      → Roman numeral with case + accidental (e.g. "V", "vi", "vii°", "V+")
--        root_pc    → 0..11 pitch class of the suggested chord's root
--        quality    → 'maj' / 'min' / 'dim' / 'aug' from getScaleDegrees
--        name       → human chord name ("G", "Am", "B°", "Aaug")
--        rationale  → short text ("dominant", "tonic", etc.)
--
-- No norns runtime globals (no engine/screen/grid/params/clock/metro calls).
-- Lua version target: 5.3 (norns matron); compatible with 5.4/5.5 locally.

local harmony = require('harmony')

local M = {}

-- Roman numeral lookup. Major-quality degrees are uppercase, minor and dim
-- are lowercase. Diminished gets a trailing 'o' (ASCII for °) since norns
-- screen.text doesn't reliably render unicode. Augmented gets '+'.
local UPPER_ROMAN = { 'I', 'II', 'III', 'IV', 'V', 'VI', 'VII' }
local LOWER_ROMAN = { 'i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii' }

local function roman_for(degree, quality)
  if quality == 'maj' then return UPPER_ROMAN[degree] end
  if quality == 'aug' then return UPPER_ROMAN[degree] .. '+' end
  if quality == 'dim' then return LOWER_ROMAN[degree] .. 'o' end
  return LOWER_ROMAN[degree]   -- 'min' default
end

-- Functional-progression suggestions per scale degree.
local SUGGESTIONS_BY_DEGREE = {
  [1] = { 5, 4, 6 },   -- I  → V (dominant), IV (subdominant), vi (relative minor)
  [2] = { 5, 1, 4 },   -- ii → V (predominant→dominant), I (resolution), IV
  [3] = { 6, 4, 1 },   -- iii → vi (descending fifth), IV, I
  [4] = { 5, 1, 2 },   -- IV → V (cadence prep), I (plagal), ii
  [5] = { 1, 6, 4 },   -- V  → I (resolution), vi (deceptive), IV
  [6] = { 4, 2, 5 },   -- vi → IV, ii, V (any predominant or dominant)
  [7] = { 1, 5, 3 },   -- vii° → I (resolution), V (substitute), iii
}

local function name_for(root_pc, quality)
  local rootName = harmony.ROOT_NAMES[(root_pc % 12) + 1] or '?'
  if quality == 'maj' then return rootName end
  if quality == 'min' then return rootName .. 'm' end
  if quality == 'dim' then return rootName .. 'o' end
  if quality == 'aug' then return rootName .. '+' end
  return rootName
end

local RATIONALES = {
  [1] = 'tonic',
  [2] = 'predominant',
  [3] = 'mediant',
  [4] = 'subdominant',
  [5] = 'dominant',
  [6] = 'submediant',
  [7] = 'leading',
}

-- ─── 7th-chord extension hints per degree ─────────────────────────────
-- Standard derivation from triad quality:
--   maj → "maj7" except at V which becomes "7" (dominant function)
--   min → "m7"; dim → "m7b5"; aug → "maj7#5"
local function seventh_label_for(degree, quality)
  if quality == 'maj' then
    if degree == 5 then return '7' end
    return 'maj7'
  end
  if quality == 'min' then return 'm7' end
  if quality == 'dim' then return 'm7b5' end
  if quality == 'aug' then return 'maj7#5' end
  return '7'
end

--- Diatonic 7th-chord hints for a (key_quality, scale_mode).
-- @param key_quality int  0=Major, 1=Minor.
-- @param scale_mode  int  per-family mode index.
-- @return table[]  7 entries (or empty when no scale resolves);
--                  each entry: { degree, quality, roman, ext, label }.
function M.diatonic_7ths(key_quality, scale_mode)
  local qualities = harmony.getScaleDegrees(key_quality, scale_mode)
  if qualities == nil or #qualities == 0 then return {} end
  local out = {}
  for i, entry in ipairs(qualities) do
    local roman = roman_for(i, entry.quality)
    local ext = seventh_label_for(i, entry.quality)
    out[#out + 1] = {
      degree  = i,
      quality = entry.quality,
      roman   = roman,
      ext     = ext,
      label   = roman .. ' ' .. ext,
    }
  end
  return out
end

-- Substitution tables. Keyed by (key_quality, scale_mode) tuple via a
-- "Q*8 + M" encoding (Q in {0,1}; M in {0..5}). Each entry: at least 3
-- sensible substitutions per the spec §6.1 ("at least 3" for Major).
--
-- Common substitutions across modes:
--   * Relative-mediant proxy (iii→I, vi→I or III→i)
--   * Tritone sub of dominant (V7 → bII7)
--   * Modal characteristic chord (e.g. Lydian's iv° → IV maj, Mixolydian's
--     bVII → V, Phrygian's bII → ii)
--
-- Modal-scales refactor (2026-05-11): entries for modal scales are
-- best-effort musically-defensible suggestions. Lydian / Mixolydian /
-- Dorian / Phrygian / Locrian / Harmonic / Melodic are POTENTIALLY
-- under-served if the user's musical practice deviates from common
-- jazz/modal conventions — surfaced in the implementer's concerns rather
-- than silently defaulting all modes to Major Natural's table.
local SUBS = {
  -- ── Major family ─────────────────────────────────────────────────
  -- (0, 0) Major Natural
  [0] = {
    { from = 'iii', to = 'I',    reason = 'relative major' },
    { from = 'vi',  to = 'I',    reason = 'relative minor' },
    { from = 'V7',  to = 'bII7', reason = 'tritone sub' },
  },
  -- (0, 1) Major Lydian
  [1] = {
    { from = 'iv', to = 'IV',  reason = 'Lydian #4 vs IV maj' },
    { from = 'II', to = 'V',   reason = 'characteristic II→V' },
    { from = 'iii', to = 'I',  reason = 'relative major' },
  },
  -- (0, 2) Major Mixolydian
  [2] = {
    { from = 'bVII', to = 'V',  reason = 'bVII→I cadence' },
    { from = 'v',   to = 'V',   reason = 'raised leading tone' },
    { from = 'iii', to = 'I',   reason = 'relative major' },
  },
  -- (0, 3) Harmonic Major
  [3] = {
    { from = 'bVI+', to = 'IV', reason = 'aug to subdominant' },
    { from = 'iv',  to = 'IV',  reason = 'b6 voice-lead' },
    { from = 'V7',  to = 'bII7', reason = 'tritone sub' },
  },
  -- ── Minor family ─────────────────────────────────────────────────
  -- (1, 0) Natural Minor (encoded at offset 8 to keep major/minor banks separate)
  [8] = {
    { from = 'III',  to = 'i',    reason = 'relative minor' },
    { from = 'VII',  to = 'i',    reason = 'subtonic→tonic' },
    { from = 'v',    to = 'V',    reason = 'raised leading tone' },
  },
  -- (1, 1) Dorian
  [9] = {
    { from = 'IV',   to = 'iv',   reason = 'Dorian natural 6' },
    { from = 'bVII', to = 'V',    reason = 'modal-jazz cadence' },
    { from = 'III',  to = 'i',    reason = 'relative minor' },
  },
  -- (1, 2) Phrygian
  [10] = {
    { from = 'bII',  to = 'i',    reason = 'Phrygian cadence' },
    { from = 'bVII', to = 'i',    reason = 'modal cadence' },
    { from = 'III',  to = 'i',    reason = 'relative minor' },
  },
  -- (1, 3) Locrian
  [11] = {
    { from = 'bII',  to = 'io',   reason = 'Phrygian cadence variant' },
    { from = 'bV',   to = 'io',   reason = 'b5 root coloring' },
    { from = 'bVII', to = 'io',   reason = 'modal cadence' },
  },
  -- (1, 4) Harmonic Minor
  [12] = {
    { from = 'V7',   to = 'i',    reason = 'raised leading tone V7→i' },
    { from = 'III+', to = 'i',    reason = 'aug as upper neighbour' },
    { from = 'iio',  to = 'V7',   reason = 'iio→V cadential' },
  },
  -- (1, 5) Melodic Minor (ascending form)
  [13] = {
    { from = 'V7',   to = 'i',    reason = 'leading tone V7→i' },
    { from = 'IV',   to = 'i',    reason = 'natural 6 IV→i' },
    { from = 'III+', to = 'i',    reason = 'aug mediant' },
  },
}

local function sub_key(key_quality, scale_mode)
  if key_quality == 1 then return 8 + (scale_mode or 0) end
  return (scale_mode or 0)
end

--- Substitution hints for a (key_quality, scale_mode).
-- Returns at minimum the family's Natural table if a mode-specific table
-- isn't defined; never returns Major substitutions for Minor (or vice
-- versa) — per CLAUDE.md, we keep family-scoped fallback.
-- Returns empty when the (quality, mode) tuple doesn't resolve to a known
-- scale (unknown key_quality).
-- @param key_quality int
-- @param scale_mode  int
-- @return table[]  list of { from, to, reason } entries (may be empty).
function M.substitutions(key_quality, scale_mode)
  -- Defensive: if there's no scale for this tuple at all, return empty
  -- rather than falling through to "Major Natural" subs (which would be
  -- misleading for an invalid quality).
  if harmony.scale(key_quality, scale_mode) == nil then return {} end
  local k = sub_key(key_quality, scale_mode)
  local list = SUBS[k]
  if list == nil then
    -- Fallback to family's Natural (mode 0) if mode-specific entry missing.
    list = SUBS[sub_key(key_quality, 0)]
  end
  if list == nil then return {} end
  local out = {}
  for i, e in ipairs(list) do
    out[i] = { from = e.from, to = e.to, reason = e.reason }
  end
  return out
end

local function pc(n) return ((n % 12) + 12) % 12 end

-- Modal-interchange borrowed-chord table. Major-family modes borrow from
-- their parallel Minor Natural; Minor-family modes borrow from their
-- parallel Major Natural. The Harmonic and Melodic modes ALSO borrow from
-- their family's Natural as a baseline + characteristic chord.
--
-- Modal-scales refactor (2026-05-11): borrowing rules for non-Natural
-- modes follow the simplest defensible convention — borrow from the
-- "parallel home" (Major↔Minor Natural) so the chord set stays familiar.
-- Specific exotic borrowings (e.g. Lydian borrowing from Mixolydian) are
-- musically valid but absent from this MVP table.
local function major_natural_borrowed(current_root_pc)
  current_root_pc = current_root_pc or 0
  return {
    { label = 'bIII', root_pc = pc(current_root_pc + 3),  quality = 'maj', reason = 'parallel minor' },
    { label = 'iv',   root_pc = pc(current_root_pc + 5),  quality = 'min', reason = 'parallel minor' },
    { label = 'bVI',  root_pc = pc(current_root_pc + 8),  quality = 'maj', reason = 'parallel minor' },
    { label = 'bVII', root_pc = pc(current_root_pc + 10), quality = 'maj', reason = 'parallel minor' },
  }
end

local function minor_natural_borrowed(current_root_pc)
  current_root_pc = current_root_pc or 0
  return {
    { label = 'III', root_pc = pc(current_root_pc + 4), quality = 'maj', reason = 'parallel major' },
    { label = 'IV',  root_pc = pc(current_root_pc + 5), quality = 'maj', reason = 'parallel major' },
    { label = 'V',   root_pc = pc(current_root_pc + 7), quality = 'maj', reason = 'leading tone' },
    { label = 'VI',  root_pc = pc(current_root_pc + 9), quality = 'maj', reason = 'parallel major' },
  }
end

--- Modal-interchange suggestions for the active (key_quality, scale_mode).
-- @param key_quality      int  0=Major, 1=Minor.
-- @param scale_mode       int  per-family mode index (unused in this MVP
--                              — Major modes all borrow from parallel
--                              minor; Minor modes from parallel major).
-- @param current_root_pc  int  0..11 tonic of the current key.
-- @return table[]  borrowed-chord entries: { label, root_pc, quality, reason }.
function M.modal_interchange(key_quality, scale_mode, current_root_pc)
  if key_quality == 1 then return minor_natural_borrowed(current_root_pc) end
  return major_natural_borrowed(current_root_pc)
end

--- Return ranked next-chord suggestions for the current state.
-- Modal-scales refactor (2026-05-11): reads (key_quality, scale_mode).
-- @param state table  state fields needed: params.root, params.key_quality,
--                     params.scale_mode, anchor.
-- @return table[]  list of suggestion entries (may be empty).
function M.next_chords(state)
  state = state or {}
  local p = state.params or {}
  local key_quality = p.key_quality or 0
  local scale_mode  = p.scale_mode  or 0
  local scale = harmony.scale(key_quality, scale_mode)
  if scale == nil then return {} end

  local root = p.root or 0
  local anchor = state.anchor
  if anchor == nil then anchor = root end

  -- Find anchor's degree in the scale (1..7) by matching its pitch class
  -- relative to the scale tonic (state.params.root).
  local pc_rel = ((anchor - root) % 12 + 12) % 12
  local current_degree = nil
  for i, iv in ipairs(scale.intervals) do
    if (iv % 12) == pc_rel then
      current_degree = i
      break
    end
  end
  if current_degree == nil then return {} end   -- anchor off-scale

  local qualities = harmony.getScaleDegrees(key_quality, scale_mode)
  if qualities == nil or #qualities == 0 then return {} end

  local degrees_to_suggest = SUGGESTIONS_BY_DEGREE[current_degree] or {}
  local out = {}
  for _, deg in ipairs(degrees_to_suggest) do
    local entry = qualities[deg]
    if entry ~= nil then
      local interval = scale.intervals[deg]
      if interval ~= nil then
        local root_pc = ((root + interval) % 12 + 12) % 12
        out[#out + 1] = {
          degree    = deg,
          quality   = entry.quality,
          root_pc   = root_pc,
          name      = name_for(root_pc, entry.quality),
          roman     = roman_for(deg, entry.quality),
          rationale = RATIONALES[deg] or '',
        }
      end
    end
  end
  return out
end

return M
