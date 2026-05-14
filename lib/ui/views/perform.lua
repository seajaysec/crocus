-- scripts/crocus/lib/ui/views/perform.lua
-- Phase 4 / Task 4.7 (P4, 2026-05-11): Perform dedicated screen.
-- S3 (crocus-spec-alignment.md, 2026-05-11): added STRUM_2OCT and ARP_2OCT
-- to the label cycle and primary-value formatter.
--
-- Layout (target — spec §5.3; mirrors bass.lua's pattern of a `layout(state)`
-- function feeding both M.draw and M.render_lines):
--   y=8   'PERFORM' (small label)
--   y=24  large perf_mode label (off / strum / strum 2oct / slop / arp /
--                                arp 2oct / harp / pattern)
--   y=40  primary value (mode-dependent):
--           off:        '(no perf)'
--           strum:      'strum N ms'
--           strum 2oct: 'strum N ms'  (same control surface as strum)
--           slop:       'slop NN%'
--           arp:        'rate IDX MODE'   (e.g. 'rate 2 up')
--           arp 2oct:   'rate IDX MODE'   (same as arp)
--           harp:       'harp N ms'       (reuses strum_speed)
--           pattern:    'pattern N'       (pattern_id_perf 1..11)
--   y=52  perf_lock indicator ('lock ON' / nothing)
--
-- Reads from state:
--   state.params.perf_mode        (0..7 after S3)
--   state.params.strum_speed      (5..200 ms)
--   state.params.slop_amount      (0..1)
--   state.params.arp_rate         (0..8)
--   state.params.arp_mode         (0..3)
--   state.params.pattern_id_perf  (1..11)
--   state.params.perf_lock        (0/1)
--
-- Encoder/key mapping (lib/io/encoder_routing.lua):
--   E2 → perf_mode cycle (clamped 0..7 after S3)
--   E3 → mode-dependent (PERFORM_E3_BY_MODE in encoder_routing.lua)
--   K2 short / K3 long → Phase 6+
--
-- This module is allowed to call screen.* globals — it's the UI adapter,
-- not the kernel. M.render_lines is a pure-data helper used by tests so the
-- text content can be asserted without a screen mock.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local M = {}

-- Perf-mode label cycle. Matches PERF_MODES enum in lib/kernel/perf_mode.lua.
-- S3 (2026-05-11): widened to 8 entries with STRUM_2OCT (=2) and ARP_2OCT (=5)
-- slotted immediately after their base modes.
local PERF_MODE_LABELS = {
  'off', 'strum', 'strum 2oct', 'slop',
  'arp', 'arp 2oct', 'harp', 'pattern',
}

-- Arp-mode label cycle. Mirrors arp_mode 0..3 in lib/kernel/perf_mode.step_arp_pure.
local ARP_MODE_LABELS = { 'up', 'down', 'up-down', 'rand' }

local function perf_mode_label(state)
  local mode = (state and state.params and state.params.perf_mode) or 0
  return PERF_MODE_LABELS[mode + 1] or '?'
end

local function arp_mode_label(arp_mode)
  return ARP_MODE_LABELS[(arp_mode or 0) + 1] or '?'
end

-- Build the primary-value string for the current perf_mode.
-- S3 (2026-05-11): the 2-Oct variants reuse the same control surface as
-- their base mode (strum_speed for STRUM_2OCT, arp_rate for ARP_2OCT) so
-- the primary-value text is identical — only the label distinguishes them.
local function primary_value_text(state)
  local p = (state and state.params) or {}
  local mode = p.perf_mode or 0
  if mode == 0 then  -- off
    return '(no perf)'
  elseif mode == 1 or mode == 2 then  -- strum / strum 2oct
    return string.format('strum %d ms', p.strum_speed or 30)
  elseif mode == 3 then  -- slop
    local pct = math.floor(((p.slop_amount or 0) * 100) + 0.5)
    return string.format('slop %d%%', pct)
  elseif mode == 4 or mode == 5 then  -- arp / arp 2oct
    return string.format('rate %d %s', p.arp_rate or 0, arp_mode_label(p.arp_mode))
  elseif mode == 6 then  -- harp
    return string.format('harp %d ms', p.strum_speed or 30)
  elseif mode == 7 then  -- pattern
    return string.format('pattern %d', p.pattern_id_perf or 1)
  end
  return '?'
end

-- Single source of truth for what this view shows. Each entry carries the
-- displayed text plus the layout/style. M.render_lines and M.draw both
-- consume this; tests assert on the .text field, the live draw path applies
-- the full tuple to the screen module.
local function layout(state)
  state = state or {}
  local p = state.params or {}
  local lock_on = (p.perf_lock or 0) == 1
  return {
    { text = 'PERFORM',                                        y = 8,  level = 6,  font_size = 8  },
    { text = perf_mode_label(state),                           y = 24, level = 15, font_size = 11 },
    { text = primary_value_text(state),                        y = 40, level = 10, font_size = 8  },
    { text = lock_on and 'lock ON' or '',                      y = 52, level = 8,  font_size = 8  },
  }
end

--- Draw the perform view.
-- @param state    table  OrcState from the kernel. Defensive: tolerates missing fields.
-- @param ui_state table?  UI-only state (unused in Phase 4; reserved).
function M.draw(state, ui_state)
  screen.clear()
  if screen.aa then screen.aa(0) end
  if screen.font_face then screen.font_face(1) end

  for _, line in ipairs(layout(state)) do
    if line.text ~= '' then
      screen.level(line.level)
      if screen.font_size then screen.font_size(line.font_size) end
      screen.move(0, line.y)
      screen.text(line.text)
    end
  end

  screen.update()
end

--- Pure helper for tests + future debug HUDs: returns the displayed strings
-- in order, one per line in the layout. Empty strings ('') correspond to
-- conditionally-skipped lines (e.g. lock indicator off) and are preserved
-- here so tests can assert the slot is empty without re-deriving layout.
-- @param state table  OrcState (defensive: tolerates missing fields).
-- @return table       array of strings.
function M.render_lines(state)
  local out = {}
  for i, line in ipairs(layout(state)) do out[i] = line.text end
  return out
end

return M
