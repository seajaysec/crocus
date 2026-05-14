-- scripts/crocus/test/views_geek_out_test.lua
-- Phase 6 / Task 6.3 (P6, 2026-05-11): Geek Out dedicated view.
--
-- Spec §5.3 Geek Out: "chord name, note list, voicing_dial index, scale
-- degree (when key_mode on), JAZZ/WTF chord contents when 3+ extensions".
-- §5.2: standalone diagnostic_overlay MIGRATED into Geek Out (rendered on
-- top when diagnostic_display = 1).
--
-- Asserts the view's pure render_lines helper produces the expected text
-- for each spec'd case. render_lines returns 6 slots (ordered top to bottom):
--   [1] diagnostic row (or '')
--   [2] chord name (or '---')
--   [3] note list (e.g. 'C E G Bb')
--   [4] voicing readout ('voicing +0  Crocus')
--   [5] scale degree (e.g. 'I in C Major' — '' unless key_mode = 1)
--   [6] JAZZ/WTF tag + ext (or '')

local assert_eq = require('assert_eq')
local geek_out = require('geek_out')

local T = {}

local function default_state()
  return {
    params = {
      -- Modal-scales refactor (2026-05-11): (key_quality, scale_mode) replaces scale.
      root = 0, key_quality = 0, scale_mode = 0, key_root_pc = 0, key_mode = 0,
      voicing_dial = 0, voicing_source = 0,
      extensions_normal = 0, extensions_spicy = 0,
      diagnostic_display = 0,
    },
    chord_name = 'C',
    sounding_notes = { 60, 64, 67 },  -- C major triad
  }
end

function T.test_render_lines_basic()
  local lines = geek_out.render_lines(default_state())
  assert_eq.eq(lines[1], '',          'no diagnostic by default')
  assert_eq.eq(lines[2], 'C',         'chord name')
  assert_eq.eq(lines[3], 'C E G',     'note list (de-duplicated)')
  assert_eq.eq(lines[4], 'voicing +0  Crocus')
  assert_eq.eq(lines[5], '',          'no scale degree when key_mode = 0')
  assert_eq.eq(lines[6], '',          'no JAZZ/WTF with 0 extensions')
end

function T.test_render_lines_note_list_dedupes_octaves()
  -- Same pitch class at two octaves should appear once in the note list.
  local s = default_state()
  s.sounding_notes = { 60, 64, 67, 72 }   -- C E G C
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[3], 'C E G')
end

function T.test_render_lines_note_list_handles_flats()
  -- B♭ in C minor 7th — uses harmony.ROOT_NAMES (Bb glyph).
  local s = default_state()
  s.sounding_notes = { 60, 63, 67, 70 }   -- C Eb G Bb
  s.chord_name = 'Cm7'
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[3], 'C Eb G Bb')
end

function T.test_render_lines_chord_name_dashes_when_empty()
  local s = default_state()
  s.chord_name = ''
  s.sounding_notes = {}
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[2], '---')
  assert_eq.eq(lines[3], '')
end

function T.test_render_lines_voicing_orchid_source()
  local s = default_state()
  s.params.voicing_source = 1
  s.params.voicing_dial = 24
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[4], 'voicing 24  Orchid')
end

function T.test_render_lines_voicing_negative_dial()
  local s = default_state()
  s.params.voicing_dial = -2
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[4], 'voicing -2  Crocus')
end

-- ─── Scale degree (key_mode = 1) ─────────────────────────────────────

-- Modal-scales refactor (2026-05-11): label format is "<Roman> in <Key>
-- <maj|min> [<mode>]" — matches the key view's QUALITY+suffix format.

function T.test_render_lines_scale_degree_tonic_major()
  -- C Major Natural, chord root = C → "I in C maj".
  local s = default_state()
  s.params.key_mode = 1
  s.params.key_quality = 0
  s.params.scale_mode  = 0
  s.params.key_root_pc = 0
  s.params.root = 0
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'I in C maj')
end

function T.test_render_lines_scale_degree_supertonic_minor()
  -- C Major Natural, chord root = D → "ii in C maj".
  local s = default_state()
  s.params.key_mode = 1
  s.params.key_quality = 0
  s.params.scale_mode  = 0
  s.params.root = 2   -- D
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'ii in C maj')
end

function T.test_render_lines_scale_degree_dominant_major()
  local s = default_state()
  s.params.key_mode = 1
  s.params.root = 7   -- G
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'V in C maj')
end

function T.test_render_lines_scale_degree_leading_dim()
  local s = default_state()
  s.params.key_mode = 1
  s.params.root = 11  -- B
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'viio in C maj')
end

function T.test_render_lines_scale_degree_in_a_major()
  local s = default_state()
  s.params.key_mode = 1
  s.params.key_quality = 0
  s.params.scale_mode  = 0
  s.params.key_root_pc = 9   -- A
  s.params.root = 4          -- E
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'V in A maj')
end

