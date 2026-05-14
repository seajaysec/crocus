-- scripts/crocus/test/control_router_test.lua
-- Audit Item 12 (2026-05-11) — Design spec §5.3 per-screen K2 bindings.
-- Tests that K2-short emits TOGGLE_PARAM with the correct id per view_mode.
-- Currently dormant for the user (view_mode capped at 2 in Phase 4); will
-- become live when Phase 6 widens view_mode.max.

local assert_eq = require('assert_eq')
local Router = require('control_router')

local T = {}

-- Helper: build a router with an injectable clock for deterministic timing.
local function new_router()
  local t = 0
  local r = Router.new({
    now = function() return t end,
    long_press_ms = 500,
  })
  return r, function(new_t) t = new_t end
end

-- ─── K2-short emits TOGGLE_PARAM on dedicated views ──────────────────

function T.test_k2_short_on_bass_view_emits_toggle_bass_enabled()
  local r = new_router()
  -- Press K2 at view_mode=4 (Bass).
  assert_eq.eq(r:on_key(2, 1, 4), nil, 'K2 down should return nil')
  -- Release K2 — should emit TOGGLE_PARAM{id='bass_enabled'}.
  local out = r:on_key(2, 0, 4)
  assert_eq.truthy(out ~= nil, 'K2 up on Bass view should emit an action')
  assert_eq.eq(out.type, 'TOGGLE_PARAM')
  assert_eq.eq(out.id, 'bass_enabled')
end

function T.test_k2_short_on_key_view_emits_toggle_key_mode()
  local r = new_router()
  r:on_key(2, 1, 5)  -- press
  local out = r:on_key(2, 0, 5)  -- release
  assert_eq.eq(out.type, 'TOGGLE_PARAM')
  assert_eq.eq(out.id, 'key_mode')
end

function T.test_k2_short_on_beats_view_emits_toggle_beats_running()
  local r = new_router()
  r:on_key(2, 1, 6)
  local out = r:on_key(2, 0, 6)
  assert_eq.eq(out.type, 'TOGGLE_PARAM')
  assert_eq.eq(out.id, 'beats_running')
end

-- ─── K2-short on non-dedicated views falls through ───────────────────

function T.test_k2_short_on_chord_view_returns_nil()
  local r = new_router()
  r:on_key(2, 1, 0)   -- view_mode=0 (chord, no K2 binding)
  local out = r:on_key(2, 0, 0)
  assert_eq.eq(out, nil, 'K2 on chord view should be a no-op')
end

function T.test_k2_short_on_hint_view_emits_cycle_hint_page()
  -- Phase 6 (P6 / T6.4): spec §6.1 — K2-short on the Hint view cycles
  -- pages (triads/7ths/subs/modal interchange). Router emits CYCLE_HINT_PAGE.
  -- (Pre-Phase-6 this was a no-op because crocus.lua intercepted Hint K2
  -- presses for the hint-play trigger; that path is gone — hint trigger
  -- now uses K3 only, and K2 short = page cycle per spec.)
  local r = new_router()
  r:on_key(2, 1, 2)
  local out = r:on_key(2, 0, 2)
  assert_eq.truthy(out ~= nil, 'K2-short on Hint should emit an action')
  assert_eq.eq(out.type, 'CYCLE_HINT_PAGE')
end

function T.test_k2_short_on_perform_view_returns_nil_until_phase5()
  -- Phase 4: Perform K2-short is intentionally unwired (TODO in router).
  -- Phase 5/6 will wire a secondary cycle (e.g. arp_mode under perf_mode=arp).
  local r = new_router()
  r:on_key(2, 1, 3)
  local out = r:on_key(2, 0, 3)
  assert_eq.eq(out, nil)
end

function T.test_k2_short_on_options_view_emits_options_k2_confirm()
  -- Phase 7 (P7 / T7.4, 2026-05-11): K2-short on Options view emits the
  -- generic OPTIONS_K2_CONFIRM action. The dispatch layer (crocus.lua)
  -- resolves it to RESET_TO_DEFAULTS when the cursor is on the action row
  -- (or no-op otherwise) using ui_options.current_action(state).
  local r = new_router()
  r:on_key(2, 1, 7)
  local out = r:on_key(2, 0, 7)
  assert_eq.truthy(out ~= nil, 'K2-short on Options should emit an action')
  assert_eq.eq(out.type, 'OPTIONS_K2_CONFIRM')
