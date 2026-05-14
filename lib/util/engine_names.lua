-- scripts/crocus/lib/util/engine_names.lua
-- NM-2: shared display-name mapper for the voice / bass / drum pickers.
--
-- Background and the decision matrix that drove this rule live in
-- .planning/research/engine-name-mapping.md (NM-1). Short version:
-- users install nb-compatible engines by their *mod-package directory
-- name* (entry in ~/dust/code/, the slug under norns.community/<slug>/,
-- the row in maiden's mod-config menu, the line in
-- ~/dust/data/system.mods). The pickers in crocus used to show the raw
-- nb player name (e.g. 'polyperc 1', 'mxsynths', 'jf kit', 'drumcrow 1')
-- which forces the user to learn a second naming for each engine. This
-- module produces a display string that disambiguates similar names
-- semantically (which fork shipped this voice?) when the GitHub owner
-- is known, and falls back to a mod-package-dir prefix otherwise.
--
-- Original NB-08 spec wanted entries like 'polyperc 1 (canonical)' /
-- 'plyprc 1 (sonoCircuit)' to disambiguate same-named forks by author
-- identity. The author is recoverable per-mod by reading
-- <mod_path>/.git/config remote URL — see crocus.lua source_info() +
-- read_owner(). When supplied, we render '<raw> (<owner>)'. When
-- absent (tarball install, no .git, no remote), we fall back to the
-- mod-dir-prefix rules (3/4/5 below).
--
-- Persistence requirement: every visible picker MUST route its display
-- through this module so adding a fourth picker (chord/bass/drum + ?)
-- cannot drift. Three call sites today, one function.
--
-- Pure-logic; zero norns globals. Lua 5.3 (norns matron).

local M = {}

--- Strip a leading 'nb_' (case-insensitive) from a mod directory name.
--- Used to compute the 'core' identifier that nb player names usually
--- carry as a prefix (e.g. nb_polyperc → polyperc, nb_drumcrow →
--- drumcrow). Mods without an 'nb_' prefix (oilcan, hypothetical
--- direct-registering mods) keep their full name as the core.
---
--- @param mod_dir string  the mod-package directory name.
--- @return string         core identifier with 'nb_' (or 'NB_') stripped.
local function strip_nb_prefix(mod_dir)
  local stripped = mod_dir:gsub('^[Nn][Bb]_', '', 1)
  return stripped
end

--- Lowercase a string. Lua's string.lower handles only ASCII; that's
--- fine for nb player names (mxsynths, polyperc, sidFM, etc. are
--- ASCII). Wrapping in a helper documents the intent.
local function lower(s)
  return s:lower()
end

