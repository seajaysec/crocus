-- scripts/crocus/test/runner.lua
-- Plain-Lua test discovery + execution. Lua 5.3+ compatible.
--
-- Usage from repo root:
--   lua scripts/crocus/test/runner.lua            # run all *_test.lua
--   lua scripts/crocus/test/runner.lua harmony    # run files matching 'harmony'
--
-- Conventions:
--   * Test files live at scripts/crocus/test/<name>_test.lua
--   * Each file returns a table; each key whose name starts with 'test_' is run.
--   * Test functions take no args; assert via test/lib/assert_eq.
--   * Production modules under scripts/crocus/lib/ are require-able via the
--     package.path setup below — mirrors the live norns matron load order.
--
-- Note: dev machine uses Lua 5.5 (Homebrew); norns matron runs 5.3. All test
-- code stays within the 5.3 surface so it runs identically in either runtime.

local script_path = arg[0]:gsub('runner%.lua$', '')   -- scripts/crocus/test/
local crocus_root = script_path:gsub('test/$', '')    -- scripts/crocus/
local lib_root = crocus_root .. 'lib/'

package.path = table.concat({
  script_path .. '?.lua',
  script_path .. 'lib/?.lua',
  lib_root .. 'kernel/?.lua',
  lib_root .. 'ui/?.lua',
  lib_root .. 'ui/views/?.lua',
  lib_root .. 'io/?.lua',
  lib_root .. 'perf/?.lua',
  lib_root .. 'audio/?.lua',
  lib_root .. 'util/?.lua',
  lib_root .. 'beats/?.lua',
  package.path,
}, ';')

local filter = arg[1]

local function list_test_files()
  local p = io.popen('ls -1 ' .. script_path .. '*_test.lua 2>/dev/null')
  local files = {}
  if p then
    for line in p:lines() do
      if not filter or line:find(filter, 1, true) then
        files[#files + 1] = line
      end
    end
    p:close()
  end
  return files
end

local pass, fail, errors = 0, 0, {}
for _, file in ipairs(list_test_files()) do
  local mod_name = file:match('([^/]+)%.lua$')
  local ok, tests = pcall(dofile, file)
  if not ok then
    fail = fail + 1
    errors[#errors + 1] = { file = mod_name, name = '(load)', err = tests }
    io.write('L')
  else
    for name, fn in pairs(tests) do
      if type(name) == 'string' and name:sub(1, 5) == 'test_' and type(fn) == 'function' then
        local tok, terr = pcall(fn)
        if tok then
          pass = pass + 1
          io.write('.')
        else
          fail = fail + 1
          errors[#errors + 1] = { file = mod_name, name = name, err = terr }
          io.write('F')
        end
      end
    end
  end
end
io.write('\n')

for _, e in ipairs(errors) do
  print(string.format('FAIL %s.%s\n  %s', e.file, e.name, e.err))
end

print(string.format('\n%d passed, %d failed', pass, fail))
os.exit(fail == 0 and 0 or 1)
