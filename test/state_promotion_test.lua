-- scripts/crocus/test/state_promotion_test.lua
-- Phase 1 / Task 1.4: active-root promotion on release (strict mode).

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local T = {}

local function press_chain(s, actions)
  local ring = undo.createUndoRing(32)
  local r = { state = s, undoRing = ring }
  for _, a in ipairs(actions) do
    r = state.dispatch(r.state, a, r.undoRing)
  end
  return r
end

function T.test_release_top_promotes_previous()
  -- Strict + Simple (defaults). Hold maj + C, then add E → E is active.
  -- Release E → C should be promoted back to active and continue sounding.
  local s = state.createInitialState()
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },     -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },     -- C root (x=3 → value=0 → pc=0)
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },     -- E root (x=7 → value=4 → pc=4)
  })
  -- Active root should be E (pc=4)
  assert_eq.eq(r.state.params.root, 4)
  assert_eq.eq(#r.state.active_root_stack, 2)
  -- Release E
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)
  -- Active root should be back to C (pc=0)
  assert_eq.eq(r.state.params.root, 0)
  assert_eq.eq(#r.state.active_root_stack, 1)
  -- Chord still sounding (C-major)
  assert_eq.truthy(#r.state.sounding_notes > 0)
end

function T.test_release_all_roots_stops_chord()
  local s = state.createInitialState()
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },
  })
  assert_eq.truthy(#r.state.sounding_notes > 0)
  -- Release root pad → strict-mode release-on-lift also fires when ALL
  -- chord-type pads stay held; the stack-pop path takes precedence.
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(#r.state.sounding_notes, 0)
  assert_eq.eq(#r.state.active_root_stack, 0)
end

function T.test_release_non_top_keeps_active_root()
  -- Hold maj + C + E. Active = E. Release C (not top).
  -- E stays active; chord still sounding; stack length drops by 1.
  local s = state.createInitialState()
  local r = press_chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },     -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },     -- C
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },     -- E (active)
  })
  assert_eq.eq(r.state.params.root, 4)
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  -- E still active
  assert_eq.eq(r.state.params.root, 4)
  assert_eq.eq(#r.state.active_root_stack, 1)
  assert_eq.truthy(#r.state.sounding_notes > 0)
end

return T
