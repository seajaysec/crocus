-- scripts/crocus/lib/kernel/param_spec.lua
-- Canonical kernel-param table: id, range, default, step, label. PARAM_IDS
-- preserves declaration order — iterate via ipairs(PARAM_IDS), never
-- pairs(PARAMS). Pure data; no norns globals. Lua 5.3 (norns matron).

local M = {}

-- Declaration order matches Object.keys(PARAMS) in param_spec.ts exactly. 29 entries.
-- Phase 14 net: 28 (Phase 13 surface) + 1 (view_mode added for screen view dispatcher) = 29.
M.PARAM_IDS = {
  'root',
  'chord_type',
  -- Phase 13 (D-07): legacy 'extension' int param REMOVED — extensions_normal /
  -- extensions_spicy bitfields take over.
  'voicing_dial',
  -- Phase 3 (CLEANUP-03 2026-05-10): bass_dial restored as octave offset.
  'bass_dial',
  -- Modal-scales refactor (2026-05-11): replaced single-axis `scale` param
  -- (0..10, included Chromatic) with two orthogonal axes — key_quality
  -- binary (0=Major, 1=Minor) and scale_mode per-family index. See
  -- reference/orchid-clones/findings/modal-scales-extension.md for design.
  -- Chromatic is dropped; key_mode=0 is the "no scale filtering" state.
  'key_quality',
  'scale_mode',
  'key_mode',
  -- Phase 5 reopen (2026-05-11): key_root_pc is the tonic of the active key
  -- mode (distinct from `root`, which is the pitch class of the currently
  -- played chord). Per Orchid spec §3 + §10.3, `resolve_key_mode_chord` uses
  -- `key_root_pc` as the reference for in-scale/out-of-scale snap when
  -- `key_mode = 1`. Updated only via Quick-Key (CONSUME_QUICK_KEY) or the
  -- Key screen (future E2/E3 binding); does NOT change per chord press.
  'key_root_pc',
  'octave',
  -- Audio params
  'filter_cutoff',
  'filter_resonance',
  'attack',
  'release',
  'detune',
  'reverb_send',
  'reverb_decay',
  'delay_time',
  'delay_feedback',
  -- Clock + arpeggiator params
  'bpm',
  'arp_enabled',
  'arp_mode',
  'arp_rate',
  -- Phase 13 (HIGH-2): bass_enabled gates engine_bridge bass voice (Phase 18).
  'bass_enabled',
  -- Schema versioning + v2 bitfield placeholders (Phase 9, plan 09-01)
  'schema_version',
  'extensions_normal',
  'extensions_spicy',
  -- CLEANUP-02 (2026-05-10): drop_state, voice_perm_offset, implied_omit
  -- removed (chord-shape modifiers deprecated per restructure proposal).
  'transpose',
  -- Phase 14 (VIEW-01): screen view dispatcher selection
  'view_mode',
  -- Phase 15 (PERF-01..09): performance-mode dispatch + lock
  'perf_mode',
  'strum_speed',
  'slop_amount',
  'pattern_id',
  -- Phase 4 (P4 / T4.1, 2026-05-11): orchid-alignment Pattern perf mode.
  -- pattern_id_perf 1..11 selects which placeholder pattern drives the
  -- chord-tone walk. Separate from `pattern_id` (drum-pattern selection).
  'pattern_id_perf',
  'perf_lock',
  -- Row-8/anchor spec (2026-05-04): diatonic chord-type hint toggle.
  'diatonic_hint',
  -- Wave F3 (2026-05-05): play-trigger mode toggle (row 7 col 16).
  'hold_mode',
  -- Phase 1 (P1 / T1.1, 2026-05-11): orchid-alignment play-style and
  -- extension-addition toggles. play_style 0=Simple, 1=Advanced, 2=Free.
  -- extension_addition 0=Add Note, 1=Play Chord. Orthogonal to hold_mode.
  'play_style',
  'extension_addition',
  -- Phase 2 (P2 / T2.1, 2026-05-11): orchid-alignment voicing v2.
  -- voicing_source 0=Crocus (legacy ±4 dial + voice-lead), 1=Orchid (60-step sequence).
  -- voicing_mode 0=Octave (single octave), 1=Split (pads right of split_index shift +12).
  -- voicing_split_index 0..15 grid column threshold for Split mode.
  'voicing_source',
  'voicing_mode',
  'voicing_split_index',
  -- Phase 3 (P3 / T3.1, 2026-05-11): orchid-alignment bass modes.
  -- bass_mode 0=Chords Only, 1=Unison, 2=Single Notes, 3=Solo.
  'bass_mode',
  -- Refocus phase 9 (2026-05-08): diagnostic overlay toggle. When 1, the
  -- live MIDI-tap held-set is overlaid on top of the active screen view
  -- alongside the kernel-intent sounding_notes for divergence diagnosis.
  'diagnostic_display',
  -- Phase 5 (P5 / T5.1, 2026-05-11): orchid-alignment.
  -- time_sig 0=4/4, 1=3/4, 2=6/8 (cycled by K3-long on the BPM+Beats screen
  -- per spec §5.3).
  -- modal_auto_dismiss_sec 0.5..10.0 (default 3.0) — Quick-Key Select and any
  -- future modal-gesture timeout duration in seconds (spec §5.4).
  'time_sig',
  'modal_auto_dismiss_sec',
  -- Tier A (crocus-spec-alignment §17 / Orchid spec §17, 2026-05-13):
  -- quantization for Strum / Slop / Harp per-note delays. Snap each
  -- t_offset_sec to the grid implied by the active division.
  --   0=none, 1=1/32, 2=1/16, 3=1/8, 4=1/4, 5=1/16t, 6=1/8t
  -- Triplet variants exist in spec §4.3 (snap_to_grid recognizes a trailing
  -- 't' for 3:2 ratio); we expose two of them. Pattern + Arp are NOT
  -- quantized because they're already BPM-locked to a discrete step rate.
  'quantization',
  -- Tier A (2026-05-13): compressor wet mix. Drives audio.comp_mix via
  -- lib/audio/fx.lua. Reverb/delay reuse the EXISTING dead params
  -- (reverb_send, reverb_decay, delay_time, delay_feedback) — only the
  -- comp param is new, since the previous v2 surface had no compressor.
  'compressor_mix',
}

