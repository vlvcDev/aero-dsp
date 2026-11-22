//! Tone Match, milestone 2: the search (docs/tone-match-plan.md, "Search";
//! results under "Milestone 2 results").
//!
//! Given a target recording, the player's DI of the same notes, and the
//! snippets that pair them, [`search`] finds pedalboard settings that turn the
//! DI into the target. Every candidate is an ordinary [`EngineState`],
//! rendered by the real engine and scored with [`super::score`]. Stages, cheap
//! to expensive:
//!
//! 1. **Tails**: reverb and delay starting values, from comparing the
//!    target's clean stops with a small table of reverb and delay tails
//!    rendered through the engine.
//! 2. **Captures**: every amp capture at three input levels, lite size, with a
//!    neutral cab, each snippet's first [`SearchOptions::screen_seconds`]. The
//!    render is EQ-matched to the target before scoring, so the score asks
//!    "how close can this capture get once cab and EQ are fitted?"
//!    (distortion, flatness, dynamics, fine spectrum), plus a little of the
//!    raw spectrum. The best amps are tried again between the levels and with
//!    TIGHT; drive captures go in front of the best amps and are kept when
//!    they clearly beat the amp alone.
//! 3. **Cab + EQ**: each kept capture is recorded once (Tone Lab's capture
//!    views). For every cab, the tone stack, cab cuts and amp EQ are fitted on
//!    the stored capture output's spectrum (all linear), and the best cabs are
//!    rendered exactly from the view.
//! 4. **Refine**: settings before the capture (input trim, TIGHT, compressor,
//!    drive level) by grids, each point a new recording; CMA-ES over the
//!    settings after the capture (tone stack, amp EQ, cab cuts, reverb,
//!    delay), every evaluation a replay of the stored output.
//! 5. **Choose**: the best few, each with a different amp capture.

use super::{
    BANDS, Features, Mode, Parts, RATE, Score, Snippet, WEIGHTS_EXACT, WEIGHTS_REPLAYED,
    band_levels, bands, candidate_tail, cmaes::Cmaes, score_features, tail_distance,
};
use crate::{
    EngineState, capture_info,
    nam_eq::NamEqSettings,
    tone_lab::{self, Capture, Views},
};
use rustfft::{FftPlanner, num_complex::Complex32};
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

const HZ: f32 = RATE as f32;

// ---------------------------------------------------------------- library

/// One capture in the library.
#[derive(Clone, Debug, Serialize)]
pub struct LibraryCapture {
    pub path: String,
    pub name: String,
    /// A drive pedal (its NAM metadata says `gear_type: pedal`): tried in
    /// front of an amp, never alone.
    pub drive: bool,
    /// The capture includes a cab (amp + cab, full rig).
    pub includes_cab: bool,
}

/// The captures and cabs a search may use.
#[derive(Clone, Debug, Default, Serialize)]
pub struct Library {
    pub captures: Vec<LibraryCapture>,
    pub cabs: Vec<String>,
}

fn stem(path: &str) -> String {
    Path::new(path)
        .file_stem()
        .map_or_else(|| path.to_owned(), |s| s.to_string_lossy().into_owned())
}

fn files(dir: &Path, extension: &str, recursive: bool, out: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for path in entries.flatten().map(|e| e.path()) {
        if path.is_dir() {
            if recursive {
                files(&path, extension, true, out);
            }
        } else if path
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case(extension))
        {
            out.push(path);
        }
    }
}

impl Library {
    /// Every `.nam` in `models` and every `.wav` in `irs` and its folders.
    /// Drives are told from amps by the capture's metadata
    /// ([`capture_info::gear_type`] = "pedal").
    pub fn scan(models: &Path, irs: &Path) -> Self {
        let mut nams = Vec::new();
        files(models, "nam", false, &mut nams);
        nams.sort();
        let mut wavs = Vec::new();
        files(irs, "wav", true, &mut wavs);
        wavs.sort();
        Self {
            captures: nams
                .into_iter()
                .map(|p| Self::capture(&p.to_string_lossy()))
                .collect(),
            cabs: wavs
                .into_iter()
                .map(|p| p.to_string_lossy().into_owned())
                .collect(),
        }
    }

    /// One capture's library entry.
    pub fn capture(path: &str) -> LibraryCapture {
        let p = Path::new(path);
        LibraryCapture {
            path: path.to_owned(),
            name: stem(path),
            drive: capture_info::gear_type(p).as_deref() == Some("pedal"),
            includes_cab: capture_info::includes_cab(p),
        }
    }

    /// The library without these captures (by path; the same file under
    /// another spelling of its path counts).
    pub fn without(&self, paths: &[&str]) -> Self {
        let resolve = |p: &str| std::fs::canonicalize(p).unwrap_or_else(|_| PathBuf::from(p));
        let removed: Vec<PathBuf> = paths.iter().map(|p| resolve(p)).collect();
        Self {
            captures: self
                .captures
                .iter()
                .filter(|c| !removed.contains(&resolve(&c.path)))
                .cloned()
                .collect(),
            cabs: self.cabs.clone(),
        }
    }

    fn amps(&self) -> Vec<usize> {
        (0..self.captures.len())
            .filter(|&i| !self.captures[i].drive)
            .collect()
    }

    fn drives(&self) -> Vec<usize> {
        (0..self.captures.len())
            .filter(|&i| self.captures[i].drive)
            .collect()
    }
}

// ---------------------------------------------------------------- options

#[derive(Clone, Debug, Serialize)]
pub struct SearchOptions {
    pub mode: Mode,
    pub threads: usize,
    /// Rendered before each snippet so the rig settles (stages 3 and 4).
    pub preroll_seconds: f32,
    /// Stage 2 renders only each snippet's first this many seconds, with
    /// [`SearchOptions::screen_preroll_seconds`] before it.
    pub screen_seconds: f32,
    pub screen_preroll_seconds: f32,
    /// Input levels tried in stage 2 (input trim, dB).
    pub screen_levels_db: Vec<f32>,
    /// Captures kept after stage 2 (each a different amp).
    pub keep: usize,
    /// Drives are tried in front of this many of the best amps (0: never).
    pub drive_amps: usize,
    /// A drive is kept when it beats its amp alone by this much (stage 2
    /// score), and by [`SearchOptions::drive_margin_share`] of it.
    pub drive_margin: f64,
    pub drive_margin_share: f64,
    /// Cabs rendered exactly per capture in stage 3, after the estimate.
    pub cabs_verified: usize,
    /// CMA-ES evaluations per candidate: every kept capture gets
    /// `refine_first`, the best [`SearchOptions::results`] then get the rest
    /// of `refine_evaluations`.
    pub refine_first: usize,
    pub refine_evaluations: usize,
    /// CMA-ES's starting step, as a share of each control's range.
    pub refine_sigma: f64,
    /// CMA-ES evaluates with the short (64 ms) cab IR, twice as fast; its
    /// best point is then rendered exactly.
    pub fast_refine: bool,
    /// Stage 2 tries this many of the best amps again at their level ±4.5 dB.
    pub level_refine: usize,
    /// Candidates returned, each with a different amp capture.
    pub results: usize,
    /// Keep the base state's gate, DE-MUD and DEHISS (the player's cleanup
    /// for their own guitar); otherwise they are switched off.
    pub keep_cleanup: bool,
    pub seed: u64,
}

impl Default for SearchOptions {
    fn default() -> Self {
        Self {
            mode: Mode::Replayed,
            threads: 16,
            preroll_seconds: 1.0,
            screen_seconds: 1.5,
            screen_preroll_seconds: 0.25,
            screen_levels_db: vec![-9.0, 0.0, 9.0],
            keep: 5,
            drive_amps: 2,
            drive_margin: 0.3,
            drive_margin_share: 0.08,
            cabs_verified: 3,
            refine_first: 60,
            refine_evaluations: 300,
            refine_sigma: 0.04,
            fast_refine: true,
            level_refine: 12,
            results: 3,
            keep_cleanup: true,
            seed: 0x70AE_3A7C,
        }
    }
}

// ---------------------------------------------------------------- results

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Stage {
    Tails,
    Captures,
    Cabs,
    Refine,
    Choose,
}

/// What the search is doing, for a progress bar.
#[derive(Clone, Debug, Serialize)]
pub struct Progress {
    pub stage: Stage,
    /// Of the current stage, 0 to 1.
    pub fraction: f32,
    /// Best exact score so far (stages 3 and later).
    pub best: Option<f64>,
}

/// Reverb and delay settings (None = off).
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Effects {
    /// (decay seconds, mix)
    pub reverb: Option<(f32, f32)>,
    /// (time ms, feedback, mix)
    pub delay: Option<(f32, f32, f32)>,
}

/// Stage 1's reading of the target's tails.
#[derive(Clone, Debug, Default, Serialize)]
pub struct TailEstimate {
    /// Snippets of the target with a clean stop.
    pub tails: usize,
    /// The echo found in the target's tails (median delay, ms).
    pub echo_ms: Option<f32>,
    /// The estimate: the table entry closest to the target's tails.
    pub effects: Effects,
    /// Its tail distance, and that of no effects.
    pub distance: f64,
    pub none_distance: f64,
}

/// One stage 2 result.
#[derive(Clone, Debug, Serialize)]
pub struct Screened {
    pub capture: String,
    pub drive: Option<String>,
    pub trim_db: f32,
    pub score: f64,
}