--- Whether `s` starts with `prefix` (case-insensitive). Used to detect
--- 'polyperc 1' starts-with 'polyperc' so we can strip the prefix and
--- prepend the mod-package name.
local function starts_with_ci(s, prefix)
  if #s < #prefix then return false end
  return lower(s:sub(1, #prefix)) == lower(prefix)
end

--- Parse the GitHub-style owner from a git remote URL. Used by crocus.lua
--- read_owner() but exposed here so the rule (and its tests) live in one
--- place. Handles the four URL shapes maiden / git produce:
---   https://github.com/OWNER/repo
---   https://github.com/OWNER/repo.git
---   git@github.com:OWNER/repo.git           (ssh shorthand)
---   ssh://git@github.com/OWNER/repo.git     (full ssh)
--- and reasonable variations (trailing slash, .git stripped, gitlab /
--- bitbucket / codeberg hosts — the regex doesn't care which host).
---
--- @param url string|nil  contents of `url = ...` in <mod>/.git/config.
--- @return string|nil     the OWNER segment, or nil if the URL didn't match.
function M.parse_owner_from_remote(url)
  if type(url) ~= 'string' or url == '' then return nil end
  -- Trim whitespace, strip trailing .git and trailing /
  local clean = url:match('^%s*(.-)%s*$') or url
  clean = clean:gsub('%.git/?$', '')
  clean = clean:gsub('/$', '')
  -- Strip the scheme + host so we're left with the path portion only.
  -- Two URL shapes to handle:
  --   1) proto://host/owner/repo        (https, ssh, git)
  --   2) user@host:owner/repo           (ssh shorthand)
  -- After both substitutions, `clean` is just `owner/repo` (or
  -- `owner/path/repo` for nested layouts; we still want the segment
  -- immediately above the repo).
  clean = clean:gsub('^[%w+]+://[^/]+/', '')   -- proto://host/
  clean = clean:gsub('^[%w._-]+@[^:]+:', '')   -- user@host:
  -- The owner is the path segment immediately before the repo
  -- segment. Match the LAST two slash-separated segments and return
  -- the first of them. Anchoring to $ ensures we land at the repo
  -- regardless of how many parent directories preceded it.
  local owner = clean:match('([^/]+)/[^/]+$')
  if owner == nil or owner == '' then return nil end
  return owner
end

--- Compute the display string shown in the picker for a single nb player.
---
--- @param raw_name string  nb player name as it appears in voice_raw.options
---                         (i.e. the key in note_players[]). Examples:
---                         'polyperc 1', 'mxsynths', 'jf kit', 'Oilcan 1',
---                         'drumcrow 1', 'sidFM', 'w/syn', 'none'.
--- @param mod_dir  string|nil  mod-package directory name as recovered from
---                         debug.getinfo(player.note_on, 'S').source — see
---                         crocus.lua's source_info() helper. Pass nil when
---                         introspection failed (C-implemented closures,
---                         etc.) and the function will fall back to raw.
--- @param owner    string|nil  GitHub-style owner from <mod>/.git/config —
---                         see crocus.lua's read_owner() helper. When non-
---                         empty, we render '<raw> (<owner>)' and bypass
---                         the mod_dir-prefix rules entirely. The owner
---                         carries strictly more disambiguation signal than
---                         the dir name (forks share dir prefixes; owners
---                         identify the maintainer).
--- @return string           the user-facing display string.
function M.display_name(raw_name, mod_dir, owner)
  -- Sentinel + sanity guards. The 'none' option bypasses every rule —
  -- it's a UI sentinel and must keep its identity so the rebuild and
  -- selection-restore logic in crocus.lua can match it as a fixed
  -- string.
  if raw_name == nil or raw_name == 'none' then
    return raw_name
  end
  if type(raw_name) ~= 'string' then
    return tostring(raw_name)
  end

  -- Preferred form: when the GitHub owner is known, use it as the
  -- semantic suffix. This is what the original NB-08 spec wanted —
  -- 'polyperc 1 (dstroud)' vs 'plyprc 1 (sonocircuit)' tells the
  -- user WHICH PolyPerc fork they're picking, not just which
  -- on-disk directory. Owner trumps mod_dir because it conveys
  -- maintainer identity (forks have different mod_dirs but stale
  -- prefixes; the owner answers "who shipped this?").
  if type(owner) == 'string' and owner ~= '' then
    return raw_name .. ' (' .. owner .. ')'
  end

  -- No mod_dir AND no owner → defensive fallback to raw. Keeps
  -- behaviour identical to pre-NM-2 for mods we can't introspect
  -- (very rare; source_info() catches /mods/<name>/ and
  -- /code/<name>/lib/ conventions).
  if mod_dir == nil or type(mod_dir) ~= 'string' or mod_dir == '' then
    return raw_name
  end

  local core = strip_nb_prefix(mod_dir)
  if core == nil or core == '' then
    -- Edge case: mod_dir was literally 'nb_'. Treat as if no mod_dir.
    return raw_name
  end

  -- Rule (3): exact match (case-insensitive) → just the mod_dir.
  --   raw='mxsynths', mod_dir='nb_mxsynths' → 'nb_mxsynths'
  --   raw='sidFM', mod_dir='nb_sidfm' → 'nb_sidfm'
  if lower(raw_name) == lower(core) then
    return mod_dir
  end

  -- Rule (4): raw starts with the core followed by whitespace or a
  -- non-word character → strip the core prefix from raw, prepend mod_dir.
  --   raw='polyperc 1', mod_dir='nb_polyperc' → 'nb_polyperc 1'
  --   raw='drumcrow 1', mod_dir='nb_drumcrow' → 'nb_drumcrow 1'
  --   raw='Oilcan 1',   mod_dir='oilcan'      → 'oilcan 1'
  -- We require the boundary char to avoid accidentally matching
  -- 'mxsynths' against a hypothetical core 'mx' (where the raw could
  -- legitimately be a separate engine that just happens to share a
  -- prefix). The boundary check kicks in when raw is strictly longer
  -- than core; the equal-length case is handled by rule (3) above.
  if starts_with_ci(raw_name, core) and #raw_name > #core then
    local boundary = raw_name:sub(#core + 1, #core + 1)
    -- Word-boundary check: anything that's not a letter/digit/underscore.
    if boundary:match('[^%w_]') ~= nil then
      local tail = raw_name:sub(#core + 1):match('^%s*(.*)$') or ''
      if tail ~= '' then
        return mod_dir .. ' ' .. tail
      else
        -- raw was 'core ' (trailing whitespace only) — collapse to mod_dir.
        return mod_dir
      end
    end
  end

  -- Rule (5): raw is unrelated to core. Prepend the mod_dir so the
  -- install identity is still visible, separated by a space.
  --   raw='jf kit', mod_dir='nb_jf' → 'nb_jf jf kit'
  --   raw='w/syn',  mod_dir='nb_wsyn' → 'nb_wsyn w/syn'
  return mod_dir .. ' ' .. raw_name
end

--- Compute the "engine stem" — the engine identity shared across multiple
--- instances of the same nb-mod player. Used by crocus.lua's stem-collapsed
--- pickers (NM-3 / role-based instance allocation).
---
--- nb mods typically register N voice instances of the same engine with raw
--- names like 'polyperc 1', 'polyperc 2', ..., 'polyperc 6'. The stem of all
--- of these is 'polyperc'. The instance number lets the user assign different
--- patches to different roles (chord/bass/drum) without colliding params.
---
--- Rules (applied in order):
---   1. nil / 'none' / non-string → return as-is (sentinels bypass).
---   2. Strip trailing parenthesised group ('polyperc 1 (canonical)' →
---      'polyperc 1') — disambiguator-suffixed names come from older crocus
---      versions or matron-state pollution; treat them as the bare instance.
---   3. Strip trailing whitespace + digits ('polyperc 1' → 'polyperc',
---      'jf n 2' → 'jf n', 'Oilcan 3' → 'Oilcan').
---   4. If the result is empty (string was only digits/spaces), fall back
---      to the post-paren-strip form so we never return ''.
---
--- Stems are KEYS for the picker dedupe; comparison is case-sensitive.
--- nb player names mostly preserve their author's casing ('Oilcan' has an
--- uppercase O; 'polyperc' is lowercase) — case-sensitive comparison
--- matches what the picker UI shows.
---
--- @param raw_name string  nb player raw name (key in note_players[]).
--- @return string          the engine stem.
function M.engine_stem(raw_name)
  if raw_name == nil or raw_name == 'none' then return raw_name end
  if type(raw_name) ~= 'string' then return tostring(raw_name) end
  -- Step 2: strip trailing (...) group.
  local s = raw_name:match('^(.-)%s*%b()$') or raw_name
  -- Step 3: strip trailing whitespace + digits.
  local stem = s:match('^(.-)%s+%d+$')
  if stem == nil or stem == '' then return s end
  return stem
end

return M
