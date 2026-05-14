-- scripts/crocus/lib/audio/fx.lua
-- Tier A (crocus-spec-alignment §14, Orchid spec §14, 2026-05-13).
--
-- Three FX sends backed by norns built-ins + a single softcut voice:
--   * Reverb     — norns plate reverb (audio.rev_*).
--                  reverb_send drives audio.level_eng_rev; > 0 turns the
--                  plate on, == 0 turns it off (cheap CPU win).
--                  reverb_decay drives audio.rev_param('mid_rt60', s).
--   * Compressor — norns soft-clip compressor (audio.comp_*).
--                  comp_mix is the only exposed control (one-knob design
--                  matching the existing reverb_send shape).
--   * Delay      — softcut voice 1 with self-feedback. Cheap mono send.
--                  delay_time = loop length in seconds (free-run, no
--                  BPM sync v1 — clean addition for v2).
--                  delay_feedback = pre_level (1.0 = infinite echo).
--
-- Why direct API calls over a new SuperCollider engine: the script
-- already has nb voices doing the audio work. A separate engine would
-- mean swapping nb out, breaking the existing chord pipeline. Building
-- atop `audio.*` (built-in plate + comp) and softcut (norns built-in
-- buffer engine) means zero engine-side work, zero SC code, and a clean
-- send-bus architecture: nb voices → engine output → built-in FX bus.
--
-- Spec deviations:
--   * No "Drum FX" submenu (spec §14.1) — drum voices route through the
--     same engine bus as chord voices, so the FX apply uniformly. A
--     per-bus separation would require additional softcut routing; punt
--     for now.
--   * Single mono delay rather than stereo (spec doesn't mandate; saves
--     one softcut voice for future Loop Mode).
--   * No FX lock (spec §14.1 — sound-preset interaction). Crocus has no
--     Sound Preset system (PSETs replace it), so the lock concept is
--     N/A.

local M = {}

-- ─── Module state ────────────────────────────────────────────────────
M._initialized = false
M._reverb_on   = false   -- mirrors audio.rev_on/rev_off state
M._comp_on     = false   -- mirrors audio.comp_on/comp_off state
M._delay_on    = false   -- mirrors softcut voice 1 enable state

-- ─── Public API ──────────────────────────────────────────────────────

--- Initialize the FX bus. Idempotent across script reloads. Sets up
-- softcut voice 1 with a 2-second mono loop primed for delay. Built-in
-- reverb/comp stay OFF until apply_reverb_send / apply_comp_mix flip
-- them on (CPU savings — they cost ~1% each when active).
function M.init()
  -- Reverb: start OFF; the level_eng_rev send is 0 by default.
  if audio and audio.rev_off then
    pcall(function() audio.rev_off() end)
    M._reverb_on = false
  end

  -- Compressor: start OFF.
  if audio and audio.comp_off then
    pcall(function() audio.comp_off() end)
    M._comp_on = false
  end

  -- Softcut voice 1 — delay bus. Configured once at init; per-param
  -- updates only tweak loop length + pre_level + send level (cheap).
  if softcut ~= nil then
    pcall(function()
      -- Route engine bus → softcut input. The send level is 0 by
      -- default; apply_delay_feedback flips it to 1 when delay engages.
      audio.level_eng_cut(0)
      audio.level_adc_cut(0)
      audio.level_tape_cut(0)

      softcut.enable(1, 1)
      softcut.buffer(1, 1)
      softcut.level(1, 1.0)              -- voice→main output gain (wet)
      softcut.loop(1, 1)                 -- enable loop
      softcut.loop_start(1, 0)
      softcut.loop_end(1, 2.0)           -- 2s default (matches param max)
      softcut.position(1, 0)
      softcut.rate(1, 1.0)
      softcut.fade_time(1, 0.05)
      softcut.rec(1, 1)
      softcut.play(1, 1)
      softcut.rec_level(1, 1.0)
      softcut.pre_level(1, 0)            -- feedback starts at 0 (off)
      softcut.level_input_cut(1, 1, 1.0)
      softcut.level_input_cut(2, 1, 1.0) -- also pull right channel into mono
      softcut.pan(1, 0)
      softcut.buffer_clear()
    end)
    M._delay_on = false
  end

  M._initialized = true
