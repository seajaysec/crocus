-- scripts/crocus/lib/io/control_router.lua
-- Phase 14 (HW-01..03) original; CLEANUP-01 (2026-05-10) stripped K1
-- alt-modifier + K2 short-press infrastructure now that K1/K2 are
-- deprecated (Restructure proposal: K1 = norns default / unused, K2 short
-- = unused, K2-long sequencer path is dead). What remains:
--   * E1 alone → CYCLE_VIEW_MODE
--   * E2/E3 → ENCODER_DELTA passthrough (encoder_routing handles per-view binding)
--   * K3 press tracking for long-press detection
--   * K3-long → KEY_LONG_PRESS{key=3} (consumed by state.lua perf_lock toggle)
--
-- Phase 5 (K3+E3 = arp_rate) will reintroduce a hold-modifier semantic on
-- K3 for the E3 alt-path. Until then, K3 is tracking-only for the long
-- threshold + perf_lock fire.
--
-- Pure Lua. Zero norns globals. Wraps input.lua's pure-function helpers.
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local _src = debug.getinfo(1, 'S').source
local _dir = _src:match('^@(.*/)') or './'
if not package.path:find(_dir, 1, true) then
  package.path = _dir .. '?.lua;' .. package.path
end

local input = require('input')

local M = {}
M.__index = M

local DEFAULT_LONG_PRESS_MS = 500

--- Constructor.
-- @param opts table?
--   opts.now: function returning monotonic seconds (default test-counter at 0).
--   opts.long_press_ms: number (default 500). KEY_LONG_PRESS threshold in ms.
function M.new(opts)
  opts = opts or {}
  local now = opts.now
  if now == nil then
    local t = 0
    now = function() return t end
  end
  local self = {
    _now              = now,
    _long_press_ms    = opts.long_press_ms or DEFAULT_LONG_PRESS_MS,
    _key_press_at     = { [1] = nil, [2] = nil, [3] = nil },
    _long_press_fired = { [1] = false, [2] = false, [3] = false },
    -- Phase 5 (T5.4, 2026-05-11): per-key view_mode captured at press time
    -- so tick() can route long-press actions correctly even if the user
    -- changes screens during a hold. nil = key not pressed or no view info.
    _key_press_view   = { [1] = nil, [2] = nil, [3] = nil },
    -- Phase 5 (2026-05-10): K3+E3 → arp_rate. When E3 turns while K3 is
    -- held, we emit ENCODER_DELTA{alt=true} (encoder_routing maps that to
    -- SET_PARAM_DELTA{id='arp_rate'}) AND set this flag. tick() reads it
    -- to suppress the K3-long → perf_lock toggle so users can spin arp_rate
    -- past 500ms without flipping perf_lock unintentionally.
    _k3_alt_emitted   = false,
  }
  return setmetatable(self, M)
end

--- Translate enc(n, d, view_mode?). E1 alone → CYCLE_VIEW_MODE; E2/E3 →
--- ENCODER_DELTA. The optional 3rd arg `view_mode` is embedded in the
--- emitted action so encoder_routing.route can apply per-view overrides
--- (HW-04). Kept since Phase 6 diatonic hint view will rebind E3 → inversion.
function M:on_enc(n, d, view_mode)
  if n == 1 then
    -- E1 alone cycles views (norns default volume override; intentional).
    return { type = 'CYCLE_VIEW_MODE', delta = d }
  end
  -- Phase 5: K3+E3 → ENCODER_DELTA{alt=true}; encoder_routing maps that to
  -- SET_PARAM_DELTA{id='arp_rate'}. Marks _k3_alt_emitted so K3 release
  -- skips the long-press perf_lock fire.
  if n == 3 and self._key_press_at[3] ~= nil then
    self._k3_alt_emitted = true
    local act = { type = 'ENCODER_DELTA', encoder = 3, delta = d, alt = true }
    if view_mode ~= nil then act.view_mode = view_mode end
    return act
  end
  local act = input.encoderAction(n, d)
  if act and view_mode ~= nil then
    act.view_mode = view_mode
  end
  return act
end

