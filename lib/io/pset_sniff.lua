-- scripts/crocus/lib/io/pset_sniff.lua
-- Pure helper: peek at a PSET file's stored schema_version sentinel without
-- relying on norns' params system (which has already applied the file at
-- action_read entry, so params:get('schema_version') only tells you what
-- norns DECIDED to apply — useful for diagnostic, useless for "what did
-- the file actually contain before this load?").
--
-- Why this exists (crocus-bugs.md C6 follow-up, 2026-05-11):
--   The inline regex in crocus.lua action_read was authored for the
--   PSET format `crocus_schema_version: 5` (unquoted id). The actual
--   norns PSET format quotes every id: `"crocus_schema_version": 5`.
--   The original regex `^crocus_schema_version:%s*(%d+)` never matched
--   the live file format → from_version stayed at 1 → migrator's v1
--   hard-reset branch ran on EVERY load → user PSETs were silently
--   discarded on every script restart. Side effect: row-6 broken state
--   (Free play_style) was wiped on reload because the reset path
--   reapplied defaults via params:set (non-silent action firing).
--
--   Fixing only the regex would re-introduce the persistence axis of the
--   C6 user report (broken state survives reload). The companion fix
--   (kernel_sync below) bangs every kernel param after a successful
--   schema match so state.params mirrors the post-PSET-load norns store —
--   without it, the matrix mod's `params:read(nil, true)` post-init hook
--   silently sets norns raw values without firing actions, leaving
--   state.params at createInitialState() defaults.
--
-- Pure (no norns globals). Lua 5.3 (norns matron) + 5.5 (dev).

local param_spec = require('param_spec')

local M = {}

-- ─── schema_version regex ──────────────────────────────────────────
-- Public for tests; the production action_read uses this directly to keep
-- the sniff logic in one place.
--
-- Accepts BOTH the unquoted form (legacy expectation in the prior author's
-- comment) and the quoted form (actual norns PSET output). The quote
-- character is optional via `"?` on both sides of the id.
M.SCHEMA_PATTERN = '^"?crocus_schema_version"?:%s*(%d+)'

--- Sniff a single PSET line for the schema_version sentinel.
-- @param line string  one line from a .pset file
-- @return integer|nil schema version on match, nil on miss
function M.match_schema_line(line)
  if line == nil then return nil end
  local v = line:match(M.SCHEMA_PATTERN)
  if v == nil then return nil end
  return tonumber(v)
end

--- Scan a PSET file (by lines iterator) for the schema_version sentinel.
-- @param lines_iter function returning successive lines (e.g. io.lines(f))
-- @return integer schema version, or 1 if no sentinel is present
function M.scan_schema(lines_iter)
  if lines_iter == nil then return 1 end
  for line in lines_iter do
    local v = M.match_schema_line(line)
    if v ~= nil then return v end
  end
  return 1
end

--- Mirror the post-read norns params store into state.params.
-- After norns' params:read (silent or not), the norns store is authoritative
-- for the loaded PSET values; the kernel state.params is still at
-- createInitialState() defaults. Walk every kernel PARAM_ID, read its norns
-- value, and dispatch a SET_PARAM to update state.params so the kernel
-- agrees with what the user actually saved.
--
-- @param params_facade  table  norns params system (live `_G.params` on
--                              hardware; mock with `get(self,nid)` in tests)
-- @param dispatch       fn     `function(action)` — crocus_dispatch in
--                              production; spy in tests
-- @param current_params table  state.params at call time, so we can skip
--                              ids whose norns value already matches kernel
-- @return integer       number of SET_PARAM dispatches emitted
function M.sync_norns_to_kernel(params_facade, dispatch, current_params)
  if params_facade == nil or dispatch == nil then return 0 end
  current_params = current_params or {}
  local dispatches = 0
  for _, id in ipairs(param_spec.PARAM_IDS) do
    local nid = param_spec.norns_id(id)
    -- pcall the get — a missing param (extension_addition on a partial
    -- deploy, etc.) returns nil safely. Only dispatch when norns has a
    -- value AND it differs from kernel state.
    local ok, value = pcall(params_facade.get, params_facade, nid)
    if ok and value ~= nil and value ~= current_params[id] then
      dispatch({ type = 'SET_PARAM', id = id, value = value })
      dispatches = dispatches + 1
    end
  end
  return dispatches
end

return M
