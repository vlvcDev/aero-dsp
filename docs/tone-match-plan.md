# Tone Match: plan

Rebuild the tone of a guitar recording as an aero-dsp rig, by matching it
note for note against your own playing.

Status: **milestones 1 and 2 built** (the match score and the search; results
at the end). Version 1 is the first build; version 2 (training the rig)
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

- **Notes:** run Basic Pitch (already installed for tabs,
  `services/catalog/pedal_catalog/transcription_worker.py`) on the *recording*.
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
