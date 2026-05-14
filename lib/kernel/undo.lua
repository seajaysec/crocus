-- scripts/crocus/lib/kernel/undo.lua
-- Immutable undo ring: every operation returns a NEW ring table; never
-- mutates the input. pushUndo enforces capacity by evicting the oldest
-- entry. Cursor is 0-based (-1 = empty, 0 = first, N = (N+1)th). Lua 5.3.

local M = {}

-- Make a shallow copy of t[fromIdx..toIdx] (both inclusive, 1-based) as a new sequence.
-- Used to build new buffers without mutating the input ring.
local function copySlice(t, fromIdx, toIdx)
  local out = {}
  for i = fromIdx, toIdx do
    out[#out + 1] = t[i]
  end
  return out
end

-- ─── Factory ────────────────────────────────────────────────────────

--- Create an empty undo ring.
-- @param capacity number Max snapshots to retain (default 32).
-- @return table {buffer={}, cursor=-1, capacity=capacity}
function M.createUndoRing(capacity)
  capacity = capacity or 32
  return { buffer = {}, cursor = -1, capacity = capacity }
end

-- ─── Operations ─────────────────────────────────────────────────────

--- Push a new snapshot onto the ring.
-- Truncates redo history beyond cursor; evicts oldest entry if over capacity.
-- Returns a NEW ring (immutable — never mutates input).
function M.pushUndo(ring, snapshot)
  -- Truncate redo tail. TS: buffer.slice(0, cursor + 1).
  -- Lua sequence indices 1..(cursor + 1) are inclusive; copySlice handles cursor=-1
  -- by producing an empty range (fromIdx=1, toIdx=0 -> empty out).
  local truncated = copySlice(ring.buffer, 1, ring.cursor + 1)
  truncated[#truncated + 1] = snapshot

  if #truncated > ring.capacity then
    -- Evict oldest: keep the last `capacity` entries; cursor pinned to capacity-1.
    local startIdx = #truncated - ring.capacity + 1
    return {
      buffer = copySlice(truncated, startIdx, #truncated),
      cursor = ring.capacity - 1,
      capacity = ring.capacity,
    }
  end

  return {
    buffer = truncated,
    cursor = #truncated - 1,    -- 0-based
    capacity = ring.capacity,
  }
end

--- Move cursor back by 1, returning the state at the new (previous) position.
-- Returns {ring=ring (unchanged), state=nil} if cursor <= 0 — the ring
-- reference is shared with the input.
function M.undo(ring)
  if ring.cursor <= 0 then
    return { ring = ring, state = nil }
  end
  local newCursor = ring.cursor - 1
  return {
    ring = { buffer = ring.buffer, cursor = newCursor, capacity = ring.capacity },
    state = ring.buffer[newCursor + 1],   -- 0-based -> 1-based
  }
end

--- Move cursor forward by 1, returning the state at the new position.
-- Returns {ring (unchanged), state=nil} if already at the end.
function M.redo(ring)
  if ring.cursor >= #ring.buffer - 1 then
    return { ring = ring, state = nil }
  end
  local newCursor = ring.cursor + 1
  return {
    ring = { buffer = ring.buffer, cursor = newCursor, capacity = ring.capacity },
    state = ring.buffer[newCursor + 1],
  }
end

-- ─── Predicates ─────────────────────────────────────────────────────

function M.canUndo(ring)
  return ring.cursor > 0
end

function M.canRedo(ring)
  return ring.cursor < #ring.buffer - 1
end

return M
