# Tone Match: plan

Rebuild the tone of a guitar recording as an aero-dsp rig, by matching it
note for note against your own playing.

Status: **plan**. Version 1 is the first build; version 2 (training the rig)
follows if version 1 leaves a gap. Nothing is built yet.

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