/// One rig found.
#[derive(Clone, Debug, Serialize)]
pub struct Candidate {
    /// Pedalboard settings over the base state's other settings.
    pub state: EngineState,
    /// Exact score (per snippet inside).
    pub score: Score,
    pub capture: String,
    pub drive: Option<String>,
    pub cab: Option<String>,
    /// The settings in a line.
    pub summary: String,
    /// The candidate against the target in Tone Lab's words.
    pub comparison: String,
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct Counts {
    /// Stage 2 renders (lite captures, short excerpts).
    pub screens: usize,
    /// Full renders that record the captures' output.
    pub recordings: usize,
    /// Renders that replay a stored capture output.
    pub replays: usize,
    /// Other short renders (tail table, cab responses).
    pub other: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct SearchReport {
    /// Best first.
    pub candidates: Vec<Candidate>,
    pub tails: TailEstimate,
    /// Stage 2, best first (each capture at its best level).
    pub screened: Vec<Screened>,
    /// Drive + amp pairs that beat the amp alone in stage 2.
    pub drives_kept: usize,
    /// Seconds per stage.
    pub seconds: Vec<(Stage, f64)>,
    pub total_seconds: f64,
    pub counts: Counts,
    /// The best exact score after each step of stages 3 and 4.
    pub trace: Vec<(String, f64)>,
}

// ---------------------------------------------------------------- internals

/// Settings before the captures: changing any of them needs a new recording.
#[derive(Clone, Debug, PartialEq)]
struct Pre {
    amp: usize,
    drive: Option<usize>,
    trim_db: f32,
    drive_db: f32,
    tight_hz: f32,
    /// (threshold dB, ratio)
    compressor: Option<(f32, f32)>,
}

/// Settings after the amp capture: answered by replaying its stored output.
#[derive(Clone, Debug, PartialEq)]
struct Post {
    /// Index into the library's cabs; None = cab off.
    cab: Option<usize>,
    tone: [f32; 3],
    eq: [f32; 6],
    low_cut_hz: f32,
    high_cut_hz: f32,
    effects: Effects,
}

/// Snippet windows laid end to end, each after a pre-roll, as one input.
struct Layout {
    input: Vec<f32>,
    /// Each snippet's range in `input`.
    segments: Vec<(usize, usize)>,
}

impl Layout {
    fn new(di: &[f32], windows: &[(f32, f32)], preroll: f32) -> Self {
        let mut input = Vec::new();
        let mut segments = Vec::new();
        for &(start, end) in windows {
            let a = ((start.max(0.0) * HZ) as usize).min(di.len());
            let b = ((end.max(0.0) * HZ) as usize).clamp(a, di.len());
            let from = a.saturating_sub((preroll * HZ) as usize);
            input.extend_from_slice(&di[from..a]);
            let s = input.len();
            input.extend_from_slice(&di[a..b]);
            segments.push((s, input.len()));
        }
        Self { input, segments }
    }

    fn mono_segments(&self, output: &[[f32; 2]]) -> Vec<Vec<f32>> {
        self.segments
            .iter()
            .map(|&(a, b)| {
                let b = b.min(output.len());
                super::downmix(&output[a.min(b)..b])
            })
            .collect()
    }
}

/// A recording's capture views, the capture output's spectrum per snippet,
/// and the exact score of the render.
type Recording = (Arc<Views>, Arc<Vec<Vec<f64>>>, Score);

/// A named set of variants of the settings before the capture.
type PrePhase<'a> = (&'a str, &'a dyn Fn(&Work) -> Vec<Pre>);

/// A candidate under refinement.
#[derive(Clone)]
struct Work {
    pre: Pre,
    post: Post,
    views: Arc<Views>,
    /// Power spectrum of the amp capture's output per snippet.
    spectra: Arc<Vec<Vec<f64>>>,
    score: Score,
}

struct Search<'a> {
    options: &'a SearchOptions,
    library: &'a Library,
    neutral: EngineState,
    targets: Vec<Features>,
    screen_targets: Vec<Features>,
    layout: Layout,
    screen_layout: Layout,
    cancel: &'a AtomicBool,
    progress: &'a (dyn Fn(&Progress) + Sync),
    counts: Mutex<Counts>,
    best: Mutex<f64>,
    trace: Mutex<Vec<(String, f64)>>,
    eq_layout: NamEqSettings,
}

const CANCELLED: &str = "cancelled";

/// Stage 2: the raw (un-EQ-matched) spectrum counts this much against the
/// EQ-matched score.
const LOOSE_SPECTRUM: f64 = 0.25;
/// TIGHT tried in stage 2's second pass (Hz).
const SCREEN_TIGHT_HZ: f32 = 180.0;
/// Tone stack and amp EQ gain grids for the fit (dB).
const TONE_RANGE: f32 = 12.0;
const EQ_RANGE: f32 = 15.0;
const FIT_STEP: f32 = 0.5;
/// The fit's cost per dB of gain (keeps settings modest when they don't help).
const FIT_COST_PER_DB: f64 = 0.004;
/// The amp EQ is used when it improves the fitted spectrum by this much (dB).
const EQ_WORTH_DB: f64 = 0.15;
/// Effects are switched on only if that improves the exact score this much.
const EFFECT_MARGIN: f64 = 0.05;

/// Runs `job(0..count)` on `threads` threads; None if cancelled.
fn parallel<T: Send>(
    threads: usize,
    count: usize,
    cancel: &AtomicBool,
    job: impl Fn(usize) -> T + Sync,
) -> Option<Vec<T>> {
    let next = AtomicUsize::new(0);
    let results: Mutex<Vec<Option<T>>> = Mutex::new((0..count).map(|_| None).collect());
    std::thread::scope(|scope| {
        for _ in 0..threads.max(1).min(count) {
            scope.spawn(|| {
                loop {
                    if cancel.load(Ordering::Relaxed) {
                        break;
                    }
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    if i >= count {
                        break;
                    }
                    let value = job(i);
                    results.lock().expect("results")[i] = Some(value);
                }
            });
        }
    });
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    Some(
        results
            .into_inner()
            .expect("results")
            .into_iter()
            .map(|r| r.expect("every job ran"))
            .collect(),
    )
}

/// The base state with every setting the search controls at neutral, and
/// time-varying and pitch effects (out of version 1's scope) off.
fn neutral_state(base: &EngineState, keep_cleanup: bool) -> EngineState {
    let mut s = base.clone();
    s.custom_patch = None;
    s.sample_rate = RATE;
    s.tuner_enabled = false;
    s.metronome_enabled = false;
    s.pre_model = None;
    s.pre_bypassed = false;
    s.model = None;
    s.amp_bypassed = false;
    s.pedal_drive_db = 0.0;
    s.pedal_mix = 1.0;
    s.pedal_level_db = 0.0;
    s.input_trim_db = 0.0;
    s.amp_bass_db = 0.0;
    s.amp_mid_db = 0.0;
    s.amp_treble_db = 0.0;
    s.amp_tight_hz = 0.0;
    s.amp_eq.enabled = true;
    s.amp_eq.pre = false;
    for band in &mut s.amp_eq.bands {
        band.gain_db = 0.0;
    }
    s.cabinet_enabled = false;
    s.cabinet_ir = None;
    s.cabinet_folder = None;
    s.cabinet_gain_db = 0.0;
    s.cabinet_low_cut_hz = 0.0;
    s.cabinet_high_cut_hz = 0.0;
    s.compressor_enabled = false;
    s.compressor_visible = false;
    s.reverb_enabled = false;
    s.reverb_visible = false;
    s.delay_enabled = false;
    s.delay_visible = false;
    s.eq_enabled = false;
    s.eq_visible = false;
    for (enabled, visible) in [
        (&mut s.chorus_enabled, &mut s.chorus_visible),
        (&mut s.flanger_enabled, &mut s.flanger_visible),
        (&mut s.tremolo_enabled, &mut s.tremolo_visible),
        (&mut s.harmonizer_enabled, &mut s.harmonizer_visible),
        (&mut s.octaver_enabled, &mut s.octaver_visible),
    ] {
        *enabled = false;
        *visible = false;
    }
    if !keep_cleanup {
        s.gate_enabled = false;
        s.demud_enabled = false;
        s.dehiss_enabled = false;
    }
    s
}

fn apply_effects(s: &mut EngineState, effects: &Effects) {
    match effects.reverb {
        Some((decay, mix)) => {
            s.reverb_enabled = true;
            s.reverb_visible = true;
            s.reverb_decay_seconds = decay;
            s.reverb_mix = mix;
        }
        None => {
            s.reverb_enabled = false;
            s.reverb_visible = false;
        }
    }
    match effects.delay {
        Some((time, feedback, mix)) => {
            s.delay_enabled = true;
            s.delay_visible = true;
            s.delay_time_ms = time;
            s.delay_feedback = feedback;
            s.delay_mix = mix;
        }
        None => {
            s.delay_enabled = false;
            s.delay_visible = false;
        }
    }
}

fn mean(values: impl IntoIterator<Item = f64>) -> f64 {
    let (mut sum, mut n) = (0.0, 0usize);
    for v in values {
        sum += v;
        n += 1;
    }
    if n == 0 { 0.0 } else { sum / n as f64 }
}

fn mean_abs(a: &[f32], b: &[f32]) -> f64 {
    mean(a.iter().zip(b).map(|(x, y)| f64::from((x - y).abs())))
}

/// The score's total without its tail part (stage 2 renders excerpts).
fn total_without_tail(parts: &Parts, mode: Mode) -> f64 {
    let weights = match mode {
        Mode::Exact => WEIGHTS_EXACT,
        Mode::Replayed => WEIGHTS_REPLAYED,
    };
    parts
        .to_array()
        .iter()
        .zip(weights)
        .enumerate()
        .filter(|(i, _)| *i != 5)
        .map(|(_, (p, w))| p * w)
        .sum()
}

/// `audio` through a zero-phase filter that gives it `target`'s 1/6-octave
/// spectral envelope (smoothed over three bands, at most ±24 dB).
fn eq_matched(planner: &mut FftPlanner<f32>, audio: &[f32], target: &[f32]) -> Vec<f32> {
    if audio.is_empty() {
        return Vec::new();
    }
    let own = bands(&tone_lab::power_spectrum(audio));
    let raw: Vec<f32> = target.iter().zip(&own).map(|(t, o)| t - o).collect();
    let n_bands = raw.len();
    let difference: Vec<f32> = (0..n_bands)
        .map(|i| {
            let a = raw[i.saturating_sub(1)];
            let c = raw[(i + 1).min(n_bands - 1)];
            (0.25 * a + 0.5 * raw[i] + 0.25 * c).clamp(-24.0, 24.0)
        })
        .collect();
    let n = (audio.len() + 8192).next_power_of_two();
    let mut buffer: Vec<Complex32> = audio
        .iter()
        .map(|s| Complex32::new(*s, 0.0))
        .chain(std::iter::repeat(Complex32::new(0.0, 0.0)))
        .take(n)
        .collect();
    planner.plan_fft_forward(n).process(&mut buffer);
    for k in 0..=n / 2 {
        let f = k as f32 * HZ / n as f32;
        let position = (6.0 * (f.max(1.0) / super::BAND_LOW_HZ as f32).log2())
            .clamp(0.0, (n_bands - 1) as f32);
        let i = position.floor() as usize;
        let j = (i + 1).min(n_bands - 1);
        let frac = position - i as f32;
        let db = difference[i] * (1.0 - frac) + difference[j] * frac;
        let gain = 10f32.powf(db / 20.0) / n as f32;
        buffer[k] *= gain;
        if k > 0 && k < n / 2 {
            buffer[n - k] *= gain;
        }
    }
    planner.plan_fft_inverse(n).process(&mut buffer);
    buffer[..audio.len()].iter().map(|c| c.re).collect()
}

/// Per-band dB response of one filter control at each grid gain, sampled as
/// [`super::bands`] samples a band (16 points across it, power averaged).
struct ResponseTable {
    /// [control][grid index][band]
    db: Vec<Vec<Vec<f32>>>,
    grid: Vec<f32>,
}

fn band_points() -> Vec<Vec<f64>> {
    const POINTS: usize = 16;
    (0..BANDS)
        .map(|i| {
            let centre = super::BAND_LOW_HZ * 2f64.powf(i as f64 / 6.0);
            let (low, high) = (
                centre * 2f64.powf(-1.0 / 12.0),
                centre * 2f64.powf(1.0 / 12.0),
            );
            (0..POINTS)
                .map(|j| low * (high / low).powf((j as f64 + 0.5) / POINTS as f64))
                .collect()
        })
        .collect()
}

impl ResponseTable {
    fn new(controls: usize, range: f32, response: impl Fn(usize, f32, f64) -> f64) -> Self {
        let steps = (2.0 * range / FIT_STEP).round() as usize;
        let grid: Vec<f32> = (0..=steps).map(|i| -range + i as f32 * FIT_STEP).collect();
        let points = band_points();
        let db = (0..controls)
            .map(|c| {
                grid.iter()
                    .map(|&g| {
                        points
                            .iter()
                            .map(|band| {
                                let p = band.iter().map(|&f| response(c, g, f)).sum::<f64>()
                                    / band.len() as f64;
                                (10.0 * p.max(1e-30).log10()) as f32
                            })
                            .collect()
                    })
                    .collect()
            })
            .collect();
        Self { db, grid }
    }