function T.test_render_lines_scale_degree_in_c_lydian()
  -- Modal scale gets a suffix in the label.
  local s = default_state()
  s.params.key_mode = 1
  s.params.key_quality = 0
  s.params.scale_mode  = 1   -- Lydian
  s.params.key_root_pc = 0
  s.params.root = 0
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'I in C maj lyd')
end

function T.test_render_lines_scale_degree_in_c_dorian()
  local s = default_state()
  s.params.key_mode = 1
  s.params.key_quality = 1   -- Minor
  s.params.scale_mode  = 1   -- Dorian
  s.params.key_root_pc = 0
  s.params.root = 0
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], 'i in C min dor')
end

function T.test_render_lines_scale_degree_off_scale_returns_empty()
  local s = default_state()
  s.params.key_mode = 1
  s.params.root = 1   -- C# (out-of-scale in C major)
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], '', 'off-scale chord root has no diatonic degree')
end

function T.test_render_lines_scale_degree_key_mode_off_returns_empty()
  -- key_mode = 0 → no scale degree shown.
  local s = default_state()
  s.params.key_mode = 0
  s.params.root = 7
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[5], '')
end

-- ─── JAZZ/WTF (extensions) ───────────────────────────────────────────

function T.test_render_lines_jazz_with_3_extensions()
  -- 3 extensions held → JAZZ tag + ext list.
  -- extensions_normal = 0b0111 → m7 + M7 + 9 (3 bits set).
  local s = default_state()
  s.params.extensions_normal = 7   -- bits 0,1,2 → m7 + M7 + 9
  local lines = geek_out.render_lines(s)
  assert_eq.truthy(lines[6]:find('JAZZ', 1, true) ~= nil,
    'JAZZ tag with 3 extensions, got: ' .. lines[6])
end

function T.test_render_lines_wtf_with_4_extensions()
  -- 4 extensions held → WTF tag.
  local s = default_state()
  s.params.extensions_normal = 15  -- all 4 normal bits
  local lines = geek_out.render_lines(s)
  assert_eq.truthy(lines[6]:find('WTF', 1, true) ~= nil,
    'WTF tag with 4 extensions, got: ' .. lines[6])
end

function T.test_render_lines_jazz_mixed_normal_spicy()
  -- 2 normal + 1 spicy = 3 total → JAZZ.
  local s = default_state()
  s.params.extensions_normal = 3   -- m7 + M7
  s.params.extensions_spicy = 1    -- b9 (post-S2 spicy bit 0)
  local lines = geek_out.render_lines(s)
  assert_eq.truthy(lines[6]:find('JAZZ', 1, true) ~= nil)
end

function T.test_render_lines_no_jazz_below_3()
  local s = default_state()
  s.params.extensions_normal = 3   -- only 2 bits
  local lines = geek_out.render_lines(s)
  assert_eq.eq(lines[6], '', '<3 extensions = no JAZZ/WTF tag')
end

-- ─── Diagnostic overlay migration (§5.2) ─────────────────────────────

function T.test_render_lines_diagnostic_shown_when_enabled()
  local s = default_state()
  s.params.diagnostic_display = 1
  s.sounding_notes = { 60, 64, 67 }
  local ui_state = { midi_held = { [60] = true, [64] = true, [67] = true } }
  local lines = geek_out.render_lines(s, ui_state)
  -- Layout: 'k:60 64 67  t:60 64 67' (no divergence).
  assert_eq.truthy(lines[1]:find('k:60 64 67', 1, true) ~= nil,
    'kernel row present, got: ' .. lines[1])
  assert_eq.truthy(lines[1]:find('t:60 64 67', 1, true) ~= nil,
    'tap row present, got: ' .. lines[1])
end

function T.test_render_lines_diagnostic_divergence_marker()
  -- kernel intent has 3 notes; tap only sees 1 → '!2' divergence count.
  local s = default_state()
  s.params.diagnostic_display = 1
  s.sounding_notes = { 60, 64, 67 }
  local ui_state = { midi_held = { [60] = true } }
  local lines = geek_out.render_lines(s, ui_state)
  assert_eq.truthy(lines[1]:find('!2', 1, true) ~= nil,
    '!2 divergence count, got: ' .. lines[1])
end

function T.test_render_lines_diagnostic_off_when_disabled()
  local s = default_state()
  s.params.diagnostic_display = 0
  local ui_state = { midi_held = { [60] = true } }
  local lines = geek_out.render_lines(s, ui_state)
  assert_eq.eq(lines[1], '', 'no diagnostic when diagnostic_display = 0')
end

function T.test_render_lines_defensive_missing_state()
  -- Empty state should not crash; chord_name defaults to '---'.
  local lines = geek_out.render_lines({})
  assert_eq.eq(lines[2], '---')
end

return T
