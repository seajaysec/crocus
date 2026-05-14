-- scripts/crocus/lib/ui/views/geek_out.lua
-- Phase 6 / Task 6.3 (P6, 2026-05-11): Geek Out dedicated screen.
--
-- Spec §5.3 Geek Out:
--   "Renders: chord name, note list (e.g. 'C E G B♭'), voicing_dial index,
--    scale degree (e.g. 'ii in C major' if key_mode on), full JAZZ/WTF
--    chord contents when 3+ extensions held."
--   "Read-only; E2/E3 inactive (or could pan/zoom — defer)."
--
-- Spec §5.2 also marks the standalone diagnostic_overlay as MIGRATED into
-- Geek Out — when state.params.diagnostic_display == 1, the kernel-intent
-- vs MIDI-tap divergence row is rendered on top of the everything-display.
--
-- Layout (target):
--   y=8   chord_name (large)
--   y=22  note list ("C E G Bb")
--   y=32  voicing readout ("voicing +2  Crocus" or "voicing 24  Orchid")
--   y=42  scale degree ("ii in C Major") — when key_mode = 1; else ''
--   y=52  JAZZ/WTF tag + extension list — when 3+ extensions held
--   y=6   diagnostic row (TOP) — when diagnostic_display = 1
--
-- Reads from state:
--   state.chord_name
--   state.sounding_notes
--   state.params.{root, key_quality, scale_mode, key_root_pc, key_mode,
--                 voicing_dial, voicing_source, extensions_normal,
--                 extensions_spicy, diagnostic_display}
-- Modal-scales refactor (2026-05-11): two-axis (key_quality, scale_mode)
-- replaces single-axis scale.
--
-- Reads from ui_state (for diagnostic overlay migration):
--   ui_state.midi_held  (channel-keyed map populated by engine_bridge.set_tap)
--
-- This module is allowed to call screen.* globals — UI adapter, not kernel.
-- M.render_lines is a pure-data helper for tests so the text content can be
-- asserted without a screen mock.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

-- Self-bootstrap: prepend lib/kernel/ to package.path so require('harmony')
-- works from this view module under both norns and plain-Lua tests.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
local _kernel_dir = _dir:gsub('/ui/views/$', '/kernel/'):gsub('\\ui\\views\\$', '\\kernel\\')
if not package.path:find(_kernel_dir, 1, true) then
  package.path = _kernel_dir .. '?.lua;' .. package.path
end

local harmony = require('harmony')

local M = {}

local UPPER_ROMAN = { 'I', 'II', 'III', 'IV', 'V', 'VI', 'VII' }
local LOWER_ROMAN = { 'i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii' }

local VOICING_SOURCE_LABELS = { [0] = 'Crocus', [1] = 'Orchid' }

local function note_name(midi)
  local pc = ((midi % 12) + 12) % 12
  return harmony.ROOT_NAMES[pc + 1] or '?'
end

