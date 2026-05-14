-- scripts/crocus/lib/ui/views/hint.lua
-- Diatonic hint view (view_mode=2).
--
-- Phase 6 (P6 / T6.4, 2026-05-11): rewritten as a 4-page paginator per spec
-- §6.1. K2-short cycles pages 1→2→3→4→1 via CYCLE_HINT_PAGE (router emits;
-- reducer bumps state.hint_page). K2-long enters Quick-Key Select (existing
-- ENTER_QUICK_KEY path). E2/E3 retain their pre-Phase-6 hint-cursor and
-- inversion semantics — K3 long preserves perf_lock.
--
-- Pages:
--   1 — Triads             chord_suggestions.next_chords (existing behavior)
--   2 — 7th chords         chord_suggestions.diatonic_7ths
--   3 — Substitutions      chord_suggestions.substitutions
--   4 — Modal interchange  chord_suggestions.modal_interchange
--
-- Layout (128x64):
--   y=8   level 5    "Hints" + page indicator + scale name (top strip)
--   y=22  level 12   row 1
--   y=38  level 8    row 2
--   y=54  level 5    row 3
--   col 0 (x=0)      cursor caret on the row matching ui_state.hint_cursor
--   y=64  bottom-right  "inv ±N" indicator
--
-- M.render_lines(state, ui_state) is a pure-data helper that returns the
-- displayed strings in order (top strip + 3 rows). Tests assert on this so
-- the page content can be verified without a screen mock.

-- Self-bootstrap: prepend lib/kernel/ to package.path so require() works
-- from this view module under both norns and plain-Lua tests. Mirrors the
-- pattern in lib/ui/views/key.lua.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
local _kernel_dir = _dir:gsub('/ui/views/$', '/kernel/'):gsub('\\ui\\views\\$', '\\kernel\\')
if not package.path:find(_kernel_dir, 1, true) then
  package.path = _kernel_dir .. '?.lua;' .. package.path
end

local harmony           = require('harmony')
local chord_suggestions = require('chord_suggestions')

local M = {}

local PAGE_LABELS = { 'triads', '7ths', 'subs', 'modal' }

-- Modal-scales refactor (2026-05-11): chord_suggestions helpers all take
-- (key_quality, scale_mode); single-axis scale enum is gone.

