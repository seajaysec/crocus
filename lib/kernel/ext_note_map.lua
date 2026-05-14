-- scripts/crocus/lib/kernel/ext_note_map.lua
-- Phase 1 / Task 1.5 (P1, 2026-05-11): Add Note extension→midi pairing map.
--
-- Tracks which MIDI note was emitted for each extension bit press when
-- `extension_addition` = 0 (Add Note). On release the reducer uses this map
-- to remove the EXACT same note from sounding_notes — pairing the note-on
-- and note-off without recomputing the chord.
--
-- Pure functions over a map keyed by 'bank:bit' (string concat). bank is
-- 'normal' or 'spicy'; bit is 0..3.

local M = {}

local function key(bank, bit)
  return bank .. ':' .. tostring(bit)
end

--- Record midi_note as having been emitted for (bank, bit). Returns a NEW map.
function M.set(map, bank, bit, midi_note)
  local out = {}
  for k, v in pairs(map) do out[k] = v end
  out[key(bank, bit)] = midi_note
  return out
end

--- Look up the midi note recorded for (bank, bit), or nil.
function M.get(map, bank, bit)
  return map[key(bank, bit)]
end

--- Pop the entry for (bank, bit). Returns (midi_or_nil, new_map).
function M.pop(map, bank, bit)
  local k = key(bank, bit)
  local note = map[k]
  local out = {}
  for kk, vv in pairs(map) do
    if kk ~= k then out[kk] = vv end
  end
  return note, out
end

return M
