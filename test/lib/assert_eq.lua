-- scripts/crocus/test/lib/assert_eq.lua
-- Minimal deep-equality + assertion helpers for the plain-Lua test runner.
-- Lua 5.3+ compatible (norns matron embeds 5.3; dev machine uses 5.5).

local M = {}

local function deep_eq(a, b)
  if a == b then return true end
  if type(a) ~= type(b) then return false end
  if type(a) ~= 'table' then return false end
  local ka, kb = 0, 0
  for k, v in pairs(a) do
    ka = ka + 1
    if not deep_eq(v, b[k]) then return false end
  end
  for _ in pairs(b) do kb = kb + 1 end
  return ka == kb
end

local function fmt(v, depth)
  depth = depth or 0
  if depth > 4 then return '...' end
  if type(v) == 'string' then return string.format('%q', v) end
  if type(v) ~= 'table' then return tostring(v) end
  local parts = {}
  for k, val in pairs(v) do
    parts[#parts + 1] = string.format('%s=%s', tostring(k), fmt(val, depth + 1))
  end
  return '{' .. table.concat(parts, ', ') .. '}'
end

function M.eq(actual, expected, msg)
  if not deep_eq(actual, expected) then
    error(string.format('%s: expected %s, got %s',
      msg or 'assert_eq', fmt(expected), fmt(actual)), 2)
  end
end

function M.neq(actual, unexpected, msg)
  if deep_eq(actual, unexpected) then
    error(string.format('%s: expected NOT %s, got %s',
      msg or 'assert_neq', fmt(unexpected), fmt(actual)), 2)
  end
end

function M.truthy(v, msg)
  if not v then
    error(string.format('%s: expected truthy, got %s', msg or 'assert_truthy', fmt(v)), 2)
  end
end

function M.falsy(v, msg)
  if v then
    error(string.format('%s: expected falsy, got %s', msg or 'assert_falsy', fmt(v)), 2)
  end
end

return M
