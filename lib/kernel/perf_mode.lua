-- scripts/crocus/lib/kernel/perf_mode.lua
-- Pure-function performance-mode planner: planEvents(notes, mode_id,
-- params, rand_seed) -> event[]. Kernel is the SOLE source of truth for
-- timing/velocity/order; lib/perf/dispatcher owns clock.run + clock.sleep.
-- Lua 5.3 (norns matron); not 5.1-safe due to bitwise ops in seeded_rng.
--
-- Mode set (S3 alignment 2026-05-11 — 8 entries):
--   * OFF (0)        — planEvents returns {}.
--   * STRUM (1)      — N-event cascade low→high; t_offset = (i-1) * strum_speed/1000.
--   * STRUM_2OCT (2) — 2N-event cascade; pool doubled across two octaves.
--   * SLOP (3)       — N events; midi UNCHANGED (PERF-05); spec §9.4 base+jitter.
--   * ARP (4)        — one event per call (dispatcher's on_tick re-invokes per tick).
--   * ARP_2OCT (5)   — same one-step shape; pool doubled across two octaves.
--   * HARP (6)       — 4N-event cascade across 4 octaves (notes_harp expansion).
--   * PATTERN (7)    — one event per tick walked through chord_tone source.

-- Phase 4 (P4 / T4.3, 2026-05-11): the PATTERN branch requires the beats
-- step engine at lib/beats/patterns.lua for the `chord_tone` source. On
-- norns, lib/kernel/init.lua only prepends lib/kernel/ to package.path —
-- lib/beats/ is unreachable by short require name unless we add it ourselves.
-- Mirrors the self-bootstrap pattern in lib/kernel/state.lua (which adds
-- lib/io/) and lib/io/control_router.lua.
local _pm_src = debug.getinfo(1, 'S').source
local _pm_dir = _pm_src:match('^@(.*/)') or './'
local _beats_dir = _pm_dir:gsub('/kernel/$', '/beats/'):gsub('\\kernel\\$', '\\beats\\')
if not package.path:find(_beats_dir, 1, true) then
  package.path = _beats_dir .. '?.lua;' .. package.path
end

local M = {}

-- ─── Mode-id enum ───────────────────────────────────────────────────────
-- Phase 4 (P4 / T4.3, 2026-05-11): orchid-alignment Pattern restored at index 5.
-- S3 alignment (2026-05-11, crocus-spec-alignment.md §S3): added STRUM_2OCT
-- and ARP_2OCT to bring the perf-mode roster to 8 entries (matches the Orchid
-- manual's 7 modes; OFF is crocus's local 'no perf' state). Each 2-Oct variant
-- slots immediately AFTER its base mode so the perf_mode_minus/plus cycle order
-- on the grid is musically intuitive (Strum → Strum 2oct → Slop → Arp → Arp 2oct →
-- Harp → Pattern). This REORDERS the indices: SLOP shifts 2→3, ARP 3→4, HARP
-- 4→6, PATTERN 5→7 — handled via schema_version bump (see migrate.lua v6
-- gate). Existing v5 PSETs hard-reset to v6 defaults; perf_mode resets to OFF
-- (musically benign).
M.PERF_MODES = {
  OFF = 0, STRUM = 1, STRUM_2OCT = 2, SLOP = 3,
  ARP = 4, ARP_2OCT = 5, HARP = 6, PATTERN = 7,
}

-- ─── Quantization (Tier A, 2026-05-13; spec §17 + §4.3) ─────────────────
-- Snap per-note delays in Strum / Slop / Harp to a grid implied by the
-- active BPM. Pattern and Arp are NOT quantized because they're already
-- BPM-locked to a discrete step rate.
--
-- Index → division label. Index = params.quantization.
M.QUANTIZATION_LABELS = { 'none', '1/32', '1/16', '1/8', '1/4', '1/16t', '1/8t' }

-- Internal: grid-second size per index. Computed against a beat (quarter
-- note) of `beat_sec = 60/bpm`. Triplet variants divide the straight-note
-- grid by 1.5 (spec §4.3 snap_to_grid).
local function quantization_grid_sec(index, bpm)
  if index == nil or index <= 0 then return nil end
  if bpm == nil or bpm <= 0 then return nil end
  local beat_sec = 60.0 / bpm
  -- denominator + triplet flag table; matches QUANTIZATION_LABELS order.
  -- index 1=1/32, 2=1/16, 3=1/8, 4=1/4, 5=1/16t, 6=1/8t
  local denoms = { 32, 16, 8, 4, 16, 8 }
  local triplets = { false, false, false, false, true, true }
  local d = denoms[index]
  if d == nil then return nil end
  local grid = beat_sec * (4.0 / d)
  if triplets[index] then grid = grid / 1.5 end
  return grid
end

-- M.quantize_delay(t_offset_sec, division_index, bpm)
-- Returns t snapped to the grid; pass-through when division is 0 (none),
-- bpm missing, or non-positive. Pure function; safe to call from any
-- planEvents branch.
function M.quantize_delay(t_offset_sec, division_index, bpm)
  if t_offset_sec == nil then return 0 end
  if t_offset_sec <= 0 then return t_offset_sec end
  local grid = quantization_grid_sec(division_index, bpm)
  if grid == nil or grid <= 0 then return t_offset_sec end
  local k = math.floor((t_offset_sec / grid) + 0.5)
  return k * grid
end

-- ─── seeded_rng (xorshift32) — Pitfall B ────────────────────────────────
--
-- 5.3+ ONLY (uses bitwise ops). Mask after each shift for uint32 coercion.
-- seed=0 falls back to seed=1 (xorshift32 zero-state guard). Returns a
-- stateful closure; each call returns a float in [0, 1).
function M.seeded_rng(seed)
  local s = (seed or 1) & 0xFFFFFFFF
  if s == 0 then s = 1 end
  return function()
    s = s ~ ((s << 13) & 0xFFFFFFFF)
    s = s & 0xFFFFFFFF
    s = s ~ (s >> 17)
    s = s ~ ((s << 5) & 0xFFFFFFFF)
    s = s & 0xFFFFFFFF
    return s / 4294967296
  end
end

-- Modes: 0=up, 1=down, 2=updown, 3=random.
-- Phase 15: math.random -> injected rng (Pitfall B / Pattern-Mapper Risk #1).
-- If `rng` is nil, falls back to math.random — kept for tests that don't
-- care about determinism. Production planEvents always supplies a rng when
-- rand_seed is set.
function M.step_arp_pure(notes, mode_idx, st, rng)
  local L = #notes
  if L == 0 then return nil, st end
  if L == 1 then
    return notes[1],
      { index = 1, direction = st.direction, last_index = 1 }
  end
  if mode_idx == 0 then  -- up
    local idx = (st.index % L) + 1   -- Lua 1-indexed
    return notes[idx],
      { index = idx, direction = 1, last_index = idx }
  elseif mode_idx == 1 then  -- down
    local idx
    if st.index <= 1 then idx = L else idx = st.index - 1 end
    return notes[idx],
      { index = idx, direction = -1, last_index = idx }
  elseif mode_idx == 2 then  -- updown ping-pong (spec §9.5)
    -- Phase 9-fix (audit 2026-05-11) — VERIFIED: this branch is already
    -- spec-equivalent. The audit's claim of an endpoint stutter was incorrect
    -- (the audit's trace mis-evaluated `3 > L=3` as true, which it is not).
    --
    -- Verification: spec formula `pos = cycle_len - pos when pos >= L` for
    -- L=4 produces sequence 1,2,3,4,3,2,1,2,3,4,... . The bounce algorithm
    -- below (next_i = L-1 on overshoot upward, next_i = 2 on overshoot
    -- downward) produces the IDENTICAL sequence with no duplicates at
    -- the endpoints. Traced for L=3 and L=4 against spec — both match.
    --
    -- Kept the bounce form rather than rewriting to spec's modulo formula
    -- because the state shape {index, direction, last_index} (shared with
    -- up/down branches) lets the dispatcher swap modes mid-arp without
    -- stale-index corruption.
    local next_i = st.index + st.direction
    local dir = st.direction
    if next_i > L then
      next_i = L - 1; dir = -1
    elseif next_i < 1 then
      next_i = 2; dir = 1
    end
    if next_i < 1 then next_i = 1 end
    if next_i > L then next_i = L end
    return notes[next_i],
      { index = next_i, direction = dir, last_index = next_i }
  else  -- random (mode 3+)
    local function rand_int(n)
      if rng then return math.floor(rng() * n) + 1 end
      return math.random(n)
    end
    local idx = rand_int(L)
    local attempts = 0
    while idx == st.last_index and attempts < 16 do
      idx = rand_int(L)
      attempts = attempts + 1
    end
    return notes[idx],
      { index = idx, direction = st.direction, last_index = idx }
  end
end

-- ─── notes_harp helper (consumed by HARP) ───────────────────────────────
--
-- Stacks N octave-copies of input.
--
-- Phase 9-fix (audit 2026-05-11): default octaves 3 → 4 per Orchid spec §9.7
-- (`octaves = 4`). The earlier PERF-08 comment "≥3 octaves" preserved a
-- pre-v2 Crocus design that diverged from spec. Pure, kernel-leaf. Caller
-- responsibility: pass sorted ascending input.
function M.notes_harp(notes, octaves)
  local octs = octaves or 4
  local out = {}
  for oct = 0, octs - 1 do
    for _, n in ipairs(notes) do
      out[#out + 1] = n + oct * 12
    end
  end
  return out
end

-- ─── planEvents ─────────────────────────────────────────────────────────
--
-- 8 modes after S3 (2026-05-11):
--   * OFF        — returns {}.
--   * STRUM      — N-event cascade low→high.
--   * STRUM_2OCT — 2N-event cascade; pool doubled across two octaves.
--   * SLOP       — N events; midi UNCHANGED (PERF-05); timing jitter via seeded_rng.
--   * ARP        — one event per call (one-step-per-call contract; dispatcher's
--                  on_tick re-invokes per fired tick).
--   * ARP_2OCT   — same one-step-per-call shape; pool doubled across two octaves.
--   * HARP       — 4N-event cascade across 4 octaves (notes_harp expansion).
--   * PATTERN    — one event per tick walked through chord_tone source.
local DEFAULT_VEL = 0.8

-- ─── expand_notes_two_oct (consumed by STRUM_2OCT / ARP_2OCT) ──────────
-- Returns a new array {n1..nN, n1+12..nN+12}. Caller responsibility: pass
-- a sorted ascending input — the result interleaves exactly two octaves of
-- the same shape so the cascade reads bottom-octave low→high then top-octave
-- low→high (Orchid §9.3 strum direction is monodirectional; §9.5 arp pool
-- expands rather than reorders).
local function expand_notes_two_oct(notes)
  local out = {}
  for _, n in ipairs(notes) do out[#out + 1] = n end
  for _, n in ipairs(notes) do out[#out + 1] = n + 12 end
  return out
end

-- ─── plan_strum (extracted from STRUM body) ──────────────────────────
-- Cascades `notes` low→high with strum_speed_ms stagger between events.
-- Used by the STRUM and STRUM_2OCT branches; the latter passes a doubled
-- pool via expand_notes_two_oct.
local function plan_strum(notes, params)
  if #notes == 0 then return {} end
  local speed_ms = params.strum_speed or 30
  local q = params.quantization or 0
  local bpm = params.bpm or 120
  local out = {}
  for i, midi in ipairs(notes) do
    -- Lua 1-indexed: i runs 1..N; t_offset uses (i-1) so the first event
    -- fires at t=0 and subsequent events stagger by strum_speed/1000.
    local t = ((i - 1) * speed_ms) / 1000
    t = M.quantize_delay(t, q, bpm)
    out[i] = {
      midi = midi,
      t_offset_sec = t,
      vel = DEFAULT_VEL,
      dur_sec = -1,
    }
  end
  return out
end

-- ─── plan_arp (extracted from ARP body) ──────────────────────────────
-- One-step-per-call; uses seeded_rng for deterministic random arp branch.
-- Velocity sourced from params.key_velocity (active-root velocity per spec
-- §3.2; Orchid §9.5). Used by the ARP and ARP_2OCT branches; the latter
-- passes a doubled pool via expand_notes_two_oct so step_arp_pure walks
-- through 2N positions before wrapping.
local function plan_arp(notes, params, rand_seed)
  if #notes == 0 then return {} end
  local arp_mode = params.arp_mode or 0
  local rng = nil
  if rand_seed ~= nil then
    rng = M.seeded_rng(rand_seed)
  end
  -- planEvents is stateless per-call; the dispatcher owns the running
  -- arp_state across ticks. Use a fresh state here so a single planEvents
  -- call always returns the FIRST step from a clean cycle.
  -- Audit Item 26 (2026-05-11): index=0 (spec-correct initial state per
  -- Orchid §9.5).
  local fresh = { index = 0, direction = 1, last_index = 0 }
  local midi, _new_state = M.step_arp_pure(notes, arp_mode, fresh, rng)
  if midi == nil then return {} end
  -- Phase 4 (P4 / T4.6, 2026-05-11): velocity sourced from key_velocity.
  local vel = DEFAULT_VEL
  if params.key_velocity ~= nil then
    vel = params.key_velocity / 127
    if vel < 0 then vel = 0 elseif vel > 1 then vel = 1 end
  end
  return {
    { midi = midi, t_offset_sec = 0, vel = vel, dur_sec = -1 },
  }
end

function M.planEvents(notes, mode_id, params, rand_seed)
  notes = notes or {}
  params = params or {}
  if mode_id == M.PERF_MODES.OFF then return {} end
  if mode_id == M.PERF_MODES.STRUM then
    return plan_strum(notes, params)
  end
  if mode_id == M.PERF_MODES.STRUM_2OCT then
    -- S3 (crocus-spec-alignment.md §S3): same cascade shape as STRUM but the
    -- chord pool is doubled across two octaves. The cascade fires N original
    -- notes then N octave-up copies, with the same per-note strum_speed
    -- stagger throughout (so the audible sweep covers ≈2× the keyboard range).
    return plan_strum(expand_notes_two_oct(notes), params)
  end
  if mode_id == M.PERF_MODES.SLOP then
    if #notes == 0 then return {} end
    -- Phase 9-fix (audit 2026-05-11): replace the pre-v2 Crocus jitter-only
    -- model (uniform 0..80ms per-note offset) with the spec §9.4 base-cascade
    -- + ±jitter model:
    --   base_sec = 0.050   # 50ms per-note stagger
    --   jitter_max_sec = lerp(perform_value, 0, 15, 0.0, 0.050)
    --   delay = max(0, i * base_sec + uniform(-jitter_max_sec, +jitter_max_sec))
    -- Crocus uses slop_amount (0..1) instead of Orchid's perform_value (0..15);
    -- the lerp maps slop_amount × 0.050 → 0..50ms jitter, matching the spec's
    -- bound. base_sec=50ms is the fixed per-note stagger that gives Slop its
    -- characteristic "rolled-out chord" feel even at slop=0.
    --
    -- PERF-05 (preserved): midi values are NEVER mutated by SLOP. Only
    -- t_offset_sec is randomized via the seeded RNG (Pitfall B determinism).
    local slop = params.slop_amount or 0
    local base_sec = 0.050        -- spec §9.4 base cascade
    local jitter_max = slop * 0.050   -- spec §9.4 lerp(0..1, 0..0.050)
    local q = params.quantization or 0
    local bpm = params.bpm or 120
    local rng = M.seeded_rng(rand_seed)
    local out = {}
    for i, midi in ipairs(notes) do
      -- rng() in [0,1); convert to ±jitter_max via (2x - 1) * jitter_max.
      local jitter = (rng() * 2 - 1) * jitter_max
      local t_offset = (i - 1) * base_sec + jitter
      if t_offset < 0 then t_offset = 0 end
      t_offset = M.quantize_delay(t_offset, q, bpm)
      out[i] = {
        midi = midi,             -- unchanged (PERF-05)
        t_offset_sec = t_offset,
        vel = DEFAULT_VEL,
        dur_sec = -1,
      }
    end
    return out
  end
  if mode_id == M.PERF_MODES.ARP then
    return plan_arp(notes, params, rand_seed)
  end
  if mode_id == M.PERF_MODES.ARP_2OCT then
    -- S3 (crocus-spec-alignment.md §S3): same one-step-per-call shape as ARP,
    -- but the note pool is doubled across two octaves. step_arp_pure walks
    -- through 2N positions before wrapping (a triad becomes a 6-note pattern).
    return plan_arp(expand_notes_two_oct(notes), params, rand_seed)
  end
  if mode_id == M.PERF_MODES.PATTERN then
    -- Phase 4 (P4 / T4.3, 2026-05-11): orchid-alignment Pattern perf mode.
    -- Walks chord tones via the beats step engine's `chord_tone` source.
    -- One event per tick (mirrors ARP's one-step-per-call contract); the
    -- dispatcher's on_tick re-invokes per fired tick.
    if #notes == 0 then return {} end
    -- Lazy-require to avoid a top-of-file dependency between the kernel
    -- (pure data + planEvents) and the beats engine. Both live under
    -- scripts/crocus/lib/ and are pure-data Lua, but separating the
    -- require to here keeps the Lua test runner happy when only perf_mode
    -- is loaded without the patterns module on package.path.
    local patterns = require('patterns')
    local pattern_id = params.pattern_id_perf or 1
    local step = params.step_index or 0
    -- Pattern walks at its own intrinsic step count per
    -- findings/drum-pattern-meter-independence.md — wrap at the pattern's
    -- own length, not a hardcoded 16. (Every shipped chord-tone pattern is
    -- 16 steps today, so observable behavior is unchanged for v2.)
    local pattern_length = patterns.length(pattern_id, 'chord_tone')
    local s = patterns.step(pattern_id, step % pattern_length, 'chord_tone')
    if not s.plays then return {} end
    local chord_idx = params.chord_index or 0
    local midi = notes[(chord_idx % #notes) + 1]
    -- Velocity = (step_velocity/127) * (key_velocity/127). Both factors
    -- normalized to 0..1 before multiplication (spec §3.1; Orchid §9.6).
    local step_vel = (s.velocity or 100) / 127
    local key_vel = (params.key_velocity or 100) / 127
    local vel = step_vel * key_vel
    if vel < 0 then vel = 0 elseif vel > 1 then vel = 1 end
    return { { midi = midi, t_offset_sec = 0, vel = vel, dur_sec = -1 } }
  end
  if mode_id == M.PERF_MODES.HARP then
    -- One-shot cascade across 4 octaves of chord-tones (Orchid spec §9.7).
    -- Same STRUM cascade shape; notes_harp expands the pool.
    --
    -- Phase 9-fix (audit 2026-05-11): two corrections per Orchid spec §9.7:
    --   1. Octave count 3 → 4 (`octaves = 4` in spec pseudocode).
    --   2. Velocity scaled by 0.7 from the key velocity (`harp_vel =
    --      round(velocity * 0.7)`). When params.key_velocity is omitted
    --      (test callers; legacy invocations), fall back to DEFAULT_VEL * 0.7
    --      so the 0.7 scaling still applies relative to the historical 0.8.
    if #notes == 0 then return {} end
    local speed_ms = params.strum_speed or 30
    local expanded = M.notes_harp(notes, 4)
    local key_vel_norm
    if params.key_velocity ~= nil then
      key_vel_norm = params.key_velocity / 127
      if key_vel_norm < 0 then key_vel_norm = 0 elseif key_vel_norm > 1 then key_vel_norm = 1 end
    else
      key_vel_norm = DEFAULT_VEL
    end
    local harp_vel = key_vel_norm * 0.7
    local q = params.quantization or 0
    local bpm = params.bpm or 120
    local out = {}
    for i, midi in ipairs(expanded) do
      -- Lua 1-indexed; t_offset uses (i-1) so first event fires at t=0.
      local t = ((i - 1) * speed_ms) / 1000
      t = M.quantize_delay(t, q, bpm)
      out[i] = {
        midi = midi,
        t_offset_sec = t,
        vel = harp_vel,
        dur_sec = -1,
      }
    end
    return out
  end
  return {}
end

return M