    fn index(&self, gain: f32) -> usize {
        (((gain - self.grid[0]) / FIT_STEP).round().max(0.0) as usize).min(self.grid.len() - 1)
    }
}

/// The cab's low and high cuts: per setting (Hz, 0 = off, first), the
/// per-band dB response, measured through the engine.
struct CutTable {
    hz: Vec<f32>,
    db: Vec<Vec<f32>>,
}

/// Everything the stage 3 fit looks up.
struct Tables {
    tone: ResponseTable,
    eq: ResponseTable,
    low: CutTable,
    high: CutTable,
}

/// Low and high cut settings the fit tries (Hz).
const LOW_CUTS: [f32; 9] = [60.0, 80.0, 100.0, 130.0, 170.0, 220.0, 290.0, 380.0, 500.0];
const HIGH_CUTS: [f32; 8] = [
    3000.0, 4000.0, 5000.0, 6300.0, 8000.0, 10000.0, 12500.0, 16000.0,
];
/// The fit's cost of switching a cut on.
const FIT_COST_PER_CUT: f64 = 0.03;

impl Fit {
    fn apply(&self, post: &mut Post) {
        post.tone = self.tone;
        post.eq = self.eq;
        post.low_cut_hz = self.low_cut_hz;
        post.high_cut_hz = self.high_cut_hz;
    }
}

/// Fitted tone stack, amp EQ and cab cuts for one capture + cab.
#[derive(Clone, Debug)]
struct Fit {
    tone: [f32; 3],
    eq: [f32; 6],
    low_cut_hz: f32,
    high_cut_hz: f32,
    /// Mean absolute band difference (dB) the fit leaves.
    distance: f64,
}

impl<'a> Search<'a> {
    fn check(&self) -> Result<(), String> {
        if self.cancel.load(Ordering::Relaxed) {
            Err(CANCELLED.into())
        } else {
            Ok(())
        }
    }

    fn report(&self, stage: Stage, fraction: f32) {
        let best = *self.best.lock().expect("best");
        (self.progress)(&Progress {
            stage,
            fraction: fraction.clamp(0.0, 1.0),
            best: best.is_finite().then_some(best),
        });
    }

    fn note_best(&self, score: f64) {
        let mut best = self.best.lock().expect("best");
        if score < *best {
            *best = score;
        }
    }

    fn mark(&self, step: &str, works: &[Work]) {
        let best = works
            .iter()
            .map(|w| w.score.total)
            .fold(f64::INFINITY, f64::min);
        self.trace
            .lock()
            .expect("trace")
            .push((step.to_owned(), best));
    }

    fn count(&self, f: impl FnOnce(&mut Counts)) {
        f(&mut self.counts.lock().expect("counts"));
    }

    fn parallel<T: Send>(
        &self,
        count: usize,
        job: impl Fn(usize) -> T + Sync,
    ) -> Result<Vec<T>, String> {
        parallel(self.options.threads, count, self.cancel, job).ok_or_else(|| CANCELLED.into())
    }

    /// The rig for `pre` and `post` over the neutral base.
    fn state(&self, pre: &Pre, post: &Post) -> EngineState {
        let mut s = self.neutral.clone();
        let lib = &self.library.captures;
        s.model = Some(lib[pre.amp].path.clone());
        if let Some(d) = pre.drive {
            s.pre_model = Some(lib[d].path.clone());
            s.pedal_drive_db = pre.drive_db;
        }
        s.input_trim_db = pre.trim_db;
        s.amp_tight_hz = pre.tight_hz;
        if let Some((threshold, ratio)) = pre.compressor {
            s.compressor_enabled = true;
            s.compressor_visible = true;
            s.compressor_threshold_db = threshold;
            s.compressor_ratio = ratio;
        }
        match post.cab {
            Some(c) => {
                s.cabinet_enabled = true;
                s.cabinet_ir = Some(self.library.cabs[c].clone());
            }
            None => {
                s.cabinet_enabled = false;
                s.cabinet_ir = None;
            }
        }
        [s.amp_bass_db, s.amp_mid_db, s.amp_treble_db] = post.tone;
        for (band, gain) in s.amp_eq.bands.iter_mut().zip(post.eq) {
            if !band.cut {
                band.gain_db = gain;
            }
        }
        s.cabinet_low_cut_hz = post.low_cut_hz;
        s.cabinet_high_cut_hz = post.high_cut_hz;
        apply_effects(&mut s, &post.effects);
        s
    }

    fn score_output(&self, output: &[[f32; 2]], layout: &Layout, targets: &[Features]) -> Score {
        let candidate: Vec<Features> = layout
            .mono_segments(output)
            .iter()
            .map(|a| Features::analyze(a))
            .collect();
        score_features(targets.iter().zip(&candidate), self.options.mode)
    }

    // ------------------------------------------------------------ stage 1

    /// A plucked note that stops dead after 1.2 s, 0.3 s in, then silence.
    fn burst() -> (Vec<f32>, f32) {
        let start = (0.3 * HZ) as usize;
        let note = (1.2 * HZ) as usize;
        let total = (4.0 * HZ) as usize;
        let mut x = vec![0.0f32; total];
        for (i, o) in x[start..start + note].iter_mut().enumerate() {
            let t = i as f32 / HZ;
            let mut v = 0.0;
            for h in 1..10 {
                v += (std::f32::consts::TAU * 110.0 * h as f32 * t).sin() / h as f32;
            }
            *o = 0.25 * v * (-t * 0.8).exp();
        }
        (x, (start + note) as f32 / HZ)
    }

