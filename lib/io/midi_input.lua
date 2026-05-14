-- scripts/crocus/lib/io/midi_input.lua
-- MIDI Input adapter — bridges norns midi vport events to kernel actions.
--
-- Spec basis (Orchid spec §3 line 269, §22 line 2079, Phase 8 plan):
--   - midi_in_channel: "omni" by default (0 in this module; 1..16 filter).
--   - External MIDI notes drive the chord engine like the on-device keyboard
--     (root pad surface). pc = note % 12; velocity = MIDI vel (0..127).
--   - Existing reducer at lib/kernel/state.lua:681 already honors
--     `action.velocity` when pushing onto active_root_stack — Phase 9-fix
--     velocity plumbing flows through to chord_velocity_for + nb player +
--     arp/pattern walkers without further changes.
--
-- 2026-05-12 extension — Arturia Minilab 3 default mapping (ChordLab brief
-- at reference/orchid-clones/chordlab/PROJECT_BRIEF.md):
--   - Pads (notes 36..43 on channel 10) → synthesized GRID_KEY_DOWN/UP at
--     the corresponding crocus chord-type cell. Pads act like the grid's
--     chord-type pads — hold to gate chord, release to stop.
--   - CCs (channel 1, factory map): map to crocus params via CC_MAP.
--     Absolute CCs (faders, factory-default encoders) → SET_PARAM with
--     scaled value. Relative-binary CCs (main encoder, CC 28) → SET_PARAM_DELTA.
--     Momentary press CCs (CC 118 main encoder press) → action on rising edge.
--   - Mod strip (CC 1) → strum_speed; sustain pedal (CC 64) → hold_mode.
--   - Goal stated by user 2026-05-12: "get by with just this controller and
--     the norns, grid optional." Defaults aim for usable workflow without
--     reconfiguration in Arturia MCC.
--
-- Action shapes emitted:
--   keyboard note_on  → GRID_KEY_DOWN { x = pc + 3, y = 7, cols, rows,
--                                       velocity, midi_origin, t_sec? }
--   keyboard note_off → GRID_KEY_UP   { x = pc + 3, y = 7, midi_origin }
--   pad note_on       → GRID_KEY_DOWN { x = <chord-type x>, y = <ct y>,
--                                       cols, rows, midi_origin, t_sec? }
--   pad note_off      → GRID_KEY_UP   { x = <ct x>, y = <ct y>, midi_origin }
--   CC absolute       → SET_PARAM     { id, value }   (value = scaled to range)
--   CC relative_binary→ SET_PARAM_DELTA { id, delta } (delta = value - 64)
--   CC press          → custom action (e.g. CYCLE_VIEW_MODE on rising edge)
--
-- Pure helper M.translate_event is unit-testable without norns globals.
-- The connect/event-bind side requires norns midi globals.
--
-- Lua version target: 5.3 (norns matron). Pure helpers + a thin connect()
-- wrapper that holds the device handle.

local M = {}

-- ---------------------------------------------------------------------------
-- Static maps
-- ---------------------------------------------------------------------------