M.PARAMS = {
  root             = { id = 'root',             min = 0,    max = 11,    default = 0,     step = 1,    label = 'Root' },
  chord_type       = { id = 'chord_type',       min = 0,    max = 7,     default = 2,     step = 1,    label = 'Chord Type' },
  -- Phase 13 (D-07): legacy `extension` PARAMS entry DELETED — bitfields take over.
  -- Refocus 2026-05-08: range clamped ±24 → ±4 to match the orchid clone
  -- stage-3 algorithm's natural bound (4 inversions / 4 spread tiers).
  -- PSET migration handles ±24 v1/v2 values (see migrate.lua v2→v3).
  --
  -- Phase 9-fix (audit 2026-05-11): nominal max widened -4..+4 → -4..60 so the
  -- schema's union covers BOTH source ranges (Crocus ±4, Orchid 0..60). The
  -- source-aware clamp at SET_PARAM (state.lua) narrows to the active source's
  -- effective range at clamp-time. Default raised 0 → 20 to match Orchid spec
  -- §3 default voicing_index (mid-register, v3.84 default per spec quote).
  voicing_dial     = { id = 'voicing_dial',     min = -4,   max = 60,    default = 20,    step = 1,    label = 'Voicing' },
  -- CLEANUP-03 (2026-05-10): bass_dial restored as octave offset on top of
  -- the fixed root-12 floor. Range ±2 covers four octaves of bass placement
  -- (-24 to +24 semitones from root). voicing.getBassNote multiplies by 12.
  bass_dial        = { id = 'bass_dial',        min = -2,   max = 2,     default = 0,     step = 1,    label = 'Bass Octave' },
  -- Modal-scales refactor (2026-05-11). See PARAM_IDS header.
  -- key_quality binary: 0=Major, 1=Minor. Quick-Key writes this; user can
  -- also flip it on the Key screen (E2).
  -- scale_mode per-family index. Max=5 covers Minor's 6-mode range (0..5);
  -- the SET_PARAM and OPTIONS_E3_DELTA handlers clamp on the fly via
  -- harmony.max_scale_mode(key_quality) so Major-key edits stay in 0..3.
  key_quality      = { id = 'key_quality',      min = 0,    max = 1,     default = 0,     step = 1,    label = 'Key Quality' },
  -- 2026-05-13 (user-requested): widened to 7 to cover Minor Pentatonic (6)
  -- and Blues (7). Major family is still 0..4 (Natural through Pentatonic);
  -- the SET_PARAM clamp via harmony.max_scale_mode narrows per-quality.
  scale_mode       = { id = 'scale_mode',       min = 0,    max = 7,     default = 0,     step = 1,    label = 'Scale Mode' },
  key_mode         = { id = 'key_mode',         min = 0,    max = 1,     default = 0,     step = 1,    label = 'Key Mode' },
  -- Phase 5 reopen (2026-05-11): tonic of the active key mode (Orchid §3 /
  -- §10.3). Distinct from `root` (per-chord played pc). Range 0..11 = C..B.
  key_root_pc      = { id = 'key_root_pc',      min = 0,    max = 11,    default = 0,     step = 1,    label = 'Key Root' },
  octave           = { id = 'octave',           min = 1,    max = 7,     default = 3,     step = 1,    label = 'Octave' },
  -- Audio params
  filter_cutoff    = { id = 'filter_cutoff',    min = 50,   max = 18000, default = 2500,  step = 1,    label = 'Cutoff' },
  filter_resonance = { id = 'filter_resonance', min = 0,    max = 1,     default = 0.2,   step = 0.01, label = 'Resonance' },
  attack           = { id = 'attack',           min = 0.001,max = 4,     default = 0.01,  step = 0.001,label = 'Attack' },
  release          = { id = 'release',          min = 0.01, max = 8,     default = 0.6,   step = 0.01, label = 'Release' },
  detune           = { id = 'detune',           min = 0,    max = 25,    default = 8,     step = 1,    label = 'Detune' },
  reverb_send      = { id = 'reverb_send',      min = 0,    max = 1,     default = 0.2,   step = 0.01, label = 'Reverb Send' },
  reverb_decay     = { id = 'reverb_decay',     min = 0.5,  max = 10,    default = 2.5,   step = 0.1,  label = 'Reverb Decay' },
  delay_time       = { id = 'delay_time',       min = 0,    max = 2,     default = 0.375, step = 0.001,label = 'Delay Time' },
  delay_feedback   = { id = 'delay_feedback',   min = 0,    max = 0.95,  default = 0.35,  step = 0.01, label = 'Delay Feedback' },
  -- Clock + arpeggiator params
  bpm              = { id = 'bpm',              min = 40,   max = 240,   default = 120,   step = 1,    label = 'BPM' },
  arp_enabled      = { id = 'arp_enabled',      min = 0,    max = 1,     default = 0,     step = 1,    label = 'Arp On' },
  arp_mode         = { id = 'arp_mode',         min = 0,    max = 3,     default = 0,     step = 1,    label = 'Arp Mode' },
  -- Wave F7-extended (2026-05-05 hardware-feedback round 2): max 3 → 8 to
  -- expose much-slower arp rates the user asked for. Indices 0..3 preserve
  -- v1 PSET semantics (1/4, 1/8, 1/16, 1/32 — same divisors as before);
  -- indices 4..8 add 1/2, 1/1, 2-bar, 4-bar, 8-bar pacing (divisors 2, 1,
  -- 0.5, 0.25, 0.125 in lib/perf/dispatcher.ARP_RATE_DIVISORS). Slow options
  -- appended at the END (not the front) so existing PSET arp_rate values
  -- migrate identity-mapped — a v1 PSET with arp_rate=0 still means 1/4.
  arp_rate         = { id = 'arp_rate',         min = 0,    max = 8,     default = 2,     step = 1,    label = 'Arp Rate' },
  -- Phase 13 (HIGH-2): bass_enabled toggled via row 7 col 9; gates engine_bridge bass voice.
  bass_enabled     = { id = 'bass_enabled',     min = 0,    max = 1,     default = 1,     step = 1,    label = 'Bass On' },
  -- Schema versioning + v2 bitfield placeholders (Phase 9).
  -- S3 (crocus-spec-alignment.md, 2026-05-11): bumped default 5 → 6 because
  -- the perf_mode enum REORDERS (STRUM_2OCT/ARP_2OCT slot in the middle,
  -- shifting SLOP/ARP/HARP/PATTERN to new positions). v5 PSETs storing e.g.
  -- perf_mode=2 (was SLOP) would silently reinterpret as STRUM_2OCT — the
  -- migrate.lua v6 gate hard-resets v5 payloads to defaults.
  schema_version    = { id = 'schema_version',    min = 1,    max = 99,    default = 6,     step = 1,    label = 'Schema Version' },
  extensions_normal = { id = 'extensions_normal', min = 0,    max = 15,    default = 0,     step = 1,    label = 'Extensions (normal)' },
  extensions_spicy  = { id = 'extensions_spicy',  min = 0,    max = 15,    default = 0,     step = 1,    label = 'Extensions (spicy)' },
  -- CLEANUP-02 (2026-05-10): drop_state / voice_perm_offset / implied_omit
  -- entries removed.
  transpose         = { id = 'transpose',         min = -12,  max = 12,    default = 0,     step = 1,    label = 'Transpose' },
  -- Phase 14 (VIEW-01): screen view dispatcher selection. Read by lib/ui/screen.lua
  -- dispatcher.
  -- Refocus 2026-05-08: 3 views (0=chord, 1=chord_keyboard, 2=hint); max clamped 7 → 2.
  -- Phase 6 (P6 / T6.1, 2026-05-11): orchid-alignment widens to 8 views per the
  -- canonical E1 cycle in spec §5.1 — 0=Home (chord_keyboard), 1=Geek Out,
  -- 2=Hint, 3=Perform, 4=Bass, 5=Key, 6=BPM+Beats, 7=Options.
  view_mode         = { id = 'view_mode',         min = 0,    max = 7,     default = 0,     step = 1,    label = 'View' },
  -- Phase 15 (PERF-01..09): performance-mode dispatch + lock. Read by
  -- lib/perf/dispatcher in tandem with the pure kernel.perf_mode.planEvents.
  -- Refocus 2026-05-08: contiguous 5-mode set (cut Strum2/Arp2/Pattern).
  -- Phase 4 (P4 / T4.1, 2026-05-11): orchid-alignment Pattern restored at index 5.
  -- S3 (crocus-spec-alignment.md, 2026-05-11): roster widens to 8 entries with
  -- STRUM_2OCT (=2) and ARP_2OCT (=5). Each 2-Oct variant slots immediately
  -- after its base mode so the perf_mode_minus/plus cycle order is musical:
  -- 0=off, 1=Strum, 2=Strum 2oct, 3=Slop, 4=Arp, 5=Arp 2oct, 6=Harp, 7=Pattern.
  perf_mode         = { id = 'perf_mode',         min = 0,    max = 7,     default = 0,     step = 1,    label = 'Perf Mode' },
  strum_speed       = { id = 'strum_speed',       min = 5,    max = 200,   default = 30,    step = 1,    label = 'Strum Speed' },
  slop_amount       = { id = 'slop_amount',       min = 0,    max = 1,     default = 0,     step = 0.01, label = 'Slop' },
  pattern_id        = { id = 'pattern_id',        min = 1,    max = 8,     default = 1,     step = 1,    label = 'Pattern' },
  -- Phase 4 (P4 / T4.1, 2026-05-11): orchid-alignment Pattern perf mode selector.
  -- 11 placeholder patterns (P1..P11) walked by `patterns.step(id, step, 'chord_tone')`.
  -- Separate from `pattern_id` which selects the drum walker pattern.
  pattern_id_perf   = { id = 'pattern_id_perf',   min = 1,    max = 11,    default = 1,     step = 1,    label = 'Pattern (perf)' },
  perf_lock         = { id = 'perf_lock',         min = 0,    max = 1,     default = 0,     step = 1,    label = 'Perf Lock' },
  -- Row-8/anchor spec (2026-05-04): when 1, chord-type pads brighten by diatonic
  -- quality of the current anchor's scale degree. Suppressed when anchor is
  -- off-scale or scale is chromatic. Default 1 (on).
  diatonic_hint     = { id = 'diatonic_hint',     min = 0,    max = 1,     default = 1,     step = 1,    label = 'Diatonic Hint' },
  -- Wave F3 (2026-05-05): play-trigger mode. 1 = strict/crocus (Wave E semantics
  -- — chord-type pad is the audio trigger, root row selects pitch). 0 = latch —
  -- root press triggers and latches the chord; same-root re-press stops it.
  -- Default 1 because crocus mode is the user's stated default.
  hold_mode         = { id = 'hold_mode',         min = 0,    max = 1,     default = 1,     step = 1,    label = 'Hold Mode' },
  -- Phase 1 (P1 / T1.1, 2026-05-11): orchid-alignment.
  --   play_style 0=Simple (chord-type pad gates trigger in strict; root press
  --     triggers in latch). 1=Advanced (either order triggers). 2=Free (root
  --     row plays bare notes — chord engine bypassed).
  --   extension_addition 0=Add Note (mid-chord extension press appends a
  --     single note without revoicing). 1=Play Chord (full recompute).
  play_style         = { id = 'play_style',         min = 0,    max = 2,     default = 0,     step = 1,    label = 'Play Style' },
  extension_addition = { id = 'extension_addition', min = 0,    max = 1,     default = 0,     step = 1,    label = 'Ext Addition' },
  -- Phase 2 (P2 / T2.1, 2026-05-11): orchid-alignment voicing v2.
  -- voicing_source: 0=Crocus (existing apply_voicing ±4 dial + voice-lead),
  --                 1=Orchid (60-step generate_voicing_sequence; dial range 0..60).
  -- voicing_mode: 0=Octave (no pad-position shift), 1=Split (pads right of split shift +12).
  -- voicing_split_index: grid column threshold for Split mode (0..15).
  -- Phase 9-fix (audit 2026-05-11): default flipped 0 → 1 (Orchid). The Orchid
  -- voicing algorithm matches the published Visualizer table (spec §7 + the
  -- companion orchid-voicings-tables.md) and is the canonical "Orchid + more"
  -- behavior. Source=0 (Crocus) remains available for users preferring the
  -- legacy voice-leading algorithm; it is no longer the default.
  voicing_source       = { id = 'voicing_source',       min = 0,    max = 1,     default = 1,     step = 1,    label = 'Voicing Src' },
  voicing_mode         = { id = 'voicing_mode',         min = 0,    max = 1,     default = 0,     step = 1,    label = 'Voicing Mode' },
  voicing_split_index  = { id = 'voicing_split_index',  min = 0,    max = 15,    default = 8,     step = 1,    label = 'Split Index' },
  -- Phase 3 (P3 / T3.1, 2026-05-11): orchid-alignment bass mode.
  -- 0=Chords Only (bass at chord_root - 12; default — current behavior).
  -- 1=Unison (bass follows the played pad's pc/octave_offset; relevant when
  --   key_mode nudges out-of-key notes).
  -- 2=Single Notes (bass plays alongside chord; bare-root press without
  --   chord-type held → bass-only, no chord engine).
  -- 3=Solo (bass plays from chord engine; main chord synth muted).
  bass_mode            = { id = 'bass_mode',            min = 0,    max = 3,     default = 0,     step = 1,    label = 'Bass Mode' },
  -- Refocus phase 9 (2026-05-08): diagnostic display toggle.
  -- 0 = off (default), 1 = on. Phase 6 (P6 / T6.6, 2026-05-11): the
  -- diagnostic display moved INTO the Geek Out view (was a separate overlay
  -- on top of every view). When = 1, the Geek Out view (view_mode = 1)
  -- renders a top-row kernel-intent vs MIDI-tap divergence line.
  diagnostic_display = { id = 'diagnostic_display', min = 0,    max = 1,     default = 0,     step = 1,    label = 'Diagnostic Display' },
  -- Phase 5 (P5 / T5.1, 2026-05-11): orchid-alignment.
  -- time_sig: 0=4/4, 1=3/4, 2=6/8. K3-long on BPM+Beats screen cycles 0→1→2→0.
  -- modal_auto_dismiss_sec: timeout for Quick-Key Select + any future modal
  --   gesture (spec §5.4). Range 0.5..10s, step 0.5, default 3s.
  time_sig             = { id = 'time_sig',             min = 0,    max = 2,     default = 0,     step = 1,    label = 'Time Sig' },
  modal_auto_dismiss_sec = { id = 'modal_auto_dismiss_sec', min = 0.5,  max = 10.0,  default = 3.0,   step = 0.5,  label = 'Modal Timeout' },
  -- Tier A (2026-05-13). Index = M.QUANTIZATION_LABELS slot:
  --   0='none' (pass-through), 1='1/32', 2='1/16', 3='1/8', 4='1/4',
  --   5='1/16t', 6='1/8t' (triplets).
  quantization         = { id = 'quantization',         min = 0,    max = 6,     default = 0,     step = 1,    label = 'Quantization' },
  -- Tier A (2026-05-13): compressor wet-mix. Drives audio.comp_mix via
  -- lib/audio/fx.lua. Single-knob design matching the existing reverb_send.
  -- Default 0 = compressor OFF (no CPU cost when unused).
  compressor_mix       = { id = 'compressor_mix',       min = 0,    max = 1,     default = 0,     step = 0.01, label = 'Comp Mix' },
}

--- Returns a state object with every param set to its default value.
-- Mirrors createDefaultState() in param_spec.ts.
function M.createDefaultState()
  local state = {}
  for _, id in ipairs(M.PARAM_IDS) do
    state[id] = M.PARAMS[id].default
  end
  return state
end

-- Norns-namespace prefix for every crocus-registered param ID. Internal
-- kernel keys stay bare (state.params.root, .key_mode, etc.); the prefix
-- is applied ONLY at the registration boundary in crocus.lua so norns'
-- global params namespace never sees a generic id like 'key_mode',
-- 'bpm', 'octave', 'voice', 'arp_mode', 'bass_dial', 'attack',
-- 'release', etc. — those collide with iiitoii and other multi-mod
-- loaders that register many nb voices as siblings under one script.
M.NORNS_PREFIX = 'crocus_'

--- Apply the crocus norns-id prefix to a bare kernel id.
-- @param id string|nil  bare kernel/EP/MV/DV id, or nil
-- @return string|nil    prefixed id (or nil if input was nil)
function M.norns_id(id)
  if id == nil then return nil end
  return M.NORNS_PREFIX .. id
end

return M
