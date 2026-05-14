-- scripts/crocus/test/midi_input_test.lua
-- MIDI Input adapter — pure-translator tests.
--
-- Verifies translate_event(_many) produces the right action shapes for
-- keyboard notes, Minilab 3 pads (channel 10), and CC mappings (faders,
-- encoders, sustain pedal, main encoder press/rotate). The connect/cleanup
-- side requires norns globals and is exercised on-device.

local assert_eq = require('assert_eq')
local mi = require('midi_input')
local T = {}

local function note_msg(type, note, vel, ch)
  return { type = type, note = note, vel = vel, ch = ch }
end
local function cc_msg(cc, val, ch)
  return { type = 'cc', cc = cc, val = val, ch = ch or 1 }
end

-- ── Keyboard notes (non-pad-channel) ────────────────────────────────────

function T.test_keyboard_note_on_emits_root_grid_key_down_with_velocity()
  local a = mi.translate_event(note_msg('note_on', 60, 100, 1), 0)
  assert_eq.eq(a.type, 'GRID_KEY_DOWN')
  assert_eq.eq(a.x, 3)         -- pc=0 → x=3 (root row C anchor)
  assert_eq.eq(a.y, 7)
  assert_eq.eq(a.velocity, 100)
  -- 2026-05-12 face-value: MIDI 60 (C4) → crocus octave 4.
  assert_eq.eq(a.force_octave, 4)
end

function T.test_face_value_octave_low_register()
  -- MIDI 36 (C2 on a 25-key Minilab) → crocus octave 2.
  local a = mi.translate_event(note_msg('note_on', 36, 90, 1), 0)
  assert_eq.eq(a.x, 3)         -- still pc=0 → x=3
  assert_eq.eq(a.force_octave, 2)
end

function T.test_face_value_octave_high_register()
  -- MIDI 84 (C6) → crocus octave 6.
  local a = mi.translate_event(note_msg('note_on', 84, 90, 1), 0)
  assert_eq.eq(a.force_octave, 6)
end

function T.test_face_value_octave_clamps_below_min()
  -- MIDI 11 (B-1, below crocus range) → clamped to 1.
  local a = mi.translate_event(note_msg('note_on', 11, 90, 1), 0)
  assert_eq.eq(a.force_octave, 1)
end

function T.test_face_value_octave_clamps_above_max()
  -- MIDI 120 (out of range) → clamped to 7.
  local a = mi.translate_event(note_msg('note_on', 120, 90, 1), 0)
  assert_eq.eq(a.force_octave, 7)
end

function T.test_face_value_octave_release_no_force()
  -- Release events don't need force_octave (no chord trigger).
  local a = mi.translate_event(note_msg('note_off', 60, 0, 1), 0)
  assert_eq.eq(a.force_octave, nil)
end

function T.test_keyboard_note_full_octave_mapping()
  for pc = 0, 11 do
    local a = mi.translate_event(note_msg('note_on', 60 + pc, 80, 1), 0)
    assert_eq.eq(a.x, pc + 3)
  end
end

function T.test_keyboard_note_off_emits_grid_key_up()
  local a = mi.translate_event(note_msg('note_off', 60, 0, 1), 0)
  assert_eq.eq(a.type, 'GRID_KEY_UP')
  assert_eq.eq(a.x, 3)
  assert_eq.eq(a.y, 7)
end

function T.test_keyboard_vel_zero_maps_to_release()
  local a = mi.translate_event(note_msg('note_on', 60, 0, 1), 0)
  assert_eq.eq(a.type, 'GRID_KEY_UP')
end

-- ── Minilab pad routing (channel 10) ────────────────────────────────────

-- 2026-05-12 simplified mapping: 8 pads → 8 chord types, no compound.
-- Each pad press emits exactly ONE GRID_KEY_DOWN at the corresponding
-- chord-type cell. No extension bit side effects.
function T.test_pad_maj_one_action_chord_type_cell()
  local r = mi.translate_event_many(note_msg('note_on', 36, 90, 10), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].type, 'GRID_KEY_DOWN')
  assert_eq.eq(r.actions[1].x, 2)   -- maj cell
  assert_eq.eq(r.actions[1].y, 1)
  assert_eq.eq(r.actions[1].velocity, 90)
