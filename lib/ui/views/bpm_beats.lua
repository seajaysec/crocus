-- scripts/crocus/lib/ui/views/bpm_beats.lua
-- Phase 5 / Task 5.7 (P5, 2026-05-11): BPM+Beats dedicated screen.
--
-- Spec §5.3 BPM+Beats screen:
--   E2: bpm (40..240)
--   E3: cycle drum pattern_id (1..N from beats roster)
--   K2 short: toggle beats_running (wired in control_router K2_SHORT_TOGGLE_BY_VIEW[6])
--   K3 long: cycle time_sig (4/4 → 3/4 → 6/8) — new param time_sig
--            (wired in control_router K3_LONG_BY_VIEW[6] → CYCLE_TIME_SIG)
--
-- Layout:
--   y=8   'BPM' (label, small)
--   y=24  large BPM value (e.g. '120')
--   y=40  time signature + pattern name (e.g. '4/4  4-on-floor')
--   y=52  beats_running indicator ('beats ON' / 'beats off')
--
-- Reads from state:
--   state.params.bpm        (40..240)
--   state.params.pattern_id (1..8 — index into beats.patterns.BEATS)
--   state.params.time_sig   (0=4/4, 1=3/4, 2=6/8)
--   state.beats_running     (0/1 — norns-only param mirrored on kernel state)
--
-- This module is allowed to call screen.* globals — it's the UI adapter,
-- not the kernel. M.render_lines is a pure-data helper used by tests.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

-- Self-bootstrap: prepend lib/beats/ to package.path so `require('patterns')`
-- works from this view module under both norns and plain-Lua tests. Mirrors
-- the pattern used in lib/kernel/state.lua + lib/io/control_router.lua.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
-- lib/ui/views/ → lib/beats/
local _beats_dir = _dir:gsub('/ui/views/$', '/beats/'):gsub('\\ui\\views\\$', '\\beats\\')
if not package.path:find(_beats_dir, 1, true) then
  package.path = _beats_dir .. '?.lua;' .. package.path
end

local patterns = require('patterns')

local M = {}

local TIME_SIG_LABELS = { '4/4', '3/4', '6/8' }

local function time_sig_label(state)
  local ts = (state and state.params and state.params.time_sig) or 0
  return TIME_SIG_LABELS[ts + 1] or '?'
end

-- Resolve the drum-pattern display name. param_spec defines pattern_id 1..8;
-- beats.patterns.BEATS is 1-indexed with matching entries.
local function pattern_name(state)
  local pid = (state and state.params and state.params.pattern_id) or 1
  local entry = patterns.BEATS[pid]
  if entry == nil or entry.name == nil then
    return 'pattern ' .. tostring(pid)
  end
  return entry.name
end

-- Build the y=40 line: time_sig + pattern name. The two visible facts both
-- live on this row to keep the layout compact (mirrors bass.lua's pattern of
-- packing 2-3 facts per row when none warrants its own line).
local function time_sig_and_pattern(state)
  return string.format('%s  %s', time_sig_label(state), pattern_name(state))
end

local function layout(state)
  state = state or {}
  local p = state.params or {}
  local running = (state.beats_running or 0) == 1
  return {
    { text = 'BPM',                          y = 8,  level = 6,  font_size = 8  },
    { text = tostring(p.bpm or 120),         y = 24, level = 15, font_size = 11 },
    { text = time_sig_and_pattern(state),    y = 40, level = 10, font_size = 8  },
    { text = running and 'beats ON' or 'beats off', y = 52, level = 8, font_size = 8 },
  }
end

--- Draw the BPM+Beats view.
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

--- Pure helper for tests + future debug HUDs.
-- @param state table  OrcState (defensive).
-- @return table       array of strings, one per line.
function M.render_lines(state)
  local out = {}
  for i, line in ipairs(layout(state)) do out[i] = line.text end
  return out
end

return M
