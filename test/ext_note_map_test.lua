-- scripts/crocus/test/ext_note_map_test.lua
-- Phase 1 / Task 1.5: ext_note_map pairs (bank, bit) → emitted midi note.

local assert_eq = require('assert_eq')
local enm = require('ext_note_map')
local T = {}

function T.test_set_and_get()
  local map = {}
  map = enm.set(map, 'normal', 0, 60)   -- m7 bit added note 60
  assert_eq.eq(enm.get(map, 'normal', 0), 60)
end

function T.test_pop_returns_and_clears()
  local map = {}
  map = enm.set(map, 'spicy', 2, 70)
  local note, new_map = enm.pop(map, 'spicy', 2)
  assert_eq.eq(note, 70)
  assert_eq.eq(enm.get(new_map, 'spicy', 2), nil)
end

function T.test_get_missing_returns_nil()
  assert_eq.eq(enm.get({}, 'normal', 0), nil)
end

function T.test_pop_missing_returns_nil()
  local note, new_map = enm.pop({}, 'normal', 1)
  assert_eq.eq(note, nil)
  assert_eq.eq(new_map, {})
end

function T.test_banks_independent()
  local map = {}
  map = enm.set(map, 'normal', 0, 60)
  map = enm.set(map, 'spicy', 0, 61)
  assert_eq.eq(enm.get(map, 'normal', 0), 60)
  assert_eq.eq(enm.get(map, 'spicy', 0), 61)
end

return T
