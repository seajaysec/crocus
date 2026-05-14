-- scripts/crocus/lib/io/input.lua
-- Pure helpers: translate norns callback arguments into kernel Action tables.
-- Norns→kernel coordinate translation (1-based → 0-based) lives here so the
-- kernel keeps its 0-based semantics. Pure functions; no norns globals.
-- Lua 5.3 (norns matron).
--
-- Bindings:
--   E1 → alt modifier (no kernel action) — control_router consumes K1+E1
--        to cycle view_mode (lib/io/control_router.lua).
--   E2 → encoder_routing dispatch: default voicing_dial; per-view overrides
--        live in lib/io/encoder_routing.lua (e.g. Bass view E2 → bass_dial).
--   E3 → encoder_routing dispatch: default octave; per-view overrides as above.
--   K1 → alt modifier (no kernel action; norns convention).
--   K2 → view-dependent action via control_router; short-press
--        examples — Hint K2 cycles hint_page; long-press across Home/Hint/Key
--        enters Quick-Key Select (spec §10.2 K2-long).
--   K3 → view-dependent action via control_router; long-press toggles
--        perf_lock by default, with per-view overrides (e.g. BPM+Beats K3-long
--        cycles time_sig per spec §5.3).
--
-- Phase 14 (plan 14-03): these helpers are now WRAPPED by lib/io/control_router
-- for K1-alt-modifier + long-press + K1+E1 view-cycle semantics. input.lua
-- remains the stateless action factory; control_router owns press-tracking
-- and view-aware routing.
--
-- Phase 9-fix (audit 2026-05-11): docstring rewritten — the prior "K2 → UNDO /
-- K3 → REDO" lines were stale (control_router.lua has overridden these
-- bindings since Phase 14). The helpers themselves don't bind K2/K3 anymore;
-- control_router.handle_key_action is the single entry point for K-press.

local M = {}

--- Translate norns enc(n,d) into a kernel Action, or nil for unbound encoders.
-- @param n number  Encoder index (1..3). 1 is alt-modifier (unused in kernel).
-- @param d number  Signed integer delta from the norns encoder.
-- @return table|nil  ENCODER_DELTA action or nil if encoder is not bound.
function M.encoderAction(n, d)
  if n == 2 or n == 3 then
    return { type = 'ENCODER_DELTA', encoder = n, delta = d }
  end
  return nil
end

--- Translate norns g.key(x,y,z) into a GRID_KEY_DOWN/UP action.
-- norns delivers 1-based grid coords; the kernel expects 0-based. Subtract 1.
-- @param x number    1-based column from norns (1..cols).
-- @param y number    1-based row from norns (1..rows).
-- @param z number    Press state (1 = down, 0 = up).
-- @param cols number Connected grid columns (16 for a 128 grid).
-- @param rows number Connected grid rows (8 for a 128 grid).
-- @return table  GRID_KEY_DOWN (with cols/rows) or GRID_KEY_UP action.
function M.gridKeyAction(x, y, z, cols, rows)
  if z == 1 then
    return { type = 'GRID_KEY_DOWN', x = x - 1, y = y - 1, cols = cols, rows = rows }
  else
    return { type = 'GRID_KEY_UP', x = x - 1, y = y - 1 }
  end
end

--- Translate norns key(n,z) into UNDO / REDO action on press, nil otherwise.
-- @param n number  Key index (1..3). 1 is alt-modifier (unused in kernel).
-- @param z number  Press state (1 = down, 0 = up). Only press emits an action.
-- @return table|nil  UNDO/REDO action, or nil for release / unbound keys.
function M.keyAction(n, z)
  if z ~= 1 then return nil end       -- only on press, not release
  if n == 2 then return { type = 'UNDO' } end
  if n == 3 then return { type = 'REDO' } end
  return nil                          -- K1 is alt modifier, no action
end

return M