end

-- ─── TOGGLE_PARAM reducer (kernel side) ───────────────────────────────

function T.test_reducer_toggle_param_flips_kernel_value()
  -- Confirm the TOGGLE_PARAM reducer toggles state.params.<id> for a kernel-
  -- registered param. This is the path that fires when no norns-side hook
  -- exists; crocus.lua intercepts norns-registered params separately.
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  s.params.bass_enabled = 1
  local r = state.dispatch(s, { type = 'TOGGLE_PARAM', id = 'bass_enabled' },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.params.bass_enabled, 0, '1 → 0')

  local r2 = state.dispatch(r.state, { type = 'TOGGLE_PARAM', id = 'bass_enabled' },
    r.undoRing)
  assert_eq.eq(r2.state.params.bass_enabled, 1, '0 → 1')
end

function T.test_reducer_toggle_param_unknown_id_noop()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local before = s.params.bass_enabled
  local r = state.dispatch(s, { type = 'TOGGLE_PARAM', id = 'no_such_param' },
    undo.createUndoRing(32))
  -- bass_enabled untouched.
  assert_eq.eq(r.state.params.bass_enabled, before)
end

-- ─── K3 long-press still fires (regression check) ────────────────────

function T.test_k3_long_press_still_fires()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 0)  -- press K3 at t=0
  set_t(0.6)         -- 600ms later (past 500ms threshold)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1, 'K3 long-press should fire once at threshold')
  assert_eq.eq(actions[1].type, 'KEY_LONG_PRESS')
  assert_eq.eq(actions[1].key, 3)
end

-- ─── Phase 5 (T5.4): K2-long view-mode-aware → ENTER_QUICK_KEY ─────────
--
-- Spec §5.3 Key screen: "K2 long: enter Quick-Key Select mode"
-- Spec §7.1: "Quick-Key Select — K2-long on Home/Key screens"
-- Spec §6.1 Hint screen: "K2 long enters Quick-Key Select"
--
-- The router emits ENTER_QUICK_KEY for the views where the spec wires K2-long
-- → Quick-Key (views 0, 1, 2, 5). Other views (3=Perform, 4=Bass, 6=BPM+Beats,
-- 7=Options) currently get no K2-long binding — spec §5.3 lists nothing for
-- those screens, so router returns nil and the long-press is a no-op.

function T.test_k2_long_on_home_view_emits_enter_quick_key()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 0)   -- press K2 at view_mode=0 (Home/chord)
  set_t(0.6)          -- past long-press threshold
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1, 'K2 long-press on Home should fire once')
  assert_eq.eq(actions[1].type, 'ENTER_QUICK_KEY')
end

function T.test_k2_long_on_chord_keyboard_view_emits_enter_quick_key()
  -- view_mode=1 = chord_keyboard (the eventual Home post-Phase 6).
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 1)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1)
  assert_eq.eq(actions[1].type, 'ENTER_QUICK_KEY')
end

function T.test_k2_long_on_hint_view_emits_enter_quick_key()
  -- Spec §6.1: "K2 long enters Quick-Key Select"
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 2)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1)
  assert_eq.eq(actions[1].type, 'ENTER_QUICK_KEY')
end

function T.test_k2_long_on_key_view_emits_enter_quick_key()
  -- Spec §5.3 Key screen: "K2 long: enter Quick-Key Select mode"
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 5)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1)
  assert_eq.eq(actions[1].type, 'ENTER_QUICK_KEY')
end

