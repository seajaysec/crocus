-- scripts/crocus/test/param_spec_test.lua
-- Phase 1 / Task 1.1: param_spec adds play_style + extension_addition.

local assert_eq = require('assert_eq')
local ps = require('param_spec')
local T = {}

function T.test_play_style_param_exists()
  assert_eq.truthy(ps.PARAMS.play_style, 'play_style param missing')
  assert_eq.eq(ps.PARAMS.play_style.min, 0)
  assert_eq.eq(ps.PARAMS.play_style.max, 2)
  assert_eq.eq(ps.PARAMS.play_style.default, 0)
end

function T.test_extension_addition_param_exists()
  assert_eq.truthy(ps.PARAMS.extension_addition, 'extension_addition param missing')
  assert_eq.eq(ps.PARAMS.extension_addition.min, 0)
  assert_eq.eq(ps.PARAMS.extension_addition.max, 1)
  assert_eq.eq(ps.PARAMS.extension_addition.default, 0)
end

function T.test_play_style_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'play_style' then found = true end
  end
  assert_eq.truthy(found, 'play_style not in PARAM_IDS')
end

function T.test_extension_addition_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'extension_addition' then found = true end
  end
  assert_eq.truthy(found, 'extension_addition not in PARAM_IDS')
end

-- Phase 2 (P2 / T2.1): voicing v2 params (voicing_source/mode/split_index).
-- Phase 9-fix (audit 2026-05-11): voicing_source default flipped 0 → 1 so a
-- fresh PSET uses the Orchid voicing algorithm (spec §7) by default. The
-- Crocus algorithm (source=0) is preserved for users who prefer voice-leading.
function T.test_voicing_source()
  assert_eq.truthy(ps.PARAMS.voicing_source, 'voicing_source param missing')
  assert_eq.eq(ps.PARAMS.voicing_source.min, 0)
  assert_eq.eq(ps.PARAMS.voicing_source.max, 1)
  assert_eq.eq(ps.PARAMS.voicing_source.default, 1)
end

-- Phase 9-fix (audit 2026-05-11): voicing_dial schema range widened (-4..60)
-- to cover both source ranges; default raised 0 → 20 per Orchid spec §3
-- (voicing_index=20 is the v3.84 mid-register default). The source-aware
-- clamp in state.lua narrows to ±4 for Crocus and 0..60 for Orchid at
-- SET_PARAM time.
function T.test_voicing_dial_schema_widened()
  assert_eq.truthy(ps.PARAMS.voicing_dial, 'voicing_dial param missing')
  assert_eq.eq(ps.PARAMS.voicing_dial.min, -4)
  assert_eq.eq(ps.PARAMS.voicing_dial.max, 60)
  assert_eq.eq(ps.PARAMS.voicing_dial.default, 20)
end

function T.test_voicing_mode()
  assert_eq.truthy(ps.PARAMS.voicing_mode, 'voicing_mode param missing')
  assert_eq.eq(ps.PARAMS.voicing_mode.min, 0)
  assert_eq.eq(ps.PARAMS.voicing_mode.max, 1)
  assert_eq.eq(ps.PARAMS.voicing_mode.default, 0)
end

function T.test_voicing_split_index()
  assert_eq.truthy(ps.PARAMS.voicing_split_index, 'voicing_split_index param missing')
  assert_eq.eq(ps.PARAMS.voicing_split_index.min, 0)
  assert_eq.eq(ps.PARAMS.voicing_split_index.max, 15)
  assert_eq.eq(ps.PARAMS.voicing_split_index.default, 8)
end

function T.test_voicing_source_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'voicing_source' then found = true end
  end
  assert_eq.truthy(found, 'voicing_source not in PARAM_IDS')
end

function T.test_voicing_mode_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'voicing_mode' then found = true end
  end
  assert_eq.truthy(found, 'voicing_mode not in PARAM_IDS')
end

