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

## The pedalboard plays as a graph

`pedalboard::document` compiles the pedalboard's state into a straight
chain of these nodes, in the classic chain's order, and live audio plays
it. After every control request the engine re-compiles and compares
(`sync_board` in main.rs): knob and on/off changes are live updates to the
running graph; adding or removing a pedal or changing a capture prepares a
new graph and swaps it in (about 70 ms, with a 20 ms fade each way).

- Rig-level stages wrap whatever plays (`rig::finish`): looper, rig level,
  master bypass, safety limiter; the input squelch sits ahead of the graph.
- Calibration is a document section, applied once the captures load.
- A Patch Lab patch applied to the guitar overrides the pedalboard until
  you return to it (`patch_status.active` is a Patch Lab patch;
  `pedalboard_graph` is the board).
- `PEDAL_GRAPH_RIG=0` plays the classic chain instead (fallback).
- Preview renders use the same graph (`pedalboard::rig`). Tone Lab still
  renders with the classic chain, because it replays recorded capture
  outputs inside it; the two agree to float rounding.
- `tests/pedalboard_graph.rs` proves the graph sample-identical to the
  classic chain (to about -190 dB) for your presets (opt-in) and for every
  pedal at once, and that everyday edits are live updates.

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
  Phase 2 puts these around the graph's output (and input) instead.
- The pedalboard's fixed order and its single drive -> amp -> cab chain.
- Measured equivalence: the effects above give identical samples on both
  sides; the full NAM amp + EQ + level matching + cab rig agrees with the
  same Patch Lab document to within float rounding (about -92 dB worst),
  from the rig's bypass/calibration plumbing multiplying by 1.0.
