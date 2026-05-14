-- scripts/crocus/test/migrate_test.lua
-- Phase 7 (P7 / T7.1, 2026-05-11): crocus-orchid-alignment clean-break gate.
-- S3 (crocus-spec-alignment.md, 2026-05-11): bumped CURRENT_SCHEMA_VERSION
-- 5 → 6 to gate the perf_mode enum REORDER (STRUM_2OCT/ARP_2OCT inserted).
-- v5 PSETs storing perf_mode = 2..5 would silently reinterpret under v6 enum
-- semantics, so they hard-reset (consistent with the established clean break).
--
-- The intermediate v1→v2→v3→v4→v5 transform chain was dropped in Phase 7.
-- v6 alignment = current; ANY loaded PSET with schema_version<6 (or,
-- defensively, >6) is hard-reset to v6 defaults via param_spec.createDefaultState().
-- The migrate API now returns (payload, was_reset) so the script layer
-- (crocus.lua) can surface a one-time "v1 PSET reset to defaults" log line.
--
-- See docs/superpowers/specs/2026-05-11-crocus-orchid-alignment-design.md §8.3
-- "Clean break: v2 PSETs not v1-compatible".

local assert_eq = require('assert_eq')
local migrate = require('migrate')
local param_spec = require('param_spec')

local T = {}

-- ─── CURRENT_SCHEMA_VERSION sanity ─────────────────────────────────

function T.test_current_schema_version_is_6()
  assert_eq.eq(migrate.CURRENT_SCHEMA_VERSION, 6,
    'S3 alignment bumps schema_version 5 → 6')
end

-- ─── Pre-alignment PSET versions all hard-reset to defaults ──────

function T.test_v1_payload_hard_resets()
  -- Per the original D-07 convention, absent schema_version ≡ v1.
  -- Pre-alignment PSETs (v1 with arbitrary fields) → hard reset.
  local pset = { root = 5, octave = 4, scale = 2 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true, 'v1 PSET was reset')
  assert_eq.eq(out.schema_version, 6, 'reset payload stamped at v6')
  assert_eq.eq(out.root, param_spec.PARAMS.root.default, 'root reset to default')
  assert_eq.eq(out.octave, param_spec.PARAMS.octave.default, 'octave reset to default')
end

function T.test_v2_payload_hard_resets()
  local pset = { schema_version = 2, root = 5 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true)
  assert_eq.eq(out.schema_version, 6)
  assert_eq.eq(out.root, param_spec.PARAMS.root.default)
end

function T.test_v3_payload_hard_resets()
  local pset = { schema_version = 3, root = 5, view_mode = 1 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true)
  assert_eq.eq(out.schema_version, 6)
  assert_eq.eq(out.root, param_spec.PARAMS.root.default)
  assert_eq.eq(out.view_mode, param_spec.PARAMS.view_mode.default)
end

function T.test_v4_payload_hard_resets()
  local pset = { schema_version = 4, root = 5, scale = 2 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true)
  assert_eq.eq(out.schema_version, 6)
  -- The pre-alignment `scale` field is not in v6; the reset payload should
  -- not carry it (it's not part of the defaults).
  assert_eq.eq(out.scale, nil, 'pre-alignment scale field not in v6 reset payload')
end

-- S3 (2026-05-11): v5 PSETs are now PRE-S3 — perf_mode REORDER means
-- v5 perf_mode integers (e.g. 2 = SLOP) would silently reinterpret as
-- v6 STRUM_2OCT. Hard-reset is the established clean-break path.
function T.test_v5_payload_hard_resets()
  local pset = { schema_version = 5, root = 5, perf_mode = 3 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true, 'v5 PSET pre-S3; hard reset')
  assert_eq.eq(out.schema_version, 6)
  assert_eq.eq(out.root, param_spec.PARAMS.root.default,
    'pre-S3 root field reset to default (clean break)')
  assert_eq.eq(out.perf_mode, param_spec.PARAMS.perf_mode.default,
    'pre-S3 perf_mode reset to OFF (musically benign)')
end

-- ─── v6 PSETs pass through unchanged ─────────────────────────────

function T.test_v6_payload_passes_through()
  local pset = { schema_version = 6, root = 5 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, false, 'v6 PSET is current; not reset')
  assert_eq.eq(out.schema_version, 6)
  assert_eq.eq(out.root, 5, 'v6 PSET field preserved')
end

function T.test_v6_payload_returns_original_table()
  -- The contract: v6 PSETs pass through. We don't promise NOT to return the
  -- same table reference (we do, in fact), but the field content must match.
  local pset = { schema_version = 6, root = 7, octave = 5, perf_mode = 4 }
  local out, _ = migrate.migrateToCurrent(pset)
  assert_eq.eq(out.root, 7)
  assert_eq.eq(out.octave, 5)
  assert_eq.eq(out.perf_mode, 4)   -- ARP under v6 enum
end

-- ─── Defensive paths ─────────────────────────────────────────────

function T.test_future_version_hard_resets()
  -- A PSET from a future binary stamped at v99: hard reset.
  local pset = { schema_version = 99, root = 5 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true, 'future-version PSET defensively reset')
  assert_eq.eq(out.schema_version, 6)
end

function T.test_nil_payload_returns_defaults_no_reset()
  -- Cold start: no payload at all. Caller gets defaults; was_reset=false
  -- because there was nothing to reset.
  local out, was_reset = migrate.migrateToCurrent(nil)
  assert_eq.eq(was_reset, false, 'nil payload is not a reset event')
  assert_eq.eq(out.schema_version, 6)
  assert_eq.eq(out.root, param_spec.PARAMS.root.default)
end

-- ─── Float schema_version handled ───────────────────────────────

function T.test_float_schema_version_6_0_passes_through()
  -- Hardware float-key gotcha: schema_version may come back as 6.0 from
  -- a controlspec read. Should be treated as integer 6.
  local pset = { schema_version = 6.0, root = 5 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, false, 'float 6.0 ≡ 6; not reset')
  assert_eq.eq(out.root, 5)
end

function T.test_float_schema_version_3_0_hard_resets()
  local pset = { schema_version = 3.0, root = 5 }
  local out, was_reset = migrate.migrateToCurrent(pset)
  assert_eq.eq(was_reset, true, 'float 3.0 ≡ 3 < 6; hard reset')
  assert_eq.eq(out.schema_version, 6)
end

-- ─── resetWarnings is a no-op-safe stub ─────────────────────────

function T.test_reset_warnings_is_callable()
  -- crocus.lua cleanup() calls migrate.resetWarnings(); make sure it still
  -- exists post-clean-break refactor.
  migrate.resetWarnings()
  -- A second call should remain a no-op.
  migrate.resetWarnings()
end

return T
