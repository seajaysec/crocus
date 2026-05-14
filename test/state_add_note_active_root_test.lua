-- scripts/crocus/test/state_add_note_active_root_test.lua
-- Phase 1 / Task 1.7: ramification — ext note binds to ACTIVE root at press
-- time; survives an active-root change until its own button is released.

local assert_eq = require('assert_eq')
local state = require('state')
local undo = require('undo')
local enm = require('ext_note_map')
local T = {}

local function chain(s, actions)
  local ring = undo.createUndoRing(32)
  local r = { state = s, undoRing = ring }
  for _, a in ipairs(actions) do
    r = state.dispatch(r.state, a, r.undoRing)
  end
  return r
end

function T.test_ext_note_bound_to_active_at_press()
  -- Hold C + E (active=E), press 9 → 9 is bound to E (E + 14 semitones = F#).
  -- Release E (promote C) → previously-added F# STAYS in sounding_notes
  -- until the 9 button is released.
  local s = state.createInitialState()
  local r = chain(s, {
    { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 },   -- maj
    { type = 'GRID_KEY_DOWN', x = 3, y = 7, cols = 16, rows = 8 },   -- C root
    { type = 'GRID_KEY_DOWN', x = 7, y = 7, cols = 16, rows = 8 },   -- E root (active)
    { type = 'GRID_KEY_DOWN', x = 2, y = 3, cols = 16, rows = 8 },   -- 9 ext
  })
  -- Confirm 9 was added relative to E (E + 14 semitones)
  local added = enm.get(r.state.ext_note_map, 'normal', 2)
  assert_eq.truthy(added, 'ext_note_map missing entry')
  local pc_of_added = added % 12
  assert_eq.eq(pc_of_added, 6, 'added note pc should be F# (6) — E + 14')

  -- Release E. C becomes active. The added F# should STILL be in sounding.
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 7, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.params.root, 0, 'promotion should restore C as root')
  local found = false
  for _, n in ipairs(r.state.sounding_notes) do
    if n == added then found = true end
  end
  assert_eq.truthy(found, 'added ext note should persist across active-root change')
  -- ext_note_map entry should still be present (button still held).
  assert_eq.eq(enm.get(r.state.ext_note_map, 'normal', 2), added)

  -- Now release the 9 button → ext note finally goes away.
  r = state.dispatch(r.state, { type = 'GRID_KEY_UP', x = 2, y = 3, cols = 16, rows = 8 }, r.undoRing)
  local still_found = false
  for _, n in ipairs(r.state.sounding_notes) do
    if n == added then still_found = true end
  end
  assert_eq.falsy(still_found, 'added ext note should drop on ext-button release')
end

-- ─── B1 (crocus-bugs.md, 2026-05-11): Add Note ext anchor must use snapped pc ──
-- In Key Mode + out-of-key root press, Add Note extension press must
-- compute its midi note relative to the SNAPPED chord root
-- (state.params.root) — not the PHYSICAL pc held in the active_root_stack
-- (active.pc, used for Unison Bass). Otherwise Add Note and Play Chord
-- modes audibly disagree on the same gesture.
--
-- Scenario per B1 hardware diagnostic: Key Mode C-major on, hold maj
-- chord-type pad, press C# root pad → snaps to C, plays C major chord.
-- Tap m7 extension pad → must add Bb (m7 of C, pc=10), NOT B (m7 of C#,
-- pc=11). Pre-fix, code uses active.pc=1 (C#) → 1 + 10 = 11 = B (wrong).
-- Post-fix, code uses state.params.root=0 (C) → 0 + 10 = 10 = Bb (correct).
function T.test_add_note_uses_snapped_root_in_key_mode()
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  -- Enable Key Mode (C-major default key_root_pc=0, key_quality=0=Major,
  -- scale_mode=0=Natural).
  local r = state.dispatch(s, { type = 'SET_PARAM', id = 'key_mode', value = 1 }, ring)
  -- Hold maj chord-type pad (y=1, x=2 → chord_type_normal value=2 → maj).
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, r.undoRing)
  -- Press C# root pad (y=7, x=4 → cell.value = x-3 = 1 → physical pc=1=C#).
  -- Key Mode snaps C# to C in C major → state.params.root becomes 0;
  -- active_root_stack stores physical pc=1.
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 4, y = 7, cols = 16, rows = 8 }, r.undoRing)
  assert_eq.eq(r.state.params.root, 0, 'C# in C-major Key Mode must snap to C')
  -- Verify the active_root_stack has the PHYSICAL pc (B1 expects this).
  local active_top = r.state.active_root_stack[#r.state.active_root_stack]
  assert_eq.truthy(active_top, 'active_root_stack should have the held root entry')
  assert_eq.eq(active_top.pc, 1, 'active_root_stack stores physical pc=C# per Unison-bass contract')
  -- Tap m7 extension (y=3, x=0 → extension_normal value=0 → m7 bit).
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 0, y = 3, cols = 16, rows = 8 }, r.undoRing)
  local added = enm.get(r.state.ext_note_map, 'normal', 0)
  assert_eq.truthy(added, 'ext_note_map entry for normal/m7 must exist after Add Note press')
  local pc_of_added = added % 12
  -- Bb (pc=10) is m7 of snapped C; B (pc=11) is m7 of physical C#.
  assert_eq.eq(pc_of_added, 10,
    'Add Note ext must anchor to SNAPPED root (C → Bb pc=10), not physical (C# → B pc=11)')
end

-- B1 sanity: with Key Mode OFF, snapped == physical, so the add-note pc
-- equals the physical pc. Acts as a regression guard — the fix must NOT
-- accidentally break the no-snap case (Unison-bass-on-physical pad is
-- still anchored from the stack for bass; chord engine's params.root and
-- active.pc agree when no snap is in play).
function T.test_add_note_anchor_unaffected_when_key_mode_off()
  local s = state.createInitialState()
  local ring = undo.createUndoRing(32)
  -- key_mode default is 0 (off). Skip explicit SET_PARAM.
  local r = state.dispatch(s, { type = 'GRID_KEY_DOWN', x = 2, y = 1, cols = 16, rows = 8 }, ring)  -- maj
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 4, y = 7, cols = 16, rows = 8 }, r.undoRing)  -- C#
  assert_eq.eq(r.state.params.root, 1, 'Key Mode off: physical C# stays at pc=1')
  r = state.dispatch(r.state, { type = 'GRID_KEY_DOWN', x = 0, y = 3, cols = 16, rows = 8 }, r.undoRing)  -- m7
  local added = enm.get(r.state.ext_note_map, 'normal', 0)
  assert_eq.truthy(added)
  -- m7 of C# = B (pc=11) — same answer pre-fix and post-fix.
  assert_eq.eq(added % 12, 11, 'Key Mode off: m7 anchored to physical = pc 11 (B)')
end

return T
