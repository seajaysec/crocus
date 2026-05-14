-- scripts/crocus/lib/ui/quick_key.lua
-- Phase 5 / Task 5.2 (P5, 2026-05-11): Quick-Key Select state machine module.
--
-- Pure helpers — no norns globals, no clock dependency. The caller threads a
-- `now` value (typically from `util.time()` or a clock helper) on enter() and
-- tick(); the helper compares elapsed against state.timeout to expire the
-- modal.
--
-- Spec §5.4 state machine:
--   1. Idle.
--   2. K2-long-press on Home OR Key screen → enter QUICK_KEY mode.
--      Show "Pick key" modal text on current screen.
--   3. In QUICK_KEY: next root-pad press →
--      - key_root_pc = grid_pad_pc(x)
--      - key_quality = "Minor" if any Min chord-type pad is held during
--        the tap else "Major"
--      - key_mode = 1
--      - exit QUICK_KEY, return to home
--   4. Idle timeout: 3 seconds with no activity → exit without changes
--      (new param `modal_auto_dismiss_sec`, default 3, range 0.5..10).
--
-- Note: the kernel reducer in state.lua owns the actual mutation of
-- state.params.key_root_pc / key_quality / scale_mode / key_mode and the
-- consume-but-don't-trigger ramification per spec §11. This module is a
-- flat-state helper exposing the pure transitions so they can be tested
-- without the full kernel pipeline.
--
-- Modal-scales refactor (2026-05-11): on_root_tap now exposes the
-- (key_quality, scale_mode) tuple semantics. It writes key_quality and
-- preserves scale_mode if valid for the new quality (else resets to 0).
-- See reference/orchid-clones/findings/modal-scales-extension.md.
--
-- Lua version target: 5.3 (norns); compatible with 5.4/5.5 locally.

local harmony = require('harmony')

local M = {}

local DEFAULT_TIMEOUT_SEC = 3.0   -- Spec §5.4: "default 3"

--- Enter QUICK_KEY mode. Sets active=true and records entered_at.
-- @param s    table?  optional starting state (mutated and returned)
-- @param now  number? monotonic seconds at the moment of K2-long fire.
-- @return table        the updated state.
function M.enter(s, now)
  s = s or {}
  s.active = true
  s.entered_at = now or 0
  return s
end

--- Consume a root-pad tap while QUICK_KEY is active. Sets key_root_pc and
-- derives key_quality (0=Major, 1=Minor) from min_held; preserves the
-- caller-provided scale_mode if valid for the new quality, else resets it
-- to 0 (Natural). Clears the active flag.
--
-- Modal-scales refactor (2026-05-11): key_quality is now numeric (0/1) to
-- match the new kernel param. The pure-helper flat state also carries an
-- optional scale_mode field to test the preservation rule; the live kernel
-- reducer mirrors this logic against state.params.scale_mode.
-- @param s         table   the QUICK_KEY state (may carry scale_mode).
-- @param pc        int     pitch class (0..11) of the tapped pad.
-- @param min_held  bool    true if a Min chord-type pad was held during tap.
-- @return table             the updated state.
function M.on_root_tap(s, pc, min_held)
  s = s or {}
  s.key_root_pc = pc
  local new_q = min_held and 1 or 0
  s.key_quality = new_q
  local cur_mode = s.scale_mode or 0
  if not harmony.is_valid_scale_mode(new_q, cur_mode) then
    s.scale_mode = 0
  end
  s.active = false
  return s
end

--- Tick the timeout. If active and (now - entered_at) > timeout, clear active.
-- @param s    table   the QUICK_KEY state.
-- @param now  number  monotonic seconds.
-- @return table        the updated state.
function M.tick(s, now)
  s = s or {}
  if not s.active then return s end
  local timeout = s.timeout or DEFAULT_TIMEOUT_SEC
  local entered = s.entered_at or now or 0
  if (now or 0) - entered > timeout then
    s.active = false
  end
  return s
end

--- Convenience for views: is this state currently in QUICK_KEY mode?
-- @param s    table?  the state (or nil).
-- @return bool         true if active flag set.
function M.is_active(s)
  if s == nil then return false end
  return s.active == true
end

return M