end

function T.test_pad_min_one_action()
  local r = mi.translate_event_many(note_msg('note_on', 37, 90, 10), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].x, 1)
  assert_eq.eq(r.actions[1].y, 1)
end

function T.test_pad_dim_one_action()
  -- Pad 23 (MIDI 38) is now DIM (was MAJ7 pre-simplification).
  local r = mi.translate_event_many(note_msg('note_on', 38, 90, 10), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].x, 0)
  assert_eq.eq(r.actions[1].y, 1)
end

function T.test_pad_aug_one_action()
  -- Pad 24 (MIDI 39) AUG. QA 2026-05-13 fix: spicy row x=0 → cell.value=1 → ct=5.
  local r = mi.translate_event_many(note_msg('note_on', 39, 90, 10), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].x, 0)
  assert_eq.eq(r.actions[1].y, 0)
end

function T.test_pad_sus4()
  -- Pad 25 (MIDI 40) SUS4. Normal row x=3 → cell.value=3 → ct=3.
  local r = mi.translate_event_many(note_msg('note_on', 40, 90, 10), 0)
  assert_eq.eq(r.actions[1].x, 3)
  assert_eq.eq(r.actions[1].y, 1)
end

function T.test_pad_sus2_in_spicy_row()
  -- Pad 26 (MIDI 41) SUS2. QA 2026-05-13 fix: spicy row x=3 → cell.value=0 → ct=4.
  local r = mi.translate_event_many(note_msg('note_on', 41, 90, 10), 0)
  assert_eq.eq(r.actions[1].x, 3)
  assert_eq.eq(r.actions[1].y, 0)
end

function T.test_pad_m7b5()
  -- Pad 27 (MIDI 42) M7B5. QA 2026-05-13 fix: spicy row x=1 → cell.value=2 → ct=6.
  local r = mi.translate_event_many(note_msg('note_on', 42, 90, 10), 0)
  assert_eq.eq(r.actions[1].x, 1)
  assert_eq.eq(r.actions[1].y, 0)
end

function T.test_pad_msharp5()
  -- Pad 28 (MIDI 43) M#5. QA 2026-05-13 fix: spicy row x=2 → cell.value=3 → ct=7.
  local r = mi.translate_event_many(note_msg('note_on', 43, 90, 10), 0)
  assert_eq.eq(r.actions[1].x, 2)
  assert_eq.eq(r.actions[1].y, 0)
end

function T.test_pad_release_emits_chord_type_grid_key_up()
  local r = mi.translate_event_many(note_msg('note_off', 36, 0, 10), 0)
  assert_eq.eq(r.actions[1].type, 'GRID_KEY_UP')
  assert_eq.eq(r.actions[1].x, 2)
  assert_eq.eq(r.actions[1].y, 1)
end