function T.test_voicing_split_index_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'voicing_split_index' then found = true end
  end
  assert_eq.truthy(found, 'voicing_split_index not in PARAM_IDS')
end

-- Phase 3 (P3 / T3.1): bass_mode param (0..3 = Chords Only / Unison / Single Notes / Solo).
function T.test_bass_mode_param_min()
  assert_eq.truthy(ps.PARAMS.bass_mode, 'bass_mode param missing')
  assert_eq.eq(ps.PARAMS.bass_mode.min, 0)
end

function T.test_bass_mode_param_max()
  assert_eq.eq(ps.PARAMS.bass_mode.max, 3)
end

function T.test_bass_mode_param_default()
  assert_eq.eq(ps.PARAMS.bass_mode.default, 0)
end

function T.test_bass_mode_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'bass_mode' then found = true end
  end
  assert_eq.truthy(found, 'bass_mode not in PARAM_IDS')
end

-- Phase 4 (P4 / T4.1): pattern_id_perf 1..11; perf_mode.max bumps to 5 (PATTERN).
-- S3 (2026-05-11): perf_mode.max widens further to 7 with STRUM_2OCT/ARP_2OCT.
function T.test_pattern_id_perf_min()
  assert_eq.truthy(ps.PARAMS.pattern_id_perf, 'pattern_id_perf param missing')
  assert_eq.eq(ps.PARAMS.pattern_id_perf.min, 1)
end

function T.test_pattern_id_perf_max()
  assert_eq.eq(ps.PARAMS.pattern_id_perf.max, 11)
end

function T.test_pattern_id_perf_default()
  assert_eq.eq(ps.PARAMS.pattern_id_perf.default, 1)
end

function T.test_pattern_id_perf_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'pattern_id_perf' then found = true end
  end
  assert_eq.truthy(found, 'pattern_id_perf not in PARAM_IDS')
end

function T.test_perf_mode_max_7()
  -- S3: 8 entries (OFF=0..PATTERN=7).
  assert_eq.eq(ps.PARAMS.perf_mode.max, 7)
end

-- Phase 5 (P5 / T5.1, 2026-05-11): time_sig + modal_auto_dismiss_sec.
-- Spec §5.3: K3 long cycles time_sig (4/4 → 3/4 → 6/8); index 0..2.
-- Spec §5.4: modal_auto_dismiss_sec default=3.0, range 0.5..10.
function T.test_time_sig_param_exists()
  assert_eq.truthy(ps.PARAMS.time_sig, 'time_sig param missing')
  assert_eq.eq(ps.PARAMS.time_sig.min, 0)
  assert_eq.eq(ps.PARAMS.time_sig.max, 2)
  assert_eq.eq(ps.PARAMS.time_sig.default, 0)
  assert_eq.eq(ps.PARAMS.time_sig.step, 1)
end

function T.test_time_sig_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'time_sig' then found = true end
  end
  assert_eq.truthy(found, 'time_sig not in PARAM_IDS')
end

function T.test_modal_auto_dismiss_sec_param_exists()
  assert_eq.truthy(ps.PARAMS.modal_auto_dismiss_sec, 'modal_auto_dismiss_sec param missing')
  assert_eq.eq(ps.PARAMS.modal_auto_dismiss_sec.min, 0.5)
  assert_eq.eq(ps.PARAMS.modal_auto_dismiss_sec.max, 10.0)
  assert_eq.eq(ps.PARAMS.modal_auto_dismiss_sec.default, 3.0)
  assert_eq.eq(ps.PARAMS.modal_auto_dismiss_sec.step, 0.5)
end

function T.test_modal_auto_dismiss_sec_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'modal_auto_dismiss_sec' then found = true end
  end
  assert_eq.truthy(found, 'modal_auto_dismiss_sec not in PARAM_IDS')
end

-- ─── Phase 5 reopen (2026-05-11): key_root_pc surface ────────────────

