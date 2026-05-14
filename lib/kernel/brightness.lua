-- scripts/crocus/lib/kernel/brightness.lua
-- Pure-data: grid LED brightness constants. Consumed exclusively by
-- grid_layout.computeGridLEDs (Phase 12 D-10 guardrail). REQ BRIGHT-01
-- verbatim values. Lua 5.3 (norns matron).

local M = {}

M.OFF          = 0
M.FLOOR        = 1
M.IMPLIED_LOW  = 6
M.IMPLIED_HIGH = 8
M.ACTIVE       = 15

-- ─── Row-8/anchor spec (2026-05-04) brightness band ─────────────────
-- The user spec uses a 5-level perceptually-distinct mapping:
--   16 bright (currently active / held)        → ACTIVE (norns grid maxes at 15)
--   12 high   (strongly suggested next action) → HIGH
--    8 low    (available and reasonable)       → LOW (was IMPLIED_HIGH; same value)
--    4 dim    (available but not suggested)    → DIM
--    0 off    (cannot do anything from here)   → OFF
-- LOW is an alias of IMPLIED_HIGH (same value) to keep grep coverage of
-- existing call sites while exposing the spec's vocabulary for new
-- zones (row 8 anchor-relative, chord-type diatonic hint).
M.DIM  = 4
M.HIGH = 12
M.LOW  = 8     -- alias for IMPLIED_HIGH; matches spec naming

-- Phase 4 (2026-05-10): R8 root row uses a brightness palette midway
-- between the existing constants. MID_HIGH (10) sits between LOW (8)
-- and HIGH (12); MID_DIM (5) sits between DIM (4) and IMPLIED_LOW (6).
-- Out-of-scale R8 cells use MID_DIM; in-scale use MID_HIGH; root cell
-- uses ACTIVE. See grid_layout.lua's `root` zone brightness rule.
M.MID_HIGH = 10
M.MID_DIM  = 5

return M