function T.test_k2_long_on_bass_view_is_noop()
  -- Spec §5.3 Bass screen: K3-long opens nb-voice picker; no K2-long binding.
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 4)
  set_t(0.6)
  local actions = r:tick(0.6)
  -- Filter out any KEY_LONG_PRESS for K3 (none here — K2 only).
  local k2_actions = {}
  for _, a in ipairs(actions) do
    if a.type == 'ENTER_QUICK_KEY' or (a.type == 'KEY_LONG_PRESS' and a.key == 2) then
      k2_actions[#k2_actions + 1] = a
    end
  end
  assert_eq.eq(#k2_actions, 0, 'K2-long on Bass should be no-op')
end

function T.test_k2_long_on_perform_view_is_noop()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 3)
  set_t(0.6)
  local actions = r:tick(0.6)
  local k2_actions = {}
  for _, a in ipairs(actions) do
    if a.type == 'ENTER_QUICK_KEY' or (a.type == 'KEY_LONG_PRESS' and a.key == 2) then
      k2_actions[#k2_actions + 1] = a
    end
  end
  assert_eq.eq(#k2_actions, 0, 'K2-long on Perform should be no-op')
end

function T.test_k2_long_on_bpm_view_is_noop()
  -- Spec §5.3 BPM+Beats: K3-long cycles time_sig; no K2-long binding.
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 6)
  set_t(0.6)
  local actions = r:tick(0.6)
  local k2_actions = {}
  for _, a in ipairs(actions) do
    if a.type == 'ENTER_QUICK_KEY' or (a.type == 'KEY_LONG_PRESS' and a.key == 2) then
      k2_actions[#k2_actions + 1] = a
    end
  end
  assert_eq.eq(#k2_actions, 0)
end

function T.test_k2_short_after_long_press_suppressed()
  -- If K2-long has fired, the subsequent K2 release should NOT emit
  -- TOGGLE_PARAM (regression on the Bass/Key/BPM views which have K2-short).
  local r, set_t = new_router()
  set_t(0)
  r:on_key(2, 1, 5)   -- press K2 at view=5 (Key)
  set_t(0.6)
  local long_actions = r:tick(0.6)
  assert_eq.eq(#long_actions, 1)
  -- Now release.
  local short_out = r:on_key(2, 0, 5)
  assert_eq.eq(short_out, nil, 'short release after long-fire should be suppressed')
end

-- ─── Phase 5 (T5.4): K3-long view-mode-aware → CYCLE_TIME_SIG ──────────
--
-- Spec §5.3 BPM+Beats: "K3 long: cycle time_sig (4/4 → 3/4 → 6/8)"
-- Spec §5.3 (all other dedicated screens): "K3 long: perf_lock" — preserved.

function T.test_k3_long_on_bpm_view_emits_cycle_time_sig()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 6)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1)
  assert_eq.eq(actions[1].type, 'CYCLE_TIME_SIG')
end

function T.test_k3_long_on_home_view_preserves_perf_lock()
  -- Default behavior across all non-BPM views: K3-long emits
  -- KEY_LONG_PRESS{key=3} which the reducer maps to perf_lock toggle.
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 0)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(#actions, 1)
  assert_eq.eq(actions[1].type, 'KEY_LONG_PRESS')
  assert_eq.eq(actions[1].key, 3)
end

function T.test_k3_long_on_bass_view_preserves_perf_lock()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 4)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(actions[1].type, 'KEY_LONG_PRESS')
  assert_eq.eq(actions[1].key, 3)
end

function T.test_k3_long_on_key_view_preserves_perf_lock()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 5)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(actions[1].type, 'KEY_LONG_PRESS')
  assert_eq.eq(actions[1].key, 3)
end

function T.test_k3_long_on_perform_view_preserves_perf_lock()
  local r, set_t = new_router()
  set_t(0)
  r:on_key(3, 1, 3)
  set_t(0.6)
  local actions = r:tick(0.6)
  assert_eq.eq(actions[1].type, 'KEY_LONG_PRESS')
end

-- ─── ENTER_QUICK_KEY reducer wiring (state.lua side) ─────────────────

function T.test_reducer_enter_quick_key_sets_active()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  local r = state.dispatch(s, { type = 'ENTER_QUICK_KEY', now = 0 },
    undo.createUndoRing(32))
  assert_eq.eq(r.state.quick_key.active, true)
end

function T.test_reducer_cycle_time_sig_wraps()
  local state = require('state')
  local undo = require('undo')
  local s = state.createInitialState()
  -- Default time_sig=0 (4/4).
  assert_eq.eq(s.params.time_sig, 0)
  local r = state.dispatch(s, { type = 'CYCLE_TIME_SIG' }, undo.createUndoRing(32))
  assert_eq.eq(r.state.params.time_sig, 1, '0 → 1 (3/4)')
  local r2 = state.dispatch(r.state, { type = 'CYCLE_TIME_SIG' }, r.undoRing)
  assert_eq.eq(r2.state.params.time_sig, 2, '1 → 2 (6/8)')
  local r3 = state.dispatch(r2.state, { type = 'CYCLE_TIME_SIG' }, r2.undoRing)
  assert_eq.eq(r3.state.params.time_sig, 0, '2 → 0 (wrap)')
end

return T
