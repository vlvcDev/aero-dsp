# Tone Match: plan

Rebuild the tone of a guitar recording as an aero-dsp rig, by matching it
note for note against your own playing.

Status: **milestones 1 and 2 built** (the match score and the search), with
**milestone 2b's search fixes** (results at the end). Version 1 is the first build; version 2 (training the rig)
follows if version 1 leaves a gap.

## The idea in one paragraph

You give aero-dsp a recording of guitar playing. It finds a few clear moments
in it (a sustained A, an open G chord, a palm-muted E, a note that rings out
into silence) and asks you to play each one. Because you play *the same notes*,
the difference between your clean DI and the recording is mostly the rig, not
the music. aero-dsp then searches its own captures, cabs, EQ and effects for the
rig that turns your notes into theirs, renders the best few exactly, and lets
you pick by ear with a blind A/B.

## What is new here

| | Matches | Needs | Output |
| --- | --- | --- | --- |
| Positive Grid Amp Match (BIAS Amp 2, BIAS Head) | an amp tone from a recording (20 s+) or a mic'd amp | the recording | a matched amp model ([MusicRadar](https://www.musicradar.com/news/guitars/positive-grid-launches-bias-head-with-amp-match-635268), [Sound On Sound](https://www.soundonsound.com/reviews/positive-grid-bias-mini-guitar-bias-amp-2-pro)) |
| Capture products (NAM, Quad Cortex, ToneX) | a physical amp or pedal | the gear and a reamp session | a capture |
| Research: effect parameter estimation | one effect type, usually synthetic data | a trained network | parameters of a known plug-in ([Jürgens et al., DAFx 2020](https://dafx2020.mdw.ac.at/Proceedings/papers/DAFx2020_paper_2.pdf); [Comunità et al.](https://arxiv.org/abs/2012.03216v1); [blind DDSP, Peladeau & Peeters 2024](https://arxiv.org/html/2310.11781v1); [TAPE](https://arxiv.org/pdf/2610.40759)) |
| **Tone Match (this plan)** | the **whole rig**: capture, cab, EQ, compression, reverb, delay | the recording, and you playing a few of its notes | an ordinary aero-dsp preset you can tweak |

The note-matched comparison is the key move. Blind methods have to guess the
dry signal; we ask you to play it. And because aero-dsp's effects are a small
set of deterministic units with known controls, the result is a real rig, not
an opaque model.

Two lessons from the research shape the design:

- **Judge by sound, not by parameters.** A rig that sounds the same can have
  quite different settings; parameter distance "does not translate well to a
  perceptual distance" ([Peladeau & Peeters](https://arxiv.org/html/2310.11781v1)).
  Every stage scores rendered audio, and the final say is a blind A/B.
- **Estimate first, then search while listening.** Recent work that predicts a
  configuration and then searches while checking the reconstructed sound beats
  either alone ([arXiv 2604.22276](https://arxiv.org/pdf/2604.22276)). We get the
  same structure without training a network: direct estimates where the signal
  gives them away (delay time, reverb decay), search where it doesn't.

## Version 1 scope

**In:**

- Recordings of **solo guitar** (or an isolated guitar stem), WAV/FLAC, up to
  60 s.
- 3 to 6 snippets that you confirm, each played back by you on your guitar.
- The search covers: **amp capture** (from your local library), **input level
  into it**, **cab IR** (library and folders), **amp tone stack + 6-band amp
  EQ**, **TIGHT**, **cab cuts**, **compressor**, **reverb**, **delay**, and a
  **drive capture** when the evidence calls for one.
- Results are **board-expressible**, so they apply as normal pedalboard
  settings (not custom patches) and save as presets.
- Three candidates, the blind A/B from Tone Lab, APPLY and SAVE AS PRESET.

**Out (later versions):**

- Full band mixes (needs source separation, such as Demucs).
- Modulation (chorus, flanger, tremolo) and pitch effects, which vary over time.
- Searching TONE3000 for captures you don't have.
- Correcting for a different guitar or pickups (the match absorbs some of
  this into EQ; see Risks).
- Pi-speed tuning (version 1 targets the desktop; the Pi runs it slower in the
  background).

## How it works

### 1. Find the moments (catalog service, Python)

- **Notes:** run Basic Pitch on the *recording*. (Guitar transcription,
  which installed it, was removed in November 2026; this step would need its
  own note detector.)
  It returns notes with start, end, pitch, amplitude and bends.
- **Chords:** group notes that start together (within 40 ms) and name the chord
  with the existing chord tools (`chords.py`). Distortion adds harmonics that
  can read as extra notes, and Basic Pitch's accuracy on distorted guitar has
  not been benchmarked (its published guitar result, 66 F1, is on clean jazz
  guitar: [arXiv 2402.15258](https://arxiv.org/pdf/2402.15258)). So you **confirm
  or relabel** every snippet; nothing depends on the transcription being right.
- **Choosing snippets:** score candidates and pick a spread:
  - a **single sustained note** in the low and the high register (distortion
    profile, spectrum);
  - a **chord** (how the rig handles many notes at once: intermodulation,
    compression);
  - a **palm-muted or chugged** passage when there is one (low end, tightness);
  - a note or chord that **stops cleanly into silence** (reverb and delay
    tails; music rarely stops cleanly, which is why blind reverb estimation on
    music is hard: [Ratnam et al.](https://www.ee.columbia.edu/~dpwe/papers/Ratnam03-reverb.pdf),
    [arXiv 2010.11167](https://arxiv.org/pdf/2010.11167)).
  - Prefer notes that are loud, isolated in time (others aren't still ringing),
    and 0.5 to 3 s long.

### 2. Play them back (app + engine)

- For each snippet the app shows its name ("Open G chord", "A, 5th fret, low E
  string" when the pitch implies it), a waveform, and PLAY to hear it.
- PLAY IT: you play the snippet. The take comes from the rolling clean-DI
  buffer the Riff Vault keeps (`RiffVault::latest_clean`), so nothing extra is
  recorded or saved.
- **Checks:** the app finds your onset, checks the pitches match (Basic Pitch on
  your DI, or the tuner's pitch tracker for single notes), and asks you to redo
  it if they don't. It also warns when you played much quieter or louder than
  the recording suggests, because picking strength changes how hard the amp is
  driven.
- **Alignment:** onsets are lined up by cross-correlating onset-strength
  envelopes (±100 ms); both clips are trimmed to the shorter one.

### 3. Measure (engine, Rust: `tone_match.rs`)

Each snippet is compared after **loudness matching** (BS.1770, as Tone Lab
already does), so the match is about tone, not the recording's master volume.
Gain is still meaningful because your input is calibrated (`input_reference`).

| Feature | Tells us | Computed on |
| --- | --- | --- |
| Spectral envelope (1/6-octave bands, dB) | cab, EQ, overall voicing | the sustained part |
| Multi-resolution STFT distance (log magnitude, 3 window sizes) | everything at once, robust to phase ([auraloss](https://pypi.org/project/auraloss/0.2.0/) style) | whole snippet |
| **Harmonic richness against level** | how much gain, which kind of capture | a single note *as it decays*: the decay sweeps the input level, so one note shows the whole gain curve |
| Attack and sustain envelope | compression, sag | onset to 300 ms |
| Tail energy decay (backward integration) | reverb decay and mix | after a clean stop |
| Tail envelope autocorrelation | delay time, feedback, mix | after a clean stop |
| Tone Lab's seven qualities | a readable report ("2 steps brighter") | sustained part |

The **match score** is a weighted sum of these. Its weights are set in
milestone 1 (below), where we check that the score ranks the true rig first.

### 4. Search (engine)

Every candidate is a pedalboard state, compiled to a graph
(`pedalboard::document`) and rendered offline exactly as it would play. The
search is staged from cheap to expensive:

1. **Read off the tails.** Delay time and feedback from the tail's
   autocorrelation peaks; reverb decay from the tail's decay slope; the wet
   level of each from the tail's energy relative to the note. Starting values,
   refined later.
2. **Capture and gain.** Render every local capture (132 today) on your
   snippets at three input levels (−9, 0, +9 dB) with a neutral cab, and score
   the **distortion profile and spectral envelope**. Keep the best 5. Optionally
   add a drive capture in front of the best amp if the profile shows more gain
   than any amp alone reaches.
   - Cost: about 10 s of audio × 3 levels × 132 captures. Parallel over cores
     (`std::thread::scope`; this machine has 20). Expected under a minute on
     the desktop; measured in milestone 1.
3. **Cab and EQ.** For each kept capture, try every cab IR. Then fit EQ almost
   for free: the tone stack and amp EQ are linear filters, so (as Tone Lab's
   Shape already does) the best setting is a least-squares fit of their
   responses to *target spectrum minus rendered spectrum*, using the stored
   capture output (Tone Lab's capture views, `prepare_with_models`) without
   re-running the capture.
4. **Refine.** Local search over the continuous controls together: input level,
   tone stack, amp EQ, TIGHT, cab cuts, compressor threshold and ratio, reverb
   decay and mix, delay time, feedback and mix. Use CMA-ES, which beats gradient
   descent and Bayesian optimisation on similar sound-matching problems
   ([arXiv 2603.15905](https://arxiv.org/abs/2603.15905);
   [arXiv 2210.10857](https://ar5iv.labs.arxiv.org/html/2210.10857)), with a
   budget of about 300 renders per candidate. Settings after the captures
   replay the stored capture output, so they are cheap (Tone Lab's 0.27 s
   what-if path; faster on short snippets).
5. **Choose.** The three best rigs with **different captures**, each scored
   per snippet, with a short readable comparison ("low end matches; 1 step
   less fizz than the recording").

### 5. Choose by ear (app)

- Three candidate cards: capture and cab names, the match score per snippet,
  and the readable comparison.
- HEAR: the recording's snippet, then yours through the candidate.
- BLIND CHECK: Tone Lab's random-order A/B at equal loudness. Results go in the
  existing listening log, which also tells us how well the match score agrees
  with ears.
- APPLY plays the candidate; SAVE AS PRESET keeps it.

## Engine and protocol

- New module `crates/pedal-engine/src/tone_match.rs`: features, score, search.
  It reuses `pedalboard::document`, graph preparation with capture views
  (`prepare_with_models`), Tone Lab's loudness matching and spectra, and the
  offline graph render. No new DSP.
- A background job, like transcription:
  - `tone_match_start {recording, snippets: [{target: [start, end], riff_take or di range}], options}` → `{job}`
  - `tone_match_status {job}` → stage, progress, best score so far
  - `tone_match_result {job}` → candidates (pedalboard state, scores, comparison)
  - `tone_match_render {job, candidate, snippet}` → WAV for HEAR and BLIND CHECK
  - `tone_match_cancel {job}`
- The catalog service gains `analyze_recording` (notes, chords, suggested
  snippets).
- UI: a **Tone Match** item in the header's TONE ▾ menu, opening a sheet that
  walks through the steps (recording → snippets → play them → matching →
  candidates).

## How we will know it works

The Riff Vault already holds **46 takes with both the clean DI and the rig's
output** (`.pedal-dev/riffs/*-clean.wav`, `*-rig.wav`). Each is a test case with
a known answer: the processed take is the "recording", the clean take is "your
playing", and the right rig exists. No new data is needed.

- **Score check (gate for milestone 1):** for each take, the true rig must score
  better than rigs with one thing changed (another capture, ±3 dB EQ, another
  cab, reverb off). If the score can't rank the truth first, nothing downstream
  will work.
- **Recovery:** run the full match on those takes (with the true capture
  available, and with it removed). Measure the audio distance between the match
  and the true output, and how often the true capture is in the top 3.
- **By ear:** a listening pack of blind A/Bs (true rig vs match), as
  `tonelab_listen` does for Tone Lab. The target for version 1 is that, on most
  takes, you can't reliably tell the match from the original when the right
  capture is available.
- **Real recordings:** a handful of solo-guitar recordings from outside the app,
  judged by ear.
- **Speed:** time per stage on the desktop and on the Pi.

## Milestones

1. **Score and evaluation harness (engine).** Features, match score, and the
   score check on the 46 Riff Vault takes. A command-line example,
   `tonematch_eval`, that prints how often the true rig wins. *Gate: tune or
   rethink the features until the true rig ranks first reliably.*
2. **Search (engine).** Stages 1 to 5 on aligned (recording, DI) snippet pairs,
   with `tonematch_eval` reporting recovery, audio distance and time. Ends with
   a listening pack.
3. **Finding and playing snippets (catalog + engine).** Recording analysis,
   snippet choice, capturing your DI from the rolling buffer, pitch checks and
   alignment.
4. **The app.** Protocol, the Tone Match sheet, candidates, HEAR, BLIND CHECK,
   APPLY, SAVE AS PRESET.
5. **Validation and write-up.** Real recordings, listening results, docs, and
   the decision about version 2.

Each milestone ends working and tested on its own. Milestones 1 and 2 need no
UI, so the hard question, whether the matching works, is answered first.

## Risks

| Risk | What we do |
| --- | --- |
| The match score doesn't agree with ears | Milestone 1 gate; the blind check logs how often ears agree; weights are tuned on those results |
| None of your captures is close to the recorded amp | Report it honestly ("closest capture is X; the recording has more gain than any of yours"); version 2 searches TONE3000 |
| Your guitar differs from theirs | Expected; EQ absorbs some of it. Show it as "their tone on your guitar". A later version can fit a separate guitar-voicing EQ before the rig |
| You play the snippet differently (voicing, strength) | Pitch check and redo; loudness guidance; several snippets so one bad take doesn't decide |
| Room, mic and mastering in the recording | Part of the target. The cab and EQ fit absorb mic colour; loudness matching removes master level |
| Reverb or delay is not readable (no clean stops) | Leave them at the estimate from other snippets or off, and say so |
| Too slow on the Pi | Desktop first; on the Pi it runs in the background, with a smaller capture pool and fewer refinement steps |

## Version 2: train the rig (differentiable refinement)

The graph can be treated like a small neural network whose weights are the
rig's real controls: render the clean DI through it, compare with the target,
work out how the difference changes with each control, nudge every control
downhill, repeat. This is differentiable DSP, or gray-box modelling (review:
[arXiv 2308.15422](https://arxiv.org/pdf/2308.15422); blind effect estimation
with it: [Peladeau & Peeters](https://arxiv.org/html/2310.11781v1),
[TAPE](https://arxiv.org/pdf/2610.40759)). Unlike a black-box model, the result
is still a rig you can edit, because the "weights" are knobs.

It **adds a stage** to version 1; it does not replace the search.

1. **Search picks what can't be learned:** structure, capture, cab (version 1,
   stages 1 to 3).
2. **Gradients tune every continuous control together:** input level, tone
   stack, amp EQ, TIGHT, cab cuts, compressor, reverb and delay mix. Delay time
   and reverb decay stay at their tail estimates (stage 1) and are only
   fine-tuned, because their gradients point nowhere until they're close.
3. **Learned nodes absorb what's left (optional):** new node types designed to
   be trained, cheap enough to run live:
   - **Learned EQ:** a high-resolution filter (dozens of bands) for mic,
     room and guitar differences the regular EQ can't reach.
   - **Learned waveshaper:** a smooth curve before or after a capture, to nudge
     distortion character.

   They appear on the board and in advanced mode like any node, with a
   readable summary, and can be switched off to hear what they add.

### How

- **A differentiable twin in Python.** Our DSP is Rust without automatic
  differentiation, so each unit used by Tone Match gets a twin in PyTorch (or
  JAX) in the catalog service, which already has a Python environment. Each
  twin is **proved against the Rust render** before it's trusted, the same way
  the graph was proved against the classic chain (`tests/unit_golden.rs`). The
  alternative, Rust's experimental `#[autodiff]` (Enzyme, nightly only), is
  worth revisiting if it stabilises.
- **NAM captures stay frozen** at first: the twin runs the capture's WaveNet
  forward and passes gradients through it to the controls in front of it.
  Fine-tuning a capture itself overfits a few seconds of audio easily; if ever
  tried, only with a tiny step size and a check on held-out snippets.
- **Recursive parts** (compressor envelope, IIR filters, delay feedback) are
  slow and unstable to backpropagate through sample by sample. We use the
  known workarounds: frequency-domain filter responses for EQ and filters,
  shortened backpropagation through time for envelopes, and smooth stand-ins
  for hard decisions (the gate's open/closed).
- **The loss depends on the data:**
  - *Note-matched snippets* (you played it, not them): timing and picking
    differ, so compare time-averaged spectra, envelopes and the distortion
    profile, which are differentiable too.
  - *Exact pairs* (Riff Vault takes, a reamp of the same DI): frame-by-frame
    multi-resolution STFT distance, which trains much more strongly.
- **The final word stays with the Rust render and your ears:** the trained
  settings are written back to the rig, rendered by the real engine, scored,
  and offered through the blind check like any other candidate.

### When it pays off

With version 1's 20 to 40 continuous controls, CMA-ES should do about as well
with far less machinery. Gradients win when there are many parameters: learned
nodes, many nodes at once, or (cautiously) captures. So version 2 is worth
building once version 1 shows a consistent gap that the regular controls can't
close; the Riff Vault evaluation measures exactly that gap.

### Milestones (version 2)

1. **Twins and their proof.** Differentiable twins of gain, tone stack, amp EQ,
   cab cuts and reverb/delay mix, each matched against Rust renders.
2. **Gradient refinement** after the version 1 search, compared with CMA-ES on
   the Riff Vault takes (score, audio distance, time).
3. **Learned EQ and waveshaper nodes** in the engine (Rust, real-time) and the
   twin, then trained on the takes where a gap remains; judged by blind A/B.

## Open questions

- Should results be allowed to become **custom patches** (for example, two
  reverbs) when that matches better, or stay board-expressible? Version 1
  stays on the board.
- When version 2 searches **TONE3000**, captures download during the search,
  which needs your TONE3000 login and network access. Opt-in per search?
- Should a later version add a **learned first guess** (a small network trained
  on renders of our own captures, in the spirit of TAPE) to make the search
  faster? Only if search time turns out to be the bottleneck.
- PyTorch or JAX for the differentiable twin? PyTorch has the larger audio
  ecosystem (auraloss, torchaudio); JAX is faster for small custom kernels.

## Milestone 1 results

Built: `crates/pedal-engine/src/tone_match.rs` (features and match score,
unit-tested) and `examples/tonematch_eval.rs` (the score check). Run it with
`cargo run --release --example tonematch_eval -- [--quick] [--out DIR]`
(`--quick` uses 8 takes; `--detail` prints each snippet's features).

**Setup.** All 46 Riff Vault clean takes load (including the 8
WAVE_FORMAT_EXTENSIBLE float ones), first 60 s each. Per take: 3–4 snippets
(the loudest 2 s windows, plus a 2.7 s window ending in a 20 dB stop when the
take has one: 20 of 46 do). Two true rigs per take (one of the 5 presets over
`engine-state.json`, and a seeded random rig), 92 in all, with 2,881 near
misses that change something (71 more changed nothing audible, such as a
compressor that never engages or a cab swap on a rig with the cab off, and
are left out). **Replayed** candidates come from the DI perturbed to mimic a
second performance: ±2 dB gain, 10–40 ms later, each window ±150 ms.

**Score.** Per snippet, after BS.1770 loudness matching, weights
(Replayed / Exact):

| Part | Measures | Weight |
| --- | --- | --- |
| spectrum | 1/6-octave bands 60 Hz–12 kHz, mean removed, L1 dB | 2 / 2 |
| stft | log-magnitude L1 at 512/1024/2048 (frame-wise in Exact, time-averaged in Replayed) | 1 / 1 |
| distortion | share of energy above 1.5 kHz against frame level (6 dB bins) | 0.25 / 0.25 |
| flatness | spectral flatness against frame level | 0.25 / 0.25 |
| envelope | Exact: 5 ms RMS envelope L1; Replayed: crest, level percentiles, attack, sustain slope | 0.25 / 0.5 |
| tail | after a clean stop: level at 50 ms–1.2 s, decay slope, echo delay and strength | 0.5 / 0.5 |
| qualities | Tone Lab's seven qualities, mean steps (also a readable diff) | 0.5 / 0.5 |

**Win rate of the true rig** (true rig scores lower than the near miss):

| Class | n | Exact | Replayed |
| --- | ---: | ---: | ---: |
| another amp capture | 730 | 100 % | 99.9 % |
| another cab | 581 | 100 % | 100 % |
| cab low / high cut moved | 156 | 100 % | 100 % |
| compressor toggled | 74 | 100 % | 98.6 % |
| delay toggled | 92 | 100 % | 100 % |
| delay time ×1.5 | 36 | 100 % | 100 % |
| drive added / removed | 92 | 100 % | 100 % |
| reverb mix ±0.15 | 108 | 100 % | 99.1 % |
| reverb toggled | 92 | 100 % | 98.9 % |
| bass ±3 dB | 184 | 100 % | 100 % |
| mid ±3 dB | 184 | 100 % | 99.5 % |
| treble ±3 dB | 184 | 100 % | 100 % |
| input trim ±3 dB | 165 | 100 % | 94.5 % |
| input trim ±6 dB | 184 | 100 % | 97.8 % |
| trim ±3 dB *closer than the replay* | 19 | 100 % | 21 % |
| **all** | 2,881 | **100 %** | **98.9 %** (99.3 % without the "closer" row) |

**Each feature alone** (Replayed, over the pairs it separates): spectrum
98.7 %, qualities 97.8 %, STFT 97.7 %, distortion 92.9 %, flatness 92.7 %,
tail 90.2 % (only 23 of 92 true rigs have a detectable stop in a snippet; there
it decides reverb and delay: 95–100 %), envelope dynamics 90.1 %. In Exact mode
every feature alone ranks the truth first on every pair it separates.

**Timing.** 6,180 renders of about 12 s of audio each (snippets plus 1 s
pre-roll per snippet) in 24.5 min on 16 threads: 4.2 renders/s, about 50×
real time overall; scoring is negligible beside rendering. The 8-take quick
run takes under 4 minutes.

**Conclusions.**

- *Gate: passed.* The score ranks the true rig first on 100 % of near misses
  in Exact mode and 99.3 % in Replayed mode (excluding the cases below where
  the near miss really is closer).
- *Exact mode is trivial by construction*: the true rig renders bit-identical
  audio (score 0, checked), so any audible change wins. Its useful output is
  the margin, not the win rate.
- *Replayed mode here is easier than a real second performance*: the replay is
  the same DI moved in level and time, so picking, timing and voicing never
  differ. The distortion and dynamics features were noisier than the spectral
  ones under even this mild perturbation (window jitter changes which notes
  are in a snippet), so they carry small weights. Weights searched on these
  results did slightly better by dropping them (99.5 %), but that would be
  fitting a test that cannot show what they add; real replays (milestone 3)
  are where to revisit the weights.
- *Failing classes are "hard because small", not missing features:* nearly all
  remaining losses are input trim on clean rigs (cleenfendr, a clean JCM800:
  a level change into a clean amp is just level, which loudness matching
  removes) or trims in the direction that partly cancels the replay's own
  gain error, so the near miss's input level is at most about 1.3 dB further
  from the target's than the replayed truth's. Where the trim brings the level *closer* than the
  replay ("closer" row) the near miss should win, and mostly does. The few
  others (an amp from the same capture family, one mid −3 dB, one
  compressor toggle, one reverb toggle, one reverb mix) lose by under 0.6
  score units.
- *Snippet choice matters for time effects:* reverb and delay are decided
  mostly by the tail, which needs a clean stop. Without one, reverb mix ±0.15
  still wins 99 %, through the spectrum and the gaps between notes, but it is
  the smallest margin of any class (median 0.41).

## Milestone 2 results

Built: `tone_match::search` (`src/tone_match/search.rs`), a small CMA-ES
(`src/tone_match/cmaes.rs`), and the evaluation `examples/tonematch_search.rs`
(the takes, snippets and seeded true rigs are shared with `tonematch_eval`
through `examples/tonematch_common/`). Tone Lab's capture views (`record`,
`replay_with`, `Capture`) are now `pub(crate)` so the search can use them.

```sh
cargo run --release --example tonematch_search -- [--quick] [--takes N] \
    [--modes replayed,exact] [--conditions a,b] [--rigs preset,random] \
    [--pack 6] [--budget 300] [--first 60] [--threads 16] [--indices 0,5,11] \
    [--take NAME] [--out DIR]
```

### API

```rust
pub fn search(
    target: &[f32], di: &[f32], snippets: &[Snippet],   // mono, 48 kHz
    base: &EngineState, library: &Library, options: &SearchOptions,
    progress: &(dyn Fn(&Progress) + Sync), cancel: &AtomicBool,
) -> Result<SearchReport, String>                       // Err("cancelled")
```

- `Library::scan(models, irs)`: every `.nam`, and every `.wav` in the IR
  folder and its subfolders. `Library::without(paths)` removes captures (condition B).
- `SearchReport`: `candidates` (best first; each an `EngineState`, its exact
  `Score` with per-snippet scores, capture / drive / cab, a one-line summary
  and Tone Lab's readable comparison), the tail estimate, stage 2's ranking,
  seconds per stage, render counts, and a trace of the best score after
  each step.
- `Progress { stage, fraction, best }` for the later background job;
  `cancel` is checked at every job boundary.
- `evaluate` and `render_snippets` render and score any rig exactly the way
  the search does (used for the true rigs and the listening pack).
- A candidate is the base state with every setting the search controls set
  explicitly: captures, trim, TIGHT, tone stack, amp EQ (post, the base's band
  layout), cab and cuts, compressor (threshold and ratio; attack, release and
  make-up stay the base's), reverb, delay. Modulation, pitch effects and the
  EQ pedal are switched off (out of scope). The base's gate, DE-MUD and DEHISS
  are kept (`keep_cleanup`, on by default): they are the player's cleanup for
  their own guitar, not part of the recording's tone.

### How each stage works, as built

1. **Tails.** The target's clean stops (milestone 1's tail feature) are
   compared with a table of tails rendered through the engine: a plucked
   note that stops dead, played through the post-capture chain (with the
   base's gate, which shortens tails as it does on the real rig), for no
   effect, 20 reverbs (decay 0.6–10 s × mix 0.1–0.5) and, when the target's
   tail has an echo, 16 delays at the echo's time (feedback 0–0.7 × mix
   0.1–0.5), then the best reverb with the best delay. The closest entry seeds
   stage 3. Without a tail both effects start off. About 40 short renders,
   under 0.2 s.
   *Deviation:* matching a rendered table instead of reading feedback and mix
   off the envelope with formulas. The table uses the engine's own reverb,
   delay and gate, so it needs no calibration.
2. **Capture and input level.** Every amp capture at −9, 0 and +9 dB of input
   trim, with a neutral cab (the library cab closest to the median cab
   response; none for captures that include a cab), neutral EQ and no
   cleanup, on each snippet's first 1.5 s (0.25 s pre-roll). *Deviations, for
   speed:* lite capture size and the 64 ms IR in this stage only. Each render
   is **EQ-matched** to the target before scoring (a zero-phase filter with
   the target's 1/6-octave envelope), so the score asks how close the capture
   can get once cab and EQ are fitted: distortion profile, flatness,
   dynamics, the STFT's fine structure and the qualities, plus 0.25 × the raw
   spectrum distance ("spectrum loosely"). The tail part is left out because
   excerpts cut the tails. A second pass tries the best 12 amps at their level
   ±4.5 dB and with TIGHT at 180 Hz. Each amp is then at its best setting,
   and the best 5 amps are kept.
   **Drives:** told from amps by NAM metadata (`gear_type: pedal`, 38 of the
   132 captures). Every drive is tried in front of the best 2 amps at two
   input levels, and a drive is kept only if it beats that amp alone by
   max(0.3, 8 %). Two things showed up while building this. First, with only
   three input levels and no TIGHT in this stage, drives won about half the
   time for the wrong reason: a bass-cutting pedal ("Mud Remover") stood in
   for TIGHT, and a level-normalized drive stood in for an input level
   between the grid's. The second pass removed most of those false drives.
   Second, the plan's gate ("try a drive only when the target is richer than
   any amp reaches") was not built. Trying the drives on the 2 best amps
   costs 152 short renders (about 3 s), and the margin decides. The result is
   measured below as "drive yes/no right".
3. **Cab and EQ.** Each kept capture is recorded once at full quality (Tone
   Lab's capture view). Every cab's power response is measured by rendering
   an impulse through the cab alone, and the cab cuts' responses the same way.
   The tone stack and the cab cuts, plus the amp EQ when it improves the
   fit by 0.15 dB, are fitted by coordinate descent on gain grids (0.5 dB
   steps; 9 low cuts, 8 high cuts). The objective is the score's band
   distance per snippet, computed as capture-output spectrum × cab × filter
   responses. A test checks this estimate against real renders: 0.2 dB mean
   band error with the cab, tone stack, amp EQ and cuts. Each capture's 3 best
   cabs (of 20 and none) are then rendered exactly from the view, and the
   best is kept.
   *Deviation:* the cab cuts are fitted here too, because they are linear.
   CMA-ES's small steps could not reach a 500 Hz low cut from "off".
4. **Refine.** First, effects on or off, by exact replays. Then the settings
   before the capture, which need new recordings, by grids, as the plan
   suggested ("grouping"):
   - for all 5 captures, a line search on the input trim (±3 dB, more 3 dB
     steps while they help, then ±1.5 dB);
   - CMA-ES over the settings after the capture (tone stack, amp EQ, cab
     cuts, reverb decay and mix, delay time, feedback and mix) for 60
     evaluations each;
   - for the best 3, TIGHT (0/100/150/200/250 Hz), the compressor (off,
     −35 dB 3:1, −20 dB 6:1; switched on together with the trim lowered by
     0, 6 or 12 dB, because its make-up gain raises the level into the amp
     and the two cannot be found one at a time), the drive's level
     (−6/0/+6/+12 dB), and the trim ±1.5 dB again;
   - CMA-ES for the remaining 240 evaluations (300 per finalist);
   - a last check of switching each effect off.

   Each pre-capture variant is recorded, its EQ and cuts are re-fitted on the
   new capture output, and it is scored exactly. CMA-ES works in the unit box
   (cuts and effect times on log scales), with a starting step of 0.04 of each
   range. Every evaluation replays the stored capture output.
   *Deviation, for speed:* CMA-ES evaluates with the 64 ms IR (twice as fast).
   Its best point is then rendered exactly and kept only if it beats the
   starting point exactly.
   *Deviation:* trim, TIGHT, the compressor and the drive level are not CMA-ES
   dimensions. They would need a new recording at almost every point, so they
   are searched by grids instead. A coarse trim grid with cached recordings
   was the plan's suggestion; this is that idea, done coordinate-wise.
5. **Choose.** The best 3, each with a different amp capture. Stage 2 keeps
   one entry per amp, so they already are.

Parallel throughout (`std::thread::scope`, `SearchOptions::threads`, 16 by
default). One search makes about 470 stage 2 renders, 70 recordings and
1,080 replays. The CMA-ES is
the tutorial's (μ/μ_w, λ) with rank-one and rank-μ updates and CSA. Its tests
(a 6-D quadratic in 400 evaluations; Rosenbrock from (−1, 1) in 900, 10 of 12
seeds to 1e-4) were set against a NumPy transcription of the tutorial's
reference code, which does the same on these functions.

### Evaluation as run

The plan was all 46 takes × 2 true rigs × {Replayed, Exact} × {A, B}, 368
searches. That sweep was **deferred because of CPU cost**: at roughly 1 to
1.5 minutes per search it keeps the machine at full load for 6 hours or more.
What ran instead:

- **Exact, A and B:** the `--quick` 8 takes, 16 threads (32 searches,
  41 min).
- **Replayed, A and B:** 12 takes (the quick 8 plus takes 2, 14, 31 and 44),
  `nice -n 19`, 6 threads (48 searches, 83 min). Its timings are therefore
  slower than a normal search. Use the Exact run for timing.

The true rigs are the same as milestone 1's full run: seeded by a take's index
among all 46, now also with `--quick`, so the quick 8 here are the same rigs as
those takes in the 46-take run. Replayed is the main condition, Exact the
reference. Scores are this plan's match score (lower is better). "MR-STFT" is
the frame-wise multi-resolution STFT distance of the best match against the
target, with both rendered from the *original* DI (the best match's trim moved
by the replay's gain, which the search had matched). "Another true rig" is the
same distance between the take's two true rigs, for scale.

To run the deferred sweep (about 6 to 8 hours):

```sh
nice -n 19 cargo run --release --example tonematch_search -- \
    --modes replayed,exact --conditions a,b --pack 6 --threads 6 --out OUT_DIR
```

**Score and audio distance**

| | n | found score (median) | true rig | found − true | found / true | found ≤ true | MR-STFT best vs target (dB) | another true rig (dB) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Replayed A, 12 takes | 24 | 3.85 | 1.50 | +2.29 | 2.7 | 0 % | 2.15 | 7.33 |
| Replayed B, 12 takes | 24 | 5.07 | 1.50 | +2.98 | 3.4 | 0 % | 2.37 | 7.33 |
| Replayed A, quick 8 | 16 | 3.91 | 1.44 | +2.31 | 3.1 | 0 % | 2.02 | 7.87 |
| Replayed B, quick 8 | 16 | 5.07 | 1.44 | +3.57 | 3.4 | 0 % | 2.32 | 7.87 |
| Exact A, quick 8 | 16 | 5.11 | 0 | +5.11 | – | 0 % | 2.07 | 7.87 |
| Exact B, quick 8 | 16 | 5.95 | 0 | +5.95 | – | 0 % | 2.08 | 7.87 |

**Parts recovered** (best candidate; "right" means the same as the true rig)

| | true capture best | in top 3 | in stage 2's kept 5 | cab right | reverb on/off | delay on/off | delay time ≤ 20 ms | compressor on/off | drive yes/no |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Replayed A, 12 takes | 38 % (9/24) | 38 % | 42 % | 91 % (20/22) | 50 % | 79 % | 2/9 | 50 % | 54 % |
| Replayed B, 12 takes | – | – | – | 95 % (21/22) | 58 % | 79 % | 2/9 | 54 % | 54 % |
| Exact A, quick 8 | 44 % (7/16) | 50 % | 56 % | 100 % (15/15) | 81 % | 69 % | 2/5 | 44 % | 56 % |
| Exact B, quick 8 | – | – | – | 100 % (15/15) | 75 % | 81 % | 5/6 | 50 % | 62 % |

By rig type (Replayed A, 12 takes): the true capture is in the top 3 for 6 of
12 random rigs but only 3 of 12 presets. Found − true is +2.31 for random
rigs and +2.17 for presets. The input trim is off by a median of 4.9 dB
(absolute).

**Where the score goes** (Replayed A, median of the best score after each
step): cab + EQ fit 6.72 → effects on/off 4.93 → trim 4.72 → CMA-ES (all)
4.72 → TIGHT 4.19 → compressor 4.19 → drive level 4.19 → trim ±1.5 4.05 →
CMA-ES (finalists) 3.85. The parts of the best match against the true rig's
(medians): spectrum 0.99 / 0.30, STFT 0.60 / 0.13, distortion 0.69 / 0.40,
flatness 1.16 / 0.51, envelope dynamics 1.47 / 0.98, qualities 0.67 / 0.23.

**Time per search**

| | median / max (s) | tails | captures | cabs | refine | stage 2 renders / recordings / replays |
|---|---:|---:|---:|---:|---:|---:|
| Exact, quick 8 (16 threads) | 77 / 103 | 0.0 | 14.5 | 3.2 | 58 | 470 / 70 / 1,078 |
| Replayed, 12 takes (6 threads, nice 19) | 95 / 142 | 0.0 | 21.4 | 3.3 | 73 | 470 / 70 / 1,078 |

Snippets total 8 to 11 s per take, with 1 s of pre-roll before each. **The
60 s target is not met.** At 16 threads a search takes 77 s (median),
and the dev runs on the same build took 55 to 75 s. Refinement is
three quarters of it. Every replay plays the 0.5 s cab IR through the
zero-latency partitioned convolver on both channels of the stereo graph,
which is 85 % of a replay's cost. Stage 2 is the rest (lite captures; about
470 short renders).

**Listening pack:**
`/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2/replayed12/pack/`.
Six takes (Replayed, A, alternating random and preset rigs). Each folder has
`target.wav`, `true-rig.wav` (the true rig on the replayed DI), `match-1..3.wav`
(the candidates on the replayed DI), a blind pair `blind-A.wav` /
`blind-B.wav` (true rig against match 1, in random order), and a README with
both rigs' settings. All files are at the target's loudness (BS.1770). The
answers are in `answer_key.json`, one level up. Not yet listened to.

### Failure cases, with diagnosis

1. **The true capture is not in stage 2's kept 5 (the main failure: 58 % of
   Replayed A searches).** Stage 2 screens amps alone, lite size, on 1.5 s
   excerpts, with no drive, compressor or effects. It fails most on presets
   whose sound depends on what is in front of the amp. Every preset with a
   drive (GorppenGrop: ENGL Savage + TS808 at pedal mix 0.21;
   APP-SD1-Drive-II: E530 + SD1; mid-dist: 5153 Ivory Blue IV + TS808) ranked
   its true amp 15th to 39th. A blended drive (mix 0.21) is not even
   expressible: the search keeps pedal mix at 1. The library also has 28 near
   twins (the APP 5153 Ivory Red/Blue/Green family). Choosing "Red VII"
   for "Red X" counts as a miss, though the audio is close (MR-STFT 3.6 dB
   against 7.3 dB for a different rig).
2. **Right capture and cab, still far from the truth (e.g. JC120 clean: 9.14
   against 1.41; Mesa Rectifier: 8.52 against 2.33).** The dynamics and
   flatness parts dominate. The true rigs compress hard before the amp (JC120:
   −33 dB at 8.7:1, random attack and release), and the search's
   compressor is a 3-point grid that keeps the base's attack, release and
   make-up. The trim line search then makes up for the missing compression
   with gain (JC120: +22.5 dB against +5.6). In the Mesa case a tail-less
   target got a reverb (0.5 s, 47 %) that CMA-ES found useful for the
   dynamics part. The tail part then cost 5.8.
3. **Presets with settings outside the search space.** "cleenfendr" has a
   flanger, and its 500 Hz low cut and 8 kHz high cut are extreme. The search
   finds the capture and cab, but scores 6 to 7 against 1 to 3. It also
   reaches for a TS9, TIGHT, a compressor and a big trim to imitate the
   flanger.
4. **Time effects are mostly decided without tails.** Only 9 of 24 Replayed
   searches had a snippet with a clean stop. Delay on/off is 79 % right, but
   the delay time is within 20 ms only 2 times in 9. Without a tail, CMA-ES
   moves the delay time freely to shape the gaps between notes. Reverb on/off
   is a coin flip (50 %).
5. **Condition B is close to A** (median found score 5.07 against 3.85). With
   the true amp removed, the nearest relative in the library does about as
   well as a wrong pick in A. The large family of similar captures makes the
   library forgiving.

### Conclusions

- **The search works end to end and finds rigs that sound much closer than an
  unrelated rig, but not yet close to the truth.** The best match's audio
  distance from the target is about 2.1 dB MR-STFT (median), against 7.3 dB
  between two different rigs. Its match score is 2.7× the true rig's in
  Replayed mode, and it never beats the truth. On this evidence, the plan's
  version 1 target ("you can't reliably tell the match from the original")
  is not met. The listening pack is there to check that by ear.
- **The linear part is solved.** Given the capture's output, the cab is
  right 91 to 100 % of the time, and the spectral fit of tone stack, cuts and
  amp EQ predicts the render within 0.2 dB per band. Cab + EQ fitting is the
  largest single gain in the trace.
- **The non-linear, pre-capture part is not.** Capture identity, drive,
  compressor and input level are found badly: the true capture is in the top
  3 only 38 % of the time, the trim is off by about 5 dB, and the compressor
  and drive are right about half the time. Their effects trade off against
  each other (compressor make-up against trim, drive against TIGHT and level),
  and stage 2 judges captures without them.
- **CMA-ES is not the bottleneck.** It took the median from 4.05 to 3.85.
  A starting step of 0.12 made it useless (every sample worse than the fitted
  start), and 0.04 works. The score's landscape is rough around good points,
  and the remaining gap is structural.

### What to change before milestone 3

1. **Stage 2 with the front of the rig:** screen each amp with a few
   pre-amp configurations (TIGHT, compressor, a boost at blend) and on
   full-length snippets for the top 20 at full size. Or screen hierarchically,
   by capture family: cluster near-identical captures by their render, screen
   one per cluster, then search within the best clusters. Report the top 3 by
   family, not by file.
2. **Pre-capture controls searched jointly, not one at a time:** a small
   CMA-ES (or a 2-D grid) over trim × compressor threshold, ratio and attack,
   with recordings cached on a coarse lattice. Allow pedal mix below 1.
3. **Effects only on evidence:** without a tail, keep reverb and delay off
   unless switching them on improves the spectrum or STFT parts, not just
   the dynamics. Fix the delay time when no echo was measured.
4. **Speed:** offline renders could use a block FFT convolver and a mono path
   for the cab (both channels are identical here). That is about 2× on
   replays, and brings a search near 40 s. Stage 2 can drop to two levels plus
   a refinement.
5. **Milestone 3's real second performances** will be harder than these
   replays (milestone 1). The capture and pre-amp failures above need fixing
   first, and the score weights should be revisited there.
6. **Run the deferred 46-take sweep** (command above) once the fixes are in, at
   low priority.

## Milestone 2b: search fixes

Milestone 2's failure cases, worked on in the search (`src/tone_match/search.rs`,
the new `src/tone_match/evidence.rs`) and the renderer (`src/convolution.rs`,
`src/cabinet.rs`). Not committed yet.

```sh
nice -n 19 cargo run --release --example tonematch_search -- \
    --indices 0,2,5,11,14,17,23,28,31,34,40,44 --modes replayed \
    --conditions a,b --pack 6 --threads 6 --out OUT_DIR
```

`tonematch_search` now runs on 6 threads by default (`SearchOptions::threads`
too) and also takes `--screen-seconds`.

### What changed

1. **Capture screening with the front of the rig, by family.**
   - Every amp is screened alone at −6 and +6 dB (two levels, not three).
   - **Families:** captures whose screening renders are near-identical
     (the stage 2 distance after EQ matching, averaged over both levels)
     are grouped by complete-linkage clustering (`tone_match::cluster`). The
     threshold is 0.2 of the median distance between two captures, because
     the distances scale with the take. On the dev takes this joins the APP
     5153 Ivory channels' near-identical settings (Blue V to X, Red III to
     VII, Red VIII to X, Green pairs) and the ENGL E530 variants, but nothing
     across different amps. 0.25 starts to merge unrelated amps. The 12-take
     run found a median of 77 families among the 94 amps.
   - The best member of each of the best 20 families is screened with the
     front of the rig: its level ±4.5 dB, TIGHT 180 Hz, a compressor
     (−30 dB, 6:1, 4 ms, 120 ms), and the compressor with TIGHT.
   - **Drives:** every drive goes in front of the best 2 families' best
     members at full mix, 4.5 dB into it. The best 3 of those are tried
     blended (mix 0.3). The best 3 drive settings found are also tried in
     front of the next 20 families' best members. A drive is kept when it
     beats the amp alone by max(0.3, 8 %), as before. **Pedal mix below 1 is
     now expressible:** the search sets `pedal_mix` and `pedal_level_db`, not
     only `pedal_drive_db`.
   - Every member of the best 6 families is screened at its family's best
     settings. One capture per family is shortlisted (6 families), and the 3
     candidates come from 3 different families.
   - Screens now keep the base's cleanup (gate, DE-MUD, DEHISS), as every
     exact render does. This made no measurable difference to the ranks (see
     failure cases).
   - Reported: `SearchReport::families` (members, best score, shortlisted),
     each `Screened` entry's family and front settings, and each
     `Candidate`'s family. The evaluation records the true capture's stage 2
     rank, whether its family was shortlisted, and the true rig's own stage 2
     cost (`tone_match::screen_cost`, a public diagnostic).
2. **The front of the rig searched jointly; trim prior.**
   - For the 3 finalists, the settings before the amp are searched together
     on a lattice: trim (1.5 dB steps), TIGHT (6 values), compressor ratio
     (off and 8 values), threshold (3 dB steps), attack (0.5 to 32 ms) and
     release (40 to 350 ms). With a drive, its gain, mix (0.1 to 1) and
     level (3 dB steps) join them.
   - The seeds are the current point, plus the compressor off or at 4
     settings, each with the trim at −3, 0 and +3 dB. Without the drive is a
     seed too.
   - Then 3 rounds of a pattern search take one step in each dimension plus
     coupled steps: trim with ratio, trim with threshold, and trim against
     drive level. Coupled steps are needed because each pair trades level
     into the amp against compression or drive.
   - Points are scored by stage 2 screening renders and cached by lattice
     point, so revisits are free. The best 2 are then recorded at full size,
     the EQ is refitted, and they are scored exactly.
   - **Prior:** trims beyond ±6 dB, and drive gains or levels beyond ±12 dB,
     cost 0.03 per dB (`Pre::prior`). This is added wherever the search
     compares rigs; reported scores stay exact.
   - Milestone 2's separate trim, TIGHT, compressor and drive-level grids
     are gone. CMA-ES now runs only on the finalists, after the joint search,
     with 200 evaluations each (was 60 on all 5 kept, then 240 more on the
     finalists). The delay time is no longer a CMA-ES dimension.
3. **Effects only on evidence** (`tone_match::effect_evidence`). The best rig
   is rendered dry and compared with the target, snippet by snippet.
   - **With a clean stop:** a tail at least 4 dB above the dry tail shows a
     time effect. An echo of at least 100 ms in the target's tail that the
     dry tail lacks shows a delay at that time. Otherwise the excess shows a
     reverb, or a reverb also qualifies when stage 1's tail table picked one.
   - **Without a stop:** a reverb needs the notes to decay at least 8 dB/s
     slower *and* the envelope floor to sit at least 4 dB higher. A delay
     needs a repeat in the envelope's autocorrelation 0.25 above the dry
     render's, at 100 to 1200 ms.
   - An effect with evidence is switched on (from stage 1's estimate; the
     delay at the measured time) only if it beats the dry score by 0.05
     *and* improves the spectrum, STFT and tail parts, not just the
     dynamics. Every other effect stays off.
   - The thresholds were set on 4 dev takes outside the 12 (1, 7, 20, 37:
     64 synthetic cases, each effect on or off, against the true rig dry and
     against a wrong amp). None of them had a clean stop once an effect was
     on, so the tail thresholds rest on the synthetic tests.
   - The first full run showed one bug: a 70 ms "echo" (a reverb's ringing)
     in a tail hid that reverb. Tail echoes now need at least 100 ms, like
     the envelope's. That is the only change between the two runs apart from
     the CMA-ES budget (150 → 200).
4. **Speed.**
   - Search renders use a new **offline convolver layout**
     (`convolution::offline`, `Convolver::new_offline`). It partitions the IR
     non-uniformly: 64 direct taps, then 64-, 512- and 4096-sample
     partitions. It is still zero-latency and is chosen per thread, so live
     audio keeps the uniform 128-sample layout.
   - Tests check it against direct FIR at every partition edge, against the
     live layout (within 2e-5), and through the whole renderer: a long stereo
     IR and a long mono IR with cuts, reverb and cleanup match the live
     render within 1e-5 of peak.
   - A replay with the half-second stereo IR (Megabite) fell from 0.19 to
     0.085 s per 6 s of audio. With a 0.19 s mono IR it fell from 0.078 to
     0.059 s.
   - **Mono path, where exact:** with a mono IR the cab plays both channels
     from one convolution already, so the cuts now filter once and copy it
     (bit-exact; the test checks L == R).
   - A mono path for *stereo* IRs is not exact here and was not built.
     DE-MUD and DEHISS detect on max(|L|, |R|), and the reverb runs a
     different FDN per channel, so the downmix is not a function of the mid
     signal.
   - After the cab, the reverb is now the largest per-replay cost (about
     0.07 s per 6 s), which a search cannot avoid when the rig has one.

### Results (Replayed, the same 12 takes as milestone 2)

Two full runs, both at 6 threads under `nice -n 19`, all numbers from
`searches.jsonl`. The table is the second run. The first run (CMA-ES 150, the
70 ms echo bug) differed only slightly: found score 4.98 / 6.60, compressor
58 % / 54 %, drive 67 % / 62 %, 53 s median. Milestone 2's numbers are from its
`searches.jsonl`, so its found score median (4.15) differs from the 3.85
quoted above, which was the trace's median.

| | M2 A | **M2b A** | M2 B | **M2b B** |
|---|---:|---:|---:|---:|
| found score (median) | 4.15 | 4.87 | 5.21 | 6.49 |
| found − true (median) | +2.30 | +2.83 | +3.35 | +4.99 |
| true capture best | 38 % (9/24) | 33 % (8/24) | – | – |
| true capture in top 3 | 38 % (9/24) | 38 % (9/24) | – | – |
| true capture in stage 2 shortlist (file) | 42 % (10/24) | 42 % (10/24) | – | – |
| true capture's stage 2 rank (median) | 14 | 13 | – | – |
| true family in shortlist | – | 46 % (11/24) | – | – |
| true family in top 3 | 38 % (9/24)¹ | 38 % (9/24) | – | – |
| cab right | 91 % (20/22) | 95 % (21/22) | 95 % (21/22) | 95 % (21/22) |
| reverb on/off right | 50 % (12/24) | 46 % (11/24) | 58 % (14/24) | 46 % (11/24) |
| delay on/off right | 79 % (19/24) | 71 % (17/24) | 79 % (19/24) | 62 % (15/24) |
| compressor on/off right | 50 % (12/24) | 54 % (13/24) | 54 % (13/24) | 50 % (12/24) |
| drive yes/no right | 54 % (13/24) | 71 % (17/24) | 54 % (13/24) | 67 % (16/24) |
| trim error (median, dB)² | 4.9 | 5.9 | 8.4 | 5.5 |
| MR-STFT best vs target (median, dB) | 2.17 | 2.32 | 2.39 | 2.71 |
| another true rig (median, dB) | 7.52 | 7.52 | 7.52 | 7.52 |
| seconds per search, median / max (6 threads, nice 19) | 96 / 142 | **59 / 82** | 98 / 140 | **59 / 83** |

¹ Milestone 2's candidates, checked against milestone 2b's family of the
true capture for the same take and rig.
² |found trim − (true trim − the replay's gain)|.

Per stage (median, M2b, A): captures 21.7 s, cabs 3.1 s, refine 33.0 s.
Per search: about 580 screening renders, 12 full recordings and 630
replays (milestone 2: 470, 70 and 1,080). Where the score goes (median best
after each step, A): cab + EQ fit 7.50 → effects on evidence 7.47 → front of
the rig, jointly 5.76 → CMA-ES 4.87. The joint front search is now the
largest single gain after the cab fit. Parts of the best match against the
true rig's (medians, A): spectrum 1.12 / 0.31, STFT 0.48 / 0.14, distortion
1.12 / 0.43, flatness 1.66 / 0.53, dynamics 2.51 / 1.00, qualities
0.93 / 0.24.

**Listening pack:**
`/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2b/replayed12/pack/`,
the same six takes and format as milestone 2's (`answer_key.json` one level
up from each take's folder). Not yet listened to.

### What the results say

- **Speed: met.** The median search went from 96 s to 59 s and the maximum
  from 142 s to 82 s, on 6 threads under `nice -n 19` like milestone 2's
  Replayed run. This is with more screening work, because there are fewer
  recordings and replays and the cab is cheaper. The margin is thin. The
  first run, with CMA-ES at 150, took 53 s.
- **Drives: better, still half-blind.** Drive yes/no went from 54 to
  67–71 %, and blended drives can now be found (all 3 drives kept in the A
  runs were blends at mix 0.3). Presets with a drive still lost their
  true amp in screening in 8 of 9 A searches.
- **Compressor: about the same** (50 → 54 % A). The joint search stopped
  the huge trims (the JC120 case: trim error 6.2 dB, was 16.7 dB, with the
  compressor on as in the truth). It switches the compressor on for random
  rigs that have none, though: 5 of the 10 such rigs in A.
- **Trim error: mixed** (A 4.9 → 5.9 dB, B 8.4 → 5.5 dB). The prior removed
  the extremes (the maximum fell from 16.7 to 12.9 dB in A and from 29.8 to
  12.9 dB in B). The trim stays traded
  against compression and drive level.
- **Capture identity: not improved.** True capture in the top 3: 38 %, as
  before. The true family was shortlisted in 46 % (11/24), against 42 % for
  the file itself.
- **Effects: more principled, less accurate.** Effects are now on only with
  evidence. Reverb on/off stayed near a coin flip (46 %): reverb is never
  switched on without a clean stop, and 14 of 24 true rigs have one. Delay
  on/off fell from 79 to 71 %, because without a stop the envelope detector
  rarely reaches its threshold for the true delays. The delay time, when a
  tail measured it, is within 12 ms (2 of 3; the third came from the
  envelope, at 1109 against 782 ms).
- **Found scores are worse** (+2.30 → +2.83 over the true rig in A). Part of
  milestone 2's score came from effects switched on to shape the dynamics
  part (its "effects on/off" step took the median from 6.72 to 4.93). Those
  wins were often for the wrong reason, but sometimes the truth had the
  effect. The rest is the smaller CMA-ES budget. MR-STFT moved little
  (2.17 → 2.32 dB, against 7.52 dB for another rig).

### Remaining failure cases, with diagnosis

1. **The screening metric, not its coverage, misses the amp.** For each
   search, the true rig's own front was scored by stage 2's metric (with the
   true trim, drive, blend, compressor and TIGHT; `true_screen_cost`). In
   16 of 24 A searches it scored worse than the 6th shortlisted capture.
   Even a perfect front search over every capture would miss it.
   - On the dev takes, these did not help: whole snippets instead of 1.5 s
     excerpts, full-size instead of lite captures (2.5× the time),
     reweighting the parts towards the cab-independent ones, and screening
     with the cleanup.
   - With the true rig's effects added to its screen, only 8 of 24 score
     worse than the 6th. This is an upper bound, since the other captures
     were screened dry. But the target's reverb and delay are the largest
     confound the screen has. The neutral cab is the other likely one.
   - Next: screen against an effect-free view of the target (judge only the
     notes' attacks and bodies, or estimate effects first and add them to
     the screens), or screen the best ~30 families with a fitted cab.
2. **Presets with a drive.** GorppenGrop (ENGL Savage + TS808 at mix 0.21
   behind −30 dB 8:1 compression), mid-dist (5153 Blue IV + TS808) and
   APP-SD1-Drive-II (E530 + SD1, level −12.6 dB) shortlisted their amp's
   family in only 1 of 9 A searches (take 317184). In the other 8 the true
   amp ranked 15th to 42nd, as in milestone 2. Spreading the
   best drive settings to 20 more families did not change this, which fits
   case 1.
3. **Effects without a clean stop are undecidable with these features.**
   With the base's gate on, a reverb barely moves the decay or the floor
   between notes. A delay under continuous playing shows in the envelope's
   autocorrelation, but a wrong amp moves it as much (0.2 to 0.4 on dev
   takes). Leaving effects off is the honest default. The listener decides,
   and milestone 3's snippet choice should insist on a clean stop.
4. **Compressor switched on for uncompressed rigs.** The joint search finds
   a compressor that improves the screening score for 5 of the 10 random
   rigs in A that have none, and the exact verification keeps it. A prior on the
   compressor (as for the trim), or verifying "compressor off" at the joint
   optimum's trim, is the next thing to try.
5. **Condition B is worse than in milestone 2** (found − true +4.99 against
   +3.35). With effects off and one capture per family, the nearest relative
   is often in a family that was not shortlisted.
6. **Score regressions from honesty.** Effects switched off without evidence
   cost score where the truth has them (random rigs: found − true +5.42,
   against +2.83 for presets). The score is still the judge, so this is a
   trade of score against parameter accuracy. The listening pack should
   show which the ear prefers.

## Milestone 2c: pre-render cache

Stage 2 took about 22 s of a search (about 580 short lite renders through a
neutral cab), and drives were only tried in front of the 2 best amps, so a
drive → amp rig rarely had its amp's family shortlisted (1 of 9 preset
searches in milestone 2b). The NAM captures are the expensive, non-linear
part; everything after them is linear and cheap. So the app's clean DI test
clip (`data/test-audio/guitarjam-184.wav`, 6.2 s) is rendered through the
whole library once, without a cab, and stage 2 shortlists from that.
New: `src/tone_match/prerender.rs`, `examples/tonematch_prerender.rs`,
`examples/tonematch_bench.rs`; `tonematch_search --cache DIR`.

```sh
# Build (incremental; only missing or stale units render)
nice -n 19 cargo run --release --example tonematch_prerender -- \
    --cache CACHE_DIR --threads 6
# The standard benchmark (exact situation), cache screen against the old one
nice -n 19 cargo run --release --example tonematch_bench -- \
    --cache CACHE_DIR --screens cache,old --conditions a,b --pack 6 \
    --threads 6 --out OUT_DIR
# Replayed takes with the cache screen
nice -n 19 cargo run --release --example tonematch_search -- \
    --indices 0,2,5,11,14,17,23,28,31,34,40,44 --modes replayed \
    --conditions a,b --pack 6 --threads 6 --cache CACHE_DIR --out OUT_DIR
```

### Design

**What is rendered.** The clip (resampled to 48 kHz) through every amp
capture alone at input trims −12, −6, 0, +6 and +12 dB, and through every
drive → amp pair (the drive at its default gain and level) at trims −6, +3
and +12 dB into the drive, each at full mix and at a 0.3 blend. Lite
captures (as stage 2 renders), no cab, no cleanup, every setting the search
controls neutral (`render_state`). Each drive's output is recorded once per
level and replayed into every amp (`tone_lab::record_after`): the pedal's
blend and level act after its capture, so one recording serves both blends.

**What is stored** (`Frames`, `CachedRender`). Per render: frames of 2048
samples (no overlap, Hann), the FFT bins grouped into 47 bands (about 1/6
octave from 50 Hz to 16 kHz, merged where a band would hold no bin, with
edges forced at 100 Hz, 1.5 kHz and 8 kHz), and per band two numbers, each
quantized to 0.5 dB in one byte: the band's power, and the mean of its
bins' log power. Plus the output's dynamics (crest factor, envelope
percentiles, attack, sustain). About 14 KB per render.

**Any cab, analytically** (`BandResponse`). A cab's power response is
measured as stage 3 measures it (an impulse through the cab alone). On the
bands it becomes two curves: the log of its mean power over each band
(added to the band powers; exact only if the band's spectrum is flat) and
the mean of its log power (added to the log-means; exact per bin, since the
log of a product is a sum). Cabs added later need nothing new in the cache.

**Features, note-independent** (`TargetView`, `score_entry`). The target's
snippets get the same frame analysis, pooled. A cached render is compared
with them after the neutral cab and after matching its long-term spectrum to
the target's (a gain per band: the difference smoothed over three bands,
within ±24 dB, the band-domain version of stage 2's EQ matching). Parts,
weighted 2, 0.25, 0.25, 0.1, 0.25:
1. the long-term spectrum left after that matching (60 Hz–12 kHz);
2. richness (share of power above 1.5 kHz) against level, and
3. spectral flatness (100 Hz–8 kHz, from the bands' log-means and powers)
   against level, both per 6 dB level bin, as the score's distortion
   profile;
4. the *change* in dynamics from DI to output (crest factor, and the
   envelope's median and 90th percentile): the cache's render against its
   DI, the target against the search's DI. The dynamics themselves depend
   on what is played; their change through the rig much less;
5. the raw long-term spectrum with the best library cab, after taking out
   the best quadratic trend over the bands (what a tone stack and a broad
   EQ could fix), "loosely" as in stage 2.

A drive pair costs 0.5 more (there are 38 times as many pairs as amps
alone; without it, odd pairs won by chance on the dev takes).

**Tuning, on two dev takes outside the evaluation's 12 (1 and 7, Replayed,
4 rigs).** The first weights (dynamics 0.25 with its 10th percentile,
attack and sustain; the raw spectrum without the trend; no pair cost) put
the true amp 56th, 42nd, 9th and 7th, and every top entry was a drive pair.
The target's reverb and delay, which the dry cache cannot have, moved the
dynamics part to 7–8.6 for the true amp. After the changes above: 67th,
31st, 1st and 50th. A wash on two takes; the dev budget stopped there.

The trim on the search's DI is the cache's level plus the difference of the
two DIs' playing levels (the 90th percentile of 2048-sample frame RMS), so
a quieter performance is screened with more trim. The trim prior applies.

**Keying** (`PrerenderCache`). One file per amp and per drive → amp pair
under `units/`, named by a hash of the capture paths. Its key, stored in the
file: the format version, frame and band layout, quantization step, sample
rate, a fingerprint of the render state (the engine defaults the renders
use), the levels, blends and capture size, the DI's hash, and each capture's
canonical path, size and modification time. `manifest.json` holds the DI's
level and dynamics and the settings. A file whose key differs is stale and
is rebuilt in place; adding a capture renders only its own units (its amp
alone and its pairs). Files are written to a temporary name and renamed;
a cancelled build keeps the units it finished. `build(library, options,
progress, cancel)` runs on `BuildOptions::threads`.

**Stage 2 with the cache** (`Search::screen_cached`, on when
`SearchOptions::prerender` is set):
1. Every cached render is scored; each amp keeps its best level alone and
   its best render per drive.
2. Families: complete-linkage clusters of the amps' cached renders (the
   same parts, between captures, level by level), threshold 0.2 of the
   median distance as before.
3. The best 12 families by their amp alone and the best 8 more by their
   best drive pair (`cache_families` 20, `cache_drive_families` 8) are
   rendered for real, as stage 2 renders: the best member at its cached
   trim, ±4.5 dB, with TIGHT, with the compressor, with both, and its 2 best
   cached drive pairs. A drive is kept when it beats the amp alone by
   max(0.3, 8 %), as before.
4. Every member of the best 6 families at its family's best settings; one
   capture per family is shortlisted. Stages 3–5 are unchanged.

Without a cache, the old stage 2 runs unchanged.

### Accuracy of the analytic cab

`prerender::tests::the_analytic_cab_matches_a_render`: the capture's output
analysed and filtered by the cab's band response, against the render
through the cab (0.5 s IR) analysed directly, for a high-gain and a clean
capture through three cabs (Mesa 4x12, Megabite, Bassman):

| | long-term spectrum (60 Hz–12 kHz) | per frame and band (frames within 40 dB of the loudest) | richness profile | flatness profile |
|---|---:|---:|---:|---:|
| ENGL Savage (high gain) | 0.29–0.32 dB | 1.0–1.2 dB | 0.47–0.73 dB | 0.36–0.48 dB |
| JC120 (clean) | 0.54–0.69 dB | 1.4 dB | 0.75–0.84 dB | 0.48–0.72 dB |

The test's tolerance: 0.8, 1.6, 1.0 and 1.0 dB. The error is larger for the
clean capture because its sparse harmonics are not flat within a band (the
band power then does not scale by the band's mean response), and per frame
because the cab's ringing spills between frames. Outside 60 Hz–12 kHz a
cab's response is far down and a render's floor sets the level (errors up
to 18 dB at 14–16 kHz), so the spectrum is compared over 60 Hz–12 kHz
only, as the score's is. For scale: two captures' long-term spectra differ
by several dB.

### Build

Full library (94 amps, 38 drives): 3,666 units, 22,016 renders (470 amps
alone, 114 drive recordings, 21,432 pair renders), **608 s at 6 threads**
under `nice -n 19`, **301 MB** (about 14 KB per render). Two drive levels
instead of three would make it about 200 MB and 7 minutes. Loading and
scoring the whole cache in a search: **1.6 s** (median, 6 threads).

### Results

Two full runs at 6 threads under `nice -n 19`. Run 1 is the benchmark
(`tonematch_bench`, 19 rigs: the 5 presets and 14 seeded random rigs, 9 of
them with a drive; Exact). Run 2 is the 12 Replayed takes with the cache
screen, against milestone 2b's run on the same takes and rigs. All numbers
are from `searches.jsonl`. "Rendered" is the true family among the 20 the
cache sent to real renders; "cache rank" is the true capture's rank in the
cache screen (best setting, alone or with a drive) among the 94 amps.

**Run 1: benchmark (Exact; the cache holds the target's own DI)**

| | old A | **cache A** | old B | **cache B** |
|---|---:|---:|---:|---:|
| found score (median) | 5.23 | 5.44 | 6.53 | 6.40 |
| MR-STFT best vs target (median, dB) | 2.52 | 2.31 | 2.63 | 2.72 |
| true capture best | 37 % (7/19) | 42 % (8/19) | – | – |
| true capture in top 3 | 37 % (7/19) | 47 % (9/19) | – | – |
| true family shortlisted | 47 % (9/19) | 58 % (11/19) | – | – |
| … drive rigs | 2/9 | 3/9 | – | – |
| true family rendered after the cache screen | – | 79 % (15/19); drive rigs 7/9 | – | – |
| true capture's cache rank (median) | – | 20 | – | – |
| drive yes/no right | 58 % (11/19) | 58 % (11/19) | 53 % (10/19) | 47 % (9/19) |
| cab right | 100 % (18/18) | 94 % (17/18) | 89 % (16/18) | 83 % (15/18) |
| seconds per search, median / max | 27.0 / 39.1 | **22.5 / 43.7** | 26.0 / 47.4 | **22.2 / 31.8** |
| stage 2 seconds (median) | 10.7 | **5.8** (cache 1.6) | 10.6 | **5.8** |

Guitarjam is a short clip (two snippets), so these searches are faster than
the Replayed ones.

**Run 2: Replayed, 12 takes (the target's notes are not guitarjam's)**

| | M2b A | **M2c A** | M2b B | **M2c B** |
|---|---:|---:|---:|---:|
| found score (median) | 4.87 | 5.18 | 6.49 | 6.18 |
| found − true (median) | +2.83 | +4.02 | +4.99 | +4.05 |
| true capture best | 33 % (8/24) | 21 % (5/24) | – | – |
| true capture in top 3 | 38 % (9/24) | 25 % (6/24) | – | – |
| true family shortlisted | 46 % (11/24) | 42 % (10/24) | – | – |
| … drive rigs | 1/10 | **3/10** | – | – |
| true family in top 3 | 38 % (9/24) | 25 % (6/24) | – | – |
| true family rendered after the cache screen | – | 63 % (15/24); drive rigs 7/10 | – | – |
| true capture's cache rank (median) | – | 23 | – | – |
| true capture's stage 2 rank (median) | 13 | 18 | – | – |
| drive yes/no right | 71 % (17/24) | 67 % (16/24) | 67 % (16/24) | 67 % (16/24) |
| compressor on/off right | 54 % (13/24) | 62 % (15/24) | 50 % (12/24) | 58 % (14/24) |
| cab right | 95 % (21/22) | 91 % (20/22) | 95 % (21/22) | 91 % (20/22) |
| trim error (median, dB) | 5.9 | 5.1 | 5.5 | 5.1 |
| MR-STFT best vs target (median, dB) | 2.32 | 2.48 | 2.71 | 2.67 |
| another true rig (median, dB) | 7.52 | 7.52 | 7.52 | 7.52 |
| seconds per search, median / max | 59 / 82 | **42 / 52** | 59 / 83 | **42 / 50** |
| stage 2 seconds (median) | 21.7 | **8.6** (cache 1.6) | 21.8 | **8.6** |

**Listening packs** (6 rigs each, same format as before, `answer_key.json`
one level up; not yet listened to):
`/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2c/bench/pack/`
(cache screen, A; `true-rig.wav` is the target itself in the exact
situation) and
`/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2c/replayed12/pack/`.

### What the results say

- **Speed: met.** Stage 2 went from 21.7 s to 8.6 s on the Replayed takes
  (1.6 s of it the cache), and a whole search from 59 s to 42 s (median;
  maximum 82 → 52 s). On the benchmark stage 2 halves (10.7 → 5.8 s).
- **Coverage of drive rigs: better.** The cache screens every drive → amp
  pair, so the true family of a drive rig now reaches the real renders in
  7 of 9 (benchmark) and 7 of 10 (Replayed) searches, against only the
  2 best amps' fronts before. It is shortlisted in 3 of 10 Replayed drive
  searches, against 1 of 10 in milestone 2b, and 3 of 9 on the benchmark
  (2 of 9 old).
- **Capture identity: not better on the Replayed takes, slightly better on
  the benchmark.** The true capture is in the top 3 for 25 % of the Replayed
  A searches (38 % in 2b) and its stage 2 rank fell from 13 to 18. On the
  benchmark the cache screen beats the old one (47 % against 37 %).
- **The note-independent screen holds up about as well with other notes as
  with its own.** The true capture's cache rank is 20 (median) on the
  benchmark, where the cache holds the target's DI, and 23 on the Replayed
  takes, where it does not; the true family reaches the renders in 79 %
  and 63 %. The features do not use frame alignment, so the exact
  situation helps little. But a median rank of 20–23 among 94 means the
  cache screen is a coarse filter: it works by sending 20 families to the
  renders, not by ranking the truth first.
- **Found scores**: B improved (6.49 → 6.18 median), A got worse (4.87 →
  5.18), in line with the true capture being found less often in A.

### Remaining failure cases, with diagnosis

1. **The true family reaches the renders but is not shortlisted** (A: 5 of
   15 on the Replayed takes, 4 of 15 on the benchmark, mostly drive rigs).
   This is milestone 2b's failure case 1 again: the stage 2 render metric
   on the excerpts, with the neutral cab and no effects, ranks other
   captures higher than the true one at the true one's own front. The
   cache gets the candidates to that metric; the metric decides.
2. **The cache screen itself misses about a third of the true families**
   (Replayed A: 9 of 24 not rendered). The cache cannot model the target's
   compressor settings, reverb, delay or extreme cuts, and its drives sit
   at one gain and level. On the dev takes the dynamics part measured the
   target's reverb more than the amp (the reason its 10th percentile,
   attack and sustain were dropped), and the true amp's dynamics part stays
   high (4–6) where the rig has effects.
3. **The drive pair the cache picks for the true amp is rarely the true
   drive** (TS9 for a TS808, which is close; otherwise unrelated pedals):
   with 38 drives at 6 settings, near-equivalent pairs win by chance. The
   0.5 pair cost keeps amps alone in the running but does not pick the
   drive.
4. **Weights are thinly tuned.** Two dev takes (4 rigs) gave a wash between
   the first and the final weights (true amp's cache rank 56/42/9/7 →
   67/31/1/50). More dev data would be the next step, ideally scoring each
   part's rank of the truth separately; also an effects-aware target view
   (milestone 2b's suggestion) for part 4.

