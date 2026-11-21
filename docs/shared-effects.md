# Shared effect units

The pedalboard and Patch Lab run the same code for every effect they both
offer. Each effect is a *unit* in `crates/pedal-engine/src/units.rs`: one
channel of DSP state, its parameter ranges, and how a live change applies.

| Unit | Pedalboard | Patch Lab node type |
| --- | --- | --- |
| `Gate` | GATE (detects on the clean input, applies after the amp) | `gate` (detects on the mid of its own input) |
| `Compressor` | COMP | `compressor` |
| `Eq` | EQ | `eq` |
| `Chorus`, `Flanger`, `Tremolo` | CHORUS, FLANGER, TREMOLO | `chorus`, `flanger`, `tremolo` |
| `Delay` | DELAY | `echo` (a graph `delay` is a plain delay line) |
| `Reverb` | REVERB | `reverb` (`mix` defaults to 1, a wet return) |
| `octaver::Octaver` | OCTAVER | `octaver` |
| `dehiss::Dehiss` (stereo-linked) | DEHISS | `dehiss` |
| `demud::Demud` (stereo-linked) | DE-MUD | `demud` |
| `harmonizer::Harmonizer` (stereo-linked) | HARMONY (tracks the clean input) | `harmony` (tracks its key input, or its own input) |
| `NamEqProcessor` + `AmpControlProcessor` | NAM amp slot | `nam` with `amp` (+ optional `eq`, `normalize`) |
| `NamEqProcessor` + `PedalControlProcessor` | NAM drive slot | `nam` with `drive` (+ optional `eq`, `normalize`) |
| `cabinet::CabinetProcessor` | CAB IR | `cabinet` (+ `gain_db`, `low_cut_hz`, `high_cut_hz`) |

- **Pedalboard** (`effects.rs`): `EffectChainProcessor` holds one unit per
  effect per channel and copies its atomic controls into the unit every block
  (`configure` clamps).
- **Patch Lab** (`node_document.rs`): `StereoUnits<U>` runs a unit per channel
  as a graph node; live tweaks go through `Unit::set`, which validates.

So a fix, a new parameter, or a change of sound in a unit reaches both.

## One rig, played as a graph

What plays is always a graph document: the pedalboard compiled
(`pedalboard::document`), or a *custom patch* when Patch Lab builds
something the board can't express. The board and Patch Lab are both views
of it (`rig_document`), and both edit it (`set_rig_document`):

- A document the board can express (its stages in its order, at most one
  of each, its ranges and keys) is decompiled into the board's settings
  (`pedalboard::decompile`, checked by compiling again). So a Patch Lab
  knob edit is a board edit, and presets, captures and every board tool
  keep working on it.
- Anything else (splits, mixers, creative effects, reordered or repeated
  stages) becomes `EngineState::custom_patch`: saved with the state and in
  presets, played until you go back to the board (`deactivate_patch`).
- After every control request the engine compares what should play with
  what does (`sync_rig` in main.rs): knob and on/off changes are live
  updates; other changes prepare a new graph and swap it in (about 70 ms,
  with a 20 ms fade each way). A custom patch that can't be prepared is
  refused and the previous rig keeps playing.
- Rig-level stages wrap the graph (`rig::finish`): squelch ahead of it;
  looper, rig level, master bypass, safety limiter after it. Calibration
  is a document section.
- The classic chain no longer plays live. A capture the control thread
  loads to check it is handed to the graph (`OversampledNam::hand_off`),
  so it loads once. A capture or IR whose file is missing is left out.
- Preview renders and Tone Lab use the same graph. Tone Lab swaps the
  captures for recordings of their output (`prepare_with_models`).
- `tests/pedalboard_graph.rs` proves the graph sample-identical to the
  classic chain (`rig::build`, kept as the reference) to about -190 dB.

## Key inputs

A graph node can name a `key`: another node it listens to without
processing (a sidechain), latency-aligned with its inputs. The pedalboard's
gate and harmony listen to the clean guitar while acting after the amp; in
a graph that's a `gate` or `harmony` after the amp with `"key": <input id>`.

## Keeping it that way

- Add an effect as a unit first, then wire it into both places.
- `tests/unit_golden.rs` checks that each shared effect gives **identical
  samples** on the pedalboard and in Patch Lab for the same settings.
- Refactors that should not change the sound can be proven with the
  reference render in the same file:
  `GOLDEN_OUT=before.txt cargo test --release --test unit_golden -- --ignored`
  before and after, then compare the two files sample by sample.

## Not shared yet

- Rig-level stages that wrap the whole pedalboard rather than one effect:
  input calibration (reference level, trim, the drive-to-amp hand-off),
  rig level, the safety DC blocker/limiter, master bypass, and the looper.
  They wrap the graph's output (and input) from outside.
- The pedalboard's fixed order and its single drive -> amp -> cab chain.
- Measured equivalence: the effects above give identical samples on both
  sides; the full NAM amp + EQ + level matching + cab rig agrees with the
  same Patch Lab document to within float rounding (about -92 dB worst),
  from the rig's bypass/calibration plumbing multiplying by 1.0.
