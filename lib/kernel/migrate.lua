-- scripts/crocus/lib/kernel/migrate.lua
-- Pure-function PSET schema gate: v2-alignment clean break.
--
-- Phase 7 (P7 / T7.1, 2026-05-11) of the crocus-orchid-alignment effort
-- deliberately drops the intermediate v1→v2→v3→v4→v5 transform chain in
-- favor of a single hard-reset gate. Rationale (spec §14 + user direction
-- "We are not to hold onto legacy code just because it exists … when the
-- whole goal is to implement something that's functional in a TOTALLY NEW
-- WAY"):
--
--   * v2 alignment is itself a CLEAN BREAK from v1/v2/v3/v4 PSETs.
--   * The intermediate transforms (v1→v2, v2→v3, v3→v4, v4→v5) were dev
--     tooling that served the iterative alignment effort. They do NOT
--     ship with v2 final — preserving them implies a stability contract
--     the alignment was never meant to honor.
--   * The orchid-aligned v2 = schema_version=6 (was 5; bumped in S3 for
--     the perf_mode enum REORDER). ANY loaded payload with
--     schema_version < 6 (or, defensively, > 6) is reset to the v6
--     defaults via param_spec.createDefaultState().
--
-- Caller contract change (P7 / T7.1): migrateToCurrent() now returns
-- TWO values — (payload, was_reset). When was_reset == true the caller
-- (crocus.lua) should log "v1 PSET reset to defaults" once so the user
-- knows their saved PSET was discarded. The legacy single-value call
-- sites still work via Lua's multi-value-return-to-single-assign coercion
-- but new call sites should consume both.
--
-- Diagnostic channel = io.stderr (one line per reset event; stderr is
-- captured by matron's systemd journal and surfaces in maiden REPL/log).
-- Lua 5.3 (norns matron).
--
-- Lua 5.3 integer/float gotcha (still relevant):
--   params:get() for controlspec params returns whole-valued floats (e.g.
--   `2.0`, not integer `2`). math.tointeger coerces whole floats to int
--   while leaving non-coerceable values as-is. We use it here for the
--   schema_version range comparison so a hand-edited PSET with `5.0` (or
--   even `5.5`) still routes correctly.

local param_spec = require('param_spec')

local M = {}

--- Schema version this binary natively understands.
--  v2 alignment (Phases 1-7 of crocus-orchid-alignment, 2026-05-11):
--    schema_version=5 is the v2 final shape. PSETs with schema_version<5
--    were created BEFORE the alignment and have field semantics that
--    don't match v5 (different param ranges, missing fields like
--    key_quality/scale_mode/key_root_pc, dropped fields like the
--    single-axis `scale` enum). Rather than preserve them via per-step
--    transforms (the prior approach), v2 reset-on-load.
--  S3 (crocus-spec-alignment.md, 2026-05-11): bumped 5 → 6 for the
--    perf_mode enum REORDER (STRUM_2OCT/ARP_2OCT inserted; SLOP/ARP/HARP/
--    PATTERN shift to new positions). v5 PSETs storing perf_mode=2..5 would
--    silently reinterpret under v6 semantics — hard-reset is the safest path
--    consistent with the established clean-break philosophy.
M.CURRENT_SCHEMA_VERSION = 6

-- ─── One-time warning idiom (kept for forward-compat & gap detection) ──
local warned = {}

local function warn_once(key, message)
  if not warned[key] then
    warned[key] = true
    io.stderr:write(message .. '\n')
  end
end

--- Clear the module-local warning state. Called by tests + crocus.lua cleanup().
function M.resetWarnings()
  warned = {}
end

-- ─── Hard-reset path ────────────────────────────────────────────────
-- Discards loaded payload; returns fresh default state stamped at
-- CURRENT_SCHEMA_VERSION. Caller observes was_reset=true and is
-- expected to surface a user-facing notification.
local function reset_to_defaults()
  local default = param_spec.createDefaultState()
  default.schema_version = M.CURRENT_SCHEMA_VERSION
  io.stderr:write('crocus: v1 PSET reset to defaults\n')
  return default, true
end

--- Migrate a loaded PSET payload to the current schema.
--  Returns (payload, was_reset) where was_reset is true when the original
--  payload was discarded in favor of defaults.
--
--  Routing rules:
--    payload == nil                              → defaults (was_reset=false; cold start)
--    payload.schema_version == nil               → v1 by convention → hard reset
--    payload.schema_version <  CURRENT (6)       → hard reset (v1..v5 pre-S3 PSETs)
--    payload.schema_version == CURRENT (6)       → identity (was_reset=false)
--    payload.schema_version >  CURRENT           → hard reset (defensive: future PSET on older binary)
function M.migrateToCurrent(payload)
  if payload == nil then
    local default = param_spec.createDefaultState()
    default.schema_version = M.CURRENT_SCHEMA_VERSION
    return default, false
  end
  -- Float-key defense (same hardware footgun as the old chain). Coerce
  -- 5.0 → 5 so the equality check below doesn't accidentally reset a
  -- well-formed PSET with a float-valued schema field.
  local v_raw = payload.schema_version
  local v = nil
  if type(v_raw) == 'number' then
    v = math.tointeger(v_raw) or v_raw
  end
  if v == nil then
    -- Per the original D-07 convention, absent schema_version ≡ v1 ≡ pre-
    -- alignment. Hard reset.
    return reset_to_defaults()
  end
  if v < M.CURRENT_SCHEMA_VERSION then
    return reset_to_defaults()
  end
  if v > M.CURRENT_SCHEMA_VERSION then
    -- Defensive: a PSET stamped at a future schema (user upgraded then
    -- downgraded). Hard reset rather than risk loading fields whose
    -- semantics we don't understand.
    warn_once(
      'forward_compat_v' .. tostring(v),
      string.format('[migrate] PSET is from a future schema version (%d); resetting to v%d defaults',
        v, M.CURRENT_SCHEMA_VERSION)
    )
    return reset_to_defaults()
  end
  -- v == CURRENT_SCHEMA_VERSION: pass through unchanged.
  return payload, false
end

return M