function T.test_no_pad_emits_extension_bit()
  -- Regression guard: post-simplification, NO pad should emit a SET_PARAM
  -- extension action. If this fails, the compound-action regression is back.
  for note = 36, 43 do
    local r = mi.translate_event_many(note_msg('note_on', note, 90, 10), 0)
    assert_eq.eq(#r.actions, 1)   -- exactly one action per pad press
    assert_eq.eq(r.actions[1].type, 'GRID_KEY_DOWN')
  end
end

function T.test_pad_vel_zero_treated_as_release()
  local r = mi.translate_event_many(note_msg('note_on', 36, 0, 10), 0)
  assert_eq.eq(r.actions[1].type, 'GRID_KEY_UP')
end

function T.test_pad_disabled_falls_through_to_keyboard()
  -- When pad routing disabled, a note on ch 10 is treated as keyboard.
  local r = mi.translate_event_many(note_msg('note_on', 36, 90, 10), 0,
                                    { pad_enabled = false })
  -- Falls through to keyboard handler: pc = 36 % 12 = 0 → x = 3.
  assert_eq.eq(r.actions[1].x, 3)
  assert_eq.eq(r.actions[1].y, 7)
end

function T.test_pad_on_non_pad_channel_falls_through_to_keyboard()
  -- Note 36 on channel 1 (not pad channel) → treated as keyboard, not pad.
  local r = mi.translate_event_many(note_msg('note_on', 36, 90, 1), 0)
  assert_eq.eq(r.actions[1].x, 3)   -- pc = 0 → x = 3 (keyboard root)
  assert_eq.eq(r.actions[1].y, 7)
end

-- ── CC: absolute mapping (faders, factory encoders) ─────────────────────

function T.test_cc_absolute_maps_value_to_param_range()
  -- 2026-05-13: strum_speed moved from CC 1 (broken Mod strip) to CC 90
  -- (Encoder 4). Value 127 → max (200).
  local r = mi.translate_event_many(cc_msg(90, 127, 1), 0)
  assert_eq.eq(r.actions[1].type, 'SET_PARAM')
  assert_eq.eq(r.actions[1].id,   'strum_speed')
  assert_eq.eq(r.actions[1].value, 200)
end

function T.test_cc_1_mod_strip_unmapped()
  -- 2026-05-13: Mod strip (CC 1) freed for user binding.
  local r = mi.translate_event_many(cc_msg(1, 127, 1), 0)
  assert_eq.eq(#r.actions, 0, 'mod strip emits no action')
end

function T.test_cc_87_now_maps_to_slop_amount()
  -- CC 87 (Encoder 2): post-2026-05-12 redesign moved slop_amount here from
  -- Fader 4 (CC 31) to free Fader 4 for spicy extensions.
  local r = mi.translate_event_many(cc_msg(87, 127, 1), 0)
  assert_eq.eq(r.actions[1].type, 'SET_PARAM')
  assert_eq.eq(r.actions[1].id, 'slop_amount')
end

function T.test_cc_absolute_zero_value_maps_to_param_min()
  -- 2026-05-13: bass_dial moved from CC 86 to CC 14 (Fader 1, Orchid layout).
  -- Value 0 → min (-2).
  local r = mi.translate_event_many(cc_msg(14, 0, 1), 0)
  assert_eq.eq(r.actions[1].value, -2)
end

function T.test_cc_86_now_maps_to_arp_rate()
  -- 2026-05-13: arp_rate moved from Fader 1 (CC 14) to Encoder 1 (CC 86).
  local r = mi.translate_event_many(cc_msg(86, 127, 1), 0)
  assert_eq.eq(r.actions[1].type, 'SET_PARAM')
  assert_eq.eq(r.actions[1].id, 'arp_rate')
end

-- ── Curated CC mode (Faders 3 & 4 → extensions) ─────────────────────────

function T.test_cc_30_curated_normal_fully_down_is_no_extension()
  -- Fader 3 (CC 30) → extensions_normal. Value 0 = none (mask 0).
  local r = mi.translate_event_many(cc_msg(30, 0, 1), 0)
  assert_eq.eq(r.actions[1].type, 'SET_PARAM')
  assert_eq.eq(r.actions[1].id, 'extensions_normal')
  assert_eq.eq(r.actions[1].value, 0)
end

function T.test_cc_30_curated_normal_low_register_m7()
  -- Value 16..31 → index 2 → m7 (mask 1).
  local r = mi.translate_event_many(cc_msg(30, 20, 1), 0)
  assert_eq.eq(r.actions[1].value, 1)
end

function T.test_cc_30_curated_normal_full_up_is_dom13()
  -- Value 127 → index 8 → m7+13 (mask 9, bits 0+3). Per
  -- lib/kernel/harmony.lua:115 bit 3 = 13 (interval 21), not 6.
  local r = mi.translate_event_many(cc_msg(30, 127, 1), 0)
  assert_eq.eq(r.actions[1].value, 9)
end

function T.test_cc_31_curated_spicy_fully_down_is_no_extension()
  local r = mi.translate_event_many(cc_msg(31, 0, 1), 0)
  assert_eq.eq(r.actions[1].id, 'extensions_spicy')
  assert_eq.eq(r.actions[1].value, 0)
end

function T.test_cc_31_curated_spicy_full_up_is_all_altered()
  -- Value 127 → index 8 → all (mask 15).
  local r = mi.translate_event_many(cc_msg(31, 127, 1), 0)
  assert_eq.eq(r.actions[1].value, 15)
end

function T.test_cc_31_curated_spicy_mid_b13()
  -- Value 64..79 → index 5 → b13 (mask 8).
  local r = mi.translate_event_many(cc_msg(31, 70, 1), 0)
  assert_eq.eq(r.actions[1].value, 8)
end

function T.test_curated_index_maps_all_8_stops()
  -- Sanity: each CC range of 16 maps to a unique 1-indexed slot.
  local seen = {}
  for cc = 0, 127 do
    local idx = mi.curated_index(cc, 8)
    seen[idx] = (seen[idx] or 0) + 1
  end
  for i = 1, 8 do
    assert_eq.truthy(seen[i] and seen[i] > 0)
  end
end

function T.test_curated_index_clamps_to_n()
  -- CC value 127 → index n_states (not n_states + 1).
  assert_eq.eq(mi.curated_index(127, 8), 8)
end

function T.test_cc_absolute_mid_value_scales_correctly()
  -- CC 15 → voicing_dial (range -4..60, span 64). Value 64 → ratio 64/127
  -- ≈ 0.504. 0.504 * 64 + (-4) ≈ 28.25 → snap (floor + 0.5) → 28.
  -- Asserts the math is consistent — exact value matters for predictability,
  -- not for spec compliance per se.
  local r = mi.translate_event_many(cc_msg(15, 64, 1), 0)
  assert_eq.eq(r.actions[1].value, 28)
end

function T.test_cc_87_slop_fader_float_param()
  -- Encoder 2 (CC 87) → slop_amount (0..1, step 0.01). Value 63 → ~0.496.
  -- Moved here from Fader 4 (CC 31) in the 2026-05-12 redesign.
  local r = mi.translate_event_many(cc_msg(87, 63, 1), 0)
  local v = r.actions[1].value
  assert_eq.truthy(v >= 0.49 and v <= 0.5)
end

-- ── CC: relative-binary encoder (main encoder CC 28) ────────────────────

function T.test_cc_relative_binary_detent_no_op()
  -- Value 64 = detent (no movement). No action emitted.
  local r = mi.translate_event_many(cc_msg(28, 64, 1), 0)
  assert_eq.eq(#r.actions, 0)
end

function T.test_cc_relative_binary_positive_delta()
  -- Value 65 = +1 delta.
  local r = mi.translate_event_many(cc_msg(28, 65, 1), 0)
  assert_eq.eq(r.actions[1].type, 'SET_PARAM_DELTA')
  assert_eq.eq(r.actions[1].id,   'view_mode')
  assert_eq.eq(r.actions[1].delta, 1)
end

function T.test_cc_relative_binary_negative_delta()
  -- Value 63 = -1 delta.
  local r = mi.translate_event_many(cc_msg(28, 63, 1), 0)
  assert_eq.eq(r.actions[1].delta, -1)
end

-- ── CC: press_action (main encoder press, shift) ────────────────────────

function T.test_cc_press_action_on_rising_edge()
  -- CC 118 main encoder press, value > 0 → CYCLE_VIEW_MODE.
  local r = mi.translate_event_many(cc_msg(118, 127, 1), 0)
  assert_eq.eq(r.actions[1].type, 'CYCLE_VIEW_MODE')
end

function T.test_cc_press_action_zero_value_no_op()
  -- CC 118 with value 0 (button released) → no action.
  local r = mi.translate_event_many(cc_msg(118, 0, 1), 0)
  assert_eq.eq(#r.actions, 0)
end

-- ── CC 27 Shift — UNMAPPED 2026-05-13 (was modifier) ───────────────────

function T.test_cc_27_shift_unmapped()
  -- 2026-05-13: Shift+pad system removed per user feedback.
  local r = mi.translate_event_many(cc_msg(27, 127, 1), 0)
  assert_eq.eq(#r.actions, 0, 'CC 27 emits no action')
end

function T.test_pad_without_shift_emits_chord_type_as_before()
  -- Sanity: Shift NOT held → pad press routes normally (GRID_KEY_DOWN at
  -- chord-type cell). Module state must be clean from prior tests.
  -- (Subsequent tests rely on this not leaking shift_held = true.)
  local r = mi.translate_event_many(note_msg('note_on', 36, 90, 10), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].type, 'GRID_KEY_DOWN')
  mi.translate_event_many(note_msg('note_off', 36, 0, 10), 0)
end

-- ── CC 64 — Hold button / sustain pedal → cycle play_style (2026-05-13) ──

function T.test_cc_64_press_cycles_play_style()
  -- Press edge (val >= 64) cycles play_style.
  local r = mi.translate_event_many(cc_msg(64, 127, 1), 0)
  assert_eq.eq(#r.actions, 1)
  assert_eq.eq(r.actions[1].type, 'CYCLE_PARAM')
  assert_eq.eq(r.actions[1].id, 'play_style')
  assert_eq.eq(r.actions[1].delta, 1)
end

function T.test_cc_64_release_no_op()
  -- Release (val < 64) emits nothing.
  local r = mi.translate_event_many(cc_msg(64, 0, 1), 0)
  assert_eq.eq(#r.actions, 0)
end

-- ── CC: disabled / unmapped ─────────────────────────────────────────────

function T.test_cc_unmapped_returns_no_action()
  local r = mi.translate_event_many(cc_msg(7, 100, 1), 0)
  assert_eq.eq(#r.actions, 0)
end

function T.test_cc_disabled_returns_no_action()
  local r = mi.translate_event_many(cc_msg(1, 127, 1), 0, { cc_enabled = false })
  assert_eq.eq(#r.actions, 0)
end

-- ── Channel filter ──────────────────────────────────────────────────────

function T.test_channel_filter_omni_accepts_all()
  for ch = 1, 16 do
    local a = mi.translate_event(note_msg('note_on', 60, 90, ch), 0)
    assert_eq.eq(a.type, 'GRID_KEY_DOWN')
  end
end

function T.test_channel_filter_specific_rejects_others()
  local kept = mi.translate_event(note_msg('note_on', 60, 90, 3), 3)
  local dropped = mi.translate_event(note_msg('note_on', 60, 90, 7), 3)
  assert_eq.eq(kept.type, 'GRID_KEY_DOWN')
  assert_eq.eq(dropped, nil)
end

-- ── Unsupported message types ───────────────────────────────────────────

function T.test_pitchbend_returns_no_action()
  local r = mi.translate_event_many({type='pitchbend', val=100, ch=1}, 0)
  assert_eq.eq(#r.actions, 0)
end

function T.test_aftertouch_returns_no_action()
  local r = mi.translate_event_many({type='aftertouch', note=60, vel=50, ch=1}, 0)
  assert_eq.eq(#r.actions, 0)
end

function T.test_clock_returns_no_action()
  local r = mi.translate_event_many({type='clock'}, 0)
  assert_eq.eq(#r.actions, 0)
end

function T.test_nil_returns_no_action()
  local r = mi.translate_event_many(nil, 0)
  assert_eq.eq(#r.actions, 0)
end

-- ── Helpers ─────────────────────────────────────────────────────────────

function T.test_scale_absolute_cc_param_unknown_passthrough()
  assert_eq.eq(mi.scale_absolute_cc(100, 'no_such_param'), 100)
end

function T.test_relative_binary_delta_detent_zero()
  assert_eq.eq(mi.relative_binary_delta(64), 0)
end

function T.test_relative_binary_delta_extremes()
  assert_eq.eq(mi.relative_binary_delta(127), 63)
  assert_eq.eq(mi.relative_binary_delta(1),   -63)
  assert_eq.eq(mi.relative_binary_delta(0),   -64)
end

return T
