-- scripts/crocus/lib/ui/views/bass.lua
-- Phase 3 / Task 3.4 (P3, 2026-05-11): Bass dedicated screen.
--
-- Layout (target — implementation may evolve in Phase 6 when the full E1
-- screen cycle ships):
--   y=8   'BASS' (label)
--   y=24  large bass-mode label (Chords Only / Unison / Single Notes / Solo)
--   y=40  octave readout ('octave +N')
--   y=52  bass on/off ('bass ON' / 'bass off')
--
-- Reads from state:
--   state.params.bass_mode     (0..3)
--   state.params.bass_dial     (-2..+2 octave offset)
--   state.params.bass_enabled  (0/1)
--
-- Encoder/key mapping (lib/io/encoder_routing.lua):
--   E2 → bass_mode delta
--   E3 → bass_dial delta
--   K2 short → toggle bass_enabled  (Phase 5+ when key routing land)
--   K3 long → open bass nb-voice picker (Phase 5+)
--
-- This module is allowed to call screen.* globals — it's the UI adapter, not
-- the kernel. M.render_lines is a pure-data helper used by tests so the
-- text content can be asserted without a screen mock.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local M = {}

local BASS_MODE_LABELS = { 'Chords Only', 'Unison', 'Single Notes', 'Solo' }

-- Return the bass-mode label for state.params.bass_mode (0..3).
-- Defensive: out-of-range or nil returns '?'.
local function bass_mode_label(state)
  local mode = (state and state.params and state.params.bass_mode) or 0
  return BASS_MODE_LABELS[mode + 1] or '?'
end

-- Single source of truth for what this view shows. Each entry carries the
-- displayed text plus the layout/style it would render with. M.render_lines
-- and M.draw both consume this; tests assert on the .text field, the live
-- draw path applies the full tuple to the screen module.
local function layout(state)
  state = state or {}
  local p = state.params or {}
  return {
    { text = 'BASS',                                                  y = 8,  level = 6,  font_size = 8  },
    { text = bass_mode_label(state),                                  y = 24, level = 15, font_size = 11 },
    { text = string.format('octave %+d', p.bass_dial or 0),           y = 40, level = 8,  font_size = 8  },
    { text = ((p.bass_enabled or 1) == 1) and 'bass ON' or 'bass off', y = 52, level = 8,  font_size = 8  },
  }
end

--- Draw the bass view.
-- @param state    table  OrcState from the kernel. Defensive: tolerates missing fields.
-- @param ui_state table?  UI-only state (unused in Phase 3; reserved).
function M.draw(state, ui_state)
  screen.clear()
  if screen.aa then screen.aa(0) end
  if screen.font_face then screen.font_face(1) end

  for _, line in ipairs(layout(state)) do
    screen.level(line.level)
    if screen.font_size then screen.font_size(line.font_size) end
    screen.move(0, line.y)
    screen.text(line.text)
  end

  screen.update()
end

--- Pure helper for tests + future debug HUDs: returns the displayed strings
-- in order, one per visible line.
-- @param state table  OrcState (defensive: tolerates missing fields).
-- @return table       array of strings.
function M.render_lines(state)
  local out = {}
  for i, line in ipairs(layout(state)) do out[i] = line.text end
  return out
end

return M
