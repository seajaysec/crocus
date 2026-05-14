-- scripts/crocus/test/c6_pset_persistence_test.lua
-- crocus-bugs.md C6 follow-up: PSET persistence across script restart.
--
-- The C6 user report had FOUR claims:
--   1. Row-6 grid presses permanently disable chord triggering.
--   2. Reset-to-defaults doesn't fix it.
--   3. Script restart doesn't fix it.
--   4. Only a hard norns reboot recovers.
--
-- The prior C6 fix (lib/io/param_sync.lua) addressed (1) and (2) — kernel ↔
-- norns store sync after each dispatch + reset routed through dispatch.
--
-- Claims (3)/(4) failed end-to-end verification on hardware because the
-- regex inside crocus.lua action_read at line 1399 was authored for an
-- unquoted PSET format:
--   line:match('^crocus_schema_version:%s*(%d+)')
-- The actual norns PSET file format quotes every id:
--   "crocus_schema_version": 5
-- So the regex NEVER matched the saved schema_version. Result:
-- `from_version` always stayed at 1, the migrator's v1 hard-reset branch
-- always fired, and every script reload silently wiped the user's saved
-- PSET — including row-6-driven changes.
--
-- Two compound consequences:
--   * "Persistence" axis: PSETs do not persist across reload. The user's
--     saved play_style=2 (or any other change) is reset to 0 on every load.
--   * "Drift" axis: even after fixing the sniff so v5 PSETs are correctly
--     identified, the matrix mod's `params:read(nil, true)` post-init hook
--     applies values to the norns store SILENTLY (raw written, action NOT
--     fired). So state.params (kernel side) stays at createInitialState()
--     defaults while norns store reflects the PSET. The kernel-side chord
--     engine then reads stale defaults — a different broken state.
--
-- This test pins BOTH fixes:
--   * pset_sniff.match_schema_line accepts the quoted form.
--   * pset_sniff.sync_norns_to_kernel dispatches SET_PARAM for every
--     kernel id where the norns store value differs from state.params,
--     so the kernel converges with the post-PSET-load norns store.

local assert_eq   = require('assert_eq')
local param_spec  = require('param_spec')
local pset_sniff  = require('pset_sniff')
local state_mod   = require('state')

local T = {}

-- ─── Schema-sniff regex ─────────────────────────────────────────────

function T.test_schema_sniff_matches_quoted_id_actual_pset_format()
  -- This is the literal format norns ParamSet:write produces. Until the
  -- regex fix, this line did NOT match — root cause of C6 (3)/(4).
  local line = '"crocus_schema_version": 5'
  assert_eq.eq(pset_sniff.match_schema_line(line), 5,
    'sniff MUST match quoted norns PSET format')
end

function T.test_schema_sniff_matches_unquoted_id_legacy_form()
  -- The author's original comment + regex assumed this form. Keep
  -- backward compat in case a hand-edited PSET or future norns change
  -- emits it.
  local line = 'crocus_schema_version: 5'
  assert_eq.eq(pset_sniff.match_schema_line(line), 5,
    'sniff MUST still match unquoted legacy form')
end

function T.test_schema_sniff_misses_non_schema_lines()
  for _, line in ipairs({
    '"crocus_play_style": 2',
    '"LEVELS": 9',
    '-- crocus_schema_version is a comment',
    'crocus_schema_version_foo: 7',
    '',
  }) do
    assert_eq.eq(pset_sniff.match_schema_line(line), nil,
      string.format('non-schema line MUST NOT match: %s', line))
  end
end

function T.test_scan_schema_finds_sentinel_in_full_pset()
  -- Simulate a real PSET file: schema line is buried mid-file with quoted
  -- format. Sniff must find it.
  local lines = {
    '"LEVELS": 9',
    '"REVERB": 11',
    '"crocus_root": 0',
    '"crocus_play_style": 2',
    '"crocus_schema_version": 5',
    '"crocus_hold_mode": 1',
  }
  local function iter()
    local i = 0
    return function()
      i = i + 1
      return lines[i]
    end
  end
  assert_eq.eq(pset_sniff.scan_schema(iter()), 5,
    'scan_schema MUST locate quoted sentinel in a mixed-content PSET')
