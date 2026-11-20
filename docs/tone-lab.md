# Tone Lab

Play a guitar part through your rig once, then ask questions about your tone against it. The part can be the built-in example DI (a CC0 clip from the GuitarJam dataset, single notes on a Stratocaster), up to 30 seconds of your own playing (RECORD MY OWN), or a saved Riff Vault take. Your own playing gives the most useful answers: a palm-muted riff shows low end and mud far better than single notes.

- **What if?** Move BASS, MID or TREBLE and see every meter change instantly; HEAR IT renders the change exactly.
- **Explain:** how much each part of the rig adds to each quality of the tone, compared with switching it off.
- **Shape:** say what you want, as many things at once as you like (tighter + clearer + brighter), and choose from a few candidate tones that do it.
- **Cab folder:** every preset in a folder cab, measured on your riff and sortable by any quality.
- **Blind check:** an A/B of the original and a candidate in random order, at the same loudness, to check the result by ear.

Open it from the flask button in the top bar (starts on the example DI), or from the Riff Vault (the flask button on a saved take). Recording uses the engine's rolling clean-DI buffer, so nothing is saved unless you save it to the Riff Vault yourself; after APPLY, the same take is analysed again on the changed rig. Engine: `crates/pedal-engine/src/tone_lab.rs`; UI: `apps/pedal_ui/lib/tone_lab.dart`; protocol: `docs/control-protocol.md`, "Tone Lab".

## The words and what they measure

Seven qualities, each named by the words players use for less and more of it. Every band quality is a ratio of two bands, so none depends on loudness, and an unrelated change cannot move one just by adding energy elsewhere.

| Meter | Less ↔ more | Also called | Measures |
| --- | --- | --- | --- |
| Low end | tighter ↔ boomier | focused / loose, flabby, big | 40–150 Hz against the core mids (500 Hz–2 kHz) |
| Body | thinner ↔ thicker | thin, tinny / warm, full, fat, heavy | 80–500 Hz against 500 Hz–5 kHz |
| Mud | clearer ↔ muddier | defined / muddy, woolly, muffled | 200–500 Hz against the core mids |
| Mids | scooped ↔ mid-forward | — / honky, boxy, nasal | 600 Hz–1.6 kHz against 250–600 Hz and 1.6–4 kHz |
| Bite | smoother ↔ more bite | smooth, soft / biting, cutting, harsh | 2–5 kHz against the core mids |
| Fizz | less ↔ more fizz | creamy top / fizzy, buzzy | 5–10 kHz against 1–5 kHz |
| Brightness | darker ↔ brighter | dark, mellow / bright, crisp, airy | spectral centre of 60 Hz–10 kHz |

The vocabulary comes from the 110 guitar-tone adjectives collected from guitar forums in "Does it Chug?" (Sutar, Naradowsky & Miyao, 2024), restricted to those with a clear spectral meaning. Their study also found that guitarists' judgements do not always follow the spectral centroid, which is why brightness is one meter among seven rather than the whole story.

Boom, mud and bite share one reference band, the core mids. An earlier version measured mud against 80 Hz–2 kHz; then a low cut that made the tone tighter also made it read "muddier", and asking for tighter + clearer was a contradiction. With a shared reference, cutting one band never reads as more of a neighbouring one.

Changes are counted in **noticeable steps**: 1 dB for a band balance, about the smallest change of a broad spectral region that listeners notice in music, and 6 % for brightness. SUBTLE asks for about 1.5 steps per goal, STRONG about 3.

## Shape: several goals at once

1. **Starting points, rendered exactly:** the rig as it is, plus the changes that are not simple filters and are relevant to the goals: TIGHT settings, cab low and high cuts, DE-MUD on, off or moved, and every cab preset in the folder.
2. **Search on estimates:** on top of each starting point, a beam search (width 6, up to 3 controls) over the tone stack and the 6-band amp EQ (when it sits after the amp), in 1.5 dB steps up to ±6 dB. These are linear filters, so each setting's spectrum is the stored one times the change in the filter's response, and about 12,000 settings are scored in a couple of seconds.
3. **Exact check:** the best setting from each starting point and the best overall (16 in all) are rendered exactly from the stored capture outputs and scored again.
4. **Choice:** up to five candidates, the best of each different approach (amp EQ, TIGHT + tone stack, a cab preset, ...) first, tagged *best match* and *fewest changes*.

The score adds, per goal, the share of the requested change reached (capped at 1; going the wrong way counts 1.5× against). Every quality not asked about costs 0.35 per step it moves beyond the first, so candidates do not trade one problem for another, and each control and each dB moved cost a little, so simpler and gentler changes win ties.

Some side effects are part of what people mean. In the crowd data below, "warm", "full", "smooth" and "dark" all lift the lows and cut the highs together, so asking for thicker implies darker, and more mids reads as relatively less boom, mud and bite. Moves in the implied direction cost a third as much, up to twice the requested amount. Shape never makes the tone muddier by implication.

On the saved GorppenGrop rig, a three-goal search (tighter, clearer, brighter) takes about 4.4 s, and each of the five candidates gets at least 90 % of the way on all three goals; strong thicker + smoother + less fizz reaches 70–100 % of each.

## How it answers quickly

Tone Lab works like a small query engine over the recording.