    /// Stage 1: tail features of each reverb/delay setting in a small table,
    /// rendered on [`Self::burst`] through the post-capture chain, against the
    /// target's tails.
    fn estimate_tails(&self) -> Result<TailEstimate, String> {
        let tails: Vec<&super::Tail> = self
            .targets
            .iter()
            .filter_map(|f| f.tail.as_ref())
            .collect();
        if tails.is_empty() {
            return Ok(TailEstimate::default());
        }
        let mut echoes: Vec<f32> = tails.iter().filter_map(|t| t.echo.map(|e| e.0)).collect();
        echoes.sort_by(f32::total_cmp);
        let echo_ms = echoes.get(echoes.len() / 2).map(|s| s * 1000.0);
        let mut table: Vec<Effects> = vec![Effects::default()];
        for decay in [0.6f32, 1.2, 2.5, 5.0, 10.0] {
            for mix in [0.1f32, 0.2, 0.35, 0.5] {
                table.push(Effects {
                    reverb: Some((decay, mix)),
                    delay: None,
                });
            }
        }
        if let Some(time) = echo_ms {
            for feedback in [0.0f32, 0.25, 0.5, 0.7] {
                for mix in [0.1f32, 0.2, 0.35, 0.5] {
                    table.push(Effects {
                        reverb: None,
                        delay: Some((time, feedback, mix)),
                    });
                }
            }
        }
        let (burst, stop) = Self::burst();
        let distance = |effects: &Effects| -> Result<f64, String> {
            let mut s = self.neutral.clone();
            apply_effects(&mut s, effects);
            let output = tone_lab::render(&s, Capture::Run, Capture::Run, &burst)?;
            self.count(|c| c.other += 1);
            let f = Features::analyze(&super::downmix(&output));
            let tail = candidate_tail(&f.envelope_db, stop, 0.0);
            Ok(mean(tails.iter().map(|t| tail_distance(t, &tail))))
        };
        let mut scored: Vec<(Effects, f64)> = table
            .iter()
            .zip(self.parallel(table.len(), |i| distance(&table[i]))?)
            .map(|(e, d)| Ok((*e, d?)))
            .collect::<Result<_, String>>()?;
        // Both together: the best reverb with the best delay.
        let best_of = |pick: fn(&Effects) -> bool| {
            scored
                .iter()
                .filter(|(e, _)| pick(e))
                .min_by(|a, b| a.1.total_cmp(&b.1))
                .map(|(e, _)| *e)
        };
        if let (Some(r), Some(d)) = (
            best_of(|e| e.reverb.is_some()),
            best_of(|e| e.delay.is_some()),
        ) {
            let both = Effects {
                reverb: r.reverb,
                delay: d.delay,
            };
            let value = distance(&both)?;
            scored.push((both, value));
        }
        let none_distance = scored[0].1;
        let (effects, distance) = scored
            .iter()
            .min_by(|a, b| a.1.total_cmp(&b.1))
            .copied()
            .unwrap_or_default();
        Ok(TailEstimate {
            tails: tails.len(),
            echo_ms,
            effects,
            distance,
            none_distance,
        })
    }

    // ------------------------------------------------------------ stage 2

    fn neutral_cab(&self, responses: &[Vec<f64>]) -> Option<usize> {
        if responses.is_empty() {
            return None;
        }
        let curves: Vec<Vec<f32>> = responses.iter().map(|r| bands(r)).collect();
        let median: Vec<f32> = (0..BANDS)
            .map(|b| {
                let mut v: Vec<f32> = curves.iter().map(|c| c[b]).collect();
                v.sort_by(f32::total_cmp);
                v[v.len() / 2]
            })
            .collect();
        (0..curves.len()).min_by(|&a, &b| {
            mean_abs(&curves[a], &median).total_cmp(&mean_abs(&curves[b], &median))
        })
    }

    fn screen_state(&self, pre: &Pre, neutral_cab: Option<usize>) -> EngineState {
        let includes_cab = self.library.captures[pre.amp].includes_cab;
        let post = Post {
            cab: if includes_cab { None } else { neutral_cab },
            tone: [0.0; 3],
            eq: [0.0; 6],
            low_cut_hz: 0.0,
            high_cut_hz: 0.0,
            effects: Effects::default(),
        };
        let mut s = self.state(pre, &post);
        // Fast and plain: lite captures, the short IR, no cleanup.
        s.render_nam_quality = 0;
        s.render_quality_profile = 0;
        s.gate_enabled = false;
        s.demud_enabled = false;
        s.dehiss_enabled = false;
        s
    }

    /// Stage 2 score of one rig on the excerpts.
    fn screen(&self, pre: &Pre, neutral_cab: Option<usize>) -> f64 {
        let state = self.screen_state(pre, neutral_cab);
        let Ok(output) = tone_lab::render(
            &state,
            Capture::Run,
            Capture::Run,
            &self.screen_layout.input,
        ) else {
            return f64::INFINITY;
        };
        self.count(|c| c.screens += 1);
        let mut planner = FftPlanner::new();
        let mut raw = Vec::new();
        let candidate: Vec<Features> = self
            .screen_layout
            .mono_segments(&output)
            .iter()
            .zip(&self.screen_targets)
            .map(|(audio, target)| {
                raw.push(mean_abs(
                    &target.bands_db,
                    &bands(&tone_lab::power_spectrum(audio)),
                ));
                Features::analyze(&eq_matched(&mut planner, audio, &target.bands_db))
            })
            .collect();
        let matched = score_features(
            self.screen_targets.iter().zip(&candidate),
            self.options.mode,
        );
        total_without_tail(&matched.parts, self.options.mode) + LOOSE_SPECTRUM * mean(raw)
    }

    // ------------------------------------------------------------ stage 3

    /// Power response of each cab (on Tone Lab's spectrum grid), measured by
    /// rendering an impulse through the cab alone.
    fn cab_responses(&self) -> Result<Vec<Vec<f64>>, String> {
        let results = self.parallel(self.library.cabs.len(), |c| {
            self.count(|c| c.other += 1);
            cab_response(&self.neutral, &self.library.cabs[c])
        })?;
        results.into_iter().collect()
    }

    /// Fits the tone stack, the cab's cuts (with a cab) and the amp EQ (if it
    /// helps by [`EQ_WORTH_DB`]) so that the capture output's spectrum
    /// through `cab` matches the target's, snippet by snippet: coordinate
    /// descent on each control's grid, with the score's band distance as the
    /// objective. All of these are linear, so a setting's spectrum is the
    /// stored one plus its dB response (docs/tone-lab.md, "Shape").
    fn fit(&self, spectra: &[Vec<f64>], cab: Option<&Vec<f64>>, tables: &Tables) -> Fit {
        let levels: Vec<Vec<f32>> = spectra
            .iter()
            .map(|p| match cab {
                Some(h) => band_levels(&p.iter().zip(h).map(|(a, b)| a * b).collect::<Vec<_>>()),
                None => band_levels(p),
            })
            .collect();
        // Controls: 0..3 tone stack, 3..9 amp EQ, 9 low cut, 10 high cut.
        let table = |c: usize, g: usize| -> &Vec<f32> {
            match c {
                0..3 => &tables.tone.db[c][g],
                3..9 => &tables.eq.db[c - 3][g],
                9 => &tables.low.db[g],
                _ => &tables.high.db[g],
            }
        };
        let grid_len = |c: usize| match c {
            0..3 => tables.tone.grid.len(),
            3..9 => tables.eq.grid.len(),
            9 => tables.low.hz.len(),
            _ => tables.high.hz.len(),
        };
        let cost = |c: usize, g: usize| -> f64 {
            match c {
                0..3 => FIT_COST_PER_DB * f64::from(tables.tone.grid[g].abs()),
                3..9 => FIT_COST_PER_DB * f64::from(tables.eq.grid[g].abs()),
                _ => {
                    if g > 0 {
                        FIT_COST_PER_CUT
                    } else {
                        0.0
                    }
                }
            }
        };
        let objective = |x: &[usize; 11]| -> f64 {
            let mut response = vec![0.0f32; BANDS];
            for (c, &g) in x.iter().enumerate() {
                for (r, v) in response.iter_mut().zip(table(c, g)) {
                    *r += v;
                }
            }
            let distance = mean(levels.iter().zip(&self.targets).map(|(l, t)| {
                let curve: Vec<f32> = l.iter().zip(&response).map(|(a, b)| a + b).collect();
                let m = curve.iter().sum::<f32>() / curve.len() as f32;
                mean(
                    curve
                        .iter()
                        .zip(&t.bands_db)
                        .map(|(c, t)| f64::from((c - m - t).abs())),
                )
            }));
            distance + x.iter().enumerate().map(|(c, &g)| cost(c, g)).sum::<f64>()
        };
        let mut free: Vec<usize> = vec![0, 1, 2];
        if cab.is_some() {
            free.extend([9, 10]);
        }
        let with_eq: Vec<usize> = free
            .iter()
            .copied()
            .chain(
                (0..6)
                    .filter(|&i| !self.eq_layout.bands[i].cut)
                    .map(|i| i + 3),
            )
            .collect();
        let descend = |controls: &[usize]| {
            let mut x = [0usize; 11];
            for (c, v) in x.iter_mut().enumerate().take(9) {
                *v = if c < 3 {
                    tables.tone.index(0.0)
                } else {
                    tables.eq.index(0.0)
                };
            }
            let mut best = objective(&x);
            for _ in 0..5 {
                let before = best;
                for &c in controls {
                    for g in 0..grid_len(c) {
                        let mut y = x;
                        y[c] = g;
                        let v = objective(&y);
                        if v < best {
                            best = v;
                            x = y;
                        }
                    }
                }
                if before - best < 1e-4 {
                    break;
                }
            }
            Fit {
                tone: std::array::from_fn(|i| tables.tone.grid[x[i]]),
                eq: std::array::from_fn(|i| tables.eq.grid[x[i + 3]]),
                low_cut_hz: tables.low.hz[x[9]],
                high_cut_hz: tables.high.hz[x[10]],
                distance: best,
            }
        };
        let plain = descend(&free);
        let with_eq = descend(&with_eq);
        if with_eq.distance < plain.distance - EQ_WORTH_DB {
            with_eq
        } else {
            plain
        }
    }

    fn capture_spectra(&self, views: &Views) -> Vec<Vec<f64>> {
        let data = &views.amp.data;
        self.layout
            .segments
            .iter()
            .map(|&(a, b)| {
                let b = b.min(data.len());
                tone_lab::power_spectrum(&data[a.min(b)..b])
            })
            .collect()
    }

    /// Records `pre` (with `post` after it): the exact score of that render
    /// and the capture views.
    fn record(&self, pre: &Pre, post: &Post) -> Result<Recording, String> {
        let (views, output) = tone_lab::record(&self.state(pre, post), &self.layout.input)?;
        self.count(|c| c.recordings += 1);
        let score = self.score_output(&output, &self.layout, &self.targets);
        let spectra = self.capture_spectra(&views);
        Ok((Arc::new(views), Arc::new(spectra), score))
    }

    fn replay(&self, pre: &Pre, post: &Post, views: &Views) -> Result<Score, String> {
        self.replay_with(pre, post, views, false)
    }