-- Arturia Minilab 3 pads (factory map): notes 36..43 on channel 10 (1-indexed).
-- 2026-05-12 SIMPLIFICATION: dropped the Maj7/Min7 compound-action approach
-- (chord-type + extension bit) per user feedback — it was emitting the 7th
-- extension as a sticky param that bled into subsequent chord-type presses.
-- New mapping: 8 pads → 8 crocus chord-types directly, one-to-one. No
-- compound actions, no extension-bit side effects. User can add 7ths via
-- grid extension pads (R4) or a future Shift+pad gesture.
--
-- Pad order (matches crocus grid LAYOUT row-by-row, triads first):
--   Pad 21 (note 36) → maj    (chord_type 2, cell x=2 y=1 row R2)
--   Pad 22 (note 37) → min    (chord_type 1, cell x=1 y=1 row R2)
--   Pad 23 (note 38) → dim    (chord_type 0, cell x=0 y=1 row R2)
--   Pad 24 (note 39) → aug    (chord_type 5, cell x=1 y=0 row R1)
--   Pad 25 (note 40) → sus4   (chord_type 3, cell x=3 y=1 row R2)
--   Pad 26 (note 41) → sus2   (chord_type 4, cell x=0 y=0 row R1)
--   Pad 27 (note 42) → m7b5   (chord_type 6, cell x=2 y=0 row R1)
--   Pad 28 (note 43) → m#5    (chord_type 7, cell x=3 y=0 row R1)
--
-- Crocus grid_layout: chord_type_normal at y=1 cols 0..3 → values 0..3
-- (dim, min, maj, sus4); chord_type_spicy at y=0 cols 0..3 → values 4..7
-- (sus2, aug, m7b5, m#5). Each pad press emits a single GRID_KEY_DOWN at
-- the corresponding cell — same chord-type-pad-held semantics as grid.
-- IMPORTANT: chord_type_spicy at y=0 is REORDERED in grid_layout.lua:82-86.
-- Cell.value (which the reducer adds to 4 to get final chord_type) is:
--   x=0 → value=1 → chord_type=5 (aug)
--   x=1 → value=2 → chord_type=6 (m7b5)
--   x=2 → value=3 → chord_type=7 (m#5)
--   x=3 → value=0 → chord_type=4 (sus2)
-- So sus2 is at x=3, not x=0 as a naive reading would suggest.
-- The 2026-05-13 QA cycle caught this — pads 39/41/42/43 had been pointing
-- at the WRONG x-coord and selecting wrong chord types.
M.MINILAB3_PAD_MAP = {
  [36] = { ct_x = 2, ct_y = 1 },   -- MAJ   (normal row, cell.value=2)
  [37] = { ct_x = 1, ct_y = 1 },   -- MIN   (normal row, cell.value=1)
  [38] = { ct_x = 0, ct_y = 1 },   -- DIM   (normal row, cell.value=0)
  [39] = { ct_x = 0, ct_y = 0 },   -- AUG   (spicy row, cell.value=1 → ct=5)
  [40] = { ct_x = 3, ct_y = 1 },   -- SUS4  (normal row, cell.value=3)
  [41] = { ct_x = 3, ct_y = 0 },   -- SUS2  (spicy row, cell.value=0 → ct=4)
  [42] = { ct_x = 1, ct_y = 0 },   -- M7B5  (spicy row, cell.value=2 → ct=6)
  [43] = { ct_x = 2, ct_y = 0 },   -- M#5   (spicy row, cell.value=3 → ct=7)
}

-- 2026-05-13 — Shift+pad combinations for parameter toggling. Pads have
-- printed labels on the Minilab 3 (Arp / Pad / Prog / Loop / Stop / Play /
-- Rec / Tap); mapping each to a sensible crocus target so the silk-screen
-- label IS the memorization aid. (Pre-2026-05-13 the pads doubled as a
-- "Shift+pad" toggle surface for arp/tap-tempo/etc.; that mode added more
-- confusion than value and was removed per user feedback. Pads now do
-- ONE thing — chord-type select.)

-- Channel that pads transmit on (Minilab 3 factory: channel 10, 1-indexed).
M.DEFAULT_PAD_CHANNEL = 10

-- CC map: { [cc_number] = { id, mode, ... } }. Modes:
--   'absolute'         — value 0..127 → scaled into param min..max via SET_PARAM
--   'relative_binary'  — Arturia-style detent encoder: 64 = no change,
--                        65..127 = +1..+63, 1..63 = -63..-1 (value - 64 = delta).
--                        Emits SET_PARAM_DELTA.
--   'press_action'     — on rising edge (value > 0) emits the named action_type.
--                        e.g. CC 118 main-encoder-press → CYCLE_VIEW_MODE.
--   'threshold'        — binary param via threshold (e.g. sustain pedal):
--                        value < threshold → lo_val, value >= threshold → hi_val.
--                        Emits SET_PARAM. Off→on edge only emits if state changes
--                        (caller responsibility; we emit unconditionally and the
--                        SET_PARAM dispatch is idempotent enough).
--
-- Defaults pulled from ChordLab brief; user can override via PARAMS at runtime
-- (future MIDI-learn workflow) or by editing this table.
M.MINILAB3_CC_MAP = {
  -- 2026-05-13 (user feedback): Mod strip (CC 1) was strum_speed — broken
  -- on hardware. Moved strum_speed to Encoder 4 (CC 90); Mod strip is
  -- now unmapped and available for user binding via norns Settings > MIDI.
  --
  -- Fader 1 / Fader 2 layout matches the Orchid: chord voicing + bass
  -- voicing side-by-side (CC 14 = bass_dial, CC 15 = voicing_dial).
  [14]  = { id = 'bass_dial',      mode = 'absolute' },        -- Fader 1 (Bass Voicing — matches Orchid)
  [15]  = { id = 'voicing_dial',   mode = 'absolute' },        -- Fader 2 (Chord Voicing)
  -- CC 27 (Shift) UNMAPPED 2026-05-13 per user feedback: the Shift+pad
  -- modifier model added more confusion than value. Pads now do ONE
  -- thing — chord-type select. arp / play_style / hold_mode / bass_mode
  -- are reachable on grid + PARAMS.
  [28]  = { id = 'view_mode',      mode = 'relative_binary' }, -- Main encoder rotate
  -- Faders 3 & 4: extension banks (curated sweep — none / single ext /
  -- combos). chord_name updates live for preview between presses.
  [30]  = { id = 'extensions_normal', mode = 'curated',         -- Fader 3 → normal extensions
            curve = 'normal' },
  [31]  = { id = 'extensions_spicy',  mode = 'curated',         -- Fader 4 → spicy extensions
            curve = 'spicy' },
  -- CC 64 — Minilab 3 Hold button (also accepts a sustain pedal). Cycles
  -- play_style (Simple → Advanced → Free → wrap) per user request
  -- 2026-05-13. Press-only edge (val >= 64) so a sustain-pedal user
  -- still gets the cycle on press; release is ignored. Users who want
  -- pedal-as-sustain on an nb voice can disable crocus's CC mapping
  -- and bind the pedal via norns Settings > MIDI.
  [64]  = { mode = 'press_action', action_type = 'CYCLE_PARAM',
            cycle_id = 'play_style' },
  [86]  = { id = 'arp_rate',       mode = 'absolute' },        -- Encoder 1 (was bass_dial; arp_rate moved here)
  [87]  = { id = 'slop_amount',    mode = 'absolute' },        -- Encoder 2
  [89]  = { id = 'perf_mode',      mode = 'absolute' },        -- Encoder 3
  -- 2026-05-13 (user feedback): bass_mode was on E4 but is comfortably
  -- controllable from norns directly; freed E4 for strum_speed (which
  -- was on the broken Mod strip).
  [90]  = { id = 'strum_speed',    mode = 'absolute' },        -- Encoder 4 (was bass_mode)
  -- Encoders 5..8 (CC 110, 111, 116, 117) deliberately UNMAPPED 2026-05-12
  -- per user feedback — target use case is live jam where key/scale items
  -- are pre-set in the params menu. These CCs are FREE for the user to
  -- bind to norns voice/audio params (nb plugin knobs, etc.) via the
  -- norns Settings > MIDI menu, without conflicting with crocus.
  [118] = { mode = 'press_action',                             -- Main encoder press
            action_type = 'CYCLE_VIEW_MODE' },
}

-- Curated extension sweep states. Faders 3 & 4 walk these lists from fully
-- down (index 1 = none) through single extensions and combos. Each value
-- is the bitmask written to extensions_normal / extensions_spicy.
--
-- Normal bank bits (authoritative source: lib/kernel/harmony.lua:115):
-- 0=m7 (interval 10), 1=M7 (11), 2=9 (14), 3=13 (21). Spicy bank bits
-- (post-S2): 0=b9, 1=#9, 2=#11, 3=b13. Ordering picks musical sweet
-- spots — single-extension stops first, then common combos.
--
-- 8 stops per fader: CC value 0..127 → index 1..8 (16 CC values per stop).
M.CURATED_NORMAL_STATES = {
  { mask = 0,  label = '---'    },   -- none
  { mask = 1,  label = 'm7'     },   -- bit 0
  { mask = 2,  label = 'M7'     },   -- bit 1
  { mask = 4,  label = '9'      },   -- bit 2
  { mask = 8,  label = '13'     },   -- bit 3
  { mask = 5,  label = 'm7+9'   },   -- bits 0+2 (dom9)
  { mask = 6,  label = 'M7+9'   },   -- bits 1+2 (Maj9)
  { mask = 9,  label = 'm7+13'  },   -- bits 0+3 (dom13)
}

M.CURATED_SPICY_STATES = {
  { mask = 0,  label = '---'      },
  { mask = 1,  label = 'b9'       },   -- bit 0
  { mask = 2,  label = '#9'       },   -- bit 1
  { mask = 4,  label = '#11'      },   -- bit 2
  { mask = 8,  label = 'b13'      },   -- bit 3
  { mask = 6,  label = '#9+#11'   },   -- bits 1+2 (Hendrix-ish)
  { mask = 9,  label = 'b9+b13'   },   -- bits 0+3 (altered dom)
  { mask = 15, label = 'all'      },   -- full altered
}

--- Map CC 0..127 → curated state index 1..N. Pure helper, tests use it.
function M.curated_index(cc_value, n_states)
  if n_states <= 0 then return 1 end
  local raw = math.floor((cc_value or 0) * n_states / 128)
  if raw < 0 then raw = 0 end
  if raw >= n_states then raw = n_states - 1 end
  return raw + 1   -- 1-indexed
end

-- Param-range table for absolute scaling. Mirrors lib/kernel/param_spec PARAMS
-- but inlined here so the pure translator doesn't pull in the whole param_spec
-- module. Keep this list in sync with param_spec when adding new mappings.
M.PARAM_RANGES = {
  strum_speed   = { min = 5,   max = 200, step = 1   },
  arp_rate      = { min = 0,   max = 8,   step = 1   },
  voicing_dial  = { min = -4,  max = 60,  step = 1   },
  view_mode     = { min = 0,   max = 7,   step = 1   },
  octave        = { min = 1,   max = 7,   step = 1   },
  slop_amount   = { min = 0,   max = 1,   step = 0.01},
  hold_mode     = { min = 0,   max = 1,   step = 1   },
  bass_dial     = { min = -2,  max = 2,   step = 1   },
  bpm           = { min = 40,  max = 240, step = 1   },
  perf_mode     = { min = 0,   max = 7,   step = 1   },
  bass_mode     = { min = 0,   max = 3,   step = 1   },
  key_quality   = { min = 0,   max = 1,   step = 1   },
  scale_mode    = { min = 0,   max = 5,   step = 1   },
  key_root_pc   = { min = 0,   max = 11,  step = 1   },
  transpose     = { min = -12, max = 12,  step = 1   },
  extension_addition = { min = 0, max = 1, step = 1  },
}

-- ---------------------------------------------------------------------------
-- Internal state (module-scope; only connect/cleanup mutate)
-- ---------------------------------------------------------------------------

local device = nil
local dispatch_fn = nil
local channel_filter = 0     -- 0 = omni; 1..16 = filter
local pad_channel = M.DEFAULT_PAD_CHANNEL
local pad_enabled = true
local cc_enabled = true
local diagnostic_log = false   -- when true, prints every translated event to maiden
local time_fn = nil

-- (Shift+pad modifier state removed 2026-05-13 per user feedback.)

-- ---------------------------------------------------------------------------
-- Pure helpers
-- ---------------------------------------------------------------------------

--- Scale an absolute CC value (0..127) into the target param's range.
-- Pure; exposed for tests.
function M.scale_absolute_cc(cc_value, param_id)
  local r = M.PARAM_RANGES[param_id]
  if r == nil then return cc_value end
  local v = (cc_value or 0) / 127
  local scaled = v * (r.max - r.min) + r.min
  if r.step and r.step >= 1 then
    -- Integer-step params: snap.
    return math.floor(scaled + 0.5)
  else
    return scaled
  end
end

--- Decode an Arturia-style relative-binary CC into a signed delta.
-- 64 = no change (detent); 65..127 = +1..+63; 1..63 = -63..-1.
-- Pure; exposed for tests.
function M.relative_binary_delta(cc_value)
  if cc_value == 64 then return 0 end
  return (cc_value or 64) - 64
end

--- Pure translator: msg → list of kernel actions (or empty list / nil).
-- Returns a TABLE (possibly multi-action for compound gestures like
-- pad maj7 → chord-type + extension bit). The single-action return is
-- preserved for callers that only need the first action — see legacy
-- shim translate_event below.
--
-- @param msg table       midi.to_msg output: { type, note?, vel?, ch?, cc?, val? }
-- @param ch_filter int   0 = omni; 1..16 = filter (rejects mismatched)
-- @param opts table?     { pad_channel, pad_enabled, cc_enabled, t_sec }
-- @return table          { actions = {action1, action2, ...} }  (may be empty)
function M.translate_event_many(msg, ch_filter, opts)
  opts = opts or {}
  local pc_chan = opts.pad_channel or M.DEFAULT_PAD_CHANNEL
  local pads_on = (opts.pad_enabled ~= false)
  local cc_on   = (opts.cc_enabled  ~= false)
  local t_sec   = opts.t_sec
  local actions = {}

  if msg == nil or msg.type == nil then return { actions = actions } end

  -- Channel filter applies to ALL channels; pad detection uses the actual
  -- channel from msg.ch regardless of filter. Omni (0) passes everything;
  -- specific filter rejects msgs whose channel doesn't match.
  if ch_filter and ch_filter ~= 0 and msg.ch ~= ch_filter then
    return { actions = actions }
  end

  if msg.type == 'note_on' then
    -- Pad detection (channel == pad_channel) takes precedence over keyboard.
    if pads_on and msg.ch == pc_chan and M.MINILAB3_PAD_MAP[msg.note] then
      if (msg.vel or 0) == 0 then
        local m = M.MINILAB3_PAD_MAP[msg.note]
        actions[#actions + 1] = {
          type = 'GRID_KEY_UP', x = m.ct_x, y = m.ct_y, midi_origin = true,
        }
      else
        local m = M.MINILAB3_PAD_MAP[msg.note]
        local act = {
          type = 'GRID_KEY_DOWN',
          x = m.ct_x, y = m.ct_y,
          cols = 16, rows = 8,
          velocity = msg.vel,
          midi_origin = true,
        }
        if t_sec then act.t_sec = t_sec end
        actions[#actions + 1] = act
        -- Compound: maj7/min7 also set the extension bit.
        if m.ext_bank ~= nil then
          local ext_id = (m.ext_bank == 'normal') and 'extensions_normal' or 'extensions_spicy'
          actions[#actions + 1] = {
            type = 'SET_PARAM', id = ext_id, value = (1 << m.ext_bit),
            midi_origin = true,
          }
        end
      end
      return { actions = actions }
    end

    -- Keyboard note (non-pad-channel, or pads disabled).
    -- 2026-05-12 face-value octave: the MIDI note's actual octave drives the
    -- chord octave so a 25-key controller's range (e.g. C2..C4 = MIDI 36..60)
    -- spans crocus octaves 2..4 instead of folding to a single octave.
    -- crocus convention: octave param N → chord rooted at MIDI 12*(N+1)+pc
    -- (state.lua:1167). So note 60 (C4 in musicutil) → octv=4. Note 36 (C2)
    -- → octv=2. Clamp to param range 1..7 — keys outside the range still
    -- play at the nearest valid octave.
    local note = msg.note or 0
    local pc = note % 12
    local target_octave = math.floor(note / 12) - 1
    if target_octave < 1 then target_octave = 1 end
    if target_octave > 7 then target_octave = 7 end

    if (msg.vel or 0) == 0 then
      actions[#actions + 1] = {
        type = 'GRID_KEY_UP', x = pc + 3, y = 7, midi_origin = true,
      }
    else
      local act = {
        type = 'GRID_KEY_DOWN',
        x = pc + 3, y = 7,
        cols = 16, rows = 8,
        velocity = msg.vel,
        force_octave = target_octave,   -- kernel applies atomically with root push
        midi_origin = true,
      }
      if t_sec then act.t_sec = t_sec end
      actions[#actions + 1] = act
    end
    return { actions = actions }

  elseif msg.type == 'note_off' then
    -- Pad release on pad channel.
    if pads_on and msg.ch == pc_chan and M.MINILAB3_PAD_MAP[msg.note] then
      local m = M.MINILAB3_PAD_MAP[msg.note]
      actions[#actions + 1] = {
        type = 'GRID_KEY_UP', x = m.ct_x, y = m.ct_y, midi_origin = true,
      }
      return { actions = actions }
    end
    -- Keyboard release.
    local pc = (msg.note or 0) % 12
    actions[#actions + 1] = {
      type = 'GRID_KEY_UP', x = pc + 3, y = 7, midi_origin = true,
    }
    return { actions = actions }

  elseif msg.type == 'cc' and cc_on then
    -- Note: norns midi.to_msg uses 'cc' (not 'control_change') and field 'cc'
    -- for the controller number, 'val' for the value.
    local cc_num = msg.cc
    local cc_val = msg.val or 0
    local map = M.MINILAB3_CC_MAP[cc_num]
    if map == nil then return { actions = actions } end

    if map.mode == 'absolute' then
      local scaled = M.scale_absolute_cc(cc_val, map.id)
      actions[#actions + 1] = {
        type = 'SET_PARAM', id = map.id, value = scaled, midi_origin = true,
      }
    elseif map.mode == 'relative_binary' then
      local delta = M.relative_binary_delta(cc_val)
      if delta ~= 0 then
        actions[#actions + 1] = {
          type = 'SET_PARAM_DELTA', id = map.id, delta = delta, midi_origin = true,
        }
      end
    elseif map.mode == 'press_action' then
      -- Press-only edge: ignore release (val == 0). Sustain pedal users
      -- still get one cycle per press.
      if cc_val >= 64 then
        if map.action_type == 'TOGGLE_PARAM' then
          actions[#actions + 1] = {
            type = 'TOGGLE_PARAM', id = map.toggle_id, midi_origin = true,
          }
        elseif map.action_type == 'CYCLE_VIEW_MODE' then
          actions[#actions + 1] = {
            type = 'CYCLE_VIEW_MODE', delta = 1, midi_origin = true,
          }
        elseif map.action_type == 'CYCLE_PARAM' then
          -- 2026-05-13: Hold button (CC 64) → cycle play_style.
          actions[#actions + 1] = {
            type = 'CYCLE_PARAM', id = map.cycle_id, delta = 1,
            midi_origin = true,
          }
        else
          actions[#actions + 1] = {
            type = map.action_type, midi_origin = true,
          }
        end
      end
    elseif map.mode == 'threshold' then
      local v = (cc_val >= (map.threshold or 64)) and map.hi_val or map.lo_val
      actions[#actions + 1] = {
        type = 'SET_PARAM', id = map.id, value = v, midi_origin = true,
      }
    elseif map.mode == 'curated' then
      -- Fader sweeps through a curated list of bitmask states. Pick the
      -- corresponding bitmask value, emit SET_PARAM. The kernel SET_PARAM
      -- handler updates state.chord_name as a live preview without
      -- recomputing audible sounding_notes (see state.lua 2026-05-12).
      local states = (map.curve == 'spicy') and M.CURATED_SPICY_STATES or M.CURATED_NORMAL_STATES
      local idx = M.curated_index(cc_val, #states)
      local target_mask = states[idx].mask
      actions[#actions + 1] = {
        type = 'SET_PARAM', id = map.id, value = target_mask, midi_origin = true,
      }
    end
    return { actions = actions }
  end

  -- pitchbend / aftertouch / clock / sysex etc. not handled — return empty.
  return { actions = actions }
end

--- Legacy single-action shim. Returns the FIRST action from translate_event_many
-- (or nil if none). Existing tests + the previous integration call this.
-- Multi-action paths (pad maj7/min7) lose the extension SET_PARAM through this
-- shim — callers wanting full output use translate_event_many directly.
function M.translate_event(msg, ch_filter, t_sec)
  local r = M.translate_event_many(msg, ch_filter, {
    pad_channel = pad_channel,   -- NB: closes over the module-local at translate time
    pad_enabled = pad_enabled,
    cc_enabled  = cc_enabled,
    t_sec       = t_sec,
  })
  return r.actions[1]
end

-- ---------------------------------------------------------------------------
-- Connect / event-bind side (touches norns globals; not in pure tests)
-- ---------------------------------------------------------------------------

function M.set_dispatch(fn)        dispatch_fn = fn end
function M.set_time_fn(fn)         time_fn = fn end
function M.set_channel_filter(ch)  channel_filter = ch or 0 end
function M.set_pad_channel(ch)     pad_channel = ch or M.DEFAULT_PAD_CHANNEL end
function M.set_pad_enabled(b)      pad_enabled = (b ~= false) end
function M.set_cc_enabled(b)       cc_enabled = (b ~= false) end
function M.set_diagnostic_log(b)   diagnostic_log = (b == true) end

--- Connect (or re-connect) to a midi vport. Idempotent.
function M.connect(vport)
  if vport == nil then return end
  if device ~= nil then device.event = nil end
  device = midi.connect(vport)
  if device == nil then return end
  device.event = function(data)
    if dispatch_fn == nil then return end
    local msg = midi.to_msg(data)
    if diagnostic_log and msg ~= nil then
      print(string.format('crocus midi: type=%s ch=%s note=%s vel=%s cc=%s val=%s',
        tostring(msg.type), tostring(msg.ch), tostring(msg.note),
        tostring(msg.vel), tostring(msg.cc), tostring(msg.val)))
    end
    local t_sec = time_fn and time_fn() or nil
    local r = M.translate_event_many(msg, channel_filter, {
      pad_channel = pad_channel,
      pad_enabled = pad_enabled,
      cc_enabled  = cc_enabled,
      t_sec       = t_sec,
    })
    for _, action in ipairs(r.actions) do
      dispatch_fn(action)
    end
  end
end

function M.cleanup()
  if device ~= nil then
    device.event = nil
    device = nil
  end
  dispatch_fn = nil
end

function M.is_connected() return device ~= nil end

return M
