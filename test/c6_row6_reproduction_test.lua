-- scripts/crocus/test/c6_row6_reproduction_test.lua
-- Reproduction probe for crocus-bugs.md C6.
-- Walk each row-6 cell, then dispatch a chord trigger and check sounding_notes.
-- Coordinates are 0-based (matches gridKeyAction's GRID_KEY_DOWN payload).
-- Run with: lua test/runner.lua c6_row6_reproduction

local assert_eq = require('assert_eq')
local state_mod = require('state')
local undo = require('undo')

local T = {}

-- Press a single grid cell (DOWN+UP) and return the resulting state.
local function press(s, ring, x, y)
  local r = state_mod.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = x, y = y, cols = 16, rows = 8 }, ring)
  r = state_mod.dispatch(r.state,
    { type = 'GRID_KEY_UP', x = x, y = y, cols = 16, rows = 8 }, r.undoRing)
  return r.state, r.undoRing
end

-- Trigger a chord: press chord_type pad (Cmaj) then root row (some pc).
-- chord_type pad at (x=2, y=1) = maj. Root pad at (x=3, y=7) = relative root 0.
-- Default play_style=0 (Simple), default hold_mode=1 (strict/crocus).
-- In strict mode, root press WHILE chord_type is held → audible chord.
local function trigger_chord(s, ring)
  local r = state_mod.dispatch(s,
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)
  r = state_mod.dispatch(r.state,
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 }, r.undoRing)
  return r.state, r.undoRing
end

local function dump(s)
  return string.format(
    'play_style=%s hold_mode=%s key_mode=%s perf_mode=%s bass_mode=%s bass_enabled=%s ' ..
    'voicing_dial=%s voicing_mode=%s voicing_source=%s octave=%s',
    tostring(s.params.play_style), tostring(s.params.hold_mode),
    tostring(s.params.key_mode), tostring(s.params.perf_mode),
    tostring(s.params.bass_mode), tostring(s.params.bass_enabled),
    tostring(s.params.voicing_dial), tostring(s.params.voicing_mode),
    tostring(s.params.voicing_source), tostring(s.params.octave))
end

-- For each row-6 cell, press once from fresh state then trigger a chord;
-- record whether sounding_notes has >=1 entry.
function T.test_row6_presses_then_chord_trigger()
  -- Post-2026-05-13 reorg: master row R6 (y=5) hosts modes & cycles only;
  -- voicing±, octave±, hold-mode all moved to R5 (y=4).
  local row6_cells = {
    { name = 'play_style_cycle_minus',  x = 9,  y = 5 },
    { name = 'play_style_cycle_plus',   x = 10, y = 5 },
    { name = 'perf_mode_minus',         x = 12, y = 5 },
    { name = 'perf_mode_plus',          x = 13, y = 5 },
    { name = 'key_mode_toggle',         x = 15, y = 5 },
    -- Cells from R5 — voicing±, octave±, voicing_mode_toggle.
    { name = 'voicing_minus',           x = 9,  y = 4 },
    { name = 'voicing_plus',            x = 10, y = 4 },
    { name = 'octave_minus',            x = 12, y = 4 },
    { name = 'octave_plus',             x = 13, y = 4 },
    { name = 'voicing_mode_toggle',     x = 15, y = 4 },
    -- R7 hosts the moved hold-mode toggle.
    { name = 'chord_hold_toggle',       x = 15, y = 6 },
  }

  -- Baseline: from clean state, chord trigger MUST sound.
  do
    local s = state_mod.createInitialState()
    local ring = undo.createUndoRing(8)
    local s_after, _ = trigger_chord(s, ring)
    assert(#s_after.sounding_notes > 0,
      string.format('baseline (no row-6 press) chord SHOULD sound; got 0 notes; state=%s',
        dump(s_after)))
    print(string.format('  C6 baseline: chord sounds %d notes; chord_name=%q',
      #s_after.sounding_notes, tostring(s_after.chord_name)))
  end

  for _, cell in ipairs(row6_cells) do
    local s = state_mod.createInitialState()
    local ring = undo.createUndoRing(8)
    s, ring = press(s, ring, cell.x, cell.y)
    local s2, _ = trigger_chord(s, ring)
    local sounds = #s2.sounding_notes
    print(string.format('  C6 probe: pressed %s once → chord trigger sounds %d notes; chord_name=%q; state=%s',
      cell.name, sounds, tostring(s2.chord_name), dump(s2)))
  end
end

-- Walk play_style_cycle_plus twice (Simple→Advanced→Free) and check chord.
-- Coords post-2026-05-13 reorg: play_style_cycle_plus at (10, 5).
function T.test_play_style_cycle_twice_lands_on_free()
  local s = state_mod.createInitialState()
  local ring = undo.createUndoRing(8)
  s, ring = press(s, ring, 10, 5)   -- → Advanced (1)
  s, ring = press(s, ring, 10, 5)   -- → Free (2)
  assert_eq.eq(s.params.play_style, 2, 'play_style should be 2=Free')
  local s2, _ = trigger_chord(s, ring)
  print(string.format('  C6 probe: play_style=Free chord trigger sounds %d notes; chord_name=%q; sounding=%s',
    #s2.sounding_notes, tostring(s2.chord_name), table.concat(s2.sounding_notes, ',')))
end

return T
