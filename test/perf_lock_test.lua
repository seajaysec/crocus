-- scripts/crocus/test/perf_lock_test.lua
-- Audit Item 23 (2026-05-11): LOCKED_PARAM_IDS must cover the design spec
-- §8.5 "Performance" group: perf_mode, strum_speed, slop_amount, arp_mode,
-- arp_rate, pattern_id_perf. The previous list missed pattern_id_perf /
-- arp_mode / arp_rate and incorrectly included pattern_id (a Beats param).

local assert_eq = require('assert_eq')
local perf_lock = require('perf_lock')

local T = {}

-- ─── Membership of the canonical Performance group ───────────────────

function T.test_locked_param_ids_includes_perf_mode()
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['perf_mode'], 'perf_mode must be locked')
end

function T.test_locked_param_ids_includes_strum_speed()
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['strum_speed'], 'strum_speed must be locked')
end

function T.test_locked_param_ids_includes_slop_amount()
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['slop_amount'], 'slop_amount must be locked')
end

function T.test_locked_param_ids_includes_pattern_id_perf()
  -- Audit Item 23: Pattern perf-mode selection must be locked.
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['pattern_id_perf'],
    'pattern_id_perf must be locked (Pattern perf-mode selection)')
end

function T.test_locked_param_ids_includes_arp_mode()
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['arp_mode'], 'arp_mode must be locked (Performance group)')
end

function T.test_locked_param_ids_includes_arp_rate()
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.truthy(ids['arp_rate'], 'arp_rate must be locked (Performance group)')
end

-- ─── Beats-group params NOT in LOCKED_PARAM_IDS ──────────────────────

function T.test_locked_param_ids_excludes_pattern_id()
  -- pattern_id is the DRUM pattern (Beats group per §8.5), not a Performance
  -- setting. Removing it lets drum-pattern selections take effect across pset
  -- loads even when perf_lock=1.
  local ids = {}
  for _, id in ipairs(perf_lock.LOCKED_PARAM_IDS) do ids[id] = true end
  assert_eq.falsy(ids['pattern_id'],
    'pattern_id is a Beats param, not Performance — should NOT be locked')
end

-- ─── capture / restore round-trip with the new list ──────────────────

function T.test_capture_and_restore_protects_all_performance_params()
  -- Simulate the pset-load capture/restore flow: capture pre-load values,
  -- mutate the snapshot to simulate a pset overwrite, restore — should
  -- preserve every locked id.
  local snapshot = {
    perf_mode = 3, strum_speed = 100, slop_amount = 0.5,
    pattern_id_perf = 7, arp_mode = 2, arp_rate = 4,
    pattern_id = 9,           -- Beats param; should NOT be preserved
  }
  local captured = perf_lock.capture(snapshot, perf_lock.LOCKED_PARAM_IDS, true)

  -- Mutate the snapshot to simulate a pset-load overwriting every field.
  snapshot.perf_mode = 0; snapshot.strum_speed = 30; snapshot.slop_amount = 0
  snapshot.pattern_id_perf = 1; snapshot.arp_mode = 0; snapshot.arp_rate = 0
  snapshot.pattern_id = 1

  perf_lock.restore(snapshot, captured, true)

  -- Performance params restored.
  assert_eq.eq(snapshot.perf_mode, 3)
  assert_eq.eq(snapshot.strum_speed, 100)
  assert_eq.eq(snapshot.slop_amount, 0.5)
  assert_eq.eq(snapshot.pattern_id_perf, 7)
  assert_eq.eq(snapshot.arp_mode, 2)
  assert_eq.eq(snapshot.arp_rate, 4)
  -- Beats param NOT restored — the pset-load value is preserved.
  assert_eq.eq(snapshot.pattern_id, 1)
end

function T.test_capture_returns_nil_when_perf_lock_inactive()
  local captured = perf_lock.capture({ perf_mode = 3 }, perf_lock.LOCKED_PARAM_IDS, false)
  assert_eq.eq(captured, nil)
end

function T.test_restore_is_noop_when_perf_lock_inactive()
  local snapshot = { perf_mode = 0 }
  perf_lock.restore(snapshot, { perf_mode = 5 }, false)
  assert_eq.eq(snapshot.perf_mode, 0, 'restore should not run when perf_lock is inactive')
end

return T