| Database idea | In Tone Lab |
| --- | --- |
| Base data | the clean take (its loudest 8 s) and the rig settings |
| Materialized views | the raw output of the pedal and amp captures, recorded once when the take is opened |
| Dependency analysis | `plan_for`: which views a change leaves valid. Settings after both captures keep both (including the amp EQ when it is after the amp); settings between them (TIGHT, pedal mix, the amp model) keep the pedal output; anything else, including any setting not listed, re-renders everything |
| View-based rewriting | a what-if replays the stored outputs instead of running the captures; the result is bit-identical to a full render |
| Algebraic maintenance | the tone stack and amp EQ are linear, so their effect on the stored output spectrum is computed directly |
| Multi-query optimization | Explain and Shape evaluate many what-ifs at once; those with the same capture inputs share one recording (`evaluate_many`) |
| Provenance | Explain gives each part's Shapley value: its average effect over every combination of the other parts on and off (exact for up to 7 parts) |
| How-to queries | Shape searches for settings that reach several goals |

Measured on the saved GorppenGrop rig (compressor, TS808 capture, ENGL Savage capture, cab, DE-MUD, DEHISS, gate, reverb), 8 s take:

| Question | Time |
| --- | --- |
| Open a take | 1.8 s |
| Instant estimate | about 1 ms |
| What-if after the amp (tone stack, amp EQ, cab, DE-MUD, effects) | 0.27 s |
| What-if on TIGHT | 1.0 s |
| Explain (128 what-ifs, exact) | 5.4 s |
| Shape, three goals (about 12,000 settings estimated, 31 rendered) | 4.4 s |
| Cab folder, 12 presets | 0.6 s |

Exactness is tested: `tests/tone_lab.rs` checks 20 kinds of change on real captures against full renders, bit for bit, plus batched against one-by-one evaluation.

## Validation

There is no standard perceptual model of these words; the closest published work treats "muddy" as a word listeners use, not a measured quantity ([Frontiers in Psychology, 2024](https://public-pages-files-2025.frontiersin.org/journals/psychology/articles/10.3389/fpsyg.2024.1310176/pdf)). So the measures are checked the way new measures usually are, on 780 renders of 5 rigs × 3 takes (`docs/tone-lab-validation.md`):

1. **Construct validity:** settings whose effect is known by design move the right meter, in order, on every rig and take: BASS → low end and body, TIGHT (80–260 Hz) → low end, MID and DE-MUD → mud, amp EQ 650 Hz → mids, amp EQ 3.5 kHz → bite, cab high cut → fizz, TREBLE → brightness. 135 of 135 sweeps have Spearman ρ ≥ 0.9.
2. **Discriminant validity:** the high cut leaves mud and low end alone (under 0.2 steps); TIGHT barely moves fizz and bite; level changes move nothing on plain amp rigs (0.00).
3. **Convergent validity with psychoacoustics:** changes in bite, brightness and fizz track sharpness (Zwicker weighting as in DIN 45692, approximate loudness): r = 0.93, 0.84 and 0.83; body runs against it (r = −0.79).
4. **Convergent validity with language:** Audealize's crowd-sourced EQ curves for words (Seetharaman & Pardo, JAES 2016; 294 English words) were applied to the real rig spectra. Every word tested moved the meter it names the right way on every rig and take (645 of 645), e.g. "warm" (122 raters) → thicker, "tinny" → tighter and thinner, "muddy" → muddier, "clear" → clearer, "harsh", "sharp", "edge" → more bite, "smooth", "mellow" → smoother, "boxy", "brassy" → more mid-forward. The words were chosen with the definitions in view, so this shows agreement with how people use them rather than a blind test. "Hollow" was left out: its crowd curve lifts the mids, the opposite of guitarists' "scooped". No crowd word reliably targets fizz, which rests on checks 1–3.
5. **By ear:** the blind check records whether your ears agree with each candidate (kept in `~/.local/state/lost-audio/tone-lab-listening.jsonl`). This is the test that matters most and can only come from listening.

Two findings about rigs, not the measures:

- On about half the rigs and takes, TIGHT from off to 80 Hz makes the low end slightly *boomier* (up to 1.1 dB): a gentle cut before a high-gain amp stops the deepest lows from driving it. Only higher settings reliably tighten. Shape measures this rather than assuming TIGHT always tightens.
- Turned down 6 dB, the saved rig's fizz falls by up to 8.6 steps, because its DEHISS threshold sits at the maximum (−30 dB) and quiet playing gets treated as hiss.

Rerun the study (Audealize data from `github.com/interactiveaudiolab/audealize_api`, `static/data/eqdescriptors.json`):

```sh
cargo run --release --example tonelab_validate /tmp/renders.jsonl .pedal-dev/engine-state.json TAKE.wav [TAKE.wav ...]
python3 tools/tonelab_validation.py /tmp/renders.jsonl eqdescriptors.json > docs/tone-lab-validation.md
```

A listening pack of plain WAV files (original, every candidate, and blind A/B pairs with a separate answer key) for any goals:

```sh
cargo run --release --example tonelab_listen .pedal-dev/engine-state.json TAKE-clean.wav OUT_DIR [strong] boom- mud- brightness+
```

## Limits

- Shape changes the tone stack, amp EQ, TIGHT, cab cuts, DE-MUD and cab presets; it does not try other captures, pedal drive or gain.
- All seven meters are about spectral balance. Qualities that live in time rather than frequency (punch, attack, sag, compression, "chug") are not measured.
- Estimates (the instant meters) are exact for the tone stack itself; DE-MUD, DEHISS and the gate react to the signal, so the estimate can differ slightly from HEAR IT (within 0.1 dB on the saved rig). Shape always renders its candidates exactly.
- Clips are level-matched to the original (BS.1770 loudness) so an A/B compares tone, not volume; APPLY TO RIG keeps the real level change.
- A take is analysed with the rig as it was when opened; after APPLY the panel analyses the same take again on the changed rig.
- The example DI is 6 seconds of single notes. It is fine for brightness, bite and fizz, but low end and mud depend heavily on what is played, so record your own for those.
