-- scripts/crocus/lib/ui/views/options.lua
-- Phase 6 / Task 6.7 (P6, 2026-05-11): Options dedicated screen.
--
-- Spec §5.3 Options:
--   "Linear list view; E2 scrolls cursor; E3 adjusts selected entry's value;
--    K2 confirms selection (where applicable); K3 long: perf_lock."
--   Entries (all reachable in norns params menu):
--     play_style, hold_mode, extension_addition, voicing_source,
--     voicing_mode, bass_mode, diatonic_hint, diagnostic_display,
--     modal_auto_dismiss_sec, "Reset to Orchid defaults" action.
--
-- The cursor + per-entry-edit lives in state.options_cursor + the
-- OPTIONS_E2_DELTA / OPTIONS_E3_DELTA reducer paths. The view is the
-- single source of truth for the entry list — the dispatch layer
-- (crocus.lua) reads M.ENTRIES[state.options_cursor].param_id and
-- attaches it to OPTIONS_E3_DELTA so the kernel can apply the delta.
--
-- This module is allowed to call screen.* globals — UI adapter, not kernel.
-- M.render_lines returns the rendered text for each row (cursor-marked).
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

-- Self-bootstrap: prepend lib/kernel/ to package.path so require('param_spec')
-- works for label lookups under both norns and plain-Lua tests.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
local _kernel_dir = _dir:gsub('/ui/views/$', '/kernel/'):gsub('\\ui\\views\\$', '\\kernel\\')
if not package.path:find(_kernel_dir, 1, true) then
  package.path = _kernel_dir .. '?.lua;' .. package.path
end

local param_spec = require('param_spec')
local harmony    = require('harmony')

local M = {}

-- ENTRIES — fixed list, order matches spec §5.3 bullet ordering. The 10th
-- entry is a no-param action (action = 'RESET_TO_DEFAULTS') reserved for
-- Phase 7 wiring; for Phase 6 K2 on this row is a no-op (TODO comment
-- below). Each entry:
--   label      string  — human label shown in the list
--   param_id   string? — kernel/norns param id (nil for action rows)
--   values     table?  — optional { [int] = string } for enum-style labels
--                        on display (e.g. play_style 0→"Simple")
--   action     string? — non-param action id (Phase 7 will wire)
local PLAY_STYLE_LABELS         = { [0] = 'Simple', [1] = 'Advanced', [2] = 'Free' }
local HOLD_MODE_LABELS          = { [0] = 'Latch', [1] = 'Strict' }
local EXTENSION_ADDITION_LABELS = { [0] = 'Add Note', [1] = 'Play Chord' }
local VOICING_SOURCE_LABELS     = { [0] = 'Crocus', [1] = 'Orchid' }
local VOICING_MODE_LABELS       = { [0] = 'Octave', [1] = 'Split' }
local BASS_MODE_LABELS          = { [0] = 'Chords Only', [1] = 'Unison', [2] = 'Single Notes', [3] = 'Solo' }
local ON_OFF_LABELS             = { [0] = 'off', [1] = 'on' }
-- 2026-05-13 (user-requested): expose key_root_pc + key_quality directly in
-- Options so users without a Minilab can pick scale root + family without
-- the Quick-Key gesture. ROOT_NAMES copy mirrors harmony.ROOT_NAMES.
local KEY_ROOT_LABELS = {
  [0]='C', [1]='C#', [2]='D', [3]='Eb', [4]='E', [5]='F',
  [6]='F#', [7]='G', [8]='Ab', [9]='A', [10]='Bb', [11]='B',
}
local KEY_QUALITY_LABELS = { [0] = 'Major', [1] = 'Minor' }
-- Tier A (2026-05-13). Pinned to perf_mode.QUANTIZATION_LABELS via
-- compile-time correspondence; see test/perf_quantization_test.lua.
local QUANTIZATION_LABELS = {
  [0] = 'none', [1] = '1/32', [2] = '1/16',
  [3] = '1/8',  [4] = '1/4',  [5] = '1/16t', [6] = '1/8t',
}

-- Modal-scales refactor (2026-05-11): scale_mode is a per-family enum, so
-- its display label is computed at render-time (different list of names
-- per current key_quality). Marked with a special `dynamic_values_fn`
-- field so value_text() knows to call back into harmony.
M.ENTRIES = {
  { label = 'play_style',         param_id = 'play_style',         values = PLAY_STYLE_LABELS },
  { label = 'hold_mode',          param_id = 'hold_mode',          values = HOLD_MODE_LABELS },
  { label = 'extension_addition', param_id = 'extension_addition', values = EXTENSION_ADDITION_LABELS },
  -- 2026-05-13 (user-requested): scale_root + key_quality next to scale_mode
  -- so the full scale-selection surface lives in one place. Quick-Key gesture
  -- still works and writes the same params.
  -- 2026-05-13 fix: key_mode toggle added to Options. Without this, users
  -- could change scale_mode but hear no difference because the snap gate
  -- (key_mode) was off by default and only reachable via Quick-Key gesture
  -- or the Key view K2-short toggle.
  { label = 'key_mode',           param_id = 'key_mode',           values = ON_OFF_LABELS },
  { label = 'key_root',           param_id = 'key_root_pc',        values = KEY_ROOT_LABELS },
  { label = 'key_quality',        param_id = 'key_quality',        values = KEY_QUALITY_LABELS },
  { label = 'scale_mode',         param_id = 'scale_mode',         dynamic_values = 'scale_mode' },
  { label = 'voicing_source',     param_id = 'voicing_source',     values = VOICING_SOURCE_LABELS },
  { label = 'voicing_mode',       param_id = 'voicing_mode',       values = VOICING_MODE_LABELS },
  { label = 'bass_mode',          param_id = 'bass_mode',          values = BASS_MODE_LABELS },
  { label = 'diatonic_hint',      param_id = 'diatonic_hint',      values = ON_OFF_LABELS },
  { label = 'diagnostic_display', param_id = 'diagnostic_display', values = ON_OFF_LABELS },
  { label = 'modal_dismiss_sec',  param_id = 'modal_auto_dismiss_sec' },  -- numeric (s)
  { label = 'quantization',       param_id = 'quantization',       values = QUANTIZATION_LABELS },
  -- Action row — Phase 7 will wire a RESET_TO_DEFAULTS reducer; Phase 6
  -- leaves K2 a no-op (logged via M.confirm_label).
  { label = 'Reset to defaults',  action = 'RESET_TO_DEFAULTS' },
}

