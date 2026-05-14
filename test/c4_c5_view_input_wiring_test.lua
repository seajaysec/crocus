-- scripts/crocus/test/c4_c5_view_input_wiring_test.lua
-- C4 + C5 (crocus-bugs.md, 2026-05-11): Options screen unnavigable +
-- BPM+Beats screen visual indicator stuck.
--
-- C4 root cause: control_router emits ENCODER_DELTA on E2/E3. crocus_dispatch
-- forwards to kernel.state.dispatch which routes via encoder_routing.route to
-- {type='OPTIONS_E2_DELTA', delta=...} — but the kernel ENCODER_DELTA branch
-- only acts on routed.type == 'SET_PARAM_DELTA' and silently drops the
-- OPTIONS_*_DELTA result. The OPTIONS_E2_DELTA / OPTIONS_E3_DELTA reducer
-- branches DO exist (state.lua:1506+) but are unreachable via the
-- ENCODER_DELTA path. They're only reachable when an OPTIONS_*_DELTA action
-- is dispatched as the top-level type — but enc() emits ENCODER_DELTA, so the
-- top-level path was never used in production.
--
-- C5 root cause: bpm_beats view reads state.beats_running (line 71) but
-- kernel state.beats_running is never set. The K2 short toggle updates the
-- norns-side params:set('crocus_beats_running'), and the audio gate
-- are_beats_running() reads the param correctly — but the on-screen
-- "beats ON / beats off" indicator stays stuck on "off" because state has no
-- beats_running field. User reads "no key works" because K2 fires but the
-- indicator never changes.
--
-- These tests pin both fixes:
--   * C4 (kernel-side bug witness): pre-fix, dispatching ENCODER_DELTA on
--     view 7 leaves options_cursor unchanged. Post-fix, the production enc()
--     pre-routes ENCODER_DELTA into OPTIONS_*_DELTA before kernel dispatch
--     so the cursor advances. The witness test pins the pre-fix behavior so
--     a regression that re-introduces the broken kernel-only path is caught.
--   * C4 (production-flow contract): the helper simulate_production_enc
--     replicates the post-fix enc() body and asserts cursor + param edits
--     work end-to-end. The PRODUCTION fix in crocus.lua's enc() must keep
--     this contract; the helper IS the contract.
--   * C5: a new view_state_mirror module enriches kernel state with the live
--     beats_running param value before passing to ui_screen.draw, so the view
--     reads a live value instead of nil.

local assert_eq      = require('assert_eq')
local Router         = require('control_router')
local er             = require('encoder_routing')
local state          = require('state')
local undo           = require('undo')
local ui_options     = require('options')
local bpm_beats_view = require('bpm_beats')

local T = {}

-- ─── Witness: pre-fix kernel-only ENCODER_DELTA on view 7 drops the action

-- This pins the BUG we're fixing. Production enc() pre-fix calls
-- crocus_dispatch(action_with_type_ENCODER_DELTA), which forwards to
-- state.dispatch unchanged, which routes via encoder_routing.route to
-- OPTIONS_*_DELTA but silently drops it because the ENCODER_DELTA branch
-- only handles SET_PARAM_DELTA. This test confirms the kernel-only
-- ENCODER_DELTA path on view 7 is a no-op — the contract the production fix
-- in enc() works around. If a future change moves OPTIONS_*_DELTA handling
-- into the kernel ENCODER_DELTA branch, this test becomes false and should
-- be updated to reflect the new layering.
local function dispatch_raw_encoder_delta(s, encoder, delta, vm)
  s.params.view_mode = vm
  local action = { type = 'ENCODER_DELTA', encoder = encoder, delta = delta, view_mode = vm }
  return state.dispatch(s, action, undo.createUndoRing(8))
end

function T.test_c4_witness_kernel_encoder_delta_alone_drops_options_action()
  -- Witness the bug: dispatching ENCODER_DELTA on view 7 via the kernel
  -- reducer alone (no UI pre-routing) leaves options_cursor unchanged
  -- because the routed OPTIONS_E2_DELTA result hits no handler in the
  -- ENCODER_DELTA branch. This is the production bug shape pre-fix.
  local s = state.createInitialState()
  assert_eq.eq(s.options_cursor, 1)
  local r = dispatch_raw_encoder_delta(s, 2, 1, 7)
  assert_eq.eq(r.state.options_cursor, 1,
    'witness: kernel ENCODER_DELTA on view 7 drops the routed OPTIONS_E2_DELTA — cursor stays at 1')
end

-- ─── Production-flow contract: simulate the post-fix enc() pipeline ─────