    /// [`Self::replay`]; `fast` uses the short (64 ms) cab IR.
    fn replay_with(
        &self,
        pre: &Pre,
        post: &Post,
        views: &Views,
        fast: bool,
    ) -> Result<Score, String> {
        let mut state = self.state(pre, post);
        if fast {
            state.render_quality_profile = 0;
        }
        let output = tone_lab::replay_with(&state, views, &self.layout.input)?;
        self.count(|c| c.replays += 1);
        Ok(self.score_output(&output, &self.layout, &self.targets))
    }

    // ------------------------------------------------------------ stage 4

    /// The unit-box coordinates CMA-ES searches for `post` (with its
    /// effects' structure fixed), and back.
    fn encode(&self, post: &Post) -> Vec<f64> {
        let mut x = Vec::new();
        for g in post.tone {
            x.push(f64::from((g + TONE_RANGE) / (2.0 * TONE_RANGE)));
        }
        for (i, g) in post.eq.iter().enumerate() {
            if !self.eq_layout.bands[i].cut {
                x.push(f64::from((g + EQ_RANGE) / (2.0 * EQ_RANGE)));
            }
        }
        if post.cab.is_some() {
            x.push(if post.low_cut_hz > 0.0 {
                0.15 + 0.85 * (post.low_cut_hz / 40.0).ln() as f64 / (300.0f64 / 40.0).ln()
            } else {
                0.075
            });
            x.push(if post.high_cut_hz > 0.0 {
                0.85 * (post.high_cut_hz / 2000.0).ln() as f64 / 8f64.ln()
            } else {
                0.925
            });
        }
        if let Some((decay, mix)) = post.effects.reverb {
            x.push((decay / 0.3).ln() as f64 / 40f64.ln());
            x.push(f64::from(mix));
        }
        if let Some((time, feedback, mix)) = post.effects.delay {
            x.push((time / 20.0).ln() as f64 / 90f64.ln());
            x.push(f64::from(feedback / 0.92));
            x.push(f64::from(mix));
        }
        x.into_iter().map(|v| v.clamp(0.0, 1.0)).collect()
    }

    fn decode(&self, template: &Post, x: &[f64]) -> Post {
        let mut it = x.iter().map(|v| v.clamp(0.0, 1.0) as f32);
        let mut next = || it.next().unwrap_or(0.5);
        let mut post = template.clone();
        for g in &mut post.tone {
            *g = -TONE_RANGE + 2.0 * TONE_RANGE * next();
        }
        for (i, g) in post.eq.iter_mut().enumerate() {
            if !self.eq_layout.bands[i].cut {
                *g = -EQ_RANGE + 2.0 * EQ_RANGE * next();
            }
        }
        if post.cab.is_some() {
            let low = next();
            post.low_cut_hz = if low < 0.15 {
                0.0
            } else {
                40.0 * (300.0f32 / 40.0).powf((low - 0.15) / 0.85)
            };
            let high = next();
            post.high_cut_hz = if high > 0.85 {
                0.0
            } else {
                2000.0 * 8f32.powf(high / 0.85)
            };
        }
        if post.effects.reverb.is_some() {
            let decay = 0.3 * 40f32.powf(next());
            post.effects.reverb = Some((decay, next()));
        }
        if post.effects.delay.is_some() {
            let time = 20.0 * 90f32.powf(next());
            let feedback = 0.92 * next();
            post.effects.delay = Some((time, feedback, next()));
        }
        post
    }

    /// Records each work item's variants of the settings before the capture
    /// (refitting the EQ on the new capture output) and keeps any that score
    /// better. `variants` gives each item's alternatives.
    fn try_pre(
        &self,
        works: &mut [Work],
        variants: impl Fn(&Work) -> Vec<Pre>,
        tables: &Tables,
        responses: &[Vec<f64>],
    ) -> Result<(), String> {
        let jobs: Vec<(usize, Pre)> = works
            .iter()
            .enumerate()
            .flat_map(|(w, work)| variants(work).into_iter().map(move |p| (w, p)))
            .collect();
        let results = self.parallel(jobs.len(), |j| -> Result<Work, String> {
            let (w, pre) = &jobs[j];
            let work = &works[*w];
            let (views, spectra, score) = self.record(pre, &work.post)?;
            let mut best = Work {
                pre: pre.clone(),
                post: work.post.clone(),
                views,
                spectra,
                score,
            };
            let fit = self.fit(&best.spectra, best.post.cab.map(|c| &responses[c]), tables);
            let mut post = best.post.clone();
            fit.apply(&mut post);
            if post != best.post {
                let score = self.replay(pre, &post, &best.views)?;
                if score.total < best.score.total {
                    best.post = post;
                    best.score = score;
                }
            }
            Ok(best)
        })?;
        for ((w, _), result) in jobs.iter().zip(results) {
            let candidate = result?;
            self.note_best(candidate.score.total);
            if candidate.score.total < works[*w].score.total {
                works[*w] = candidate;
            }
        }
        Ok(())
    }

    /// Replays each work item's post-capture variants and keeps the best.
    fn try_post(
        &self,
        works: &mut [Work],
        variants: impl Fn(&Work) -> Vec<(Post, f64)>,
    ) -> Result<(), String> {
        let jobs: Vec<(usize, Post, f64)> = works
            .iter()
            .enumerate()
            .flat_map(|(w, work)| variants(work).into_iter().map(move |(p, m)| (w, p, m)))
            .collect();
        let results = self.parallel(jobs.len(), |j| {
            let (w, post, _) = &jobs[j];
            self.replay(&works[*w].pre, post, &works[*w].views)
        })?;
        for ((w, post, margin), result) in jobs.into_iter().zip(results) {
            let score = result?;
            self.note_best(score.total);
            if score.total < works[w].score.total - margin {
                works[w].post = post;
                works[w].score = score;
            }
        }
        Ok(())
    }

