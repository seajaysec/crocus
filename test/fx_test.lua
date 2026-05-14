-- scripts/crocus/test/fx_test.lua
-- Tier A (2026-05-13). Unit tests for the audio/fx module. Mocks audio +
-- softcut just enough to verify the on/off transitions and call routing.

local assert_eq = require('assert_eq')

-- ─── Mock norns audio + softcut globals ──────────────────────────────

local audio_calls = {}
local softcut_calls = {}

local function reset_calls()
  audio_calls = {}
  softcut_calls = {}
end

audio = audio or {}
audio.rev_on  = function() table.insert(audio_calls, {'rev_on'}) end
audio.rev_off = function() table.insert(audio_calls, {'rev_off'}) end
audio.comp_on  = function() table.insert(audio_calls, {'comp_on'}) end
audio.comp_off = function() table.insert(audio_calls, {'comp_off'}) end
audio.level_eng_rev = function(v) table.insert(audio_calls, {'level_eng_rev', v}) end
audio.level_eng_cut = function(v) table.insert(audio_calls, {'level_eng_cut', v}) end
audio.level_adc_cut = function(v) table.insert(audio_calls, {'level_adc_cut', v}) end
audio.level_tape_cut = function(v) table.insert(audio_calls, {'level_tape_cut', v}) end
audio.comp_mix = function(v) table.insert(audio_calls, {'comp_mix', v}) end
audio.rev_param = function(name, v) table.insert(audio_calls, {'rev_param', name, v}) end

softcut = softcut or {}
local sc_methods = {
  'enable', 'buffer', 'level', 'loop', 'loop_start', 'loop_end', 'position',
  'rate', 'fade_time', 'rec', 'play', 'rec_level', 'pre_level',
  'level_input_cut', 'pan', 'buffer_clear',
}
for _, name in ipairs(sc_methods) do
  softcut[name] = function(...)
    local args = { name }
    for _, a in ipairs({...}) do args[#args + 1] = a end
    table.insert(softcut_calls, args)
  end
end

local fx = require('fx')

-- ─── Helpers ─────────────────────────────────────────────────────────

local function has_audio_call(name, ...)
  local needle = { name, ... }
  for _, call in ipairs(audio_calls) do
    if call[1] == name then
      local ok = true
      for i, v in ipairs(needle) do
        if call[i] ~= v then ok = false; break end
      end
      if ok then return true end
    end
  end
  return false
end

local function last_audio_call(name)
  for i = #audio_calls, 1, -1 do
    if audio_calls[i][1] == name then return audio_calls[i] end
  end
  return nil
end

local function reset_fx()
  fx._initialized = false
  fx._reverb_on = false
  fx._comp_on = false
  fx._delay_on = false
  reset_calls()
end

-- ─── Tests ───────────────────────────────────────────────────────────

local T = {}

function T.test_init_starts_everything_off()
  reset_fx()
  fx.init()
  assert_eq.eq(fx._test_get_state().initialized, true)
  assert(has_audio_call('rev_off'), 'plate reverb should start off')
  assert(has_audio_call('comp_off'), 'compressor should start off')
  assert(has_audio_call('level_eng_cut', 0), 'eng→cut send starts at 0')
end

function T.test_apply_reverb_send_zero_does_not_turn_on()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_reverb_send(0)
  assert(not has_audio_call('rev_on'), '0 send must not turn rev on')
  assert_eq.eq(fx._test_get_state().reverb_on, false)
end

function T.test_apply_reverb_send_positive_turns_on()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_reverb_send(0.3)
  assert(has_audio_call('rev_on'), 'positive send turns rev on')
  local c = last_audio_call('level_eng_rev')
  assert_eq.eq(c[2], 0.3, 'send level forwarded verbatim')
  assert_eq.eq(fx._test_get_state().reverb_on, true)
end

function T.test_apply_reverb_send_back_to_zero_turns_off()
  reset_fx()
  fx.init()
  fx.apply_reverb_send(0.5)
  reset_calls()
  fx.apply_reverb_send(0)
  assert(has_audio_call('rev_off'), 'send=0 turns rev off')
  assert_eq.eq(fx._test_get_state().reverb_on, false)
end

function T.test_apply_reverb_send_clamps()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_reverb_send(1.5)
  local c = last_audio_call('level_eng_rev')
  assert_eq.eq(c[2], 1, 'clamps to 1')
  reset_calls()
  fx.apply_reverb_send(-0.5)
  assert(has_audio_call('rev_off'), 'negative clamps to 0 → off')
end

function T.test_apply_reverb_decay_forwards_to_rev_param()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_reverb_decay(4.0)
  assert(has_audio_call('rev_param', 'mid_rt60', 4.0))
end

function T.test_apply_comp_mix_zero_does_not_turn_on()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_comp_mix(0)
  assert(not has_audio_call('comp_on'))
  assert_eq.eq(fx._test_get_state().comp_on, false)
end

function T.test_apply_comp_mix_positive_turns_on()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_comp_mix(0.7)
  assert(has_audio_call('comp_on'))
  local c = last_audio_call('comp_mix')
  assert_eq.eq(c[2], 0.7)
end

function T.test_apply_delay_feedback_zero_does_not_engage()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_delay_feedback(0)
  assert(not has_audio_call('level_eng_cut', 1.0),
    'feedback=0 must not engage send')
  assert_eq.eq(fx._test_get_state().delay_on, false)
end

function T.test_apply_delay_feedback_positive_engages()
  reset_fx()
  fx.init()
  reset_calls()
  fx.apply_delay_feedback(0.4)
  assert(has_audio_call('level_eng_cut', 1.0),
    'feedback>0 engages eng→cut send')
  assert_eq.eq(fx._test_get_state().delay_on, true)
end

function T.test_apply_delay_feedback_clamps_to_95()
  reset_fx()
  fx.init()
  fx.apply_delay_feedback(0.999)
  -- pre_level call captured in softcut_calls; verify last write
  local last = nil
  for i = #softcut_calls, 1, -1 do
    if softcut_calls[i][1] == 'pre_level' then last = softcut_calls[i]; break end
  end
  assert_eq.eq(last[3], 0.95, 'pre_level clamped to 0.95')
end

function T.test_apply_delay_time_sets_loop_end()
  reset_fx()
  fx.init()
  fx.apply_delay_time(0.5)
  local last = nil
  for i = #softcut_calls, 1, -1 do
    if softcut_calls[i][1] == 'loop_end' then last = softcut_calls[i]; break end
  end
  assert_eq.eq(last[3], 0.5)
end

function T.test_apply_delay_time_clamps()
  reset_fx()
  fx.init()
  fx.apply_delay_time(5)
  local last = nil
  for i = #softcut_calls, 1, -1 do
    if softcut_calls[i][1] == 'loop_end' then last = softcut_calls[i]; break end
  end
  assert_eq.eq(last[3], 2, 'delay time clamped to 2s')
end

function T.test_cleanup_kills_everything()
  reset_fx()
  fx.init()
  fx.apply_reverb_send(0.5)
  fx.apply_comp_mix(0.5)
  fx.apply_delay_feedback(0.5)
  reset_calls()
  fx.cleanup()
  assert(has_audio_call('rev_off'))
  assert(has_audio_call('comp_off'))
  assert(has_audio_call('level_eng_rev', 0))
  assert(has_audio_call('level_eng_cut', 0))
  local s = fx._test_get_state()
  assert_eq.eq(s.reverb_on, false)
  assert_eq.eq(s.comp_on, false)
  assert_eq.eq(s.delay_on, false)
end

return T
