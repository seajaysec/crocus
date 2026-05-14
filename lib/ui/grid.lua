-- scripts/crocus/lib/ui/grid.lua
-- norns adapter: paints the kernel's computed LED grid onto a connected monome grid.
-- Pure read function; never mutates state. Called from the 15 Hz metro loop
-- in crocus.lua. Hot-plug safe: tolerates g_dev == nil and g_dev.device == nil
-- without crashing (NORNS-06).
--
-- Indexing:
--   * kernel.grid_layout.computeGridLEDs returns grid[y+1][x+1] (1-indexed).
--   * norns g:led(x, y, level) ALSO uses 1-indexed coordinates.
--   * No translation needed — loop variables 1..rows / 1..cols feed g:led directly.
--
-- UI adapter layer: may call grid device methods. Kernel-purity invariant
-- only applies to scripts/crocus/lib/kernel/. Lua 5.3 (norns matron).

-- Use norns `include` (NOT `require`) for in-script modules. include() resolves
-- relative to the script root (~/dust/code/crocus/) via dofile. require() needs
-- modules on package.path which doesn't include the script dir on norns.
local grid_layout = include('lib/kernel/grid_layout')
local param_spec  = include('lib/kernel/param_spec')   -- voicing_dial + octave range source

local M = {}

--- Map OrcState to the GridState shape expected by computeGridLEDs.
-- Defensive: tolerates partial/missing state so the redraw can be called
-- before init() finishes seeding state (Plan 06-02 first-paint pattern).
--
-- Refocus 2026-05-09: shape flattened. Pre-refocus seq_*/bank_*/playhead/
-- frame_count/tap_pulse_* fields removed (corresponding grid surface routed
-- to BUFFER). Added flat `octave` + `octave_min` + `octave_max` for the
-- row-3 oct_up/oct_down at-limit FLOOR rule.
local function state_to_grid_state(state, extras)
  state = state or {}
  extras = extras or {}
  local p = state.params or {}
  return {
    -- Harmony
    root              = p.root or 0,
    chord_type        = p.chord_type or 0,
    extensions_normal = p.extensions_normal or 0,
    extensions_spicy  = p.extensions_spicy or 0,
    -- CLEANUP-02 (2026-05-10): implied_omit / drop_state / voice_perm_offset removed.
    -- Scale + key. Modal-scales refactor (2026-05-11): replaced single-axis
    -- `scale` with (key_quality, scale_mode). key_mode=0 is now the "no
    -- scale filtering" state (was previously the Chromatic enum value).
    key_quality       = p.key_quality or 0,
    scale_mode        = p.scale_mode  or 0,
    key_mode          = p.key_mode or 0,
    -- Phase 6 (P6 / T6.5, 2026-05-11): key_root_pc threads through so the
    -- row-8 diatonic LED overlay can compute scale degrees relative to the
    -- active key tonic (not the played chord root). Required by the
    -- compute_cell_brightness `root` zone rule.
    key_root_pc       = p.key_root_pc or 0,
    -- Toggles
    arp_enabled       = p.arp_enabled or 0,
    bass_enabled      = p.bass_enabled or 0,
    -- Voicing dial value + range (at-limit FLOOR per MEDIUM-4).
    voicing_dial      = p.voicing_dial or 0,
    voicing_dial_min  = (param_spec.PARAMS.voicing_dial and param_spec.PARAMS.voicing_dial.min) or -4,
    voicing_dial_max  = (param_spec.PARAMS.voicing_dial and param_spec.PARAMS.voicing_dial.max) or 4,
    -- Octave value + range (at-limit FLOOR for ± brightness rules).
    octave            = p.octave or 3,
    octave_min        = (param_spec.PARAMS.octave and param_spec.PARAMS.octave.min) or 1,
    octave_max        = (param_spec.PARAMS.octave and param_spec.PARAMS.octave.max) or 7,
    -- Anchor (used by chord_suggestions / hint view; not consulted by R8 brightness).
    anchor            = state.anchor or (p.root or 0),
    diatonic_hint     = p.diatonic_hint or 1,
    -- Hold mode toggle (R6C16 strict-vs-latch). Renamed in proposal to
    -- "chord hold" but kernel param stays `hold_mode`.
    hold_mode         = (p.hold_mode == nil) and 1 or p.hold_mode,
    -- Phase 4 (2026-05-10): new ± clusters need at-limit visual cues.
    arp_rate          = p.arp_rate or 0,
    arp_rate_min      = (param_spec.PARAMS.arp_rate and param_spec.PARAMS.arp_rate.min) or 0,
    arp_rate_max      = (param_spec.PARAMS.arp_rate and param_spec.PARAMS.arp_rate.max) or 8,
    arp_mode          = p.arp_mode or 0,
    arp_mode_min      = (param_spec.PARAMS.arp_mode and param_spec.PARAMS.arp_mode.min) or 0,
    arp_mode_max      = (param_spec.PARAMS.arp_mode and param_spec.PARAMS.arp_mode.max) or 3,
    perf_mode         = p.perf_mode or 0,
    perf_mode_min     = (param_spec.PARAMS.perf_mode and param_spec.PARAMS.perf_mode.min) or 0,
    perf_mode_max     = (param_spec.PARAMS.perf_mode and param_spec.PARAMS.perf_mode.max) or 4,
    bass_dial         = p.bass_dial or 0,
    bass_dial_min     = (param_spec.PARAMS.bass_dial and param_spec.PARAMS.bass_dial.min) or -2,
    bass_dial_max     = (param_spec.PARAMS.bass_dial and param_spec.PARAMS.bass_dial.max) or 2,
    -- Beats-running toggle (R1C16). Sourced from a norns param (kernel
    -- state doesn't track it); caller passes the value via `extras`.
    beats_running     = extras.beats_running or 0,
    -- Phase 4 (2026-05-10): norns-only ± clusters for at-limit FLOOR
    -- brightness rules. Min/max default to a wide range so rules never
    -- false-trigger if the caller forgets to thread the spec values.
    beat_div          = extras.beat_div or 1,
    beat_div_min      = extras.beat_div_min or 1,
    beat_div_max      = extras.beat_div_max or 16,
    beats_volume      = extras.beats_volume or 0,
    beats_volume_min  = extras.beats_volume_min or 0,
    beats_volume_max  = extras.beats_volume_max or 1,
    beat_pattern      = extras.beat_pattern or 1,
    beat_pattern_min  = extras.beat_pattern_min or 1,
    beat_pattern_max  = extras.beat_pattern_max or 1,
    bass_voice        = extras.bass_voice or 1,
    bass_voice_min    = extras.bass_voice_min or 1,
    bass_voice_max    = extras.bass_voice_max or 1,
    -- Active-key overlay (preserved verbatim from v1).
    active_keys       = state.active_grid_keys or {},
    -- Phase 8 (P8 / T8.4, 2026-05-11): grid additions per spec §7.5.
    -- play_style drives the 3-tier brightness on R6C8; voicing_mode drives
    -- the binary toggle on R7C14. Threaded here so grid_layout's
    -- compute_cell_brightness can read them without reaching into
    -- state.params (the brightness layer consumes the flat grid_state).
    play_style        = p.play_style or 0,
    voicing_mode      = p.voicing_mode or 0,
  }
end

--- Redraw the entire grid surface from current OrcState.
-- @param g_dev table|nil  Connected grid device (from grid.connect()). nil-safe.
-- @param state table      Current OrcState.
-- @param cols number?     Grid columns (default 16; only 16x8 is supported by phase 6).
-- @param rows number?     Grid rows (default 8).
-- @param extras table?    Optional side-channel for fields that don't live on
--   kernel state (e.g. beats_running, which is a norns-param-only toggle).
--   Caller in crocus.lua reads norns params and passes the values in.
--   Backward-compatible: nil/missing extras → fields default to 0.
function M.redraw(g_dev, state, cols, rows, extras)
  -- Hot-plug safe: bail without error if no grid is attached.
  -- (T-06-02: grid disconnect mid-redraw → method call on nil. NORNS-06.)
  if g_dev == nil or g_dev.device == nil then return end

  cols = cols or 16
  rows = rows or 8

  local grid_state = state_to_grid_state(state, extras)
  local leds = grid_layout.computeGridLEDs(grid_state, cols, rows)

  -- leds is grid[y+1][x+1] with 1..rows × 1..cols. norns g:led wants 1-indexed too.
  for y_idx = 1, rows do
    local row = leds[y_idx]
    if row then
      for x_idx = 1, cols do
        local level = row[x_idx] or 0
        g_dev:led(x_idx, y_idx, level)
      end
    end
  end

  g_dev:refresh()
end

return M
