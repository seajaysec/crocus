-- scripts/crocus/test/active_root_test.lua
-- Phase 1 / Task 1.2: active-root promotion stack (pure helpers).

local assert_eq = require('assert_eq')
local ar = require('active_root')
local T = {}

function T.test_empty_stack_returns_nil()
  local stack = {}
  assert_eq.eq(ar.active(stack), nil)
end

function T.test_empty_predicate()
  assert_eq.truthy(ar.empty({}))
  assert_eq.falsy(ar.empty({ { pc = 0, octave_offset = 0, velocity = 100 } }))
end

function T.test_top_of_stack_wins()
  local stack = {}
  stack = ar.push(stack, { pc = 0, octave_offset = 0, velocity = 100 })
  stack = ar.push(stack, { pc = 4, octave_offset = 0, velocity = 100 })
  assert_eq.eq(ar.active(stack).pc, 4)
end

function T.test_pop_promotes_next_most_recent()
  local stack = {}
  stack = ar.push(stack, { pc = 0, octave_offset = 0, velocity = 100 })   -- C
  stack = ar.push(stack, { pc = 4, octave_offset = 0, velocity = 100 })   -- E
  stack = ar.pop(stack, 4, 0)   -- release E
  assert_eq.eq(ar.active(stack).pc, 0)   -- C now active
end

function T.test_pop_nonactive_keeps_top()
  local stack = {}
  stack = ar.push(stack, { pc = 0, octave_offset = 0, velocity = 100 })
  stack = ar.push(stack, { pc = 4, octave_offset = 0, velocity = 100 })
  stack = ar.pop(stack, 0, 0)   -- release C (not top)
  assert_eq.eq(ar.active(stack).pc, 4)   -- E still active
  assert_eq.eq(#stack, 1)
end

function T.test_push_does_not_mutate_input()
  local stack = {}
  local s1 = ar.push(stack, { pc = 0, octave_offset = 0, velocity = 100 })
  assert_eq.eq(#stack, 0)
  assert_eq.eq(#s1, 1)
end

return T
