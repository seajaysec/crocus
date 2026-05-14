-- scripts/crocus/lib/kernel/active_root.lua
-- Phase 1 / Task 1.2 (P1, 2026-05-11): active-root promotion stack.
--
-- Pure functions over an ordered list of held root-pad entries. Latest push =
-- top = active. pop() removes the matching entry (by pc + octave_offset); the
-- new top becomes the active root.
--
-- Used by state.lua in strict mode (hold_mode=1) so that holding two root
-- pads at once and releasing the most recent one "promotes" the previously
-- held root back to active — matches Orchid's chord pad hand-off semantics.
--
-- Entry shape: { pc = 0..11, octave_offset = int, velocity = 0..127 }

local M = {}

--- Push entry on top of the stack. Returns a NEW stack (immutable).
-- @param stack table existing stack (array of entries)
-- @param entry table { pc, octave_offset, velocity }
-- @return table new stack with `entry` appended
function M.push(stack, entry)
  local new = {}
  for i, e in ipairs(stack) do new[i] = e end
  new[#new + 1] = {
    pc = entry.pc,
    octave_offset = entry.octave_offset,
    velocity = entry.velocity,
  }
  return new
end

--- Pop the first matching (pc, octave_offset) entry — scanning from the top.
-- Returns a NEW stack. Top-most match wins so duplicate (pc, oct) presses
-- pair LIFO style with their releases.
-- @param stack table existing stack
-- @param pc number pitch class 0..11
-- @param octave_offset number per-press octave continuation
-- @return table new stack with one entry removed (or unchanged if no match)
function M.pop(stack, pc, octave_offset)
  local out = {}
  local removed = false
  -- Walk top-down to find the most-recent match.
  for i = #stack, 1, -1 do
    local e = stack[i]
    if not removed and e.pc == pc and e.octave_offset == octave_offset then
      removed = true
    else
      out[#out + 1] = e
    end
  end
  -- `out` is reversed; flip it back to preserve the original order minus the
  -- removed entry.
  local result = {}
  for i = #out, 1, -1 do result[#result + 1] = out[i] end
  return result
end

--- Return the current active (top) entry, or nil when empty.
function M.active(stack)
  if #stack == 0 then return nil end
  return stack[#stack]
end

--- True when the stack is empty.
function M.empty(stack)
  return #stack == 0
end

return M
