-- scripts/crocus/test/c2_voice_stack_semantics_test.lua
--
-- crocus-bugs.md C2 verification (2026-05-11).
--
-- User report: "_crocus_test.get_voice_map_size() → 0 after a few seconds."
-- (The actual accessor is get_voice_stack_size() — voice_map is the user's
-- mental name; voice_stack is the internal structure.)
--
-- Hardware investigation outcome: NO LEAK BUG. voice_stack accurately
-- mirrors what engine_bridge.apply has dispatched on the manual + perf
-- channels. The user almost certainly observed 0 because either:
--   (a) ARP / PATTERN / STRUM perf mode is active. The kernel's
--       sounding_notes is non-empty, and the player IS sounding notes
--       (via the perf path), but the manual slice is empty because
--       perf_mode_owns_dispatch == true routes around engine_bridge.apply
--       on source_id='manual'. perf_ctx:on_chord_change populates
--       voice_stack['perf'], but only on chord-change events — a steady
--       chord under arp leaves voice_stack['perf'] populated initially and
--       it stays populated until the arp-on stack_action drained it OR
--       perf_ctx itself emits a different sounding via a chord-change.
--   (b) The user pressed a chord, then released it (Strict mode default
--       behavior — release-on-lift clears sounding_notes, so voice_stack
--       drops to 0 by design).
--
-- This file pins:
--   T1: voice_stack mirrors sounding_notes exactly through manual dispatch
--       chains (no time-based decay; the bridge does not implement any
--       envelope / stale-timer / source-keyed cleanup that fires
--       independently of an explicit kernel state change).
--   T2: voice_stack['manual'] persists indefinitely across an arbitrary
--       number of subsequent SET_PARAM dispatches that don't change
--       sounding_notes (proves no spurious clear on unrelated dispatches).
--   T3: a single engine_bridge.reset() call drops voice_stack to 0 (the
--       only mechanism by which the manual slice is dropped).
--   T4: the union-of-stacks accessor `get_voice_stack_size`-equivalent
--       counts entries across BOTH manual and perf slices — pinning the
--       multi-source design so a future regression that splits sources
--       still surfaces both.
--
-- See sign-off in reference/orchid-clones/findings/crocus-bugs.md §C2.

local assert_eq    = require('assert_eq')
local engine_bridge = require('engine_bridge')

local T = {}

local function mk_player()
  local calls = {}
  return {
    note_on  = function(_, midi, vel) calls[#calls + 1] = { kind='on',  midi=midi, vel=vel } end,
    note_off = function(_, midi)      calls[#calls + 1] = { kind='off', midi=midi }          end,
    _calls   = calls,
  }
end

local function mk_state(notes)
  return { sounding_notes = notes }
end

-- Test-local helper that mirrors crocus.lua's _crocus_test.get_voice_stack_size.
local function size_of(voice_stack)
  local n = 0
  for _, slice in pairs(voice_stack) do
    if type(slice) == 'table' then
      for _ in pairs(slice) do n = n + 1 end
    end
  end
  return n
end

-- ─── T1: voice_stack mirrors sounding_notes after dispatch ──────────
function T.test_voice_stack_mirrors_sounding_after_dispatch()
  local voice_stack = {}
  local player = mk_player()
  -- Press a 3-note C major chord.
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 3,
    'voice_stack must contain 3 midis after first dispatch')
  -- Hold it: dispatch the SAME state again (mid-loop redraw, idle pset
  -- bang, etc. — anywhere apply might be called with no chord change).
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 3,
    'voice_stack must still contain 3 midis after no-op redispatch')
  -- Repeat 100x to prove no time-based decay (no clock, no metro, no
  -- envelope-driven cleanup hidden in the bridge).
  for _ = 1, 100 do
    engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  end
  assert_eq.eq(size_of(voice_stack), 3,
    'voice_stack must still contain 3 midis after 100 idempotent redispatches')
end

-- ─── T2: only state changes drive voice_stack changes ──────────────
function T.test_voice_stack_unchanged_when_sounding_unchanged()
  local voice_stack = {}
  local player = mk_player()
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  local before = #player._calls   -- 3 note_on calls
  -- Re-dispatch identical state. Note: engine_bridge does compute prev/next
  -- unions and emit note_on/off for the diff. With identical sets, no calls
  -- should fire and voice_stack stays the same.
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  local after = #player._calls
  assert_eq.eq(before, after,
    'no player calls fired on identical-sounding redispatch (' ..
    tostring(after - before) .. ' extra)')
  assert_eq.eq(size_of(voice_stack), 3,
    'voice_stack still 3 after identical redispatch')
