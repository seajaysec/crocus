# crocus

*A chord-matrix instrument for Monome norns + 128 grid.*

> ⚠️ **Pre-release.** Crocus is being played daily on hardware and the v2 feature set is functional, but I'm still ironing out known edge-case bugs ahead of the v2.0 tag and the llllllll.co thread. Expect rough edges. Issues welcome at [github.com/seajaysec/crocus/issues](https://github.com/seajaysec/crocus/issues).

![cover](grid-closeup.png)

Crocus turns the norns + grid into a chord-matrix instrument inspired by the Telepathic Instruments Orchid hardware. Pick a root, a chord type, an extension; turn the voicing dial; play. Independent clean-room reimplementation built from public material (vendor product page, manuals, and community references) — no firmware, schematics, or sample content from the original hardware were referenced.

## Documentation

- **[Manual](https://seajaysec.github.io/crocus/manual.html)** — full operating guide, per-cell reference, screen-by-screen walkthrough
- **[Hardware verification checklist](https://seajaysec.github.io/crocus/verify.html)** — V1–V5 smoke tests
- **[Landing page](https://seajaysec.github.io/crocus/)** — entry point with links

## What v2 is

Crocus v2 is a substantial behavioral realignment to Orchid's design DNA. Highlights:

- **Polyphonic root pads with active-root promotion** (strict mode). Hold two roots, the most-recent sounds; release it and the previously-held one resumes.
- **Extension `Add Note` mode** (default) emits a single new note when you press an extension while a chord is already sounding — the voiced chord stays put. Toggle to `Play Chord` for full chord retrigger.
- **Three trigger ordering styles**: Simple (chord-type-pad first), Advanced (either order), Free (direct nb-voice notes, no chord engine).
- **Two voicing engines**: Crocus (voice-leading ±4 dial) or Orchid (0..60 published-table voicings) — switch on the fly.
- **Octave / Split voicing modes**. Split shifts the chord +12 for root pads to the right of a configurable split point.
- **Four bass modes**: Chords Only / Unison / Single Notes / Solo.
- **Six performance modes**: off / strum / slop / arp / harp / pattern (11 chord-tone patterns).
- **Modal scales on a separate axis**. `key_quality` is the Major/Minor binary; `scale_mode` chooses the modal flavor (10 total — 4 Major × 6 Minor families). Quick-Key preserves the modal selection across key changes.
- **Eight dedicated screens** via E1 cycle: Chord+Keyboard / Geek Out / Hint / Perform / Bass / Key / BPM+Beats / Options.
- **Quick-Key Select** for one-gesture key changes (K2-long on Home or Key screen).
- **Reset-to-defaults** gesture (pair-held bass dial ± for ≥ 2 sec) plus Options-screen entry.
- **Polymetric drum patterns**: drum + chord-tone Pattern walkers wrap at each pattern's own step count; `time_sig` only affects the metronome and Loop count-in. Drift between mismatched meters is intentional polymeter.

> **v1 PSETs are not compatible.** They are hard-reset on load (look for `crocus: pre-v2 PSET reset to defaults` in the maiden REPL). Re-save your performance setups under v2.

## Requirements

- Norns running recent firmware.
- Monome 128 (16×8) grid (Oxi One in monome mode also works — this is the development hardware).
- nb framework installed for synth voice dispatch. PolyPerc ships with norns; MollyThePoly, MxSynths, Hieroglyphics, etc. install via `;install` in maiden.

## Install

```
;install https://github.com/seajaysec/crocus
```

In maiden, paste the above into the matron console and hit return. Reboot norns when prompted, then load `crocus` from SELECT.

## Quick start

1. **Pick a synth voice.** PARAMS > crocus > Audio > voice. On first load crocus auto-picks something polyphonic (typically PolyPerc).
2. **Press a chord-type pad and a root pad.** Hold any of the eight chord-type pads (rows 1–2 cols 1–4) and tap a root pad on row 8. You hear a chord.
3. **Turn E2 to change voicing, E3 to change octave.** The screen shows the chord name and the voicing dial position.
4. **Press an extension pad** (rows 4 + 5 cols 1–4) while the chord sounds. With the default `Add Note` mode, you hear a single new note added to the chord. Release the extension pad — that one note drops out.
5. **Cycle E1 to visit other screens.** Geek Out shows everything the kernel knows; Hint suggests next chords; Perform / Bass / Key / BPM+Beats expose per-domain controls; Options is the linear settings list.

## Grid layout

The grid is 16 cols wide × 8 rows tall. Bottom-up:

| Row | Zone | What pressing does |
|----|----|----|
| 8 | root row | 16 root cells. Cell at col 4 is the C anchor; cells to the left/right are ±semitones. Cols 13–16 wrap chromatically to the next octave. |
| 7 | reserved | empty (free for v3) |
| 6 | master row | perf± / play_style cycle / voicing± / key_mode toggle / octave± / shift stub / hold-mode toggle |
| 5 | spicy extensions + voicing-mode toggle | cols 1–4: ♭9, 11, ♯11, ♭13 · col 14: voicing_mode (Octave/Split) |
| 4 | normal extensions | cols 1–4: m7, M7, 9, 13 |
| 3 | bass cluster | bass_dial± · bass_voice± · bass-on toggle |
| 2 | normal chord types + arp cluster | cols 1–4: dim, min, maj, sus4 · arp rate± · arp mode± · arp on |
| 1 | spicy chord types + drum cluster | cols 1–4: aug, m7♭5, m♯5, sus2 · beat div± · beats vol± · beat pattern± · beats on |

Phase 8 master-row additions (the four single-cell controls):

- **R6 col 8** — `play_style_cycle`: cycles Simple → Advanced → Free. Three-tier brightness (DIM/MID/ACTIVE).
- **R6 col 11** — `key_mode_toggle`: flips diatonic snap on/off (binary).
- **R6 col 14** — `shift_stub`: reserved for v3 Loop+Shift; no-op for v2.
- **R5 col 14** — `voicing_mode_toggle`: flips Octave/Split.

See the [manual](https://seajaysec.github.io/crocus/manual.html) for the full per-cell reference.

## Norns controls

- **E1** — cycle screen view (Chord+Keyboard → Geek Out → Hint → Perform → Bass → Key → BPM+Beats → Options → wrap).
- **E2 / E3** — per-screen. On Home/Geek Out, E2 = `voicing_dial`, E3 = `octave`. Each dedicated screen rebinds E2/E3 to its own primary/secondary value (see the manual).
- **K2 short** — per-screen. On Home, no binding. On dedicated screens it toggles the screen's primary boolean (bass-on, key-mode, beats-running, Options confirm) or cycles a secondary (arp mode, Hint page).
- **K2 long** — enter Quick-Key Select on Home or Key screen.
- **K3 long** — per-screen `perf_lock` toggle (BPM+Beats: cycles `time_sig` instead).
- **K3 + E3 turn** — alt-mode encoder. From most screens this adjusts `arp_rate`.

## Voices

Crocus uses the [nb (Nota Bene)](https://github.com/sixolet/nb) framework to dispatch chord notes to whichever synth voice you pick. Open PARAMS > crocus > Audio > voice and select any installed nb-compatible voice — every connected MIDI port shows up automatically, and any installed nb mod adds its synths (PolyPerc, MollyThePoly, Hieroglyphics, MxSynths, Crow, JF, etc.). Each voice is a self-contained world of sound design; crocus contributes the harmonic logic and UI on top.

A separate `bass voice` picker routes the bass channel to its own voice (or `— share with chord —` to use the chord player). A third `drum voice` picker routes the Beats engine.

The `engines` group exposes a per-player ON/OFF toggle — turn off voices you don't want cluttering the picker.

Architectural inspiration: [dreamsequence](https://github.com/dstroud/dreamsequence) by @dstroud, which uses the same per-voice routing pattern.

## How it works (brief)

Crocus has three layers:

1. **Pure-logic kernel** (`lib/kernel/*.lua`) — no norns globals, no audio APIs. All state mutation flows through a single `dispatch(state, action) → new_state` reducer. Modules:
   - `harmony.lua` — chord interval tables, scale data, modal scale flavors
   - `voicing.lua` + `voicing_orchid.lua` — dual voicing dispatch (crocus voice-leading vs orchid published table)
   - `grid_layout.lua` — grid surface map (cell → zone → action) + per-zone brightness rules
   - `param_spec.lua` — single source of truth for param defaults, ranges, options, namespace prefix
   - `state.lua` — the pure reducer; every action (`GRID_KEY_DOWN`, `SET_PARAM`, `RESET_TO_DEFAULTS`, …) lands here
   - `undo.lua` — undo/redo ring
   - `migrate.lua` — PSET schema versioning + v1 hard-reset gate
   - `chord_suggestions.lua` — Hint screen content (diatonic + modal interchange)
   - `ext_note_map.lua` — per-extension note pairing for Add Note mode (extension press → matched note-off on release)
   - `active_root.lua` — root-press promotion stack for strict mode
   - `perf_mode.lua` — `planEvents` for strum / slop / arp / pattern / harp
2. **Norns adapters** (`lib/ui/*.lua`, `lib/io/input.lua`) — screen drawing, grid LED rendering, encoder/key/grid event mapping into kernel actions.
3. **nb voice dispatch** (`lib/audio/engine_bridge.lua` + vendored `lib/nb/`) — instead of a custom SuperCollider engine, the bridge diffs successive kernel states and emits ordered `player:note_off` → `player:note_on` calls to whichever nb-compatible voice the user selected. All sound design is owned by the chosen player.

Tested via a plain-Lua test runner: `lua test/runner.lua` (542 tests, no norns dependencies).

## Reset & clean break

Existing v1 PSETs are hard-reset to defaults on load — schema_version < 5 detects as pre-v2 and triggers `RESET_TO_DEFAULTS`. Two manual reset gestures:

- Pair-hold R3 col 9 + R3 col 10 (the bass-dial ± cells) for ≥ 2 seconds → log line `crocus: reset to defaults via pair-held bass_dial` appears in maiden; every param snaps to its default. K2 undo restores the pre-reset state.
- E1 to the Options screen → scroll E2 to "Reset to defaults" → K2 confirms → same effect.

## Credits

- **nb (Nota Bene)** by [@sixolet](https://github.com/sixolet/nb) — voice-dispatch framework that lets crocus hand off note events to any installed nb-compatible synth. Vendored at `lib/nb/`. MIT.
- **dreamsequence** by [@dstroud](https://github.com/dstroud/dreamsequence) — voicing dial algorithm pattern (`transform_chord()`), chord/scale data tables, and the architectural reference for nb-based per-voice routing. GPL-3.0; behaviorally adapted (re-implemented from spec, not verbatim copied).
- **chordsaus** by dnksaus and **ravel** by beatbaker — voicing-dial-as-integer-offset confirmation and Key Mode scale list.
- **tonal** by [@tonaljs/tonal](https://github.com/tonaljs/tonal) (MIT) — chord interval validation reference for the kernel.
- The hardware Telepathic Instruments Orchid synthesizer — this script is a clean-room reimplementation inspired by its UX. No firmware, schematics, or sample content from the original hardware were referenced.

> **License compatibility note:** nb is MIT (vendored verbatim at `lib/nb/`). dreamsequence is GPL-3.0; its patterns (voicing dial, chord/scale tables, voice routing approach) are adapted (re-implemented from spec) rather than verbatim copied. Crocus's own original code is MIT-licensed (see below).

## License

[MIT](LICENSE) — see `LICENSE` in this directory.

## Reporting issues

Open an issue at [github.com/seajaysec/crocus/issues](https://github.com/seajaysec/crocus/issues).