-- Build the three rows for the active page. Returns a 0..3 sized array of
-- { text, rationale } tuples; the caller pads to 3 visible rows with ''.
local function rows_for_page(state)
  local p = (state and state.params) or {}
  local key_quality = p.key_quality or 0
  local scale_mode  = p.scale_mode  or 0
  local page = state.hint_page or 1
  if page < 1 or page > 4 then page = 1 end

  if page == 1 then
    -- Triads (existing functional-progression suggestions).
    local sugs = chord_suggestions.next_chords(state)
    local out = {}
    for i, s in ipairs(sugs) do
      out[i] = { text = s.roman .. '  ' .. s.name, rationale = s.rationale }
    end
    return out
  end

  if page == 2 then
    -- 7th-chord extensions per scale degree (show first 3 to fit the 3-row
    -- layout; cursor scroll could page through all 7 in a future revision).
    local list = chord_suggestions.diatonic_7ths(key_quality, scale_mode)
    local out = {}
    for i = 1, math.min(3, #list) do
      local e = list[i]
      out[i] = { text = e.label, rationale = '' }
    end
    return out
  end

  if page == 3 then
    local list = chord_suggestions.substitutions(key_quality, scale_mode)
    local out = {}
    for i = 1, math.min(3, #list) do
      local e = list[i]
      out[i] = { text = e.from .. ' -> ' .. e.to, rationale = e.reason }
    end
    return out
  end

  -- page == 4
  local key_root_pc = p.key_root_pc or 0
  local list = chord_suggestions.modal_interchange(key_quality, scale_mode, key_root_pc)
  local out = {}
  for i = 1, math.min(3, #list) do
    local e = list[i]
    local name = (harmony.ROOT_NAMES[(e.root_pc % 12) + 1] or '?')
    if e.quality == 'min' then name = name .. 'm' end
    if e.quality == 'dim' then name = name .. 'o' end
    if e.quality == 'aug' then name = name .. '+' end
    out[i] = { text = e.label .. '  ' .. name, rationale = e.reason }
  end
  return out
end

-- Top-strip label: "Hints p1/4 triads     C maj lyd" — left = page header,
-- right = current key in the standard 3-letter quality + optional mode
-- suffix format (mirrors views/key.lua + views/chord_keyboard.lua).
local function top_strip_text(state)
  local p = (state and state.params) or {}
  local key_root_pc = p.key_root_pc or 0
  local rootName = harmony.ROOT_NAMES[((key_root_pc % 12) + 12) % 12 + 1] or '?'
  local key_quality = p.key_quality or 0
  local scale_mode  = p.scale_mode  or 0
  local q_short = (key_quality == 1) and 'min' or 'maj'
  local scale_entry = harmony.scale(key_quality, scale_mode)
  local key_label = rootName .. ' ' .. q_short
  if scale_entry and scale_entry.suffix and scale_entry.suffix ~= '' then
    key_label = key_label .. ' ' .. scale_entry.suffix
  end
  local page = state.hint_page or 1
  if page < 1 or page > 4 then page = 1 end
  local label = PAGE_LABELS[page] or '?'
  return string.format('Hints p%d/4 %s', page, label), key_label
end

local function draw_top_strip(state)
  local left, right = top_strip_text(state)
  screen.level(5)
  screen.move(2, 8)
  screen.text(left)
  screen.move(126, 8)
  screen.text_right(right)
end

--- Draw the hints view.
-- @param state    table  OrcState from the kernel.
-- @param ui_state table?  UI-only state (ui_state.hint_cursor, hint_inversion).
function M.draw(state, ui_state)
  state = state or {}
  ui_state = ui_state or {}

  screen.clear()
  draw_top_strip(state)

  local rows = rows_for_page(state)
  if #rows == 0 then
    screen.level(8)
    screen.move(64, 36)
    screen.text_center('No suggestions')
    screen.level(4)
    screen.move(64, 50)
    screen.text_center('(off-scale or key off)')
    screen.update()
    return
  end

  local cursor = ui_state.hint_cursor or 1
  if cursor < 1 then cursor = 1 end
  if cursor > #rows then cursor = #rows end

  local layouts = { { y = 22, level = 12 }, { y = 38, level = 8 }, { y = 54, level = 5 } }
  local n_show = math.min(3, #rows)
  for i = 1, n_show do
    local r = rows[i]
    local lo = layouts[i]
    if i == cursor then
      screen.level(15)
      screen.move(0, lo.y)
      screen.text('>')
    end
    screen.level(lo.level)
    screen.move(8, lo.y)
    screen.text(r.text)
    if r.rationale ~= nil and r.rationale ~= '' then
      screen.level(math.max(2, lo.level - 4))
      screen.move(126, lo.y)
      screen.text_right(r.rationale)
    end
  end

  -- Inversion indicator — bottom-right corner.
  local inv = ui_state.hint_inversion or 0
  if inv ~= 0 then
    screen.level(6)
    screen.move(126, 64)
    local sign = (inv > 0) and '+' or ''
    screen.text_right('inv ' .. sign .. tostring(inv))
  end

  screen.update()
end

--- Pure helper for tests. Returns the visible strings in order:
--   [1] = top-strip left text (page header)
--   [2..4] = row 1 / 2 / 3 text (empty string when row absent)
-- @param state    table  OrcState (defensive).
-- @param ui_state table?  UI-only state (unused but accepted for symmetry).
-- @return table          array of strings (length 4).
function M.render_lines(state, ui_state)
  state = state or {}
  local left, _ = top_strip_text(state)
  local rows = rows_for_page(state)
  local out = { left }
  for i = 1, 3 do
    out[i + 1] = (rows[i] and rows[i].text) or ''
  end
  return out
end

return M