-- Audit Item 12 (2026-05-11) — Design spec §5.3 per-screen K2 bindings.
-- K2-short toggles a 0/1 param on the dedicated views. The mapping is
-- registered here so the router stays the single source of truth for
-- view-mode-aware key dispatch. Other views fall through to the default
-- (K2-short = no-op).
--
-- Phase 4 wires what's wireable today: bass_enabled (Bass), key_mode (Key),
-- beats_running (BPM+Beats). Phase 5 (T5.4) adds K2-LONG dispatch (below)
-- and K3-LONG dispatch (below). Phase 6 (T6.4) adds K2_SHORT_ACTION_BY_VIEW
-- for views whose K2-short emits a non-toggle action (Hint → CYCLE_HINT_PAGE).
-- Remaining TODO:
--   * Perform (view=3) K2-short: secondary cycle (mode-dependent — Phase 7)
--   * Bass    (view=4) K3-long:  open bass nb-voice picker submenu (Phase 7)
local K2_SHORT_TOGGLE_BY_VIEW = {
  [4] = 'bass_enabled',     -- Bass screen
  [5] = 'key_mode',         -- Key screen (short toggles; long-press = Quick-Key — see K2_LONG_BY_VIEW)
  [6] = 'beats_running',    -- BPM+Beats screen
}

-- Phase 6 (P6 / T6.4, 2026-05-11): K2-short on the Hint view cycles the
-- hint page (1=triads, 2=7ths, 3=subs, 4=modal interchange) per spec §6.1.
-- This table is consulted AFTER K2_SHORT_TOGGLE_BY_VIEW — toggle views win
-- so a future overlap (none currently) defaults to the toggle semantic.
--
-- Phase 7 (P7 / T7.4, 2026-05-11): K2-short on Options view = confirm the
-- cursor-selected entry. Spec §5.3 "K2 confirms selection (where applicable)".
-- The router emits a generic OPTIONS_K2_CONFIRM; crocus_dispatch reads
-- ui_options.current_action(state) and resolves to RESET_TO_DEFAULTS when
-- the cursor is on the action row, or a no-op for value-only rows.
local K2_SHORT_ACTION_BY_VIEW = {
  [2] = 'CYCLE_HINT_PAGE',       -- Hint screen
  [7] = 'OPTIONS_K2_CONFIRM',    -- Options screen
}

-- Phase 5 (P5 / T5.4, 2026-05-11): K2-LONG dispatch per spec §5.3 + §7.1.
-- Maps view_mode → action type string. Currently only ENTER_QUICK_KEY is
-- wired (state.lua reducer consumes it).
--   * view 0 (Home/chord): ENTER_QUICK_KEY — spec §7.1 "K2-long on Home/Key"
--   * view 1 (chord_keyboard / future Home): ENTER_QUICK_KEY — Home equivalent
--   * view 2 (Hint): ENTER_QUICK_KEY — spec §6.1 "K2 long enters Quick-Key Select"
--   * view 5 (Key): ENTER_QUICK_KEY — spec §5.3 Key screen
-- Other views (3=Perform, 4=Bass, 6=BPM+Beats, 7=Options): no K2-long binding
-- per spec §5.3 — router returns nil and the long-press is a no-op.
local K2_LONG_BY_VIEW = {
  [0] = 'ENTER_QUICK_KEY',
  [1] = 'ENTER_QUICK_KEY',
  [2] = 'ENTER_QUICK_KEY',
  [5] = 'ENTER_QUICK_KEY',
}

-- Phase 5 (P5 / T5.4, 2026-05-11): K3-LONG view-mode-aware override per
-- spec §5.3. Default K3-long → perf_lock toggle (kernel KEY_LONG_PRESS{key=3})
-- is preserved for any view NOT in this table — that's "K3 long: perf_lock
-- (consistent across screens)" from spec §5.3.
--   * view 6 (BPM+Beats): CYCLE_TIME_SIG — spec §5.3 "cycle time_sig"
-- Phase 6 will add Bass K3-long → nb-voice picker (handled in script layer
-- since nb-voice cycling lives outside the kernel).
local K3_LONG_BY_VIEW = {
  [6] = 'CYCLE_TIME_SIG',
}

