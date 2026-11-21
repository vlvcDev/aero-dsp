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

- **Pedalboard** (`effects.rs`): `EffectChainProcessor` holds one unit per
  effect per channel and copies its atomic controls into the unit every block
  (`configure` clamps).
- **Patch Lab** (`node_document.rs`): `StereoUnits<U>` runs a unit per channel
  as a graph node; live tweaks go through `Unit::set`, which validates.

So a fix, a new parameter, or a change of sound in a unit reaches both.

## Keeping it that way

- Add an effect as a unit first, then wire it into both places.
- `tests/unit_golden.rs` checks that each shared effect gives **identical
  samples** on the pedalboard and in Patch Lab for the same settings.
- Refactors that should not change the sound can be proven with the
  reference render in the same file:
  `GOLDEN_OUT=before.txt cargo test --release --test unit_golden -- --ignored`
  before and after, then compare the two files sample by sample.

## Not shared yet

These still exist only on the pedalboard, or are built differently in the
two places: DEHISS, DE-MUD, HARMONY, the looper, and the NAM drive/amp and
cab IR stages (the pedalboard's amp has tone-stack EQ, TIGHT, volume and
level matching that Patch Lab's `nam` node doesn't). The pedalboard's fixed
order and single drive → amp → cab chain also differ from Patch Lab's free
graph. Folding those in, and eventually running the pedalboard itself as a
graph, would make the two fully identical.