-- Build the "C E G Bb" note-list string from state.sounding_notes (ascending,
-- de-duplicated by pitch class for display compactness).
local function note_list(state)
  local notes = (state and state.sounding_notes) or {}
  if #notes == 0 then return '' end
  local seen = {}
  local out = {}
  for _, midi in ipairs(notes) do
    local pc = ((midi % 12) + 12) % 12
    if not seen[pc] then
      seen[pc] = true
      out[#out + 1] = note_name(midi)
    end
  end
  return table.concat(out, ' ')
end

-- Count set bits in an integer (Hamming weight). 0..15 for our 4-bit masks.
local function popcount(n)
  n = n or 0
  local c = 0
  while n > 0 do
    c = c + (n & 1)
    n = n >> 1
  end
  return c
end

-- Modal-scales refactor (2026-05-11). Returns "ii in C maj" style label
-- (key indicator carries the 3-letter quality + optional mode suffix —
-- matches views/key.lua's format for consistency across the UI). Empty
-- string when: key_mode=0, the chord root is off-scale, or no scale
-- resolves (defensive). Roman numerals lower-case for min/dim, upper-case
-- for maj/aug — mirrors chord_suggestions convention.
local QUALITY_SHORT = { [0] = 'maj', [1] = 'min' }

local function scale_degree_label(state)
  local p = (state and state.params) or {}
  if (p.key_mode or 0) ~= 1 then return '' end
  local key_quality = p.key_quality or 0
  local scale_mode  = p.scale_mode  or 0
  local scale = harmony.scale(key_quality, scale_mode)
  if scale == nil then return '' end

  local root = p.root or 0
  local key_root_pc = p.key_root_pc or 0
  -- Interval from key tonic to chord root, mod 12.
  local interval = ((root - key_root_pc) % 12 + 12) % 12

  local degree = nil
  for i, iv in ipairs(scale.intervals) do
    if (iv % 12) == interval then
      degree = i
      break
    end
  end
  if degree == nil then return '' end   -- chord root off-scale

  local qualities = harmony.getScaleDegrees(key_quality, scale_mode)
  local entry = qualities and qualities[degree]
  local quality = (entry and entry.quality) or 'maj'
  local roman
  if quality == 'maj' then
    roman = UPPER_ROMAN[degree]
  elseif quality == 'aug' then
    roman = UPPER_ROMAN[degree] .. '+'
  elseif quality == 'dim' then
    roman = LOWER_ROMAN[degree] .. 'o'
  else  -- min
    roman = LOWER_ROMAN[degree]
  end

  local key_name = harmony.ROOT_NAMES[(key_root_pc % 12) + 1] or '?'
  local q_short = QUALITY_SHORT[key_quality] or 'maj'
  local label = roman .. ' in ' .. key_name .. ' ' .. q_short
  if scale.suffix ~= '' then
    label = label .. ' ' .. scale.suffix
  end
  return label
end

-- "JAZZ +9+13" or "WTF m7+M7+9+13" — when 3+ extensions held. Per spec §5.3
-- "full JAZZ/WTF chord contents when 3+ extensions held." JAZZ = 3 ext;
-- WTF = 4+ ext (stacked / spicy combinations).
local function jazz_wtf_label(state)
  local p = (state and state.params) or {}
  local normal = p.extensions_normal or 0
  local spicy  = p.extensions_spicy  or 0
  local n = popcount(normal) + popcount(spicy)
  if n < 3 then return '' end
  local tag = (n >= 4) and 'WTF' or 'JAZZ'
  local ext = harmony.extension_label_short(normal, spicy)
  if ext == '' then return tag end
  return tag .. ' ' .. ext
end

-- Voicing readout: "voicing ±N  Source". Source comes from voicing_source
-- (0=Crocus, 1=Orchid). The dial value is signed for Crocus (-4..+4) and
-- unsigned for Orchid (0..60); we render with %+d for Crocus and %d for
-- Orchid to honor each source's natural range.
local function voicing_label(state)
  local p = (state and state.params) or {}
  local src = p.voicing_source or 0
  local dial = p.voicing_dial or 0
  local src_label = VOICING_SOURCE_LABELS[src] or '?'
  if src == 0 then
    return string.format('voicing %+d  %s', dial, src_label)
  end
  return string.format('voicing %d  %s', dial, src_label)
end

-- Diagnostic-overlay migration (spec §5.2): when diagnostic_display = 1,
-- prepend a row showing kernel-intent (state.sounding_notes) vs MIDI-tap
-- held set (ui_state.midi_held). Otherwise empty string.
local function held_to_sorted_array(set)
  local out = {}
  for k, v in pairs(set or {}) do
    if v then
      local n = tonumber(k)
      if n ~= nil then out[#out + 1] = n end
    end
  end
  table.sort(out)
  return out
end

local function diagnostic_label(state, ui_state)
  local p = (state and state.params) or {}
  if (p.diagnostic_display or 0) ~= 1 then return '' end
  local k_notes = (state and state.sounding_notes) or {}
  local t_notes = held_to_sorted_array(ui_state and ui_state.midi_held)
  -- "k:60 64 67  t:60 64  !1" — divergence count appended when kernel notes
  -- are missing from the tap row.
  local tap_set = {}
  for _, n in ipairs(t_notes) do tap_set[n] = true end
  local missing = 0
  for _, n in ipairs(k_notes) do
    if not tap_set[n] then missing = missing + 1 end
  end
  local out = 'k:' .. table.concat(k_notes, ' ') .. '  t:' .. table.concat(t_notes, ' ')
  if missing > 0 then
    out = out .. '  !' .. tostring(missing)
  end
  return out
end

-- Build the line layout. Each entry carries text + display tuple. Empty
-- strings ('') represent conditionally-skipped lines (e.g. scale_degree on
-- Chromatic, JAZZ/WTF with <3 extensions). The draw path skips '' so the
-- screen doesn't render an empty row, but render_lines preserves the slot
-- so tests can assert on slot-by-slot indexing.
local function layout(state, ui_state)
  state = state or {}
  local chord_name = state.chord_name
  if chord_name == nil or chord_name == '' then chord_name = '---' end
  return {
    { text = diagnostic_label(state, ui_state),  y = 6,  level = 15, font_size = 8  },
    { text = chord_name,                          y = 20, level = 15, font_size = 16 },
    { text = note_list(state),                    y = 34, level = 10, font_size = 8  },
    { text = voicing_label(state),                y = 44, level = 8,  font_size = 8  },
    { text = scale_degree_label(state),           y = 54, level = 8,  font_size = 8  },
    { text = jazz_wtf_label(state),               y = 62, level = 8,  font_size = 8  },
  }
end

--- Draw the Geek Out view.
-- @param state    table  OrcState (defensive: tolerates missing fields).
-- @param ui_state table?  UI side-channel (reads ui_state.midi_held for diag).
function M.draw(state, ui_state)
  screen.clear()
  if screen.aa then screen.aa(0) end
  if screen.font_face then screen.font_face(1) end

  local lines = layout(state, ui_state)

  -- Render diagnostic strip first (with a dim background bar) so the rest
  -- of the view draws on top.
  local diag = lines[1]
  if diag.text ~= '' then
    screen.level(4)
    if screen.rect then
      screen.rect(0, 0, 128, 10)
      if screen.fill then screen.fill() end
    end
  end

  for _, line in ipairs(lines) do
    if line.text ~= '' then
      screen.level(line.level)
      if screen.font_size then screen.font_size(line.font_size) end
      screen.move(0, line.y)
      screen.text(line.text)
    end
  end

  screen.update()
end

--- Pure helper for tests + future debug HUDs. Returns the displayed strings
-- in order, one per line (incl. '' for conditionally-skipped lines).
-- @param state    table  OrcState (defensive).
-- @param ui_state table?  UI side-channel (used for diagnostic overlay).
-- @return table          array of strings.
function M.render_lines(state, ui_state)
  local out = {}
  for i, line in ipairs(layout(state, ui_state)) do out[i] = line.text end
  return out
end

return M
