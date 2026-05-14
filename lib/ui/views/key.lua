-- scripts/crocus/lib/ui/views/key.lua
-- Phase 5 / Task 5.6 (P5, 2026-05-11): Key dedicated screen.
--
-- Spec §5.3 Key screen:
--   E2: cycle key_quality (0=Major, 1=Minor)
--   E3: transpose (-12..+12 semitones)
--   K2 short: toggle key_mode (wired in control_router K2_SHORT_TOGGLE_BY_VIEW[5])
--   K2 long: enter Quick-Key Select mode (wired in control_router K2_LONG_BY_VIEW[5])
--   K3 long: perf_lock (default, preserved across all non-overridden views)
--
-- Modal-scales refactor (2026-05-11): the Key screen's E2 cycles
-- key_quality (binary Major/Minor). The orthogonal scale_mode axis lives
-- on the Options screen (spec extension per
-- reference/orchid-clones/findings/modal-scales-extension.md).
--
-- Layout (mirrors bass.lua / perform.lua's layout(state) → render_lines pattern):
--   y=8   'KEY' (label, small)
--   y=24  large "<KeyRoot> <QualityShort> [<ModeShort>]" label
--         e.g. "C maj", "C maj lyd", "C min dor", "C min har"
--         Natural mode emits no suffix.
--   y=40  transpose readout ('transpose +N' / 'transpose -N' / 'transpose +0')
--   y=52  key_mode indicator ('key ON' / 'key off') OR
--         "Pick key" modal hint when state.quick_key.active (spec §5.4 step 2)
--
-- Reads from state:
--   state.params.key_root_pc (0..11; tonic of the active key, see Orchid §3)
--   state.params.key_quality (0=Major, 1=Minor)
--   state.params.scale_mode  (per-family mode index)
--   state.params.transpose   (-12..+12)
--   state.params.key_mode    (0/1)
--   state.quick_key          ({ active=bool, entered_at=number } | nil)
--
-- This module is allowed to call screen.* globals — it's the UI adapter,
-- not the kernel. M.render_lines is a pure-data helper used by tests so the
-- text content can be asserted without a screen mock.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

-- Self-bootstrap: prepend lib/kernel/ to package.path so `require('harmony')`
-- works from this view module under both norns (where init.lua already does
-- this once, but doing it idempotently is cheap insurance) and plain-Lua tests
-- (where the test runner uses include-free require paths). Mirrors the
-- pattern used in lib/kernel/state.lua + lib/io/control_router.lua.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
-- lib/ui/views/ → lib/kernel/
local _kernel_dir = _dir:gsub('/ui/views/$', '/kernel/'):gsub('\\ui\\views\\$', '\\kernel\\')
if not package.path:find(_kernel_dir, 1, true) then
  package.path = _kernel_dir .. '?.lua;' .. package.path
end

local harmony = require('harmony')

local M = {}

-- Modal-scales refactor (2026-05-11): the "key" line shows tonic + 3-letter
-- quality + (optionally) 3-letter mode suffix. Examples:
--   key_quality=0, scale_mode=0  → "C maj"     (Major Natural)
--   key_quality=0, scale_mode=1  → "C maj lyd" (Major Lydian)
--   key_quality=1, scale_mode=0  → "C min"     (Minor Natural)
--   key_quality=1, scale_mode=4  → "C min har" (Harmonic Minor)
-- When key_mode = 0 the indicator appends "(key off)" so the off state is
-- visible at a glance.
local QUALITY_SHORT = { [0] = 'maj', [1] = 'min' }

local function key_label(state)
  local p = (state and state.params) or {}
  local pc = p.key_root_pc or 0
  pc = ((pc % 12) + 12) % 12
  local root_name = harmony.ROOT_NAMES[pc + 1] or '?'
  local q = p.key_quality or 0
  local m = p.scale_mode or 0
  local q_short = QUALITY_SHORT[q] or 'maj'
  local scale_entry = harmony.scale(q, m)
  local mode_suffix = (scale_entry and scale_entry.suffix) or ''
  local label = root_name .. ' ' .. q_short
  if mode_suffix ~= '' then
    label = label .. ' ' .. mode_suffix
  end
  return label
end

-- Build the bottom-line text. Quick-Key modal takes precedence over the
-- key_mode indicator per spec §5.4 step 2 ("Show 'Pick key' modal text on
-- current screen").
local function bottom_line(state)
  if state and state.quick_key and state.quick_key.active then
    return 'Pick key'
  end
  local km = state and state.params and state.params.key_mode or 0
  return (km == 1) and 'key ON' or 'key off'
end

-- Single source of truth for what this view shows.
-- Phase 5 reopen (2026-05-11): the big line is now "<KeyRoot> <Scale>" so the
-- user can see WHICH key is active (e.g. "A Major" rather than just "Major").
-- Scale-only display was an oversight when Quick-Key wrote to params.root —
-- there was nothing distinct to show. With key_root_pc as a real field we can.
local function layout(state)
  state = state or {}
  local p = state.params or {}
  return {
    { text = 'KEY',                                            y = 8,  level = 6,  font_size = 8  },
    { text = key_label(state),                                 y = 24, level = 15, font_size = 11 },
    { text = string.format('transpose %+d', p.transpose or 0), y = 40, level = 10, font_size = 8  },
    { text = bottom_line(state),                               y = 52, level = 8,  font_size = 8  },
  }
end

--- Draw the key view.
-- @param state    table  OrcState from the kernel. Defensive: tolerates missing fields.
-- @param ui_state table?  UI-only state (unused; reserved).
function M.draw(state, ui_state)
  screen.clear()
  if screen.aa then screen.aa(0) end
  if screen.font_face then screen.font_face(1) end

  for _, line in ipairs(layout(state)) do
    screen.level(line.level)
    if screen.font_size then screen.font_size(line.font_size) end
    screen.move(0, line.y)
    screen.text(line.text)
  end

  screen.update()
end

--- Pure helper for tests + future debug HUDs: returns the displayed strings
-- in order, one per visible line.
-- @param state table  OrcState (defensive).
-- @return table       array of strings.
function M.render_lines(state)
  local out = {}
  for i, line in ipairs(layout(state)) do out[i] = line.text end
  return out
end

return M
