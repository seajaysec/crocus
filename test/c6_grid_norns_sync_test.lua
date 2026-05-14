-- scripts/crocus/test/c6_grid_norns_sync_test.lua
-- C6 fix: bidirectional sync from kernel state.params back to the norns
-- params system after every dispatch. This test PINS THE FIX by simulating
-- a minimal norns params double and verifying the production sync layer
-- (lib/io/param_sync.lua) pushes the post-dispatch kernel value back into
-- the norns store after a row-6 grid press cycles play_style.
--
-- Why this test exists: the C6 bug surfaced as
--   "messing with row-6 buttons permanently disables chord triggering;
--    Reset to defaults and script restart don't fix it."
-- Root cause class: the row-6 grid presses (play_style_cycle, key_mode_toggle,
-- chord_hold_toggle, voicing±, octave±, perf_mode±) mutate state.params
-- directly in the kernel reducer. They never push the new value back to
-- the norns params store. Result: kernel state and norns store drift
-- apart. The user looks at the params menu, sees the default value, has
-- no UI handle to fix the bad state, and assumes "Reset" is broken when
-- in fact the asymmetry has hidden the broken state from them.
--
-- Fix: lib/io/param_sync.lua exposes M.sync(params_facade, prev, next)
-- which the crocus.lua dispatch wrapper calls after each successful
-- kernel dispatch. Iterates kernel.param_spec.PARAM_IDS; for each id
-- whose value diverged between prev_state.params and next_state.params,
-- writes the new value back to the norns store via params:set.

local assert_eq = require('assert_eq')
local state_mod = require('state')
local undo = require('undo')
local param_spec = require('param_spec')
local param_sync = require('param_sync')

local T = {}

-- ─── Mock params double ─────────────────────────────────────────────
-- Tracks per-id values + records every set call. Mirrors the surface
-- crocus.lua's sync layer touches: params:set(nid, v), params.lookup[nid].
local function make_params_mock(initial)
  local store = {}
  local set_log = {}
  -- Pre-register every kernel param at default.
  for _, id in ipairs(param_spec.PARAM_IDS) do
    local nid = param_spec.norns_id(id)
    store[nid] = (initial and initial[id]) or param_spec.PARAMS[id].default
  end
  local lookup = {}
  for nid, _ in pairs(store) do lookup[nid] = true end

  return {
    lookup = lookup,
    get = function(self, nid) return store[nid] end,
    set = function(self, nid, value)
      store[nid] = value
      set_log[#set_log + 1] = { id = nid, value = value }
    end,
    -- Test harness accessors:
    _store    = store,
    _set_log  = set_log,
  }
end

-- ─── Tests ─────────────────────────────────────────────────────────

-- This test FAILS if param_sync.sync does not exist or the dispatch path
-- doesn't surface the new value. Load-bearing assertion for C6.
function T.test_play_style_cycle_press_syncs_to_norns()
  local s = state_mod.createInitialState()
  local ring = undo.createUndoRing(8)
  local pmock = make_params_mock()

  assert_eq.eq(pmock:get(param_spec.norns_id('play_style')), 0,
    'norns store starts at default 0 (Simple)')
  assert_eq.eq(s.params.play_style, 0, 'kernel starts at default 0 (Simple)')

  -- Press play_style_cycle_plus (post-2026-05-13 reorg: R6C11 → x=10, y=5).
  local prev = s
  local r = state_mod.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, ring)

  assert_eq.eq(r.state.params.play_style, 1,
    'kernel state.params.play_style cycled 0→1 (Advanced) on press')

  -- *** Fix-pinning assertion ***
  param_sync.sync(pmock, prev, r.state)
  assert_eq.eq(pmock:get(param_spec.norns_id('play_style')), 1,
    'norns store mirrors kernel post-dispatch (C6 drift fix)')
end

-- Cycle three times: Simple→Advanced→Free→Simple. Each step the norns
-- store must follow the kernel.
function T.test_play_style_cycle_three_times_full_round_trip()
  local s = state_mod.createInitialState()
  local ring = undo.createUndoRing(8)
  local pmock = make_params_mock()
  local expected = { 1, 2, 0 }
  for step, want in ipairs(expected) do
    local prev = s
    local r = state_mod.dispatch(s,
      { type = 'GRID_KEY_DOWN', x = 10, y = 5, cols = 16, rows = 8 }, ring)
    r = state_mod.dispatch(r.state,
      { type = 'GRID_KEY_UP', x = 10, y = 5, cols = 16, rows = 8 }, r.undoRing)
    param_sync.sync(pmock, prev, r.state)
    s = r.state
    ring = r.undoRing
    assert_eq.eq(pmock:get(param_spec.norns_id('play_style')), want,
      string.format('step %d: norns mirrors kernel play_style=%d', step, want))
  end
end

