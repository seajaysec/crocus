-- scripts/crocus/lib/io/param_sync.lua
-- Pure helper: mirror kernel state.params changes back into the norns
-- params system after each dispatch.
--
-- Why this exists (crocus-bugs.md C6, 2026-05-11):
--   Grid-press paths (row-6 toggles, ± clusters, play_style_cycle, etc.)
--   mutate state.params directly in the kernel reducer. They do NOT push
--   the new value back to the norns params store. Result: the params menu
--   shows stale values, the user has no UI handle to inspect or recover
--   broken state, and Reset-to-defaults / script-restart UX becomes opaque
--   because "the menu already looks fine" hides the real drift.
--
-- Contract:
--   * Pure function (no norns globals). Caller passes a `params_facade`
--     table that exposes `lookup` (table) + `set(self, nid, value)` —
--     i.e. the live `_G.params` on hardware or a test double in unit
--     tests.
--   * For each id in PARAM_IDS whose value differs between prev and
--     next, call params_facade:set(norns_id(id), next_state.params[id]).
--     Skip if the param is unregistered (lookup miss).
--   * No-op on nil prev/next or missing .params subtables.
--   * The norns-side register_kernel_param action short-circuits the
--     feedback loop (it skips dispatch when state.params[id] already
--     matches the incoming value), so a sync-driven set never re-fires
--     SET_PARAM.
--
-- Lua 5.3 (norns matron). Pure; no side effects beyond params:set.

local param_spec = require('param_spec')

local M = {}

--- Sync the diff between two states into the norns params store.
-- @param params_facade  table  must expose `lookup` table + `set(self, nid, value)`
-- @param prev_state     table  prior state (with .params subtable) or nil
-- @param next_state     table  new state (with .params subtable) or nil
-- @return integer       number of params written
function M.sync(params_facade, prev_state, next_state)
  if params_facade == nil then return 0 end
  if prev_state == nil or next_state == nil then return 0 end
  if prev_state.params == nil or next_state.params == nil then return 0 end

  local writes = 0
  for _, id in ipairs(param_spec.PARAM_IDS) do
    local prev_v = prev_state.params[id]
    local next_v = next_state.params[id]
    if prev_v ~= next_v then
      local nid = param_spec.norns_id(id)
      if params_facade.lookup and params_facade.lookup[nid] then
        -- Per-id pcall mirrors the pattern the pre-C6-fix Reset loop used
        -- (`pcall(params.set, params, n, ...)`). A single mis-clamped value
        -- or a paramset-internal error must not abort the remaining sync —
        -- otherwise a runtime drift in one param would silently desync
        -- the rest.
        local ok = pcall(params_facade.set, params_facade, nid, next_v)
        if ok then writes = writes + 1 end
      end
    end
  end
  return writes
end

return M
