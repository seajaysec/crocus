-- scripts/crocus/lib/kernel/grid_layout.lua
-- Data-driven grid map (LAYOUT) + computeGridLEDs renderer. Pure functions;
-- no norns globals. Lua 5.3 (norns matron).
--
-- Refocus cleanup (2026-05-09): pruned the dead sequencer surface. Rows 1-2
-- (was step grid) and most of row 3 (was seq_toggle / banks / direction /
-- tap / clear) are now BUFFER — inert, OFF brightness, no dispatch.
--
-- Indexing:
--   * Input args (x, y, cols, rows) are 0-based.
--   * Output `grid[y+1][x+1]` is 1-indexed (matches v1 / norns g:led).
--   * Empty grid (cols=0 or rows=0) returns {}.

local brightness = require('brightness')
local harmony    = require('harmony')
local param_spec = require('param_spec')

local M = {}

-- ─── Constants ──────────────────────────────────────────────────────
-- Bit-positional name lookups for extension bands (mirror harmony.lua + voicing.lua).
local NORMAL_EXT_BIT_NAMES = { 'm7', 'M7', '9', '13' }
-- S2 (2026-05-11, crocus-spec-alignment.md §S2): natural-11 swapped for #9.
local SPICY_EXT_BIT_NAMES  = { 'b9', '#9', '#11', 'b13' }

-- 8-entry chord-type lookup matches state.lua CHORD_TYPE_INDEX + voicing.lua.
local CHORD_TYPE_INDEX = { 'dim', 'min', 'maj', 'sus4', 'sus2', 'aug', 'm7b5', 'm#5' }

local function chordTypeFromIndex(idx)
  local i = idx
  if i < 0 then i = 0 end
  if i > #CHORD_TYPE_INDEX - 1 then i = #CHORD_TYPE_INDEX - 1 end
  return CHORD_TYPE_INDEX[i + 1]
end

-- ─── LAYOUT — declarative grid map ──────────────────────────────────
--
-- Single source of truth for which (row, col) maps to which zone. Rows are
-- 0-indexed (y=0..7); cols are 0-indexed (x=0..15). All slots default to
-- BUFFER (truly inert, OFF brightness, no dispatch) when not listed.
--
--   To MOVE a function:    change its (y, x) coordinates in this table.
--   To DISABLE a function: remove its entry (slot defaults to BUFFER).
--   To ADD a function:     add an entry with { zone = '<name>', value = <int>?, sub = '<sub>'? }.
--                          Wire the matching dispatch handler in lib/kernel/state.lua
--                          and the brightness rule in compute_cell_brightness below.
--
-- Row 7 (y=7) is the chromatic root row — every column is a `root` zone with
-- value=col. It is handled inline in gridToZone rather than via this table
-- because it's a dynamic per-col mapping, not a sparse static lookup.
--
-- Refocus 2026-05-09: rows y=0, y=1 are intentionally empty (was sequencer
-- step grid). Most of row y=2 is empty (was seq_toggle / banks / direction /
-- tap / clear). Only oct_up / oct_down on (y=2, x=13) and (y=2, x=14) survive.

local BUFFER = { zone = 'buffer' }

