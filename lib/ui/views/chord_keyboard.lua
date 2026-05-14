-- scripts/crocus/lib/ui/views/chord_keyboard.lua
-- Phase 14, plan 14-02 (VIEW-05): composite view — top half is chord-view
-- content (key indicator, transpose indicator, large chord name); bottom half
-- is keyboard-view content (horizontal piano with sounding-pitch-class
-- highlights).
--
-- Owns the full screen frame: screen.clear → draw → screen.update. Invoked
-- by the dispatcher in lib/ui/screen.lua when state.params.view_mode == 3.
--
-- Layout:
--   top    (2,8)    level 5   "<root> <scale_name>"   key indicator
--   top    (126,8)  level 5   "+N"/"-N"               transpose (hidden at 0)
--   center (64,22)  level 15  "<chord_name>"          chord name (compact y)
--   bot    (y=36..60)         WHITE+BLACK keys        keyboard half
--
-- Self-contained: WHITE_PCS / BLACK_PCS / BLACK_AFTER_WHITE constants are
-- COPIED from views/keyboard.lua (do NOT cross-import sibling views — keeps
-- the dispatcher contract simple: each view = one file + one dispatch entry).
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local harmony = include('lib/kernel/harmony')

local M = {}

-- One-octave layout constants (copied from views/keyboard.lua; intentionally
-- duplicated to keep this file self-contained per the dispatcher contract).
local WHITE_PCS = { 0, 2, 4, 5, 7, 9, 11 }
local BLACK_PCS = { 1, 3, 6, 8, 10 }
local BLACK_AFTER_WHITE = { [1] = true, [2] = true, [4] = true, [5] = true, [6] = true }

local KB_X      = 2
local KB_Y      = 36     -- top edge of compressed keyboard (was 30 in single-view keyboard.lua)
local KB_HEIGHT = 24
local WHITE_W   = 18
local BLACK_W   = 10
local BLACK_H   = 14

--- Draw the chord+keyboard composite view.
-- @param state    table  OrcState from the kernel. Defensive: tolerates missing fields.
-- @param ui_state table?  UI-only state (currently unused in this view).
function M.draw(state, ui_state)
  state = state or {}
  ui_state = ui_state or {}
  local p = state.params or {}
  local notes = state.sounding_notes or {}

  screen.clear()

  -- ── Top half: chord content ─────────────────────────────────────────
  -- Modal-scales refactor (2026-05-11): top-left key indicator uses the
  -- 3-letter quality + (optional) mode suffix format consistent with the
  -- Key view ("C maj", "C maj lyd", "C min dor").
  local key_root_pc = p.key_root_pc or 0
  local rootName = harmony.ROOT_NAMES[((key_root_pc % 12) + 12) % 12 + 1] or '?'
  local key_quality = p.key_quality or 0
  local scale_mode = p.scale_mode or 0
  local quality_short = (key_quality == 1) and 'min' or 'maj'
  local scale_entry = harmony.scale(key_quality, scale_mode)
  local label = rootName .. ' ' .. quality_short
  if scale_entry and scale_entry.suffix and scale_entry.suffix ~= '' then
    label = label .. ' ' .. scale_entry.suffix
  end
  screen.level(5)
  screen.move(2, 8)
  screen.text(label)

  -- Top-right: transpose indicator ("+3" / "-2"; hidden when 0).
  local tx = p.transpose or 0
  if tx ~= 0 then
    screen.level(5)
    screen.move(126, 8)
    local sign = tx > 0 and '+' or ''
    screen.text_right(sign .. tostring(tx))
  end

  -- Center (compact y=22): chord name.
  local chordName = state.chord_name
  if chordName == nil or chordName == '' then chordName = '---' end
  screen.level(15)
  screen.move(64, 22)
  screen.text_center(chordName)

  -- ── Bottom half: keyboard ───────────────────────────────────────────
  -- Build sounding-pitch-class set (defensive against negatives via floor-mod).
  local sounding = {}
  for _, midi in ipairs(notes) do
    sounding[((midi % 12) + 12) % 12] = true
  end
  -- Bass note PC: shown at half-brightness so the user can tell which
  -- key the bass voice is playing relative to the chord above.
  local bass_pc = state.bass_note and (((state.bass_note % 12) + 12) % 12) or nil

  -- 2026-05-13 — piano-render fix (user-reported "wrong notes / count
  -- wrong" bug). Pre-fix the renderer used STROKE-only at level 4 for
  -- unsounding whites — almost invisible on the OLED, so the keyboard's
  -- 12-key shape never appeared at rest. Black keys were filled at
  -- level 2, dominating any sounding-white highlights they overlapped.
  --
  -- Fix: always FILL both whites and blacks; pick levels so the resting
  -- keyboard looks like a "piano at rest" while sounding/bass keys pop.
  --   white  unsounding  → level 2 (visible outline of all 7)
  --   white  sounding    → level 15
  --   white  bass-pc     → level 9 (medium bright, only if not sounding)
  --   black  unsounding  → level 5 (clearly visible against white at 2)
  --   black  sounding    → level 15
  --   black  bass-pc     → level 9

  local LV_WHITE_OFF, LV_WHITE_ON  = 2, 15
  local LV_BLACK_OFF, LV_BLACK_ON  = 5, 15
  local LV_BASS_HINT               = 9

  local function key_level(pc, off, on)
    if sounding[pc] then return on end
    if bass_pc == pc then return LV_BASS_HINT end
    return off
  end

  -- White keys (filled always; level varies). Draw with 1px right-edge
  -- gap (WHITE_W - 1) so adjacent keys remain visually distinct.
  for i = 1, 7 do
    local pc = WHITE_PCS[i]
    local x = KB_X + WHITE_W * (i - 1)
    screen.level(key_level(pc, LV_WHITE_OFF, LV_WHITE_ON))
    screen.rect(x, KB_Y, WHITE_W - 1, KB_HEIGHT)
    screen.fill()
  end

  -- Black keys overlay (filled at distinct level so they stand out
  -- against the white-fill underneath).
  local black_idx = 1
  for white_i = 1, 6 do   -- no black key after white 7 (B)
    if BLACK_AFTER_WHITE[white_i] then
      local pc = BLACK_PCS[black_idx]
      local x = KB_X + WHITE_W * white_i - math.floor(BLACK_W / 2)
      screen.level(key_level(pc, LV_BLACK_OFF, LV_BLACK_ON))
      screen.rect(x, KB_Y, BLACK_W, BLACK_H)
      screen.fill()
      black_idx = black_idx + 1
    end
  end

  screen.update()
end

return M