end

--- Apply reverb send level (0..1).
-- > 0 turns the plate on (if currently off); == 0 turns it off (CPU win).
function M.apply_reverb_send(v)
  if not M._initialized then return end
  v = v or 0
  if v < 0 then v = 0 elseif v > 1 then v = 1 end
  if audio == nil then return end
  if v > 0 and not M._reverb_on then
    pcall(function() audio.rev_on() end)
    M._reverb_on = true
  elseif v <= 0 and M._reverb_on then
    pcall(function() audio.rev_off() end)
    M._reverb_on = false
  end
  if M._reverb_on then
    pcall(function() audio.level_eng_rev(v) end)
  end
end

--- Apply reverb decay (mid_rt60 in seconds).
function M.apply_reverb_decay(s)
  if not M._initialized then return end
  s = s or 2.5
  if s < 0.1 then s = 0.1 end
  if audio == nil or audio.rev_param == nil then return end
  pcall(function() audio.rev_param('mid_rt60', s) end)
end

--- Apply compressor mix (0..1). > 0 turns the comp on; == 0 turns off.
function M.apply_comp_mix(v)
  if not M._initialized then return end
  v = v or 0
  if v < 0 then v = 0 elseif v > 1 then v = 1 end
  if audio == nil then return end
  if v > 0 and not M._comp_on then
    pcall(function() audio.comp_on() end)
    M._comp_on = true
  elseif v <= 0 and M._comp_on then
    pcall(function() audio.comp_off() end)
    M._comp_on = false
  end
  if M._comp_on then
    pcall(function() audio.comp_mix(v) end)
  end
end

--- Apply delay time (seconds, 0..2). Resets the softcut loop length.
function M.apply_delay_time(s)
  if not M._initialized then return end
  s = s or 0.375
  if s < 0.001 then s = 0.001 elseif s > 2 then s = 2 end
  if softcut == nil then return end
  pcall(function()
    softcut.loop_end(1, s)
    -- Defensive: nudge position back if it has wandered past the new end.
    -- Without this, shortening the loop while delay is running can leave
    -- the playhead in a dead zone until the loop wraps.
    softcut.position(1, 0)
  end)
end

--- Apply delay feedback (0..0.95). Drives softcut pre_level (echo tail
-- preservation). > 0 also flips the engine→softcut send on so audio
-- actually reaches the delay buffer; == 0 cuts the send (CPU win, and
-- silences the delay tail cleanly).
function M.apply_delay_feedback(v)
  if not M._initialized then return end
  v = v or 0
  if v < 0 then v = 0 elseif v > 0.95 then v = 0.95 end
  if softcut == nil or audio == nil then return end
  if v > 0 and not M._delay_on then
    pcall(function() audio.level_eng_cut(1.0) end)
    M._delay_on = true
  elseif v <= 0 and M._delay_on then
    pcall(function() audio.level_eng_cut(0) end)
    M._delay_on = false
  end
  -- pre_level is the buffer self-feedback amount. Map 0..0.95 directly.
  pcall(function() softcut.pre_level(1, v) end)
end

--- Mute the delay send + force level_eng_rev to 0 + comp_off + rev_off.
-- For cleanup() so a script reload doesn't leave the buffer ringing.
function M.cleanup()
  if not M._initialized then return end
  if audio ~= nil then
    pcall(function() audio.rev_off() end)
    pcall(function() audio.comp_off() end)
    pcall(function() audio.level_eng_rev(0) end)
    pcall(function() audio.level_eng_cut(0) end)
  end
  if softcut ~= nil then
    pcall(function()
      softcut.pre_level(1, 0)
      softcut.buffer_clear()
    end)
  end
  M._reverb_on = false
  M._comp_on = false
  M._delay_on = false
end

-- ─── Test seam (kernel-test only) ────────────────────────────────────
function M._test_get_state()
  return {
    initialized = M._initialized,
    reverb_on = M._reverb_on,
    comp_on = M._comp_on,
    delay_on = M._delay_on,
  }
end

return M
