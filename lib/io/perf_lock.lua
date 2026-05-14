-- scripts/crocus/lib/io/perf_lock.lua
-- Phase 15 (PERF-09) Performance-Lock helpers. crocus.lua's
-- params.action_read body wraps the pset-load migrate with capture (before) +
-- restore (after) calls from this module. When perf_lock_active is true,
-- the {perf_mode, strum_speed, slop_amount, pattern_id} param values are
-- restored to their pre-load values after migration runs (manual §7.3).
--
-- Usage shape (in crocus.lua action_read):
--   local active = (state.params.perf_lock == 1)
--   local captured = perf_lock.capture(snapshot, perf_lock.LOCKED_PARAM_IDS, active)
--   -- ...run migrate / params:read body that may mutate snapshot...
--   perf_lock.restore(snapshot, captured, active)
--
-- Pure helper; zero norns globals. Lua 5.3 (norns matron).

local M = {}

-- LOCKED_PARAM_IDS — the params Performance Lock protects across pset loads.
-- Audit Item 23 (2026-05-11) — Design spec §8.5 places the "Performance"
-- group as: perf_mode, strum_speed, slop_amount, arp_mode, arp_rate,
-- pattern_id_perf, perf_lock. perf_lock itself is the toggle and is not
-- meaningful to restore. The previous list:
--   * Included 'pattern_id' (Beats group per §8.5, not Performance) — REMOVED.
--   * Missed 'pattern_id_perf' (Pattern perf-mode selection) — ADDED.
--   * Missed 'arp_mode' and 'arp_rate' (Performance group per §8.5) — ADDED.
-- Without this fix, a PSET load with perf_lock=1 would silently clobber the
-- user's Pattern selection / ARP settings — exactly what perf_lock prevents.
M.LOCKED_PARAM_IDS = {
  'perf_mode', 'strum_speed', 'slop_amount',
  'pattern_id_perf', 'arp_mode', 'arp_rate',
}

--- Capture lock-protected param values from a snapshot.
-- @param snapshot          table  { param_id = value, ... } (read-only here)
-- @param locked_ids        array  list of param-id strings to capture
-- @param perf_lock_active  bool   if false: returns nil (no capture)
-- @return table?           map of {id = value} for each locked id, or nil
function M.capture(snapshot, locked_ids, perf_lock_active)
  if not perf_lock_active then return nil end
  if snapshot == nil or locked_ids == nil then return nil end
  local captured = {}
  for _, id in ipairs(locked_ids) do
    captured[id] = snapshot[id]
  end
  return captured
end

--- Restore captured param values into a (possibly mutated) snapshot.
-- @param snapshot          table  to mutate in place; also returned for chaining
-- @param captured          table? as returned by M.capture (or nil/no-op)
-- @param perf_lock_active  bool   if false: no-op (returns snapshot unchanged)
-- @return table            the (mutated) snapshot
function M.restore(snapshot, captured, perf_lock_active)
  if not perf_lock_active then return snapshot end
  if captured == nil then return snapshot end
  if snapshot == nil then return snapshot end
  for id, val in pairs(captured) do
    snapshot[id] = val
  end
  return snapshot
end

--- captureAndRestore — documentation-only stub.
-- The production usage is two-step (capture → run mutating action →
-- restore), so this combiner is a documentation-only signature kept here
-- in case a future caller wants the full round-trip in a single call.
-- See M.capture / M.restore for the actual API.
function M.captureAndRestore(snapshot, locked_ids, perf_lock_active)
  -- Identity by default — caller is expected to use capture/restore
  -- around their mutating action. Returning snapshot unchanged here lets
  -- the convenience wrapper compose without surprising side effects.
  return snapshot
end

return M