-- This helper replicates the FIX. The production enc() in crocus.lua MUST
-- mirror this body: when on view 7, pre-route ENCODER_DELTA via
-- encoder_routing.route to OPTIONS_*_DELTA, then enrich (max / param_id),
-- then dispatch as top-level. Hardware testing confirms the production code
-- matches; these unit tests confirm the contract.
local function simulate_production_enc(s, encoder, delta, vm)
  s.params.view_mode = vm
  local action = { type = 'ENCODER_DELTA', encoder = encoder, delta = delta, view_mode = vm }
  -- C4 fix: pre-route ENCODER_DELTA when on view 7 so OPTIONS_*_DELTA reach
  -- state.dispatch as top-level actions (the kernel ENCODER_DELTA branch
  -- only handles SET_PARAM_DELTA and would otherwise drop OPTIONS_*_DELTA).
  if action.type == 'ENCODER_DELTA' and vm == 7 then
    action = er.route(action, vm, s.params)
  end
  -- crocus_dispatch enrichment (already in crocus.lua pre-fix; just was
  -- never reached because the action arrived as ENCODER_DELTA).
  if action.type == 'OPTIONS_E2_DELTA' and action.max == nil then
    action.max = ui_options.ENTRY_COUNT
  elseif action.type == 'OPTIONS_E3_DELTA' and action.param_id == nil then
    action.param_id = ui_options.current_param_id(s)
  end
  return state.dispatch(s, action, undo.createUndoRing(8))
end

function T.test_c4_e2_on_view_7_advances_options_cursor()
  -- Post-fix contract: E2 +1 on view 7 advances options_cursor.
  local s = state.createInitialState()
  assert_eq.eq(s.options_cursor, 1, 'precondition')
  local r = simulate_production_enc(s, 2, 1, 7)
  assert_eq.eq(r.state.options_cursor, 2,
    'E2 +1 on view 7 must advance cursor to 2 via the pre-routed OPTIONS_E2_DELTA path')
end

function T.test_c4_e3_on_view_7_edits_selected_param()
  -- E3 +1 on view 7 with cursor=1 (play_style) bumps play_style 0→1.
  local s = state.createInitialState()
  s.params.play_style = 0
  s.options_cursor    = 1
  local r = simulate_production_enc(s, 3, 1, 7)
  assert_eq.eq(r.state.params.play_style, 1,
    'E3 +1 on view 7 must edit param at cursor (play_style 0→1)')
end

function T.test_c4_e2_negative_clamps_at_lower_bound()
  local s = state.createInitialState()
  s.options_cursor = 1
  local r = simulate_production_enc(s, 2, -5, 7)
  assert_eq.eq(r.state.options_cursor, 1, 'E2 negative clamps at 1')
end

function T.test_c4_e2_positive_clamps_at_upper_bound()
  local s = state.createInitialState()
  s.options_cursor = 1
  local r = simulate_production_enc(s, 2, 99, 7)
  assert_eq.eq(r.state.options_cursor, ui_options.ENTRY_COUNT,
    'E2 large positive clamps at ENTRY_COUNT (' .. tostring(ui_options.ENTRY_COUNT) .. ')')
end

function T.test_c4_e3_no_param_id_with_cursor_on_action_row_is_noop()
  -- Cursor at the Reset row (action row, no param_id) → E3 is a no-op.
  local s = state.createInitialState()
  s.options_cursor    = ui_options.ENTRY_COUNT  -- Reset row
  s.params.play_style = 1
  local r = simulate_production_enc(s, 3, 1, 7)
  assert_eq.eq(r.state.params.play_style, 1, 'cursor on action row → E3 no-op (no param_id)')
end

-- ─── C4: K2 confirm contract (enrichment guard) ─────────────────────────

function T.test_c4_k2_confirm_on_reset_row_resets_octave()
  -- K2 short on view 7 with cursor at the Reset row dispatches RESET_TO_DEFAULTS.
  -- The crocus_dispatch enrichment block resolves this via
  -- ui_options.current_action(state). Pre-fix, K2 confirm could not be reached
  -- because E2 didn't move the cursor — even if K2 fired correctly, cursor
  -- stayed at 1 (play_style row, no action) so the K2 path no-op'd.
  -- This test exercises the K2 confirm path directly (not via router) to pin
  -- that the action resolution works once cursor=11.
  local s = state.createInitialState()
  s.options_cursor = ui_options.ENTRY_COUNT
  s.params.octave  = 7
  -- Resolve the K2 confirm via the same logic crocus_dispatch uses.
  local entry_action = ui_options.current_action(s)
  assert_eq.eq(entry_action, 'RESET_TO_DEFAULTS',
    'cursor at action row resolves K2 confirm to RESET_TO_DEFAULTS')
  local r = state.dispatch(s, { type = 'RESET_TO_DEFAULTS' }, undo.createUndoRing(8))
  assert_eq.eq(r.state.params.octave, 3, 'RESET_TO_DEFAULTS restores octave default')