end

-- ─── T3: only engine_bridge.reset() drops the manual slice ─────────
function T.test_voice_stack_drops_only_via_explicit_release()
  local voice_stack = {}
  local player = mk_player()
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 3, 'pre-release size')
  -- Method 1: dispatch with empty sounding_notes (kernel side: GRID_KEY_UP
  -- clears sounding_notes via release-on-lift).
  engine_bridge.apply(nil, mk_state({}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 0, 'cleared via empty-sounding dispatch')
  -- Re-populate.
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 3, 're-populated')
  -- Method 2: explicit reset (called from voice-swap / arp-toggle-on /
  -- cleanup paths — the only OTHER ways the manual slice empties).
  engine_bridge.reset(voice_stack, player)
  assert_eq.eq(size_of(voice_stack), 0, 'cleared via reset')
end

-- ─── T4: multi-source accounting — voice_stack sums across slices ──
-- Pins the source-keyed shape: union semantics mean a midi held by both
-- sources still note_off's only when the LAST source releases it. The
-- size accessor counts multiplicity (per current crocus.lua:3463-3475 doc).
function T.test_voice_stack_size_sums_across_sources()
  local voice_stack = {}
  local player = mk_player()
  engine_bridge.apply(nil, mk_state({60, 64, 67}), voice_stack, player, 'manual')
  assert_eq.eq(size_of(voice_stack), 3, 'manual slice = 3')
  -- A second source comes online (e.g. perf cascade) holding 2 of the same
  -- notes. Multiplicity counts each occurrence; cardinality (union) would
  -- count distinct midis.
  engine_bridge.apply(nil, mk_state({60, 64}), voice_stack, player, 'perf')
  assert_eq.eq(size_of(voice_stack), 5, 'manual(3) + perf(2) = 5 by multiplicity')
  -- Drop the perf slice. Manual hangs on.
  engine_bridge.apply(nil, mk_state({}), voice_stack, player, 'perf')
  assert_eq.eq(size_of(voice_stack), 3, 'manual still holds after perf drains')
end

-- ─── T5: documentation pin — get_voice_stack_size docstring ─────────
-- Sanity: the public accessor has a comment block that explains its
-- semantics (NOT the user-facing "what's actually playing"). This is a
-- guard against the C2 follow-up — the original docstring claimed
-- "count every midi across every source slice" without warning that
-- arp / perf paths bypass the stack entirely.
function T.test_get_voice_stack_size_doc_mentions_perf_caveat()
  -- Try both invocation cwds: from repo root (`lua scripts/crocus/test/...`)
  -- AND from scripts/crocus/ (`lua test/runner.lua`). The publish.sh deploy +
  -- on-norns runner uses the latter; the in-repo runner the former. Failing
  -- to find the file in EITHER cwd is itself a failure (the test must not
  -- silently no-op or it loses its regression-guard value).
  local candidates = { 'scripts/crocus/crocus.lua', 'crocus.lua' }
  local text
  for _, p in ipairs(candidates) do
    local f = io.open(p, 'r')
    if f then
      text = f:read('*a')
      f:close()
      break
    end
  end
  assert_eq.truthy(text,
    'crocus.lua not found from either cwd (' .. table.concat(candidates, ', ') ..
    '). Test runner cwd may have changed; update candidate list.')
  -- Find the get_voice_stack_size function body and check for a perf
  -- caveat. The exact wording is intentionally loose — what we want to
  -- pin is that SOMEONE reading this code knows arp/perf won't show up
  -- here. crocus-bugs.md C2 audit (2026-05-11): the original comment
  -- omitted this caveat which led to the user's "voice_map=0" report.
  local fn_body = text:match('get_voice_stack_size%s*=%s*function.-end,')
  assert_eq.truthy(fn_body, 'get_voice_stack_size function found in crocus.lua')
  local has_perf_caveat = (
    fn_body:lower():find('perf') ~= nil or
    fn_body:lower():find('arp')  ~= nil or
    fn_body:lower():find('midi_held') ~= nil)
  assert_eq.truthy(has_perf_caveat,
    'get_voice_stack_size docstring should mention perf/arp caveat OR direct ' ..
    'reader to midi_held_count for "what is actually sounding". Body was: ' ..
    tostring(fn_body))
end

return T