function T.test_key_root_pc_param_exists()
  assert_eq.truthy(ps.PARAMS.key_root_pc, 'key_root_pc param missing')
  assert_eq.eq(ps.PARAMS.key_root_pc.min, 0)
  assert_eq.eq(ps.PARAMS.key_root_pc.max, 11)
  assert_eq.eq(ps.PARAMS.key_root_pc.default, 0)
  assert_eq.eq(ps.PARAMS.key_root_pc.step, 1)
end

function T.test_key_root_pc_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'key_root_pc' then found = true end
  end
  assert_eq.truthy(found, 'key_root_pc not in PARAM_IDS')
end

function T.test_key_root_pc_in_default_state()
  -- createDefaultState should include the new param at its default (0).
  local s = ps.createDefaultState()
  assert_eq.eq(s.key_root_pc, 0)
end

-- ─── Phase 6 (P6 / T6.1, 2026-05-11): view_mode widened 2 → 7 ─────────
-- Spec §5.1: 8 views in the canonical E1 cycle (Home, Geek Out, Hint,
-- Perform, Bass, Key, BPM+Beats, Options). view_mode is the 0-based index
-- into VIEW_MODE_DISPATCH; max therefore widens 2 → 7.

function T.test_view_mode_max_is_7()
  assert_eq.eq(ps.PARAMS.view_mode.max, 7,
    'Phase 6 widens view_mode.max from 2 to 7 for the 8-view E1 cycle')
end

function T.test_view_mode_min_default_unchanged()
  assert_eq.eq(ps.PARAMS.view_mode.min, 0)
  assert_eq.eq(ps.PARAMS.view_mode.default, 0)
end

-- ─── Modal-scales refactor (2026-05-11): key_quality + scale_mode ──────

function T.test_scale_param_removed()
  assert_eq.eq(ps.PARAMS.scale, nil,
    'modal-scales refactor: single-axis scale param replaced by key_quality + scale_mode')
end

function T.test_key_quality_param_exists()
  assert_eq.truthy(ps.PARAMS.key_quality, 'key_quality param missing')
  assert_eq.eq(ps.PARAMS.key_quality.min, 0)
  assert_eq.eq(ps.PARAMS.key_quality.max, 1)
  assert_eq.eq(ps.PARAMS.key_quality.default, 0, 'default = 0 (Major)')
  assert_eq.eq(ps.PARAMS.key_quality.step, 1)
end

function T.test_key_quality_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'key_quality' then found = true end
  end
  assert_eq.truthy(found, 'key_quality not in PARAM_IDS')
end

function T.test_scale_mode_param_exists()
  assert_eq.truthy(ps.PARAMS.scale_mode, 'scale_mode param missing')
  assert_eq.eq(ps.PARAMS.scale_mode.min, 0)
  -- 2026-05-13: max widened to 7 to cover Minor Pentatonic (6) + Blues (7).
  assert_eq.eq(ps.PARAMS.scale_mode.max, 7,
    'max=7 covers Minor families 0..7 (Natural..Blues); per-quality clamp at SET_PARAM')
  assert_eq.eq(ps.PARAMS.scale_mode.default, 0, 'default = 0 (Natural)')
  assert_eq.eq(ps.PARAMS.scale_mode.step, 1)
end

function T.test_scale_mode_in_param_ids_order()
  local found = false
  for _, id in ipairs(ps.PARAM_IDS) do
    if id == 'scale_mode' then found = true end
  end
  assert_eq.truthy(found, 'scale_mode not in PARAM_IDS')
end

function T.test_default_state_has_key_quality_and_scale_mode()
  local s = ps.createDefaultState()
  assert_eq.eq(s.key_quality, 0)
  assert_eq.eq(s.scale_mode, 0)
  assert_eq.eq(s.scale, nil, 'no legacy scale field in default state')
end

function T.test_schema_version_default_is_6()
  assert_eq.eq(ps.PARAMS.schema_version.default, 6,
    'S3 (perf_mode 2-Oct variants) bumps schema to v6')
end

return T
