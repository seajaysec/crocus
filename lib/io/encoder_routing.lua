-- scripts/crocus/lib/io/encoder_routing.lua
-- Phase 14, plan 14-04 — HW-04 implementation.
--
-- Per-view E2/E3 binding rules.
--
-- Refocus 2026-05-08: 3 views (chord=0, chord_keyboard=1, hint=2). Default
-- routing E2 = voicing_dial, E3 = octave (was bass_dial).
--
-- Phase 6 (P6 / T6.2, 2026-05-11): view inventory reordered per spec §5.1.
-- The standalone `chord` view (was index 0) is DROPPED. Home is now
-- chord_keyboard at index 0. Geek Out (index 1) and Options (index 7) are
-- new. Default routing (E2=voicing_dial, E3=octave) still applies to Home;
-- per-view overrides cover slots 1, 3, 4, 5, 6, 7.
--
-- Pure Lua. NO norns globals (no engine/screen/grid/params/clock/metro/util/
-- norns module access). Pure data + pure function — safe to require from any
-- layer without side effects.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local M = {}

-- Refocus 2026-05-08: defaults are E2 = voicing_dial, E3 = octave.
local DEFAULT_E2_PARAM = 'voicing_dial'
local DEFAULT_E3_PARAM = 'octave'

-- Sentinel: per-view encoder override marked "inactive" — E2 and/or E3 emit
-- NO action on this view. Distinct from "entry absent" (use defaults) and
-- from "entry has named param" (route to it). Used by the Geek Out view
-- (spec §5.3: "Read-only; E2/E3 inactive") and by Options (E2/E3 route via
-- a custom OPTIONS_* action — see route() below).
local INACTIVE = {}
M.INACTIVE = INACTIVE   -- exposed for tests

