-- scripts/crocus/lib/io/view_state_mirror.lua
-- crocus-bugs.md C5 (2026-05-11): mirror norns-only param values onto a
-- shallow copy of the kernel state so view modules that read state.<field>
-- (e.g. bpm_beats.lua's state.beats_running) reflect the live param value.
--
-- Background: a few params (beats_running, beats_volume, beat_pattern,
-- beat_div, bass_voice) live ONLY in norns params, not in the kernel
-- state.params snapshot. Most views thread these through ui_grid.redraw via
-- an `extras` table. The bpm_beats screen view, however, reads
-- `state.beats_running` directly per its docstring contract:
--   "state.beats_running (0/1 — norns-only param mirrored on kernel state)"
-- That mirror was never implemented. Result: K2 short on view 6 toggles the
-- norns param correctly (audio gates fine via are_beats_running()), but the
-- on-screen "beats ON / beats off" indicator stays stuck at "off" because
-- state.beats_running is always nil. From the user's perspective this looks
-- like "K2 doesn't do anything" → C5 user report.
--
-- Pure Lua. NO norns globals — caller passes pre-fetched param values via
-- the `params_view` table. Safe to require from any layer; testable without
-- the norns environment.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local M = {}

--- Return a shallow copy of `state` with norns-only param fields populated
-- from `params_view`. Currently mirrors:
--   * beats_running (0/1) → state.beats_running (read by bpm_beats view)
--
-- Does NOT mutate `state` — returns a new table that delegates to the input
-- via a shallow copy of top-level fields. View modules receive the enriched
-- copy so any cross-system mutation hazard is avoided.
--
-- @param state         table  kernel state (defensive: tolerates nil).
-- @param params_view   table  { beats_running = <0|1|nil>, ... } — the live
--                            norns param values, fetched by the caller (e.g.
--                            crocus.lua redraw via params:get).
-- @return table              shallow-copied state with mirrored fields.
function M.enrich(state, params_view)
  state = state or {}
  params_view = params_view or {}
  local out = {}
  for k, v in pairs(state) do out[k] = v end
  -- Defensive: if params_view.beats_running is nil (pre-init race / missing
  -- key), default to 0 — matches bpm_beats's existing `(state.beats_running
  -- or 0) == 1` defensive read so behavior is identical when the mirror has
  -- nothing to feed it.
  out.beats_running = params_view.beats_running or 0
  return out
end

return M