    /// CMA-ES over each work item's post-capture settings, all items'
    /// generations evaluated together, until each has used `budget` more
    /// evaluations.
    /// CMA-ES over each work item's post-capture settings, all items'
    /// generations evaluated together, until each has used `budget` more
    /// evaluations. With [`SearchOptions::fast_refine`] the evaluations use
    /// the short (64 ms) cab IR, and the best point found is then rendered
    /// exactly and kept only if it beats the starting point exactly.
    fn refine(
        &self,
        works: &mut [Work],
        budget: usize,
        seed: u64,
        report: impl Fn(f32),
    ) -> Result<(), String> {
        let fast = self.options.fast_refine;
        let starts: Vec<Vec<f64>> = works.iter().map(|w| self.encode(&w.post)).collect();
        // The starting points' values on the evaluation's terms.
        let start_values: Vec<f64> = if fast {
            self.parallel(works.len(), |i| {
                self.replay_with(&works[i].pre, &works[i].post, &works[i].views, true)
                    .map(|s| s.total)
            })?
            .into_iter()
            .collect::<Result<_, _>>()?
        } else {
            works.iter().map(|w| w.score.total).collect()
        };
        let mut optimizers: Vec<Cmaes> = starts
            .iter()
            .zip(&start_values)
            .enumerate()
            .map(|(i, (x, v))| {
                let mut es = Cmaes::new(x, self.options.refine_sigma, seed ^ (i as u64 * 0x9E37));
                es.consider(x, *v);
                es
            })
            .collect();
        let mut used = vec![0usize; works.len()];
        let debug = std::env::var_os("TONEMATCH_DEBUG").is_some();
        loop {
            let mut jobs: Vec<(usize, Vec<f64>)> = Vec::new();
            let mut asked: Vec<(usize, Vec<Vec<f64>>)> = Vec::new();
            for (i, es) in optimizers.iter_mut().enumerate() {
                if used[i] + es.population() <= budget {
                    let xs = es.ask();
                    jobs.extend(xs.iter().map(|x| (i, x.clone())));
                    asked.push((i, xs));
                }
            }
            if jobs.is_empty() {
                break;
            }
            let results = self.parallel(jobs.len(), |j| {
                let (i, x) = &jobs[j];
                let post = self.decode(&works[*i].post, x);
                // Outside the box costs, so the search stays inside it.
                let outside: f64 = x.iter().map(|v| (v - v.clamp(0.0, 1.0)).powi(2)).sum();
                self.replay_with(&works[*i].pre, &post, &works[*i].views, fast)
                    .map(|s| (post, s, outside))
            })?;
            let mut values: Vec<Vec<f64>> = vec![Vec::new(); works.len()];
            for ((i, _), result) in jobs.iter().zip(results) {
                let (post, score, outside) = result?;
                values[*i].push(score.total + 10.0 * outside);
                if !fast {
                    self.note_best(score.total);
                    if score.total < works[*i].score.total {
                        works[*i].post = post;
                        works[*i].score = score;
                    }
                }
            }
            for (i, xs) in asked {
                if debug {
                    let lo = values[i].iter().copied().fold(f64::INFINITY, f64::min);
                    eprintln!(
                        "cma {i}: generation best {lo:.3}, overall {:.3}, sigma {:.3}",
                        optimizers[i].best().1,
                        optimizers[i].sigma()
                    );
                }
                optimizers[i].tell(&xs, &values[i]);
                used[i] += xs.len();
            }
            report(used.iter().sum::<usize>() as f32 / (budget * works.len()).max(1) as f32);
        }
        if fast {
            // The best point of each, rendered exactly.
            let found: Vec<Option<Post>> = optimizers
                .iter()
                .zip(&starts)
                .zip(works.iter())
                .map(|((es, start), w)| {
                    let (x, _) = es.best();
                    (x != start.as_slice()).then(|| self.decode(&w.post, x))
                })
                .collect();
            let exact = self.parallel(works.len(), |i| {
                found[i]
                    .as_ref()
                    .map(|post| self.replay(&works[i].pre, post, &works[i].views))
            })?;
            for (i, (post, score)) in found.into_iter().zip(exact).enumerate() {
                if let (Some(post), Some(score)) = (post, score) {
                    let score = score?;
                    self.note_best(score.total);
                    if score.total < works[i].score.total {
                        works[i].post = post;
                        works[i].score = score;
                    }
                }
            }
        }
        Ok(())
    }
}

/// Searches `library` for the rig that turns `di` into `target` over
/// `snippets` (target ranges in `target`, candidate ranges in `di`; mono,
/// 48 kHz). `base` supplies every setting the search does not control.
///
/// `progress` is called as the stages advance; setting `cancel` stops the
/// search at the next job boundary with the error "cancelled".
#[allow(clippy::too_many_arguments)] // the job's inputs, kept explicit for the protocol
pub fn search(
    target: &[f32],
    di: &[f32],
    snippets: &[Snippet],
    base: &EngineState,
    library: &Library,
    options: &SearchOptions,
    progress: &(dyn Fn(&Progress) + Sync),
    cancel: &AtomicBool,
) -> Result<SearchReport, String> {
    let started = Instant::now();
    if snippets.is_empty() {
        return Err("no snippets to match".into());
    }
    let amps = library.amps();
    if amps.is_empty() {
        return Err("the library has no amp captures".into());
    }
    let cut = |audio: &[f32], (start, end): (f32, f32)| {
        let a = ((start.max(0.0) * HZ) as usize).min(audio.len());
        let b = ((end.max(0.0) * HZ) as usize).clamp(a, audio.len());
        audio[a..b].to_vec()
    };
    let shorten = |(start, end): (f32, f32)| (start, end.min(start + options.screen_seconds));
    let targets: Vec<Features> = snippets
        .iter()
        .map(|s| Features::analyze(&cut(target, s.target)))
        .collect();
    let screen_targets: Vec<Features> = snippets
        .iter()
        .map(|s| Features::analyze(&cut(target, shorten(s.target))))
        .collect();
    let windows: Vec<(f32, f32)> = snippets.iter().map(|s| s.candidate).collect();
    let short: Vec<(f32, f32)> = windows.iter().map(|w| shorten(*w)).collect();
    let neutral = neutral_state(base, options.keep_cleanup);
    let s = Search {
        options,
        library,
        eq_layout: neutral.amp_eq,
        neutral,
        targets,
        screen_targets,
        layout: Layout::new(di, &windows, options.preroll_seconds),
        screen_layout: Layout::new(di, &short, options.screen_preroll_seconds),
        cancel,
        progress,
        counts: Mutex::new(Counts::default()),
        best: Mutex::new(f64::INFINITY),
        trace: Mutex::new(Vec::new()),
    };
    let mut seconds = Vec::new();
    let mut clock = Instant::now();
    let mut lap = |stage: Stage, clock: &mut Instant| {
        seconds.push((stage, clock.elapsed().as_secs_f64()));
        *clock = Instant::now();
    };

    // Stage 1: tails.
    s.report(Stage::Tails, 0.0);
    let tails = s.estimate_tails()?;
    s.check()?;
    lap(Stage::Tails, &mut clock);

    // Stage 2: captures and input level.
    s.report(Stage::Captures, 0.0);
    let responses = s.cab_responses()?;
    let neutral_cab = s.neutral_cab(&responses);
    let levels = &options.screen_levels_db;
    let plain = |amp: usize, drive: Option<usize>, trim_db: f32| Pre {
        amp,
        drive,
        trim_db,
        drive_db: 0.0,
        tight_hz: 0.0,
        compressor: None,
    };
    let jobs: Vec<Pre> = amps
        .iter()
        .flat_map(|&a| levels.iter().map(move |&l| (a, l)))
        .map(|(a, l)| plain(a, None, l))
        .collect();
    let done = AtomicUsize::new(0);
    let scores = s.parallel(jobs.len(), |j| {
        let v = s.screen(&jobs[j], neutral_cab);
        let d = done.fetch_add(1, Ordering::Relaxed) + 1;
        if d.is_multiple_of(16) {
            s.report(Stage::Captures, d as f32 / jobs.len() as f32);
        }
        v
    })?;
    // Each amp at its best level, best first.
    let mut screened: Vec<(Pre, f64)> = Vec::new();
    for (pre, score) in jobs.into_iter().zip(scores) {
        match screened.iter_mut().find(|(p, _)| p.amp == pre.amp) {
            Some(entry) if score < entry.1 => *entry = (pre, score),
            Some(_) => {}
            None => screened.push((pre, score)),
        }
    }
    screened.sort_by(|a, b| a.1.total_cmp(&b.1));
    // The best amps again between the grid's levels, and with TIGHT (a low
    // cut before the amp; without it, a bass-cutting drive pedal wins here
    // for the wrong reason).
    let jobs: Vec<Pre> = screened
        .iter()
        .take(options.level_refine)
        .flat_map(|(p, _)| {
            [
                Pre {
                    trim_db: p.trim_db - 4.5,
                    ..p.clone()
                },
                Pre {
                    trim_db: p.trim_db + 4.5,
                    ..p.clone()
                },
                Pre {
                    tight_hz: SCREEN_TIGHT_HZ,
                    ..p.clone()
                },
            ]
        })
        .collect();
    let scores = s.parallel(jobs.len(), |j| s.screen(&jobs[j], neutral_cab))?;
    for (pre, score) in jobs.into_iter().zip(scores) {
        if let Some(entry) = screened.iter_mut().find(|(p, _)| p.amp == pre.amp)
            && score < entry.1
        {
            *entry = (pre, score);
        }
    }
    screened.sort_by(|a, b| a.1.total_cmp(&b.1));
    // Drives in front of the best amps, at the amp's level and at 9 dB less.
    let drives = library.drives();
    let mut drives_kept = 0;
    if options.drive_amps > 0 && !drives.is_empty() {
        let fronts: Vec<(Pre, f64)> = screened.iter().take(options.drive_amps).cloned().collect();
        let jobs: Vec<(usize, Pre)> = fronts
            .iter()
            .enumerate()
            .flat_map(|(f, (amp, _))| {
                drives.iter().flat_map(move |&d| {
                    [amp.trim_db, amp.trim_db - 9.0]
                        .into_iter()
                        .map(move |t| (f, plain(amp.amp, Some(d), t)))
                })
            })
            .collect();
        let scores = s.parallel(jobs.len(), |j| s.screen(&jobs[j].1, neutral_cab))?;
        for (f, (amp, alone)) in fronts.iter().enumerate() {
            let best = jobs
                .iter()
                .zip(&scores)
                .filter(|((g, _), _)| *g == f)
                .min_by(|a, b| a.1.total_cmp(b.1));
            if let Some(((_, pre), score)) = best
                && *score < alone - options.drive_margin.max(options.drive_margin_share * alone)
                && let Some(entry) = screened.iter_mut().find(|(p, _)| p.amp == amp.amp)
            {
                *entry = (pre.clone(), *score);
                drives_kept += 1;
            }
        }
        screened.sort_by(|a, b| a.1.total_cmp(&b.1));
    }
    s.check()?;
    lap(Stage::Captures, &mut clock);

    // Stage 3: cab and EQ, fitted on each kept capture's stored output.
    s.report(Stage::Cabs, 0.0);
    let kept: Vec<Pre> = screened
        .iter()
        .take(options.keep)
        .map(|(p, _)| p.clone())
        .collect();
    let tone_table = ResponseTable::new(3, TONE_RANGE, |c, g, f| {
        let mut gains = [0.0; 3];
        gains[c] = g;
        crate::tone_eq::magnitude_squared(gains, f, f64::from(RATE))
            / crate::tone_eq::magnitude_squared([0.0; 3], f, f64::from(RATE))
    });
    let eq_layout = s.eq_layout;
    let eq_table = ResponseTable::new(6, EQ_RANGE, |c, g, f| {
        let mut one = eq_layout;
        for (i, band) in one.bands.iter_mut().enumerate() {
            band.gain_db = if i == c { g } else { 0.0 };
            band.cut = band.cut && i == c;
        }
        let mut flat = one;
        flat.bands[c].gain_db = 0.0;
        crate::nam_eq::magnitude_squared(&one, f, RATE)
            / crate::nam_eq::magnitude_squared(&flat, f, RATE)
    });
    let (low, high) = cut_tables(&s.neutral, library.cabs.first())?;
    let tables = Tables {
        tone: tone_table,
        eq: eq_table,
        low,
        high,
    };
    let start_post = Post {
        cab: neutral_cab,
        tone: [0.0; 3],
        eq: [0.0; 6],
        low_cut_hz: 0.0,
        high_cut_hz: 0.0,
        effects: tails.effects,
    };
    let recorded = s.parallel(kept.len(), |k| s.record(&kept[k], &start_post))?;
    let mut cab_jobs: Vec<(usize, Post)> = Vec::new();
    let mut views = Vec::new();
    for (k, result) in recorded.into_iter().enumerate() {
        let (v, spectra, _) = result?;
        let mut fits: Vec<(Option<usize>, Fit)> = std::iter::once(None)
            .chain((0..library.cabs.len()).map(Some))
            .map(|c| (c, s.fit(&spectra, c.map(|c| &responses[c]), &tables)))
            .collect();
        fits.sort_by(|a, b| a.1.distance.total_cmp(&b.1.distance));
        for (cab, fit) in fits.into_iter().take(options.cabs_verified.max(1)) {
            let mut post = Post {
                cab,
                ..start_post.clone()
            };
            fit.apply(&mut post);
            cab_jobs.push((k, post));
        }
        views.push((v, spectra));
    }
    let cab_scores = s.parallel(cab_jobs.len(), |j| {
        let (k, post) = &cab_jobs[j];
        s.replay(&kept[*k], post, &views[*k].0)
    })?;
    let mut works: Vec<Work> = Vec::new();
    for ((k, post), score) in cab_jobs.into_iter().zip(cab_scores) {
        let score = score?;
        s.note_best(score.total);
        match works.iter_mut().find(|w| w.pre == kept[k]) {
            Some(w) if score.total < w.score.total => {
                w.post = post;
                w.score = score;
            }
            Some(_) => {}
            None => works.push(Work {
                pre: kept[k].clone(),
                post,
                views: Arc::clone(&views[k].0),
                spectra: Arc::clone(&views[k].1),
                score,
            }),
        }
    }
    s.check()?;
    s.mark("cab + EQ fit", &works);
    lap(Stage::Cabs, &mut clock);

    // Stage 4: refine. Effects on or off first (from the tail estimate, or
    // the defaults if there was no tail to read).
    s.report(Stage::Refine, 0.0);
    let default_reverb = (2.0f32, 0.2f32);
    let default_delay = (tails.echo_ms.unwrap_or(380.0), 0.3f32, 0.2f32);
    s.try_post(&mut works, |w| {
        let mut out = Vec::new();
        let mut toggled = w.post.clone();
        toggled.effects.reverb = match w.post.effects.reverb {
            Some(_) => None,
            None => Some(default_reverb),
        };
        let margin = if toggled.effects.reverb.is_some() {
            EFFECT_MARGIN
        } else {
            0.0
        };
        out.push((toggled, margin));
        let mut toggled = w.post.clone();
        toggled.effects.delay = match w.post.effects.delay {
            Some(_) => None,
            None => Some(default_delay),
        };
        let margin = if toggled.effects.delay.is_some() {
            EFFECT_MARGIN
        } else {
            0.0
        };
        out.push((toggled, margin));
        out
    })?;
    s.mark("effects on/off", &works);
    s.report(Stage::Refine, 0.05);
    // Before the capture, every kept capture: the input trim by a line
    // search (3 dB steps while they help, then 1.5 dB). Each variant is a new
    // recording.
    let trims = |s: &Search, works: &mut Vec<Work>| -> Result<(), String> {
        let step = |d: f32| {
            move |w: &Work| {
                vec![Pre {
                    trim_db: w.pre.trim_db + d,
                    ..w.pre.clone()
                }]
            }
        };
        let before: Vec<(usize, f32)> = works.iter().map(|w| (w.pre.amp, w.pre.trim_db)).collect();
        s.try_pre(
            works,
            |w| {
                [-3.0f32, 3.0]
                    .map(|d| Pre {
                        trim_db: w.pre.trim_db + d,
                        ..w.pre.clone()
                    })
                    .to_vec()
            },
            &tables,
            &responses,
        )?;
        let mut moved: Vec<(usize, f32)> = works
            .iter()
            .map(|w| {
                let old = before
                    .iter()
                    .find(|(a, _)| *a == w.pre.amp)
                    .map_or(w.pre.trim_db, |b| b.1);
                (w.pre.amp, w.pre.trim_db - old)
            })
            .collect();
        for _ in 0..3 {
            if moved.iter().all(|(_, d)| *d == 0.0) {
                break;
            }
            let last: Vec<(usize, f32)> =
                works.iter().map(|w| (w.pre.amp, w.pre.trim_db)).collect();
            let directions = moved.clone();
            s.try_pre(
                works,
                |w| {
                    let d = directions
                        .iter()
                        .find(|(a, _)| *a == w.pre.amp)
                        .map_or(0.0, |m| m.1);
                    if d == 0.0 { vec![] } else { step(d)(w) }
                },
                &tables,
                &responses,
            )?;
            moved = works
                .iter()
                .map(|w| {
                    let old = last
                        .iter()
                        .find(|(a, _)| *a == w.pre.amp)
                        .map_or(w.pre.trim_db, |b| b.1);
                    (w.pre.amp, w.pre.trim_db - old)
                })
                .collect();
        }
        s.try_pre(
            works,
            |w| {
                [-1.5f32, 1.5]
                    .map(|d| Pre {
                        trim_db: w.pre.trim_db + d,
                        ..w.pre.clone()
                    })
                    .to_vec()
            },
            &tables,
            &responses,
        )
    };
    trims(&s, &mut works)?;
    s.mark("trim", &works);
    s.report(Stage::Refine, 0.15);
    // After the capture: CMA-ES, every kept capture briefly.
    let first = options.refine_first.min(options.refine_evaluations);
    s.refine(&mut works, first, options.seed, |f| {
        s.report(Stage::Refine, 0.15 + 0.15 * f)
    })?;
    s.mark("CMA-ES, all", &works);
    // The best few: TIGHT, the compressor (with the trim lowered with it, as
    // its make-up gain raises the level into the amp), the drive's level,
    // and the trim again.
    works.sort_by(|a, b| a.score.total.total_cmp(&b.score.total));
    let finalists = options.results.max(1).min(works.len());
    works.truncate(finalists);
    let pre_phases: [PrePhase; 4] = [
        ("TIGHT", &|w: &Work| {
            [0.0f32, 100.0, 150.0, 200.0, 250.0]
                .into_iter()
                .filter(|t| (t - w.pre.tight_hz).abs() > 1.0)
                .map(|t| Pre {
                    tight_hz: t,
                    ..w.pre.clone()
                })
                .collect()
        }),
        ("compressor", &|w: &Work| {
            let mut out = Vec::new();
            for c in [None, Some((-35.0f32, 3.0f32)), Some((-20.0, 6.0))] {
                if c == w.pre.compressor {
                    continue;
                }
                let offsets: &[f32] = if c.is_some() && w.pre.compressor.is_none() {
                    &[0.0, -6.0, -12.0]
                } else if c.is_none() {
                    &[0.0, 6.0, 12.0]
                } else {
                    &[0.0]
                };
                for d in offsets {
                    out.push(Pre {
                        compressor: c,
                        trim_db: w.pre.trim_db + d,
                        ..w.pre.clone()
                    });
                }
            }
            out
        }),
        ("drive level", &|w: &Work| {
            if w.pre.drive.is_none() {
                return vec![];
            }
            [-6.0f32, 0.0, 6.0, 12.0]
                .into_iter()
                .filter(|d| (d - w.pre.drive_db).abs() > 0.1)
                .map(|d| Pre {
                    drive_db: d,
                    ..w.pre.clone()
                })
                .collect()
        }),
        ("trim ±1.5", &|w: &Work| {
            [-1.5f32, 1.5]
                .map(|d| Pre {
                    trim_db: w.pre.trim_db + d,
                    ..w.pre.clone()
                })
                .to_vec()
        }),
    ];
    for (i, (name, phase)) in pre_phases.iter().enumerate() {
        s.try_pre(&mut works, phase, &tables, &responses)?;
        s.mark(name, &works);
        s.report(
            Stage::Refine,
            0.3 + 0.2 * (i + 1) as f32 / pre_phases.len() as f32,
        );
    }
    s.refine(
        &mut works,
        options.refine_evaluations - first,
        options.seed ^ 0xF1,
        |f| s.report(Stage::Refine, 0.5 + 0.5 * f),
    )?;
    // A last look at switching each effect off.
    s.try_post(&mut works, |w| {
        let mut out = Vec::new();
        if w.post.effects.reverb.is_some() {
            let mut p = w.post.clone();
            p.effects.reverb = None;
            out.push((p, 0.0));
        }
        if w.post.effects.delay.is_some() {
            let mut p = w.post.clone();
            p.effects.delay = None;
            out.push((p, 0.0));
        }
        out
    })?;
    s.mark("CMA-ES, finalists", &works);
    s.check()?;
    lap(Stage::Refine, &mut clock);

    // Stage 5: the best, each with a different amp capture (they already are:
    // stage 2 keeps one entry per amp).
    s.report(Stage::Choose, 0.0);
    works.sort_by(|a, b| a.score.total.total_cmp(&b.score.total));
    let mut candidates: Vec<Candidate> = Vec::new();
    for w in &works {
        if candidates.len() >= options.results {
            break;
        }
        let capture = library.captures[w.pre.amp].path.clone();
        if candidates.iter().any(|c| c.capture == capture) {
            continue;
        }
        let state = s.state(&w.pre, &w.post);
        candidates.push(Candidate {
            summary: summary(&state),
            comparison: w.score.describe(),
            drive: w.pre.drive.map(|d| library.captures[d].path.clone()),
            cab: w.post.cab.map(|c| library.cabs[c].clone()),
            capture,
            score: w.score.clone(),
            state,
        });
    }
    lap(Stage::Choose, &mut clock);
    s.report(Stage::Choose, 1.0);
    let names = |p: &Pre| {
        (
            library.captures[p.amp].name.clone(),
            p.drive.map(|d| library.captures[d].name.clone()),
        )
    };
    Ok(SearchReport {
        candidates,
        tails,
        screened: screened
            .iter()
            .map(|(p, score)| {
                let (capture, drive) = names(p);
                Screened {
                    capture,
                    drive,
                    trim_db: p.trim_db,
                    score: *score,
                }
            })
            .collect(),
        drives_kept,
        seconds,
        total_seconds: started.elapsed().as_secs_f64(),
        counts: s.counts.into_inner().expect("counts"),
        trace: s.trace.into_inner().expect("trace"),
    })
}

/// The cab cuts' responses, per band, measured on `cab` as the response with
/// the cut over the response without (no cab: no cuts to fit, all flat).
fn cut_tables(neutral: &EngineState, cab: Option<&String>) -> Result<(CutTable, CutTable), String> {
    let flat = vec![0.0f32; BANDS];
    let Some(cab) = cab else {
        let none = || CutTable {
            hz: vec![0.0],
            db: vec![flat.clone()],
        };
        return Ok((none(), none()));
    };
    let plain = cab_response_with(neutral, cab, 0.0, 0.0)?;
    let table = |cuts: &[f32], low: bool| -> Result<CutTable, String> {
        let mut hz = vec![0.0];
        let mut db = vec![flat.clone()];
        for &f in cuts {
            let r = if low {
                cab_response_with(neutral, cab, f, 0.0)?
            } else {
                cab_response_with(neutral, cab, 0.0, f)?
            };
            let ratio: Vec<f64> = r
                .iter()
                .zip(&plain)
                .map(|(a, b)| a / b.max(1e-30))
                .collect();
            hz.push(f);
            db.push(band_levels(&ratio));
        }
        Ok(CutTable { hz, db })
    };
    Ok((table(&LOW_CUTS, true)?, table(&HIGH_CUTS, false)?))
}

/// Power response of a cab (on Tone Lab's spectrum grid), measured by
/// rendering an impulse through the cab alone over `neutral`.
fn cab_response(neutral: &EngineState, cab: &str) -> Result<Vec<f64>, String> {
    cab_response_with(neutral, cab, 0.0, 0.0)
}

fn cab_response_with(
    neutral: &EngineState,
    cab: &str,
    low_cut_hz: f32,
    high_cut_hz: f32,
) -> Result<Vec<f64>, String> {
    const FINE: usize = 1 << 16;
    let coarse = 4096 / 2 + 1;
    let mut s = neutral_state(neutral, false);
    s.cabinet_enabled = true;
    s.cabinet_ir = Some(cab.to_owned());
    s.cabinet_low_cut_hz = low_cut_hz;
    s.cabinet_high_cut_hz = high_cut_hz;
    s.gate_enabled = false;
    s.demud_enabled = false;
    s.dehiss_enabled = false;
    s.squelch_enabled = false;
    let mut input = vec![0.0f32; FINE];
    input[0] = 0.05;
    let output = tone_lab::render(&s, Capture::Run, Capture::Run, &input)?;
    let mut buffer: Vec<Complex32> = output
        .iter()
        .map(|[l, r]| Complex32::new(0.5 * (l + r) / 0.05, 0.0))
        .collect();
    FftPlanner::new()
        .plan_fft_forward(FINE)
        .process(&mut buffer);
    let ratio = FINE / 4096;
    Ok((0..coarse)
        .map(|k| {
            let centre = k * ratio;
            let (a, b) = (
                centre.saturating_sub(ratio / 2),
                (centre + ratio / 2).min(FINE / 2),
            );
            buffer[a..=b]
                .iter()
                .map(|c| f64::from(c.norm_sqr()))
                .sum::<f64>()
                / (b - a + 1) as f64
        })
        .collect())
}

/// Renders `state` on the snippets' candidate windows of `di` the way the
/// search does (each window after `preroll_seconds`, one rig instance in
/// turn) and returns each snippet's output (mono).
pub fn render_snippets(
    state: &EngineState,
    di: &[f32],
    snippets: &[Snippet],
    preroll_seconds: f32,
) -> Result<Vec<Vec<f32>>, String> {
    let windows: Vec<(f32, f32)> = snippets.iter().map(|s| s.candidate).collect();
    let layout = Layout::new(di, &windows, preroll_seconds);
    let output = tone_lab::render(state, Capture::Run, Capture::Run, &layout.input)?;
    Ok(layout.mono_segments(&output))
}

/// The score of `state` as the search would score it: rendered with
/// [`render_snippets`] and compared with `target` over `snippets`.
pub fn evaluate(
    state: &EngineState,
    target: &[f32],
    di: &[f32],
    snippets: &[Snippet],
    options: &SearchOptions,
) -> Result<(Score, Vec<Vec<f32>>), String> {
    let audio = render_snippets(state, di, snippets, options.preroll_seconds)?;
    let pairs: Vec<(Features, Features)> = snippets
        .iter()
        .zip(&audio)
        .map(|(s, a)| {
            let start = ((s.target.0.max(0.0) * HZ) as usize).min(target.len());
            let end = ((s.target.1.max(0.0) * HZ) as usize).clamp(start, target.len());
            (Features::analyze(&target[start..end]), Features::analyze(a))
        })
        .collect();
    let score = score_features(pairs.iter().map(|(t, c)| (t, c)), options.mode);
    Ok((score, audio))
}

/// The rig in a line: "ENGL Savage +3 dB, TS808 +6 dB, cab X (low cut
/// 90 Hz), bass −2 mid +1 treble +3, reverb 2.1 s 25 %".
pub fn summary(s: &EngineState) -> String {
    let name = |p: &Option<String>| p.as_deref().map(stem).unwrap_or_else(|| "none".into());
    let mut parts = vec![format!(
        "{} (trim {:+.1} dB)",
        name(&s.model),
        s.input_trim_db
    )];
    if s.pre_model.is_some() {
        parts.push(format!(
            "drive {} {:+.1} dB",
            name(&s.pre_model),
            s.pedal_drive_db
        ));
    }
    if s.amp_tight_hz > 0.0 {
        parts.push(format!("TIGHT {:.0} Hz", s.amp_tight_hz));
    }
    if s.compressor_enabled {
        parts.push(format!(
            "compressor {:.0} dB {:.1}:1",
            s.compressor_threshold_db, s.compressor_ratio
        ));
    }
    let mut cab = if s.cabinet_enabled {
        format!("cab {}", name(&s.cabinet_ir))
    } else {
        "no cab".into()
    };
    if s.cabinet_enabled && s.cabinet_low_cut_hz > 0.0 {
        cab.push_str(&format!(" low cut {:.0} Hz", s.cabinet_low_cut_hz));
    }
    if s.cabinet_enabled && s.cabinet_high_cut_hz > 0.0 {
        cab.push_str(&format!(" high cut {:.0} Hz", s.cabinet_high_cut_hz));
    }
    parts.push(cab);
    parts.push(format!(
        "bass {:+.1} mid {:+.1} treble {:+.1}",
        s.amp_bass_db, s.amp_mid_db, s.amp_treble_db
    ));
    let eq: Vec<String> = s
        .amp_eq
        .bands
        .iter()
        .filter(|b| b.gain_db.abs() >= 0.5)
        .map(|b| format!("{:.0} Hz {:+.1}", b.freq_hz, b.gain_db))
        .collect();
    if s.amp_eq.enabled && !eq.is_empty() {
        parts.push(format!("amp EQ {}", eq.join(", ")));
    }
    if s.reverb_enabled {
        parts.push(format!(
            "reverb {:.1} s {:.0} %",
            s.reverb_decay_seconds,
            100.0 * s.reverb_mix
        ));
    }
    if s.delay_enabled {
        parts.push(format!(
            "delay {:.0} ms fb {:.2} mix {:.0} %",
            s.delay_time_ms,
            s.delay_feedback,
            100.0 * s.delay_mix
        ));
    }
    parts.join(", ")
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The spectral estimate used by stage 3 (capture output x cab x tone
    /// stack x amp EQ) against a real render, adding one factor at a time.
    /// Skips without the local captures (`--nocapture` shows the bands).
    #[test]
    fn the_spectral_estimate_matches_a_render() {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../data");
        let amp = root.join("models/ENGL-SAVAGE-RED-RHYTHM-2-383696.nam");
        let cab = root.join("irs/Mesa_OS_4x12_57_m160-81565.wav");
        let take = root.join("test-audio/guitarjam-184.wav");
        if !amp.exists() || !cab.exists() {
            return;
        }
        let audio = crate::audio_file::AudioFile::load(&take).unwrap();
        let di = crate::audio_file::resample(&audio.mono(), 1, audio.sample_rate, RATE).unwrap();
        let input = &di[..(4.0 * HZ) as usize];
        let mut worst = 0.0f64;
        for case in 0..5 {
            let mut state = neutral_state(&EngineState::default(), false);
            state.model = Some(amp.to_string_lossy().into_owned());
            if case >= 1 {
                state.cabinet_enabled = true;
                state.cabinet_ir = Some(cab.to_string_lossy().into_owned());
            }
            if case >= 2 {
                state.amp_bass_db = -4.0;
                state.amp_treble_db = 3.0;
            }
            if case >= 3 {
                state.amp_eq.bands[0].gain_db = -5.5;
                state.amp_eq.bands[3].gain_db = 4.0;
            }
            if case >= 4 {
                state.cabinet_low_cut_hz = 150.0;
                state.cabinet_high_cut_hz = 6000.0;
            }
            let (views, output) = tone_lab::record(&state, input).unwrap();
            assert_eq!(views.amp.data.len(), input.len());
            let response = match &state.cabinet_ir {
                Some(c) if state.cabinet_enabled => cab_response_with(
                    &state,
                    c,
                    state.cabinet_low_cut_hz,
                    state.cabinet_high_cut_hz,
                )
                .unwrap(),
                _ => vec![1.0; 2049],
            };
            let power = tone_lab::power_spectrum(&views.amp.data);
            let k = |i: usize| i as f64 * f64::from(RATE) / 4096.0;
            let tone = [state.amp_bass_db, state.amp_mid_db, state.amp_treble_db];
            let estimate: Vec<f64> = power
                .iter()
                .zip(&response)
                .enumerate()
                .map(|(i, (p, h))| {
                    let f = k(i).max(1.0);
                    p * h
                        * crate::tone_eq::magnitude_squared(tone, f, f64::from(RATE))
                        * crate::nam_eq::magnitude_squared(&state.amp_eq, f, RATE)
                })
                .collect();
            let actual = bands(&tone_lab::power_spectrum(&super::super::downmix(&output)));
            let predicted = bands(&estimate);
            let error = mean_abs(&actual, &predicted);
            eprintln!("case {case}: mean band error {error:.2} dB");
            for (i, (a, p)) in actual.iter().zip(&predicted).enumerate().step_by(6) {
                eprintln!("  band {i:2} actual {a:6.1} predicted {p:6.1}");
            }
            worst = worst.max(error);
        }
        let error = worst;
        assert!(error < 0.4, "mean band error {error:.2} dB");
    }
}
