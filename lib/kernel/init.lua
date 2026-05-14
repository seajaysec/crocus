-- scripts/crocus/lib/kernel/init.lua
-- Barrel module: crocus.lua does `include('lib/kernel/init')` which dofiles
-- this file, then accesses every kernel module under M.<module>. include()
-- doesn't extend package.path, so plain `require('harmony')` can't find
-- sibling modules — we prepend our own directory to package.path below.
-- Pure Lua; no norns runtime globals. Lua 5.3 (norns matron).

-- Resolve the directory this file lives in and add it to package.path so
-- the sibling kernel modules below can be required by short name.
local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
if not package.path:find(_dir, 1, true) then
  package.path = _dir .. '?.lua;' .. package.path
end

local M = {}
M.harmony     = require('harmony')
M.voicing     = require('voicing')
M.grid_layout = require('grid_layout')
M.state       = require('state')
M.undo        = require('undo')
M.param_spec  = require('param_spec')
M.migrate     = require('migrate')   -- Phase 9, plan 09-02
M.brightness  = require('brightness')   -- Phase 12, plan 12-01
M.perf_mode   = require('perf_mode')   -- Phase 15, plan 15-01
M.chord_suggestions = require('chord_suggestions')   -- Wave F6 (2026-05-05); renamed Phase 8.2 (2026-05-08 refocus)

return M