-- All other row-6 toggle/cycle cells must also sync.
function T.test_row6_other_cells_sync_to_norns()
  -- Coords post-2026-05-13 reorg: voicing±/octave±/chord_hold moved to
  -- R5; voicing_mode_toggle and key_mode_toggle on R6 left side; perf_mode±
  -- on R6 right side.
  local cells = {
    { name = 'key_mode_toggle',   x = 15, y = 5, id = 'key_mode',  expect = 1 },
    { name = 'chord_hold_toggle', x = 15, y = 6, id = 'hold_mode', expect = 0 },
    { name = 'voicing_minus',     x = 9,  y = 4, id = 'voicing_dial', expect = 19 },
    { name = 'voicing_plus',      x = 10, y = 4, id = 'voicing_dial', expect = 21 },
    { name = 'octave_minus',      x = 12, y = 4, id = 'octave',   expect = 2 },
    { name = 'octave_plus',       x = 13, y = 4, id = 'octave',   expect = 4 },
    { name = 'perf_mode_minus',   x = 12, y = 5, id = 'perf_mode', expect = 0 },  -- clamped
    { name = 'perf_mode_plus',    x = 13, y = 5, id = 'perf_mode', expect = 1 },
  }
  for _, c in ipairs(cells) do
    local s = state_mod.createInitialState()
    local ring = undo.createUndoRing(8)
    local pmock = make_params_mock()
    local prev = s
    local r = state_mod.dispatch(s,
      { type = 'GRID_KEY_DOWN', x = c.x, y = c.y, cols = 16, rows = 8 }, ring)
    param_sync.sync(pmock, prev, r.state)
    assert_eq.eq(pmock:get(param_spec.norns_id(c.id)), c.expect,
      string.format('%s press: norns %s should reflect kernel value %d',
        c.name, c.id, c.expect))
  end
end

-- After a sequence of row-6 presses + a Reset_to_defaults, the norns store
-- must end up at all defaults (matching kernel).
function T.test_reset_after_row6_drift_restores_norns_to_defaults()
  local s = state_mod.createInitialState()
  local ring = undo.createUndoRing(8)
  local pmock = make_params_mock()

  -- Drift: cycle play_style twice (→Free), toggle key_mode (→1), toggle hold (→0).
  -- Coords post-2026-05-13 reorg.
  local presses = {
    { x = 10, y = 5 },   -- play_style_cycle_plus → 1
    { x = 10, y = 5 },   -- play_style_cycle_plus → 2 (Free)
    { x = 15, y = 5 },   -- key_mode_toggle (R6 C16) → 1
    { x = 15, y = 6 },   -- chord_hold_toggle (R7 C16) → 0
  }
  for _, p in ipairs(presses) do
    local prev = s
    local r = state_mod.dispatch(s,
      { type = 'GRID_KEY_DOWN', x = p.x, y = p.y, cols = 16, rows = 8 }, ring)
    r = state_mod.dispatch(r.state,
      { type = 'GRID_KEY_UP', x = p.x, y = p.y, cols = 16, rows = 8 }, r.undoRing)
    param_sync.sync(pmock, prev, r.state)
    s = r.state
    ring = r.undoRing
  end

  assert_eq.eq(pmock:get(param_spec.norns_id('play_style')), 2,
    'after drift: norns play_style mirrors kernel Free')
  assert_eq.eq(pmock:get(param_spec.norns_id('key_mode')), 1,
    'after drift: norns key_mode mirrors kernel 1')
  assert_eq.eq(pmock:get(param_spec.norns_id('hold_mode')), 0,
    'after drift: norns hold_mode mirrors kernel 0')

  -- Dispatch RESET_TO_DEFAULTS and sync.
  local prev = s
  local r = state_mod.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, ring)
  param_sync.sync(pmock, prev, r.state)

  assert_eq.eq(r.state.params.play_style, 0, 'kernel reset → play_style=0')
  assert_eq.eq(pmock:get(param_spec.norns_id('play_style')), 0,
    'norns store reset → play_style=0')
  assert_eq.eq(r.state.params.key_mode, 0, 'kernel reset → key_mode=0')
  assert_eq.eq(pmock:get(param_spec.norns_id('key_mode')), 0,
    'norns store reset → key_mode=0')
  assert_eq.eq(r.state.params.hold_mode, 1, 'kernel reset → hold_mode=1')
  assert_eq.eq(pmock:get(param_spec.norns_id('hold_mode')), 1,
    'norns store reset → hold_mode=1')
end

-- The sync layer never writes when nothing changed (avoid spurious
-- :set calls that could trigger unwanted side-effect actions).
function T.test_no_writes_when_nothing_changed()
  local s = state_mod.createInitialState()
  local pmock = make_params_mock()
  local writes = param_sync.sync(pmock, s, s)
  assert_eq.eq(writes, 0, 'identity dispatch produces zero writes')
  assert_eq.eq(#pmock._set_log, 0, 'no params:set calls recorded')
end

-- Unregistered params (e.g. crocus removed an id but PARAM_IDS still lists
-- it during a partial deploy) must NOT cause params:set errors.
function T.test_skips_unregistered_params()
  local s = state_mod.createInitialState()
  local s2 = state_mod.createInitialState()
  -- Force a change to a single param.
  local new_params = {}
  for k, v in pairs(s.params) do new_params[k] = v end
  new_params.play_style = 1
  s2 = { params = new_params }

  local pmock = make_params_mock()
  -- Strip play_style from the lookup to simulate "unregistered".
  pmock.lookup[param_spec.norns_id('play_style')] = nil

  local writes = param_sync.sync(pmock, s, s2)
  assert_eq.eq(writes, 0,
    'sync skips unregistered ids (no writes when lookup miss)')
end

-- Nil-safe contract.
function T.test_nil_inputs_are_no_ops()
  local pmock = make_params_mock()
  assert_eq.eq(param_sync.sync(nil, nil, nil), 0, 'all nil → 0 writes')
  assert_eq.eq(param_sync.sync(pmock, nil, nil), 0, 'nil states → 0 writes')
  local s = state_mod.createInitialState()
  assert_eq.eq(param_sync.sync(pmock, s, nil), 0, 'nil next → 0 writes')
  assert_eq.eq(param_sync.sync(pmock, nil, s), 0, 'nil prev → 0 writes')
end

return T