-- Phase 6 (P6 / T6.2, 2026-05-11): full 8-view E1 cycle.
--   Phase 3 (P3 / T3.4): Bass screen at view_mode=4.
--     E2 → bass_mode (0..3 cycle via clamped delta)
--     E3 → bass_dial (-2..+2 octave offset)
--   Phase 4 (P4 / T4.7): Perform screen at view_mode=3.
--     E2 → perf_mode (0..5 cycle via clamped delta)
--     E3 → mode-dependent (see PERFORM_E3_BY_MODE below).
--   Phase 5 (P5 / T5.6): Key screen at view_mode=5.
--     E2 → key_quality (0..1 binary; modal-scales refactor 2026-05-11 —
--       was `scale` enum 0..10 pre-refactor. scale_mode lives in Options.)
--     E3 → transpose (-12..+12 semitones)
--   Phase 5 (P5 / T5.7): BPM+Beats screen at view_mode=6.
--     E2 → bpm (40..240)
--     E3 → pattern_id (1..8 drum patterns from beats roster)
--   Phase 6 (P6 / T6.3): Geek Out screen at view_mode=1. Read-only; E2/E3 inactive.
--   Phase 6 (P6 / T6.7): Options screen at view_mode=7. Custom cursor dispatch
--     (E2 scrolls cursor; E3 adjusts selected entry's value).
local OVERRIDES = {
  [1] = { e2 = INACTIVE, e3 = INACTIVE },  -- Geek Out: read-only per spec §5.3
  [3] = { e2 = 'perf_mode',  e3 = nil },   -- Perform: E3 is mode-dependent (handled inline)
  [4] = { e2 = 'bass_mode',  e3 = 'bass_dial' },
  [5] = { e2 = 'key_quality', e3 = 'transpose' },
  [6] = { e2 = 'bpm',        e3 = 'pattern_id' },
  -- Options uses a custom dispatch path (OPTIONS_E2_DELTA / OPTIONS_E3_DELTA)
  -- because E2 moves a cursor and E3 edits the selected entry's value. Marked
  -- here so the per-view lookup doesn't fall through to defaults.
  [7] = { e2 = INACTIVE, e3 = INACTIVE },
}

-- Audit Item 16 (2026-05-11) — Design spec §5.3 lists per-mode E3 bindings
-- on the Perform screen. Replaces the previous single-mapping
-- 'strum_speed' which violated the spec. mode 0 (off) returns nil → E3
-- is a no-op on the Perform screen when no performance is active.
--
-- S3 (crocus-spec-alignment.md, 2026-05-11): the perf_mode enum REORDERED with
-- STRUM_2OCT (=2) and ARP_2OCT (=5) inserted after their base modes. The 2-Oct
-- variants share the same control surface as their base mode (no new dedicated
-- parameter needed — the doubled-octave behavior is purely note-pool expansion
-- inside the planner). Indices below now match the new enum order.
local PERFORM_E3_BY_MODE = {
  [0] = nil,                -- off: no-op
  [1] = 'strum_speed',      -- strum
  [2] = 'strum_speed',      -- strum 2oct (S3: same control as strum)
  [3] = 'slop_amount',      -- slop
  [4] = 'arp_rate',         -- arp
  [5] = 'arp_rate',         -- arp 2oct (S3: same control as arp)
  [6] = 'strum_speed',      -- harp (reused per spec §5.3)
  [7] = 'pattern_id_perf',  -- pattern
}

--- Translate ENCODER_DELTA into SET_PARAM_DELTA via the per-view binding rules.
--
-- @param action       table  { type='ENCODER_DELTA', encoder=n, delta=d, alt=bool? }
-- @param view_mode    int    0..2 (or any int; out-of-range falls back to default)
-- @param state_params table? state.params snapshot (Audit Item 16, 2026-05-11).
--                           Required when view_mode=3 (Perform) for mode-dependent
--                           E3 routing; ignored for other views.
-- @return table   { type='SET_PARAM_DELTA', id='<param>', delta=<d> }  for E2/E3 with no alt
--                 OR the original action unchanged when:
--                   - action is nil
--                   - action.type is not ENCODER_DELTA
--                   - action.alt is truthy (alt-mode encoders bypass routing)
--                   - action.encoder is not 2 or 3 (E1 or invalid)
--                   - Perform E3 with perf_mode = 0 (off) — E3 is a no-op
function M.route(action, view_mode, state_params)
  if action == nil or action.type ~= 'ENCODER_DELTA' then return action end
  -- Phase 5 (2026-05-10): K3+E3 → SET_PARAM_DELTA{id='arp_rate'}.
  -- ENCODER_DELTA{encoder=3, alt=true} comes from control_router when K3
  -- is held during E3 rotation (replaces the deprecated K1+E1 path).
  if action.encoder == 3 and action.alt then
    return { type = 'SET_PARAM_DELTA', id = 'arp_rate', delta = action.delta }
  end
  -- Other alt-flagged paths bypass per-view routing (no consumer yet).
  if action.alt then return action end
  if action.encoder ~= 2 and action.encoder ~= 3 then return action end

  -- Phase 6 (P6 / T6.7, 2026-05-11): Options screen custom dispatch — E2
  -- scrolls cursor, E3 adjusts selected entry's value. Emit dedicated
  -- action types so the kernel reducer can branch on the cursor.
  if view_mode == 7 then
    if action.encoder == 2 then
      return { type = 'OPTIONS_E2_DELTA', delta = action.delta }
    else  -- encoder == 3
      return { type = 'OPTIONS_E3_DELTA', delta = action.delta }
    end
  end

  -- Audit Item 16 (2026-05-11): Perform screen E3 is per-perf_mode (spec §5.3).
  -- Routed here BEFORE the generic override lookup so the mode-dependent
  -- mapping takes precedence over the OVERRIDES[3].e3 (which is intentionally
  -- left nil to signal "consult PERFORM_E3_BY_MODE").
  if view_mode == 3 and action.encoder == 3 then
    local pm = (state_params and state_params.perf_mode) or 0
    local id = PERFORM_E3_BY_MODE[pm]
    if id then
      return { type = 'SET_PARAM_DELTA', id = id, delta = action.delta }
    end
    -- mode 0 (off) or out-of-range — no-op. Return action unchanged so the
    -- dispatcher's ENCODER_DELTA branch falls through without state change.
    return action
  end

  local override = OVERRIDES[view_mode]
  local bind
  if action.encoder == 2 then
    bind = override and override.e2
  else   -- encoder == 3
    bind = override and override.e3
  end

  -- INACTIVE sentinel: view explicitly disables this encoder. Return the
  -- ENCODER_DELTA action unchanged — the state reducer's ENCODER_DELTA
  -- branch routes via this function and returns state unchanged when the
  -- routed action isn't SET_PARAM_DELTA, so this is a clean no-op.
  if bind == INACTIVE then return action end

  -- No entry / nil-named binding → use the default param for this encoder.
  if bind == nil then
    bind = (action.encoder == 2) and DEFAULT_E2_PARAM or DEFAULT_E3_PARAM
  end

  -- SET_PARAM_DELTA is a NEW intermediate action subtype. The dispatch
  -- handler in state.lua's ENCODER_DELTA branch interprets it: applies
  -- `delta` to the current value of `id`, clamps to spec range, and
  -- conditionally recomputes the chord (preserving v1 conditional-recompute
  -- semantics — see Issue #1 fix in 14-04-PLAN.md).
  return { type = 'SET_PARAM_DELTA', id = bind, delta = action.delta }
end

--- Diagnostic: returns the active param binding for (encoder, view_mode).
-- Used by tests + future debug HUD overlays. Returns nil for E1 or invalid
-- encoders (E1 is not routed by encoder_routing — K1+E1 emits CYCLE_VIEW_MODE
-- via control_router, which is its own action type and never reaches here).
--
-- Audit Item 16 (2026-05-11): when querying E3 on the Perform view (view_mode=3),
-- pass `perf_mode` as the optional 3rd arg for mode-dependent disambiguation.
-- Without it, returns nil (matches the spec §5.3 "off → nothing" entry).
function M.binding(encoder, view_mode, perf_mode)
  if encoder ~= 2 and encoder ~= 3 then return nil end
  if encoder == 3 and view_mode == 3 then
    return PERFORM_E3_BY_MODE[perf_mode or 0]
  end
  local override = OVERRIDES[view_mode]
  local bind = (encoder == 2) and (override and override.e2)
                              or (override and override.e3)
  -- INACTIVE → return nil (no binding). This matches spec §5.3 "Read-only;
  -- E2/E3 inactive" for Geek Out and the custom dispatch on Options.
  if bind == INACTIVE then return nil end
  if bind ~= nil then return bind end
  -- No override / nil binding → use defaults.
  return (encoder == 2) and DEFAULT_E2_PARAM or DEFAULT_E3_PARAM
end

--- Internal accessor for tests asserting the OVERRIDES table size.
-- Non-empty as of Phase 3 (Bass screen at index 4); other views grow it in P4–P8.
function M._overrides_count()
  local n = 0
  for _ in pairs(OVERRIDES) do n = n + 1 end
  return n
end

return M