-- Phase 4 (2026-05-10) layout — per restructure proposal.
-- Row themes:
--   R1 (y=0): spicy chord types  + drum cluster (beat_div / beats_volume / beat_pattern / beats_on)
--   R2 (y=1): normal chord types + arp cluster  (arp_rate / arp_mode / arp_on)
--   R3 (y=2): bass cluster                       (bass_dial / bass_voice / bass_on)
--   R4 (y=3): normal extensions (m7, M7, 9, 13)
--   R5 (y=4): spicy extensions  (b9, #9, #11, b13)  -- altered-tensions cluster (S2)
--   R6 (y=5): master row (perf_mode / voicing / octave / chord_hold)
--   R7 (y=6): reserved (empty)
--   R8 (y=7): root row — cell offset = x - 3, so C1=root-3 .. C4=root .. C16=root+12
--
-- Reset combo gesture: any cell with `reset_pair = {x,y}` resets its target
-- to the param-spec default when both cells in the pair are held simultaneously.
-- The reducer (state.lua GRID_KEY_DOWN) consults state.active_grid_keys to
-- detect simultaneous holds; norns-only ± clusters do the same check in
-- crocus.lua's g.key handler against a local held-set.
--
-- Norns-only cells (drum cluster, bass_voice picker, beats_on toggle) are
-- handled in crocus.lua's g.key callback; the kernel reducer only tracks
-- them in active_grid_keys for held-overlay rendering.
local LAYOUT = {
  -- y=0 R1: spicy chord types (left) + drum cluster (right)
  -- spicy chord_type values: aug=5 → cell.value=1 (reducer adds 4),
  -- m7b5=6 → 2, m#5=7 → 3, sus2=4 → 0.
  [0] = {
    [0]  = { zone = 'chord_type_spicy', value = 1 },  -- aug
    [1]  = { zone = 'chord_type_spicy', value = 2 },  -- m7b5
    [2]  = { zone = 'chord_type_spicy', value = 3 },  -- m#5
    [3]  = { zone = 'chord_type_spicy', value = 0 },  -- sus2
    [6]  = { zone = 'beat_div_minus',     value = 6,  reset_pair = {x=7,  y=0} },
    [7]  = { zone = 'beat_div_plus',      value = 7,  reset_pair = {x=6,  y=0} },
    [9]  = { zone = 'beats_volume_minus', value = 9,  reset_pair = {x=10, y=0} },
    [10] = { zone = 'beats_volume_plus',  value = 10, reset_pair = {x=9,  y=0} },
    [12] = { zone = 'beat_pattern_minus', value = 12, reset_pair = {x=13, y=0} },
    [13] = { zone = 'beat_pattern_plus',  value = 13, reset_pair = {x=12, y=0} },
    [15] = { zone = 'beats_running_toggle', value = 15 },
  },

  -- y=1 R2: normal chord types (left) + arp cluster (right)
  [1] = {
    [0]  = { zone = 'chord_type_normal', value = 0 },  -- dim
    [1]  = { zone = 'chord_type_normal', value = 1 },  -- min
    [2]  = { zone = 'chord_type_normal', value = 2 },  -- maj
    [3]  = { zone = 'chord_type_normal', value = 3 },  -- sus4
    [9]  = { zone = 'arp_rate_minus', value = 9,  reset_pair = {x=10, y=1} },
    [10] = { zone = 'arp_rate_plus',  value = 10, reset_pair = {x=9,  y=1} },
    [12] = { zone = 'arp_mode_minus', value = 12, reset_pair = {x=13, y=1} },
    [13] = { zone = 'arp_mode_plus',  value = 13, reset_pair = {x=12, y=1} },
    [15] = { zone = 'arp_toggle', value = 15 },
  },

  -- y=2 R3: bass cluster
  [2] = {
    [9]  = { zone = 'bass_dial_minus',  value = 9,  reset_pair = {x=10, y=2} },
    [10] = { zone = 'bass_dial_plus',   value = 10, reset_pair = {x=9,  y=2} },
    [12] = { zone = 'bass_voice_minus', value = 12, reset_pair = {x=13, y=2} },
    [13] = { zone = 'bass_voice_plus',  value = 13, reset_pair = {x=12, y=2} },
    [15] = { zone = 'bass_toggle', value = 15 },
  },

  -- y=3 R4: normal extensions in NORMAL_EXT_BIT_NAMES order (m7/M7/9/13).
  [3] = {
    [0] = { zone = 'extension_normal', value = 0 },  -- m7
    [1] = { zone = 'extension_normal', value = 1 },  -- M7
    [2] = { zone = 'extension_normal', value = 2 },  -- 9
    [3] = { zone = 'extension_normal', value = 3 },  -- 13
  },

  -- y=4 R5: spicy extensions in SPICY_EXT_BIT_NAMES order (b9, #9, #11, b13).
  -- S2 (2026-05-11, crocus-spec-alignment.md §S2): natural-11 swapped for #9
  -- to enable the Hendrix chord 7#9 = [0,4,7,10,15] per spec §6.3 Secret
  -- Chords. The previous user-reorder (b9 first via inverted pad→bit map) is
  -- dropped because the post-swap bank IS already user-friendly: b9, #9,
  -- #11, b13 reads as a tidy "altered tensions" left-to-right cluster.
  -- Pad N now maps directly to bit N.
  [4] = {
    [0] = { zone = 'extension_spicy', value = 0 },  -- b9  (bit 0)
    [1] = { zone = 'extension_spicy', value = 1 },  -- #9  (bit 1)
    [2] = { zone = 'extension_spicy', value = 2 },  -- #11 (bit 2)
    [3] = { zone = 'extension_spicy', value = 3 },  -- b13 (bit 3)
    -- R5 hosts the chord-tweak cluster: voicing dial ±, octave ±, and
    -- (post 2026-05-13 follow-up reorg) the voicing-MODE toggle on C16.
    -- All right-edge C16 cells are now binary toggles, one per row:
    -- R1=beats, R2=arp, R3=bass, R5=voicing_mode, R6=key_mode, R7=hold_mode.
    [9]  = { zone = 'voicing_minus',       value = 9,  reset_pair = {x=10, y=4} },  -- R5 C10
    [10] = { zone = 'voicing_plus',        value = 10, reset_pair = {x=9,  y=4} },  -- R5 C11
    [12] = { zone = 'octave_minus',        value = 12, reset_pair = {x=13, y=4} },  -- R5 C13
    [13] = { zone = 'octave_plus',         value = 13, reset_pair = {x=12, y=4} },  -- R5 C14
    [15] = { zone = 'voicing_mode_toggle', value = 15 },                            -- R5 C16
  },

  -- y=5 R6: modes & cycles only.
  --   C10/11 → play_style_cycle ± (Simple/Advanced/Free; pair-held = reset to default)
  --   C13/14 → perf_mode ±
  --   C16    → key_mode_toggle (right-edge binary toggle)
  [5] = {
    [9]  = { zone = 'play_style_cycle_minus', value = 9,  reset_pair = {x=10, y=5} }, -- R6 C10
    [10] = { zone = 'play_style_cycle_plus',  value = 10, reset_pair = {x=9,  y=5} }, -- R6 C11
    [12] = { zone = 'perf_mode_minus',        value = 12, reset_pair = {x=13, y=5} }, -- R6 C13
    [13] = { zone = 'perf_mode_plus',         value = 13, reset_pair = {x=12, y=5} }, -- R6 C14
    [15] = { zone = 'key_mode_toggle',        value = 15 },                           -- R6 C16
  },

  -- y=6 R7: hold-mode toggle only (right-edge binary toggle, completing
  -- the C16 column of toggles started on R1-R3 and continued on R5/R6).
  [6] = {
    [15] = { zone = 'chord_hold_toggle', value = 15 },                                -- R7 C16
  },

  -- y=7 R8: root row with offset semantics — handled inline in gridToZone.
  -- Cell value = x - 3, so x=3 (C4 visible) is the "Root" cell (offset 0).
  -- Range: -3 (relative minor anchor) to +12 (octave above root).
}

-- ─── gridToZone — single-line table read after row-7 special case ──
-- Phase 4: R8 (y=7) uses OFFSET semantics. cell.value = x - 3 so the
-- visible "Root" cell at x=3 has value 0, x=0 has value -3 (relative
-- minor anchor), x=15 has value +12 (octave above root). The reducer
-- adds value to state.params.root (mod 12) on press.
function M.gridToZone(x, y, cols, rows)
  if cols <= 0 or rows <= 0 then return nil end
  if x < 0 or x >= cols or y < 0 or y >= rows then return nil end
  if y == 7 then return { zone = 'root', value = x - 3 } end
  local row_map = LAYOUT[y] or {}
  return row_map[x] or BUFFER
end

-- CLEANUP-02: count_cycling_extensions removed (its only consumer was the
-- deprecated voice_perm_left/right brightness rule).

-- Defaults for norns-only ± clusters (kernel param_spec doesn't track them).
-- Mirrors the defaults in lib/ui/grid.lua state_to_grid_state. The runtime
-- caller MAY override per-state via state.<key>_min / state.<key>_max.
local NORNS_RANGES = {
  beat_div     = { min = 1, max = 16 },
  beats_volume = { min = 0, max = 1 },
  beat_pattern = { min = 1, max = 1 },
  bass_voice   = { min = 1, max = 1 },
}

-- Resolve (lo, hi) for a state key. Precedence: caller-passed
-- state.<key>_min/max → param_spec.PARAMS[key] → NORNS_RANGES[key]. Returns
-- nil,nil if no range source is known (caller treats as FLOOR).
local function resolve_range(state, key)
  local lo = state[key .. '_min']
  local hi = state[key .. '_max']
  if lo ~= nil and hi ~= nil then return lo, hi end
  local p = param_spec.PARAMS[key]
  if p then return p.min, p.max end
  local n = NORNS_RANGES[key]
  if n then return n.min, n.max end
  return nil, nil
end

-- Generic ± brightness: ACTIVE when the move is available, FLOOR at the
-- limit. Used by every paired-button cluster on the new layout. Self-resolves
-- the param range so callers don't need to thread *_min/*_max on state.
local function pm_brightness(state, key, is_plus)
  local value = state[key] or 0
  local lo, hi = resolve_range(state, key)
  if lo == nil or hi == nil then return brightness.FLOOR end
  if is_plus then
    if value < hi then return brightness.ACTIVE end
  else
    if value > lo then return brightness.ACTIVE end
  end
  return brightness.FLOOR
end

-- ─── Per-zone brightness rules (Phase 4 layout) ────────────────────
local function compute_cell_brightness(cell, state, chordTypeStr, inScalePCs)
  local zone = cell.zone
  if zone == 'buffer' then
    return brightness.OFF

  -- Chord-type pads (R1 spicy + R2 normal). Held → ACTIVE, others → LOW.
  elseif zone == 'chord_type_normal' then
    if state.chord_type == cell.value then return brightness.ACTIVE end
    return brightness.LOW
  elseif zone == 'chord_type_spicy' then
    local ct_idx = cell.value + 4
    if state.chord_type == ct_idx then return brightness.ACTIVE end
    return brightness.LOW

  -- Extensions (R4 normal + R5 spicy). Compatibility-gated.
  elseif zone == 'extension_normal' then
    local bit = cell.value
    local name = NORMAL_EXT_BIT_NAMES[bit + 1]
    if not harmony.isExtensionCompatible(chordTypeStr, name) then return brightness.OFF end
    local isSet = ((state.extensions_normal >> bit) & 1) ~= 0
    if isSet then return brightness.ACTIVE end
    return brightness.DIM
  elseif zone == 'extension_spicy' then
    local bit = cell.value
    local name = SPICY_EXT_BIT_NAMES[bit + 1]
    if not harmony.isExtensionCompatible(chordTypeStr, name) then return brightness.OFF end
    local isSet = ((state.extensions_spicy >> bit) & 1) ~= 0
    if isSet then return brightness.ACTIVE end
    return brightness.DIM

  -- ± clusters: kernel-state targets.
  elseif zone == 'voicing_minus' then
    return pm_brightness(state, 'voicing_dial', false)
  elseif zone == 'voicing_plus' then
    return pm_brightness(state, 'voicing_dial', true)
  elseif zone == 'octave_minus' then
    return pm_brightness(state, 'octave', false)
  elseif zone == 'octave_plus' then
    return pm_brightness(state, 'octave', true)
  elseif zone == 'arp_rate_minus' then
    return pm_brightness(state, 'arp_rate', false)
  elseif zone == 'arp_rate_plus' then
    return pm_brightness(state, 'arp_rate', true)
  elseif zone == 'arp_mode_minus' then
    return pm_brightness(state, 'arp_mode', false)
  elseif zone == 'arp_mode_plus' then
    return pm_brightness(state, 'arp_mode', true)
  elseif zone == 'perf_mode_minus' then
    return pm_brightness(state, 'perf_mode', false)
  elseif zone == 'perf_mode_plus' then
    return pm_brightness(state, 'perf_mode', true)
  elseif zone == 'bass_dial_minus' then
    return pm_brightness(state, 'bass_dial', false)
  elseif zone == 'bass_dial_plus' then
    return pm_brightness(state, 'bass_dial', true)

  -- ± clusters: norns-only targets (caller may override range via state.<key>_min/max).
  elseif zone == 'beat_div_minus' then
    return pm_brightness(state, 'beat_div', false)
  elseif zone == 'beat_div_plus' then
    return pm_brightness(state, 'beat_div', true)
  elseif zone == 'beats_volume_minus' then
    return pm_brightness(state, 'beats_volume', false)
  elseif zone == 'beats_volume_plus' then
    return pm_brightness(state, 'beats_volume', true)
  elseif zone == 'beat_pattern_minus' then
    return pm_brightness(state, 'beat_pattern', false)
  elseif zone == 'beat_pattern_plus' then
    return pm_brightness(state, 'beat_pattern', true)
  elseif zone == 'bass_voice_minus' then
    return pm_brightness(state, 'bass_voice', false)
  elseif zone == 'bass_voice_plus' then
    return pm_brightness(state, 'bass_voice', true)

  -- Phase 8 (P8 / T8.4, 2026-05-11): grid additions per spec §7.5.
  -- play_style_cycle: 3-tier brightness (Simple=DIM, Advanced=MID_HIGH,
  -- Free=ACTIVE) so a mono-grid user can read the current style at a
  -- glance. MID_HIGH (added Phase 6 for diatonic overlay) sits between
  -- DIM and ACTIVE on the perceptual scale.
  -- 2026-05-13: play_style_cycle ± share the same 3-tier brightness so
  -- both halves of the pair show the current style at a glance.
  elseif zone == 'play_style_cycle_minus' or zone == 'play_style_cycle_plus' then
    local ps = state.play_style or 0
    if ps == 0 then return brightness.DIM end       -- Simple
    if ps == 1 then return brightness.MID_HIGH end  -- Advanced
    return brightness.ACTIVE                         -- Free (and any clamped >1 value)
  -- Binary toggle cells: ACTIVE when on, LOW when off. Matches the
  -- existing chord_hold_toggle pattern (LOW/ACTIVE for "selected mode").
  elseif zone == 'key_mode_toggle' then
    return ((state.key_mode or 0) == 1) and brightness.ACTIVE or brightness.LOW
  elseif zone == 'voicing_mode_toggle' then
    return ((state.voicing_mode or 0) == 1) and brightness.ACTIVE or brightness.LOW

  -- Toggles (R1C16, R2C16, R3C16, R6C16).
  elseif zone == 'arp_toggle' then
    if state.arp_enabled == 1 then return brightness.ACTIVE end
    return brightness.DIM
  elseif zone == 'bass_toggle' then
    if state.bass_enabled == 1 then return brightness.ACTIVE end
    return brightness.DIM
  elseif zone == 'beats_running_toggle' then
    if state.beats_running == 1 then return brightness.ACTIVE end
    return brightness.DIM
  elseif zone == 'chord_hold_toggle' then
    -- Two valid modes (strict=1 / latch=0). ACTIVE/LOW pattern (mirrors
    -- chord-type "selected mode" semantics) rather than ACTIVE/DIM.
    local hm = state.hold_mode
    if hm == nil then hm = 1 end
    if hm == 1 then return brightness.ACTIVE end
    return brightness.LOW

  -- R8 root row. cell.value is the FIXED pitch class (after -3 left-shift):
  -- R8C4 = 0 (C "Root"), R8C1 = -3 → pc 9 (A relative minor), R8C16 = +12
  -- → pc 0 (octave above).
  --
  -- Phase 6 (P6 / T6.5, 2026-05-11): diatonic-hint overlay per spec §6.2.
  -- When state.diatonic_hint = 1 (default) AND key_mode = 1 (a key is
  -- active), the brightness reflects the chord-quality of the resulting
  -- scale degree under the active (key_quality, scale_mode):
  --   Major   → ACTIVE
  --   Minor   → MID_HIGH
  --   Dim/Aug → MID_DIM
  --   Out-of-scale → LOW (per CLAUDE.md "never below DIM" — LOW = 8 > DIM = 4)
  -- Press-overlay (active_grid_keys) wins via the post-render pass.
  --
  -- Modal-scales refactor (2026-05-11):
  --   * Two-axis (key_quality, scale_mode) replaces the single-axis scale.
  --   * Chromatic enum dropped; key_mode = 0 IS the "no scale filtering"
  --     state. When key_mode = 0 we fall through to the legacy
  --     ACTIVE/MID_HIGH/MID_DIM cell.value heuristic — same as the old
  --     Chromatic suppression rule.
  elseif zone == 'root' then
    local diatonic_hint = state.diatonic_hint
    if diatonic_hint == nil then diatonic_hint = 1 end
    local key_quality = state.key_quality or 0
    local scale_mode  = state.scale_mode  or 0
    local key_mode    = state.key_mode    or 0
    local pc = ((cell.value % 12) + 12) % 12

    -- Diatonic-hint overlay path: requires diatonic_hint=1 AND a scale
    -- context (key_mode=1). Without key_mode there's no "in/out-of-key"
    -- distinction to render.
    if diatonic_hint == 1 and key_mode == 1 then
      local scale = harmony.scale(key_quality, scale_mode)
      if scale ~= nil then
        local key_root_pc = ((state.key_root_pc or 0) % 12 + 12) % 12
        local interval = ((pc - key_root_pc) % 12 + 12) % 12
        local degree = nil
        for i, iv in ipairs(scale.intervals) do
          if (iv % 12) == interval then
            degree = i
            break
          end
        end
        if degree ~= nil then
          local qualities = harmony.getScaleDegrees(key_quality, scale_mode)
          local entry = qualities and qualities[degree]
          local q = (entry and entry.quality) or 'maj'
          if q == 'maj' then return brightness.ACTIVE end
          if q == 'min' then return brightness.MID_HIGH end
          -- 'dim' / 'aug' → MID_DIM
          return brightness.MID_DIM
        end
        -- Out-of-scale → LOW (never below DIM per CLAUDE.md rule).
        return brightness.LOW
      end
    end

    -- Legacy fall-through (diatonic_hint=0 OR key_mode=0 OR missing scale).
    if cell.value == 0 then
      return brightness.ACTIVE
    end
    if inScalePCs[pc] then
      return brightness.MID_HIGH
    end
    return brightness.MID_DIM
  end
  return brightness.OFF
end

-- ─── computeGridLEDs (brightness.* exclusive — Phase 12 guardrail material) ──
function M.computeGridLEDs(state, cols, rows)
  if cols <= 0 or rows <= 0 then return {} end

  -- Initialize all cells to brightness.OFF.
  local grid = {}
  for y = 0, rows - 1 do
    grid[y + 1] = {}
    for x = 0, cols - 1 do
      grid[y + 1][x + 1] = brightness.OFF
    end
  end

  -- Resolve current chord-type and scale.
  local chordTypeStr = chordTypeFromIndex(state.chord_type or 0)
  -- Modal-scales refactor (2026-05-11): inScalePCs is now (key_quality,
  -- scale_mode)-keyed. When key_mode=0 ("no scale filtering" — the former
  -- Chromatic case), every pitch class is considered in-scale so the legacy
  -- fall-through paints all root cells equally.
  local inScalePCs = {}
  if (state.key_mode or 0) == 0 then
    for pc = 0, 11 do inScalePCs[pc] = true end
  else
    local scale = harmony.scale(state.key_quality or 0, state.scale_mode or 0)
                  or harmony.scale(0, 0)
    for _, iv in ipairs(scale.intervals) do
      local pc = ((iv % 12) + 12) % 12
      inScalePCs[pc] = true
    end
  end
  -- Per-cell render.
  for y = 0, rows - 1 do
    for x = 0, cols - 1 do
      local cell = M.gridToZone(x, y, cols, rows)
      if cell ~= nil then
        grid[y + 1][x + 1] = compute_cell_brightness(cell, state, chordTypeStr, inScalePCs)
      end
    end
  end

  -- Active-key overlay (carries forward from v1).
  local active = state.active_keys or {}
  for _, key in ipairs(active) do
    if key.x >= 0 and key.x < cols and key.y >= 0 and key.y < rows then
      grid[key.y + 1][key.x + 1] = brightness.ACTIVE
    end
  end

  return grid
end

return M
