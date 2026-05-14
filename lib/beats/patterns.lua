-- scripts/crocus/lib/beats/patterns.lua
-- BEAT-1: Pre-programmed Beats roster, modeled on Orchid manual §11.4.
--
-- Orchid ships a selection of pre-programmed Beats that loop at the master
-- BPM. The user picks one, presses BPM Dial to start/stop, and turns the
-- BPM Dial to adjust tempo. This module ships the Lua-side equivalent: a
-- fixed roster of 16th-note-resolution patterns that the crocus.lua metro
-- walker steps through, dispatching note_on/note_off pairs to the
-- selected nb drum player.
--
-- Pattern shape:
--   { name   = string                   -- visible label in the picker
--     length = integer (1..N)           -- number of 16th-note steps before
--                                          the pattern wraps (16 = one bar
--                                          in 4/4)
--     hits   = list of { step, note, vel }
--                                          step: 0..length-1 (0-based —
--                                                matches the master_walker
--                                                step % pattern.length indexing)
--                                          note: 0..127 (General MIDI drum
--                                                map: 36 kick, 38 snare,
--                                                42 closed hat, 46 open hat,
--                                                49 crash)
--                                          vel:  0.0..1.0 (passed to
--                                                player:note_on as the
--                                                velocity scalar; the
--                                                bridge multiplies by
--                                                beats_volume at dispatch
--                                                time)
--   }
--
-- General MIDI drum mapping is the de-facto standard for drum players
-- (drumcrow, rudiments, smpKit, Ableton drum racks via MIDI). Synth-style
-- drum players treat these as MIDI pitches and produce different timbres
-- per note — still musically useful as "tuned drums".
--
-- This module is PURE DATA. No norns globals, no side effects on load.
--
-- Lua 5.1 safe (no // operator, no goto-with-labels) so the patterns file
-- can be syntax-checked with the system `lua` on norns (which is 5.1)
-- even though matron itself runs 5.3.
--
-- Patterns currently live as Lua tables here. Per
-- `reference/orchid-clones/findings/drum-pattern-meter-independence.md`,
-- future work will reorganize by-meter into `patterns/4-4/`, `patterns/3-4/`,
-- etc. directories so users can drop in non-4/4 content. The engine is
-- already meter-independent (this refactor): drum + Pattern walkers wrap
-- at each pattern's intrinsic step count, never at the time signature's.

local M = {}

-- General MIDI drum constants. Local so the patterns table reads cleanly.
local KICK   = 36
local SNARE  = 38
local CHAT   = 42  -- closed hi-hat
local OHAT   = 46  -- open hi-hat
local CRASH  = 49

-- The 'off' sentinel is exposed as the first roster entry by crocus.lua's
-- visible picker. Patterns are looked up by 1-based index AFTER the off
-- sentinel — i.e. picker option index 2 maps to BEATS[1]. The metro
-- walker is responsible for that offset (this file just holds patterns).
M.BEATS = {
  -- 1: 4-on-the-floor with 8th-note hats. Canonical house/disco feel.
  {
    name = '4-on-floor',
    length = 16,
    hits = {
      -- kick: every quarter
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  4, note = KICK,  vel = 1.00 },
      { step =  8, note = KICK,  vel = 1.00 },
      { step = 12, note = KICK,  vel = 1.00 },
      -- snare: 2 and 4
      { step =  4, note = SNARE, vel = 0.85 },
      { step = 12, note = SNARE, vel = 0.85 },
      -- 8th-note hats (steps 0,2,4,6,8,10,12,14)
      { step =  0, note = CHAT,  vel = 0.50 },
      { step =  2, note = CHAT,  vel = 0.40 },
      { step =  4, note = CHAT,  vel = 0.50 },
      { step =  6, note = CHAT,  vel = 0.40 },
      { step =  8, note = CHAT,  vel = 0.50 },
      { step = 10, note = CHAT,  vel = 0.40 },
      { step = 12, note = CHAT,  vel = 0.50 },
      { step = 14, note = CHAT,  vel = 0.40 },
    },
  },

  -- 2: classic rock (kick on 1+3, snare on 2+4, syncopated kick on 'and').
  {
    name = 'rock',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  6, note = KICK,  vel = 0.85 },  -- 'and' of beat 2
      { step =  8, note = KICK,  vel = 1.00 },
      { step = 14, note = KICK,  vel = 0.75 },  -- pickup into 1
      { step =  4, note = SNARE, vel = 0.90 },
      { step = 12, note = SNARE, vel = 0.90 },
      -- 8th-note closed hats
      { step =  0, note = CHAT,  vel = 0.55 },
      { step =  2, note = CHAT,  vel = 0.40 },
      { step =  4, note = CHAT,  vel = 0.55 },
      { step =  6, note = CHAT,  vel = 0.40 },
      { step =  8, note = CHAT,  vel = 0.55 },
      { step = 10, note = CHAT,  vel = 0.40 },
      { step = 12, note = CHAT,  vel = 0.55 },
      { step = 14, note = CHAT,  vel = 0.40 },
    },
  },

  -- 3: half-time / hip-hop boom-bap. Snare on 3 only (slower feel).
  {
    name = 'half-time',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  6, note = KICK,  vel = 0.70 },
      { step = 10, note = KICK,  vel = 0.85 },
      { step =  8, note = SNARE, vel = 0.95 },  -- the only snare, on beat 3
      -- 8th-note hats with light velocity variation
      { step =  0, note = CHAT,  vel = 0.50 },
      { step =  2, note = CHAT,  vel = 0.35 },
      { step =  4, note = CHAT,  vel = 0.45 },
      { step =  6, note = CHAT,  vel = 0.35 },
      { step =  8, note = CHAT,  vel = 0.50 },
      { step = 10, note = CHAT,  vel = 0.35 },
      { step = 12, note = CHAT,  vel = 0.45 },
      { step = 14, note = CHAT,  vel = 0.35 },
    },
  },

  -- 4: breakbeat (Amen-flavored, 1 bar of 16). Off-kilter snare placements.
  {
    name = 'breakbeat',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 1.00 },
      { step = 10, note = KICK,  vel = 0.80 },
      { step =  4, note = SNARE, vel = 0.90 },
      { step =  7, note = SNARE, vel = 0.65 },  -- ghost
      { step = 12, note = SNARE, vel = 0.90 },
      -- 16th-note hats throughout (steps 0..15)
      { step =  0, note = CHAT,  vel = 0.45 },
      { step =  1, note = CHAT,  vel = 0.30 },
      { step =  2, note = CHAT,  vel = 0.40 },
      { step =  3, note = CHAT,  vel = 0.30 },
      { step =  4, note = CHAT,  vel = 0.45 },
      { step =  5, note = CHAT,  vel = 0.30 },
      { step =  6, note = CHAT,  vel = 0.40 },
      { step =  7, note = CHAT,  vel = 0.30 },
      { step =  8, note = CHAT,  vel = 0.45 },
      { step =  9, note = CHAT,  vel = 0.30 },
      { step = 10, note = CHAT,  vel = 0.40 },
      { step = 11, note = CHAT,  vel = 0.30 },
      { step = 12, note = CHAT,  vel = 0.45 },
      { step = 13, note = CHAT,  vel = 0.30 },
      { step = 14, note = CHAT,  vel = 0.40 },
      { step = 15, note = CHAT,  vel = 0.30 },
    },
  },

  -- 5: samba (16 steps, 2-bar bossa-flavored kick figure). Open hat on
  -- the 'ands' to give a brushed feel.
  {
    name = 'samba',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  3, note = KICK,  vel = 0.65 },
      { step =  6, note = KICK,  vel = 0.75 },
      { step =  8, note = KICK,  vel = 1.00 },
      { step = 11, note = KICK,  vel = 0.65 },
      { step = 14, note = KICK,  vel = 0.75 },
      { step =  2, note = SNARE, vel = 0.55 },  -- rim-flavored ghost
      { step = 10, note = SNARE, vel = 0.55 },
      -- closed hat on every 16th, open hat on every 'and' of an 8th
      { step =  0, note = CHAT,  vel = 0.40 },
      { step =  1, note = CHAT,  vel = 0.30 },
      { step =  2, note = OHAT,  vel = 0.45 },
      { step =  3, note = CHAT,  vel = 0.30 },
      { step =  4, note = CHAT,  vel = 0.40 },
      { step =  5, note = CHAT,  vel = 0.30 },
      { step =  6, note = OHAT,  vel = 0.45 },
      { step =  7, note = CHAT,  vel = 0.30 },
      { step =  8, note = CHAT,  vel = 0.40 },
      { step =  9, note = CHAT,  vel = 0.30 },
      { step = 10, note = OHAT,  vel = 0.45 },
      { step = 11, note = CHAT,  vel = 0.30 },
      { step = 12, note = CHAT,  vel = 0.40 },
      { step = 13, note = CHAT,  vel = 0.30 },
      { step = 14, note = OHAT,  vel = 0.45 },
      { step = 15, note = CHAT,  vel = 0.30 },
    },
  },

  -- 6: jazz brushes. Sparse kick + snare on 2/4 with constant 8th-note
  -- shuffle on closed hat. The "ride" pattern is approximated by snare
  -- ghost notes on offbeats — no GM ride map (51) used to keep this
  -- working with minimal drum players.
  {
    name = 'jazz brushes',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 0.70 },
      { step =  8, note = KICK,  vel = 0.65 },
      { step =  4, note = SNARE, vel = 0.55 },
      { step = 12, note = SNARE, vel = 0.55 },
      -- 8th-note hats with shuffle-flavored velocities
      { step =  0, note = CHAT,  vel = 0.45 },
      { step =  2, note = CHAT,  vel = 0.30 },
      { step =  4, note = CHAT,  vel = 0.40 },
      { step =  6, note = CHAT,  vel = 0.30 },
      { step =  8, note = CHAT,  vel = 0.45 },
      { step = 10, note = CHAT,  vel = 0.30 },
      { step = 12, note = CHAT,  vel = 0.40 },
      { step = 14, note = CHAT,  vel = 0.30 },
    },
  },

  -- 7: dembow / reggaeton (3+3+2 kick figure, snare on 2+4).
  {
    name = 'dembow',
    length = 16,
    hits = {
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  3, note = KICK,  vel = 0.85 },
      { step =  6, note = KICK,  vel = 0.85 },
      { step = 10, note = KICK,  vel = 0.85 },
      { step =  4, note = SNARE, vel = 0.90 },
      { step = 12, note = SNARE, vel = 0.90 },
      -- 8th-note closed hats
      { step =  0, note = CHAT,  vel = 0.50 },
      { step =  2, note = CHAT,  vel = 0.40 },
      { step =  4, note = CHAT,  vel = 0.50 },
      { step =  6, note = CHAT,  vel = 0.40 },
      { step =  8, note = CHAT,  vel = 0.50 },
      { step = 10, note = CHAT,  vel = 0.40 },
      { step = 12, note = CHAT,  vel = 0.50 },
      { step = 14, note = CHAT,  vel = 0.40 },
    },
  },

  -- 8: simple kick-only (good for sub-bass-driven music). One crash on
  -- step 0 to mark the start of the loop.
  {
    name = 'kick + crash',
    length = 16,
    hits = {
      { step =  0, note = CRASH, vel = 0.70 },
      { step =  0, note = KICK,  vel = 1.00 },
      { step =  4, note = KICK,  vel = 1.00 },
      { step =  8, note = KICK,  vel = 1.00 },
      { step = 12, note = KICK,  vel = 1.00 },
    },
  },
}

