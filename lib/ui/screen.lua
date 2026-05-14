-- scripts/crocus/lib/ui/screen.lua
-- Phase 14 (VIEW-01): screen view dispatcher.
--
-- Reads state.params.view_mode (integer 0..7) and delegates to the matching
-- view module under lib/ui/views/. Each view module owns its full screen.clear
-- → draw → screen.update lifecycle so view-internal clearing stays colocated
-- with view-internal drawing.
--
-- This file ROLE-CHANGED in Phase 14 (was: monolithic single-view drawer).
--
-- Phase 6 (P6 / T6.2, 2026-05-11): orchid-alignment view consolidation per
-- spec §5.1/§5.2. Canonical E1 cycle:
--   0 Home (chord_keyboard) — chord name + keyboard
--   1 Geek Out              — full state debug + diagnostic overlay
--   2 Hint                  — 4-page diatonic hints (K2-short cycles pages)
--   3 Perform               — perf_mode dispatch + values
--   4 Bass                  — bass_mode + bass_dial
--   5 Key                   — scale + key_root_pc + Quick-Key
--   6 BPM+Beats             — bpm + pattern_id + time_sig
--   7 Options               — linear list of opt-toggles
--
-- The standalone chord-name view (formerly slot 0) is DROPPED — the same
-- chord name is shown in chord_keyboard (Home) and Geek Out. The standalone
-- diagnostic_overlay rendering is MIGRATED into the Geek Out view (it
-- renders on top of the everything-display when diagnostic_display = 1).
--
-- ── How to add a view (VIEW-01) ───────────────────────────────────────
--   1. Create lib/ui/views/<name>.lua exporting `M.draw(state, ui_state)`
--      that calls screen.clear at start and screen.update at end (each view
--      owns its full frame; the dispatcher does not clear or update).
--   2. Add a single entry to VIEW_MODE_DISPATCH below at the next free
--      integer index (currently 0..7; future indices contiguous).
--   3. Update PARAMS.view_mode.max in lib/kernel/param_spec.lua if
--      you exceed the current 0..7 range.
--
-- The kernel-purity grep gate does NOT apply here (this is the UI adapter
-- layer; screen.* globals are allowed). Phase 5 invariant only applies to
-- scripts/crocus/lib/kernel/.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local M = {}

-- Canonical view-mode order. Integer = state.params.view_mode index.
-- Phase 6 (P6 / T6.2, 2026-05-11): 8 views per spec §5.1. Drops the
-- standalone chord-alone view (was index 0) and adds Geek Out (1) and
-- Options (7).
local VIEW_MODE_DISPATCH = {
  [0] = { name = 'chord_keyboard', module = include('lib/ui/views/chord_keyboard') },
  [1] = { name = 'geek_out',       module = include('lib/ui/views/geek_out') },
  [2] = { name = 'hint',           module = include('lib/ui/views/hint') },
  [3] = { name = 'perform',        module = include('lib/ui/views/perform') },
  [4] = { name = 'bass',           module = include('lib/ui/views/bass') },
  [5] = { name = 'key',            module = include('lib/ui/views/key') },
  [6] = { name = 'bpm_beats',      module = include('lib/ui/views/bpm_beats') },
  [7] = { name = 'options',        module = include('lib/ui/views/options') },
}

--- Draw the active view per state.params.view_mode.
-- @param state    table  OrcState from the kernel. Defensive: tolerates missing fields.
-- @param ui_state table?  UI-only state (e.g. selectedEncoder).
function M.draw(state, ui_state)
  state = state or {}
  ui_state = ui_state or {}
  local vm = (state.params and state.params.view_mode) or 0
  local entry = VIEW_MODE_DISPATCH[vm] or VIEW_MODE_DISPATCH[0]   -- fallback to Home
  entry.module.draw(state, ui_state)
end

return M