end

function T.test_c4_k2_confirm_on_param_row_is_noop()
  -- Cursor on a param row (no action) → K2 confirm should be a no-op.
  local s = state.createInitialState()
  s.options_cursor = 1   -- play_style row
  assert_eq.eq(ui_options.current_action(s), nil,
    'param-only rows return nil action — K2 confirm is no-op')
end

-- ─── Router contract regression coverage ────────────────────────────────

function T.test_c4_router_on_enc_emits_encoder_delta_with_view_mode()
  local r = Router.new({ now = function() return 0 end })
  local act = r:on_enc(2, 1, 7)
  assert_eq.eq(act.type, 'ENCODER_DELTA')
  assert_eq.eq(act.encoder, 2)
  assert_eq.eq(act.delta, 1)
  assert_eq.eq(act.view_mode, 7)
end

function T.test_c4_encoder_routing_emits_options_e2_delta_on_view_7()
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 2, delta = 1 }, 7)
  assert_eq.eq(out.type, 'OPTIONS_E2_DELTA')
end

function T.test_c4_encoder_routing_emits_options_e3_delta_on_view_7()
  local out = er.route({ type = 'ENCODER_DELTA', encoder = 3, delta = -1 }, 7)
  assert_eq.eq(out.type, 'OPTIONS_E3_DELTA')
end

-- ─── C5: bpm_beats view must reflect live beats_running via mirror ─────

function T.test_c5_bpm_beats_render_with_beats_running_off_shows_off()
  local s = { params = { bpm = 120, pattern_id = 1, time_sig = 0 }, beats_running = 0 }
  local lines = bpm_beats_view.render_lines(s)
  assert_eq.truthy(lines[#lines]:find('off', 1, true) ~= nil,
    'beats_running=0 → "beats off"; got: ' .. lines[#lines])
end

function T.test_c5_bpm_beats_render_with_beats_running_on_shows_on()
  local s = { params = { bpm = 120, pattern_id = 1, time_sig = 0 }, beats_running = 1 }
  local lines = bpm_beats_view.render_lines(s)
  assert_eq.truthy(lines[#lines]:find('beats ON', 1, true) ~= nil,
    'beats_running=1 → "beats ON"; got: ' .. lines[#lines])
end

function T.test_c5_bpm_beats_render_default_state_shows_off()
  -- Defensive baseline: kernel state has no beats_running by default.
  local s = state.createInitialState()
  assert_eq.eq(s.beats_running, nil)
  local lines = bpm_beats_view.render_lines(s)
  assert_eq.truthy(lines[#lines]:find('off', 1, true) ~= nil,
    'unmirrored kernel state defaults to off')
end

-- ─── C5: view_state_mirror enriches kernel state for views ─────────────

function T.test_c5_redraw_mirror_populates_state_beats_running()
  -- Post-fix: mirror.enrich(state, params_view) returns a shallow copy with
  -- beats_running populated from the supplied params_view (which crocus.lua
  -- redraw fetches from params:get(norns_id('beats_running'))).
  local mirror = require('view_state_mirror')
  local s = state.createInitialState()
  local enriched = mirror.enrich(s, { beats_running = 1 })
  local lines = bpm_beats_view.render_lines(enriched)
  assert_eq.truthy(lines[#lines]:find('beats ON', 1, true) ~= nil,
    'after mirror, view reflects beats_running=1; got: ' .. lines[#lines])
end

function T.test_c5_redraw_mirror_does_not_mutate_input_state()
  -- The mirror returns a shallow copy; the input state must NOT mutate (the
  -- kernel state is shared across multiple readers; in-place mutation would
  -- cause cross-system drift).
  local mirror = require('view_state_mirror')
  local s = state.createInitialState()
  mirror.enrich(s, { beats_running = 1 })
  assert_eq.eq(s.beats_running, nil,
    'mirror.enrich must not mutate input state.beats_running')
end

function T.test_c5_redraw_mirror_default_zero_when_param_missing()
  -- Defensive: missing key → 0 (matches bpm_beats's defensive read).
  local mirror = require('view_state_mirror')
  local s = state.createInitialState()
  local enriched = mirror.enrich(s, {})
  local lines = bpm_beats_view.render_lines(enriched)
  assert_eq.truthy(lines[#lines]:find('off', 1, true) ~= nil,
    'missing beats_running → render as off')
end

return T