end

function T.test_scan_schema_defaults_to_1_when_absent()
  -- Pre-alignment PSETs had no schema_version sentinel — they are v1 by
  -- convention. Confirm the function returns 1 in that case.
  local lines = {
    '"crocus_root": 0',
    '"crocus_play_style": 0',
  }
  local function iter()
    local i = 0
    return function()
      i = i + 1
      return lines[i]
    end
  end
  assert_eq.eq(pset_sniff.scan_schema(iter()), 1,
    'absent sentinel → v1 (hard-reset path)')
end

-- ─── Norns-to-kernel sync ───────────────────────────────────────────

-- Mock norns params store: backed by a flat id→value table.
local function make_params_mock(values)
  local store = {}
  for nid, v in pairs(values or {}) do store[nid] = v end
  return {
    _store = store,
    get = function(self, nid) return self._store[nid] end,
  }
end

function T.test_sync_norns_to_kernel_dispatches_for_diverged_ids()
  -- Simulate post-PSET-load state:
  --   norns store has play_style=2, key_mode=1 (loaded from PSET via the
  --     matrix mod's silent params:read)
  --   kernel state.params still at defaults from createInitialState
  -- The sync helper must emit SET_PARAM dispatches for play_style and
  -- key_mode so the kernel converges with the norns store.
  local state = state_mod.createInitialState()
  local pmock = make_params_mock({
    [param_spec.norns_id('play_style')] = 2,
    [param_spec.norns_id('key_mode')]   = 1,
    [param_spec.norns_id('root')]       = 0,           -- matches default
    [param_spec.norns_id('hold_mode')]  = 1,           -- matches default
  })
  local dispatched = {}
  local dispatch = function(a) dispatched[#dispatched + 1] = a end
  local n = pset_sniff.sync_norns_to_kernel(pmock, dispatch, state.params)
  -- play_style + key_mode diverge; root + hold_mode match defaults so
  -- those are skipped. (Other PARAM_IDS not in the mock return nil from
  -- the mock's get, also skipped.) Expect exactly 2 dispatches.
  assert_eq.eq(n, 2, 'two diverged params should produce two dispatches')
  local seen = {}
  for _, a in ipairs(dispatched) do
    assert_eq.eq(a.type, 'SET_PARAM', 'all dispatches must be SET_PARAM')
    seen[a.id] = a.value
  end
  assert_eq.eq(seen.play_style, 2, 'play_style dispatch carries norns value 2')
  assert_eq.eq(seen.key_mode,   1, 'key_mode dispatch carries norns value 1')
end

function T.test_sync_norns_to_kernel_no_writes_when_values_match()
  -- After RESET_TO_DEFAULTS, both norns and kernel are at defaults. The
  -- sync must be idempotent (zero dispatches).
  local state = state_mod.createInitialState()
  local store = {}
  for _, id in ipairs(param_spec.PARAM_IDS) do
    store[param_spec.norns_id(id)] = param_spec.PARAMS[id].default
  end
  local pmock = make_params_mock(store)
  local dispatched = {}
  local n = pset_sniff.sync_norns_to_kernel(pmock,
    function(a) dispatched[#dispatched + 1] = a end,
    state.params)
  assert_eq.eq(n, 0, 'matching values → zero dispatches')
  assert_eq.eq(#dispatched, 0, 'no SET_PARAM emitted')
end

function T.test_sync_norns_to_kernel_handles_nil_inputs()
  assert_eq.eq(pset_sniff.sync_norns_to_kernel(nil, nil, nil), 0,
    'all nil → 0 dispatches')
  local state = state_mod.createInitialState()
  local pmock = make_params_mock({})
  assert_eq.eq(pset_sniff.sync_norns_to_kernel(pmock, nil, state.params), 0,
    'nil dispatch → 0 dispatches')
  assert_eq.eq(pset_sniff.sync_norns_to_kernel(nil, function() end, state.params), 0,
    'nil params → 0 dispatches')
end

-- ─── End-to-end: PSET round-trip preserves play_style ──────────────
-- The integration story: user cycles play_style on row 6 → kernel + norns
-- both become 2 (Free) → params:write saves "crocus_play_style": 2 to disk
-- → script restart → matron clears params, calls init(), matrix mod fires
-- params:read(nil, true) → norns raw values restored from PSET, but kernel
-- state at createInitialState defaults → action_read fires → sniff
-- correctly identifies v5 → identity migrate (no reset) → sync_norns_to_kernel
-- bangs kernel state to mirror norns → state.params.play_style == 2.

function T.test_end_to_end_v6_pset_round_trip_via_sniff_plus_sync()
  -- S3 (2026-05-11): bumped to v6 alongside the perf_mode enum REORDER.
  -- The test verifies the CURRENT-schema round-trip mechanism — when a PSET
  -- is at the current version, no migrate reset, sync just bangs kernel to
  -- match norns. (Pre-S3 PSETs at v5 hard-reset; that is migrate_test's
  -- domain, not this end-to-end mechanism test.)
  --
  -- Step 1: starting kernel state at defaults.
  local state = state_mod.createInitialState()
  assert_eq.eq(state.params.play_style, 0, 'initial kernel play_style is 0')

  -- Step 2: simulate the post-`params:read` norns store: every kernel id
  -- carries the value from the user's saved PSET.
  local saved_pset = {}
  for _, id in ipairs(param_spec.PARAM_IDS) do
    saved_pset[param_spec.norns_id(id)] = param_spec.PARAMS[id].default
  end
  saved_pset[param_spec.norns_id('play_style')] = 2  -- user cycled to Free
  saved_pset[param_spec.norns_id('key_mode')]   = 1  -- user toggled Key Mode
  saved_pset[param_spec.norns_id('hold_mode')]  = 0  -- user toggled latch
  saved_pset[param_spec.norns_id('schema_version')] = 6

  local pmock = make_params_mock(saved_pset)

  -- Step 3: sniff the saved schema_version from the file lines (mimic
  -- the action_read body).
  local file_lines = {
    '"LEVELS": 9',
    '"crocus_root": 0',
    '"crocus_play_style": 2',
    '"crocus_schema_version": 6',
    '"crocus_key_mode": 1',
    '"crocus_hold_mode": 0',
  }
  local function iter()
    local i = 0
    return function()
      i = i + 1
      return file_lines[i]
    end
  end
  local sniffed = pset_sniff.scan_schema(iter())
  assert_eq.eq(sniffed, 6,
    'sniff MUST correctly identify v6 PSET (would fail pre-fix → 1)')

  -- Step 4: with sniff=v6, action_read takes the identity branch → no
  -- migrate reset. So we now sync norns → kernel.
  local dispatched_actions = {}
  local dispatch = function(action)
    dispatched_actions[#dispatched_actions + 1] = action
    -- Mimic the production register_kernel_param.action behavior: apply
    -- the SET_PARAM to state.params so subsequent sync calls don't
    -- re-dispatch (idempotence).
    if action.type == 'SET_PARAM' then
      state.params[action.id] = action.value
    end
  end
  local n = pset_sniff.sync_norns_to_kernel(pmock, dispatch, state.params)

  -- Three diverged ids: play_style, key_mode, hold_mode.
  assert_eq.eq(n, 3, 'three diverged params → three SET_PARAM dispatches')
  assert_eq.eq(state.params.play_style, 2, 'kernel play_style mirrors saved 2 (Free)')
  assert_eq.eq(state.params.key_mode,   1, 'kernel key_mode mirrors saved 1')
  assert_eq.eq(state.params.hold_mode,  0, 'kernel hold_mode mirrors saved 0')

  -- Step 5: round-trip idempotence. Calling sync again with the now-
  -- aligned state.params produces zero dispatches.
  local n2 = pset_sniff.sync_norns_to_kernel(pmock, dispatch, state.params)
  assert_eq.eq(n2, 0, 'second sync is a no-op (idempotent)')
end

return T