M.ENTRY_COUNT = #M.ENTRIES   -- 11 after scale_mode insertion

-- Format the value for an entry given the current state. Numeric values use
-- string.format('%g') to avoid trailing .0; enum values look up in the
-- entry's `values` table; action rows show '(press K2)'.
--
-- Modal-scales refactor (2026-05-11): dynamic_values='scale_mode' resolves
-- the current name via harmony.scale(key_quality, scale_mode).name — so
-- the displayed label depends on key_quality (Major-family Lydian vs
-- Minor-family Dorian both live at scale_mode=1).
local function value_text(entry, state)
  if entry.action ~= nil then return '(press K2)' end
  local p = (state and state.params) or {}
  local val = p[entry.param_id]
  if val == nil then
    local spec = param_spec.PARAMS[entry.param_id]
    val = spec and spec.default or 0
  end
  if entry.dynamic_values == 'scale_mode' then
    local q = p.key_quality or 0
    local scale = harmony.scale(q, val)
    return (scale and scale.name) or 'Natural'
  end
  if entry.values ~= nil then
    return entry.values[val] or tostring(val)
  end
  return string.format('%g', val)
end

-- Build the linear list rows. Each row: "<cursor?> <label>  <value>"
-- The view shows up to 6 rows at a time (128x64 ÷ 10-px line height ≈ 6).
-- When the cursor is past row 6, we scroll: rows are sliced [cursor-5..cursor].
local VISIBLE_ROWS = 6
local ROW_HEIGHT = 9
local ROW_Y0 = 16  -- first row baseline y

local function build_rows(state)
  local cursor = (state and state.options_cursor) or 1
  if cursor < 1 then cursor = 1 end
  if cursor > #M.ENTRIES then cursor = #M.ENTRIES end

  -- Window the visible slice so the cursor row stays on screen.
  local start = 1
  local stop = math.min(VISIBLE_ROWS, #M.ENTRIES)
  if cursor > VISIBLE_ROWS then
    start = cursor - VISIBLE_ROWS + 1
    stop = cursor
  end

  local rows = {}
  for i = start, stop do
    local entry = M.ENTRIES[i]
    local marker = (i == cursor) and '> ' or '  '
    local val = value_text(entry, state)
    rows[#rows + 1] = {
      text   = marker .. entry.label .. '  ' .. val,
      level  = (i == cursor) and 15 or 8,
      cursor = (i == cursor),
      index  = i,
    }
  end
  return rows
end

--- Draw the Options view.
function M.draw(state, ui_state)
  state = state or {}
  ui_state = ui_state or {}

  screen.clear()
  if screen.aa then screen.aa(0) end
  if screen.font_face then screen.font_face(1) end

  -- Header.
  screen.level(6)
  if screen.font_size then screen.font_size(8) end
  screen.move(2, 8)
  screen.text('Options')

  local rows = build_rows(state)
  for i, r in ipairs(rows) do
    screen.level(r.level)
    if screen.font_size then screen.font_size(8) end
    screen.move(0, ROW_Y0 + (i - 1) * ROW_HEIGHT)
    screen.text(r.text)
  end

  screen.update()
end

--- Pure helper for tests + future debug HUDs. Returns the displayed strings
-- in order: header followed by 1..VISIBLE_ROWS row texts.
-- @param state    table  OrcState (defensive).
-- @return table          array of strings.
function M.render_lines(state)
  local out = { 'Options' }
  for i, r in ipairs(build_rows(state)) do
    out[i + 1] = r.text
  end
  return out
end

--- Lookup the param_id (if any) for the currently-selected entry. Used by
--- the dispatch layer (crocus.lua) to attach action.param_id to
--- OPTIONS_E3_DELTA.
-- @param state table  OrcState (reads options_cursor).
-- @return string|nil  param id or nil for action rows.
function M.current_param_id(state)
  local cursor = (state and state.options_cursor) or 1
  if cursor < 1 then cursor = 1 end
  if cursor > #M.ENTRIES then cursor = #M.ENTRIES end
  return M.ENTRIES[cursor].param_id
end

--- Lookup the action id (if any) for the currently-selected entry. Used by
--- crocus.lua to dispatch on K2 confirm.
function M.current_action(state)
  local cursor = (state and state.options_cursor) or 1
  if cursor < 1 then cursor = 1 end
  if cursor > #M.ENTRIES then cursor = #M.ENTRIES end
  return M.ENTRIES[cursor].action
end

return M