-- Convenience: a list of just the names, in order. Used by crocus.lua to
-- build the visible picker options. Includes 'off' as the first entry per
-- the spec (the 'off' selection is what default 1 maps to — no metro work).
function M.names_with_off()
  local out = { 'off' }
  for _, p in ipairs(M.BEATS) do
    out[#out + 1] = p.name
  end
  return out
end

-- ─── time_sig → metronome / loop count-in steps per bar ──────────────
-- Spec §5.3 + Orchid §13.3 parse_beats_per_bar: time_sig is a 3-value
-- selector that maps to 16th-note steps per bar.
--   0 = 4/4 → 16 sixteenth-notes per bar (default)
--   1 = 3/4 → 12 sixteenth-notes per bar
--   2 = 6/8 → 12 sixteenth-notes per bar (the 6/8 *feel* comes from
--           pattern accent positions, not from step count)
--
-- IMPORTANT — purpose per findings/drum-pattern-meter-independence.md:
-- This helper exists for the metronome accent placement and Loop Mode
-- count-in only. It is **NOT** consulted by the drum walker (Beats) or
-- by the Pattern perf-mode walker. Drum patterns and chord-tone patterns
-- walk at their own intrinsic step count (`pattern.length` / `#steps`),
-- producing polymetric drift against the metronome when meters mismatch
-- — intentional musical color, not a bug.
--
-- Defensive: any unrecognised time_sig (nil, out-of-range) returns 16 so
-- callers behave like the default 4/4 case.
function M.steps_per_bar(time_sig)
  if time_sig == 1 then return 12 end
  if time_sig == 2 then return 12 end
  return 16   -- 0 (4/4) and defensive fallback
end

-- ─── pattern length lookup (meter-independent walker boundary) ───────
-- Returns the intrinsic step count of `pattern_id` under `source`. The
-- Beats drum walker and Pattern perf-mode walker both wrap at this value,
-- per findings/drum-pattern-meter-independence.md. Defensive fallback
-- returns 16 for unknown ids (matches the default 4/4 / 16-step roster).
--
-- @param pattern_id integer 1-based pattern index.
-- @param source     string? 'drum' (default) or 'chord_tone'.
-- @return integer   number of steps (>=1).
function M.length(pattern_id, source)
  source = source or 'drum'
  if source == 'chord_tone' then
    local p = M.CHORD_TONE_PATTERNS[pattern_id] or M.CHORD_TONE_PATTERNS[1]
    if p == nil or p.steps == nil then return 16 end
    -- steps is 0-indexed (0..N-1). Count entries directly.
    local n = 0
    for _ in pairs(p.steps) do n = n + 1 end
    return n > 0 and n or 16
  end
  local pattern = M.BEATS[pattern_id]
  if pattern == nil or pattern.length == nil then return 16 end
  return pattern.length
end

-- ─── Phase 4 (P4 / T4.2): chord-tone patterns ──────────────────────────
--
-- 11 placeholder patterns (P1..P11) for the new Pattern perf mode. Each
-- pattern is a 16-step array of `{ plays = bool, velocity = 0..127 }`.
-- When source='chord_tone', `patterns.step(id, step_idx, source)` reads
-- from this table; the perf-mode planner then picks the next chord tone
-- via `chord_index`.
--
-- These are SHIP-AND-TUNE placeholders per spec §3.1: provide musical
-- variety in density/accent so the user immediately hears different
-- characters per pattern. Content can be refined in v2.1 without
-- breaking the API or PSET storage (only `pattern_id_perf` is persisted).
--
-- Convention:
--   * Step indices 0..N-1 where N = pattern length (currently 16 for every
--     shipped chord-tone pattern; 0-based to match the drum walker and
--     the `step % pattern_length` callsite in perf_mode.planEvents).
--   * `plays = true` → emit a chord-tone event at this step.
--   * `plays = false` → silent step.
--   * `velocity` in 0..127 (MIDI scale). The perf-mode planner divides
--     by 127 before multiplying with `key_velocity / 127`.
--   * `name` is informational; not surfaced in the picker (`pattern_id_perf`
--     is an int slider in the norns params menu).

-- Helper: build a 16-step pattern from a list of {step, vel} hits.
-- All unspecified steps default to { plays = false, velocity = 0 }.
local function mk_chord_tone(name, hits)
  local steps = {}
  for i = 0, 15 do steps[i] = { plays = false, velocity = 0 } end
  for _, h in ipairs(hits) do
    steps[h[1]] = { plays = true, velocity = h[2] }
  end
  return { name = name, steps = steps }
end

M.CHORD_TONE_PATTERNS = {
  -- 1: 8th-note pulse (every 2nd 16th, mid velocity). Constant, gentle.
  mk_chord_tone('8th pulse', {
    {0,100},{2,80},{4,100},{6,80},{8,100},{10,80},{12,100},{14,80},
  }),
  -- 2: quarter-note pulse (every 4 steps). Sparse, anchor.
  mk_chord_tone('1/4 pulse', {
    {0,110},{4,100},{8,110},{12,100},
  }),
  -- 3: off-beat 8ths (the "ands"). Syncopated.
  mk_chord_tone('off-beat', {
    {2,95},{6,85},{10,95},{14,85},
  }),
  -- 4: 16th-note constant (every step). Dense; quiet velocity.
  mk_chord_tone('16th run', {
    {0,90},{1,60},{2,75},{3,60},{4,90},{5,60},{6,75},{7,60},
    {8,90},{9,60},{10,75},{11,60},{12,90},{13,60},{14,75},{15,60},
  }),
  -- 5: dotted 8ths (1, +, 4, e — 3+3+3+3+4 pattern). Forward-leaning.
  mk_chord_tone('dotted', {
    {0,110},{3,95},{6,95},{9,95},{12,95},
  }),
  -- 6: bossa-flavored (3+3+2 in 8ths over a bar). Latin pulse.
  mk_chord_tone('3+3+2', {
    {0,105},{6,90},{8,100},{14,85},
  }),
  -- 7: sparse half-time (only 1 and 3). Wide spaces.
  mk_chord_tone('half-time', {
    {0,115},{8,105},
  }),
  -- 8: rolling 16ths with accents on 1 and 3 (a hat-like feel).
  mk_chord_tone('rolling', {
    {0,115},{2,70},{4,85},{6,70},{8,115},{10,70},{12,85},{14,70},
  }),
  -- 9: gallop (1, e, +, ? — pickup-and-hit pairs).
  mk_chord_tone('gallop', {
    {0,110},{1,80},{4,90},{5,75},{8,110},{9,80},{12,90},{13,75},
  }),
  -- 10: cinquillo (2-3 son clave variant: 1, +, 3, 3e, 4). Latin.
  mk_chord_tone('clave', {
    {0,110},{3,90},{6,90},{10,90},{12,100},
  }),
  -- 11: minimalist (step 0 only). The longest space — chord stinger.
  mk_chord_tone('stinger', {
    {0,120},
  }),
}

--- Step-resolution API.
--
-- Returns the step record for (pattern_id, step_idx) under the requested
-- `source`. Backward-compat: `source` is optional and defaults to 'drum'.
--
-- Source semantics:
--   * 'drum'       — returns { plays, hits } for the existing drum walker.
--                    Note: the existing `crocus.lua master_tick` body iterates
--                    `pattern.hits` directly; this API is provided alongside
--                    for callers (tests / future refactors) that want the
--                    decoded per-step view. `plays = true` if any hit at this
--                    step; `hits` is the matching subset (possibly empty).
--   * 'chord_tone' — returns { plays, velocity } per CHORD_TONE_PATTERNS.
--                    Velocity is 0..127 MIDI scale.
--
-- @param pattern_id integer 1-based pattern index.
-- @param step_idx   integer 0-based step within the 16-step bar.
-- @param source     string? 'drum' (default) or 'chord_tone'.
-- @return table     step record (shape depends on source).
function M.step(pattern_id, step_idx, source)
  source = source or 'drum'
  if source == 'chord_tone' then
    -- Defensive clamp: out-of-range pattern_id falls back to P1.
    local p = M.CHORD_TONE_PATTERNS[pattern_id] or M.CHORD_TONE_PATTERNS[1]
    local s = p.steps[step_idx] or { plays = false, velocity = 0 }
    return { plays = s.plays, velocity = s.velocity }
  end
  -- 'drum' (default): decode hits at this step for the requested BEATS entry.
  local pattern = M.BEATS[pattern_id]
  if pattern == nil then
    return { plays = false, hits = {} }
  end
  local hits_here = {}
  for _, h in ipairs(pattern.hits) do
    if h.step == step_idx then hits_here[#hits_here + 1] = h end
  end
  return { plays = #hits_here > 0, hits = hits_here }
end

return M