--- Translate key(n, z, view_mode?). Tracks press timestamps for K2 + K3
--- long-press detection. K1 has no long-press consumer. K2-short emits
--- TOGGLE_PARAM on dedicated views per spec §5.3; K2-long emits
--- ENTER_QUICK_KEY on Home/Key/Hint views per spec §7.1 + §5.3 + §6.1.
--- Returns nil for K2 + K3 press/release events that need long-press
--- detection — long-press fires from tick() on threshold cross.
function M:on_key(n, z, view_mode)
  if z == 1 then
    self._key_press_at[n] = self._now()
    self._long_press_fired[n] = false
    -- Phase 5 (T5.4): capture the view_mode at PRESS time so tick() can
    -- dispatch the right long-press action even if the user (somehow)
    -- cycles screens during the hold. The press's intent was set at
    -- press-down, not at threshold cross.
    self._key_press_view[n] = view_mode
    if n == 3 then self._k3_alt_emitted = false end   -- Phase 5: reset per K3 down
    return nil
  end
  -- Key up.
  local press_at = self._key_press_at[n]
  self._key_press_at[n] = nil
  self._key_press_view[n] = nil

  -- Audit Item 12 (2026-05-11): K2-short on dedicated views toggles a param.
  -- Phase 5 (T5.4): if K2-long has already fired (via tick), the release is
  -- the tail of a long-press — suppress short emission so users don't get
  -- a TOGGLE_PARAM bonus on top of the ENTER_QUICK_KEY they intended.
  if n == 2 and z == 0 and press_at ~= nil then
    if self._long_press_fired[2] then return nil end   -- ignore short release after long fire
    local id = K2_SHORT_TOGGLE_BY_VIEW[view_mode]
    if id ~= nil then
      return { type = 'TOGGLE_PARAM', id = id }
    end
    -- Phase 6 (P6 / T6.4): non-toggle K2-short actions (e.g. Hint page cycle).
    local atype = K2_SHORT_ACTION_BY_VIEW[view_mode]
    if atype ~= nil then
      return { type = atype }
    end
  end
  -- K1, K3, and K2 on non-dedicated views: no short-press action.
  return nil
end

--- Test/diagnostic helper used by the _crocus_test.inject_tick remote-test
--- hook in crocus.lua. Replaces the injected clock with a constant returning t.
--- Production code uses `now = util.time` (continuous wall clock) and never
--- calls this. Hardware-test scenarios use it to drive long-press detection
--- without real-time waiting.
function M:_test_set_now(t)
  self._now = function() return t end
end

--- Polling tick. Called from a 50ms metro in crocus.lua. Reads the
--- injected clock, compares against _key_press_at, fires long-press actions
--- once per threshold cross.
---
--- K2 long-press (Phase 5 / T5.4): view-aware via K2_LONG_BY_VIEW. Currently
---   only ENTER_QUICK_KEY is mapped (views 0, 1, 2, 5).
--- K3 long-press: view-aware via K3_LONG_BY_VIEW (view 6 → CYCLE_TIME_SIG)
---   with default fall-through to KEY_LONG_PRESS{key=3} (which the reducer
---   maps to perf_lock toggle — spec §5.3 "K3 long: perf_lock (consistent
---   across screens)").
--- K3+E3 arp_rate suppresses ONLY the default KEY_LONG_PRESS path so users
---   can spin arp past 500ms without flipping perf_lock. View-mode overrides
---   still fire (a user holding K3 on BPM+Beats AND spinning E3 is ambiguous
---   intent, but the spec's explicit binding takes precedence).
--- Returns a list of zero-or-more action tables.
function M:tick(now_s)
  if now_s == nil then now_s = self._now() end
  local actions = {}
  local threshold_s = self._long_press_ms / 1000

  -- K2: long-press → view-mode-aware dispatch (Phase 5 / T5.4).
  local k2_press_at = self._key_press_at[2]
  if k2_press_at and not self._long_press_fired[2] then
    if (now_s - k2_press_at) >= threshold_s then
      self._long_press_fired[2] = true
      local vm = self._key_press_view[2]
      local atype = K2_LONG_BY_VIEW[vm]
      if atype ~= nil then
        -- Include the press timestamp so reducers that need a clock
        -- reference (e.g. ENTER_QUICK_KEY records entered_at for timeout
        -- comparison) get a consistent value from the router's injected
        -- clock — mirrors how _test_set_now drives deterministic tests.
        actions[#actions + 1] = { type = atype, now = now_s }
      end
      -- view not in K2_LONG_BY_VIEW → no-op (no action emitted; threshold
      -- still marked fired so the matching release suppresses short emit).
    end
  end

  -- K3: long-press → view-mode-aware override or default perf_lock.
  local k3_press_at = self._key_press_at[3]
  if k3_press_at and not self._long_press_fired[3] then
    if (now_s - k3_press_at) >= threshold_s then
      self._long_press_fired[3] = true
      local vm = self._key_press_view[3]
      local override = K3_LONG_BY_VIEW[vm]
      if override ~= nil then
        -- View-mode-aware override (e.g. BPM+Beats → CYCLE_TIME_SIG).
        actions[#actions + 1] = { type = override }
      elseif not self._k3_alt_emitted then
        -- Default behavior preserved: K3-long toggles perf_lock via reducer.
        actions[#actions + 1] = { type = 'KEY_LONG_PRESS', key = 3 }
      end
    end
  end
  return actions
end

return M
