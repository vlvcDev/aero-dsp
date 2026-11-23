//! Tone Match: the match score (milestone 1) and the search (milestone 2,
//! [`search`]); see docs/tone-match-plan.md.
//!
//! Compares a candidate rendering with a target recording over a few
//! **snippets** and says how far apart they sound. Lower is better; identical
//! audio scores 0. Every snippet is loudness-matched first (BS.1770, Tone
//! Lab's [`tone_lab::loudness_lufs`]), so the score is about tone, not level.
//!
//! Two modes:
//! - [`Mode::Exact`]: the candidate was rendered from the same DI as the
//!   target, so frame-by-frame comparisons are allowed.
//! - [`Mode::Replayed`]: the candidate's DI is another performance of the same
//!   notes. Only time-averaged or distribution features are used, nothing that
//!   assumes sample or frame alignment (the tail comparison looks for the
//!   matching offset within ±[`OFFSET_SEARCH_SECONDS`]).
//!
//! The features (each documented where it is computed):
//! a. spectral envelope, 1/6-octave bands ([`Parts::spectrum`]);
//! b. multi-resolution STFT log-magnitude distance ([`Parts::stft`]);
//! c. distortion profile, harmonic richness against level
//!    ([`Parts::distortion`]);
//! d. envelope: shape over time or its dynamics ([`Parts::envelope`]);
//! e. tail after a clean stop: decay and echoes ([`Parts::tail`]);
//! f. Tone Lab's seven qualities ([`Parts::qualities`], also a readable diff).
//!
//! The total is a weighted sum ([`WEIGHTS_EXACT`], [`WEIGHTS_REPLAYED`]); the
//! weights were set on the Riff Vault takes by `examples/tonematch_eval.rs`
//! (results at the end of docs/tone-match-plan.md).

pub mod cmaes;
pub mod evidence;
pub mod prerender;
pub mod search;

pub use evidence::{EffectEvidence, effect_evidence};
pub use search::{
    CacheRanked, CacheScreen, Candidate, Compression, Effects, Family, Library, LibraryCapture,
    Progress, SearchOptions, SearchReport, Stage, cluster, evaluate, render_snippets, screen_cost,
    search, summary,
};

use crate::tone_lab::{self, Attribute, Attributes};
use rustfft::{FftPlanner, num_complex::Complex32};
use serde::Serialize;

pub const RATE: u32 = 48_000;
const HZ: f64 = RATE as f64;

/// How the candidate relates to the target.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    /// Rendered from the same DI: frame-by-frame comparison allowed.
    Exact,
    /// Another performance of the same notes: time-averaged features only.
    Replayed,
}

/// One compared moment: its time range (seconds) in the target and in the
/// candidate. In [`Mode::Exact`] they are normally the same.
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Snippet {
    pub target: (f32, f32),
    pub candidate: (f32, f32),
}

impl Snippet {
    /// The same range in both.
    pub fn same(start: f32, end: f32) -> Self {
        Self {
            target: (start, end),
            candidate: (start, end),
        }
    }
}

/// Per-feature distances (lower is closer; 0 for identical audio). Units are
/// chosen so that 1 is roughly "a small but clear difference".
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Parts {
    /// a. Spectral envelope: 1/6-octave band levels (dB) from 60 Hz to 12 kHz,
    /// long-term average over the snippet, each curve minus its own mean; mean
    /// absolute difference in dB. Cab, EQ and overall voicing.
    pub spectrum: f64,
    /// b. Multi-resolution STFT log-magnitude distance (Hann windows of 512,
    /// 1024 and 2048 samples, 75 % overlap, 30 Hz–16 kHz, floor at −90 dB),
    /// mean absolute difference in dB averaged over the three sizes. Exact:
    /// frame by frame. Replayed: of the time-averaged power per bin.
    pub stft: f64,
    /// c. Distortion profile: per frame (2048 samples, about 43 ms) the level
    /// relative to the snippet's loudest frame and the harmonic richness (the
    /// share of energy above 1.5 kHz, in dB). Frames are binned by level
    /// (6 dB bins down to −42 dB) and the richness-against-level curves are
    /// compared over the bins both have: mean absolute difference in dB. A
    /// note decaying sweeps the input level, so one note shows the gain curve.
    pub distortion: f64,
    /// c'. The same curve with spectral flatness (geometric over arithmetic
    /// mean of the power, 100 Hz–8 kHz, dB) as the richness. Kept as a
    /// separate part: it measures noise-like fill-in rather than brightness.
    pub flatness: f64,
    /// d. Envelope: the RMS envelope (5 ms smoothing, 1 ms steps) in dB
    /// relative to its peak. Exact: mean absolute difference over time (floor
    /// −60 dB). Replayed: differences of crest factor, level percentiles
    /// (10/50/90 %), attack time and sustain slope (see [`Dynamics`]).
    pub envelope: f64,
    /// e. Tail after the snippet's last clean stop (the level falls ≥ 20 dB):
    /// the envelope at 50 ms–1.2 s after the stop relative to the note,
    /// its decay rate, and the echo found by autocorrelating the tail's
    /// envelope (delay time and strength). 0 when the target has no tail.
    pub tail: f64,
    /// f. Tone Lab's seven qualities: mean absolute difference in noticeable
    /// steps (1 dB for band balances, 6 % for brightness).
    pub qualities: f64,
}

/// Part names in [`Parts::to_array`] order.
pub const PART_NAMES: [&str; 7] = [
    "spectrum",
    "stft",
    "distortion",
    "flatness",
    "envelope",
    "tail",
    "qualities",
];

/// Weights of [`Parts`] (in [`PART_NAMES`] order) for [`Mode::Exact`].
/// Every feature alone ranks the true rig first on the Riff Vault check, so
/// these only set the scale; the frame-wise envelope counts more than in
/// Replayed mode because it is exact here.
pub const WEIGHTS_EXACT: [f64; 7] = [2.0, 1.0, 0.25, 0.25, 0.5, 0.5, 0.5];
/// Weights of [`Parts`] (in [`PART_NAMES`] order) for [`Mode::Replayed`].
/// Set on the Riff Vault check (docs/tone-match-plan.md, "Milestone 1
/// results"): the spectral envelope is the most reliable single feature, the
/// STFT and qualities back it up, the tail decides reverb and delay where
/// there is a clean stop, and the distortion profile and dynamics, which are
/// noisier between performances, count a little. Searched weights that drop
/// them entirely did slightly better on this data (99.5 % against 99.3 %),
/// but the replays here differ only in level and timing, so they cannot show
/// what those features add for a real second performance.
pub const WEIGHTS_REPLAYED: [f64; 7] = [2.0, 1.0, 0.25, 0.25, 0.25, 0.5, 0.5];

impl Parts {
    pub fn to_array(self) -> [f64; 7] {
        [
            self.spectrum,
            self.stft,
            self.distortion,
            self.flatness,
            self.envelope,
            self.tail,
            self.qualities,
        ]
    }

    fn from_array(a: [f64; 7]) -> Self {
        Self {
            spectrum: a[0],
            stft: a[1],
            distortion: a[2],
            flatness: a[3],
            envelope: a[4],
            tail: a[5],
            qualities: a[6],
        }
    }

    /// The weighted sum for `mode`.
    pub fn total(self, mode: Mode) -> f64 {
        let weights = match mode {
            Mode::Exact => WEIGHTS_EXACT,
            Mode::Replayed => WEIGHTS_REPLAYED,
        };
        self.to_array()
            .iter()
            .zip(weights)
            .map(|(p, w)| p * w)
            .sum()
    }
}

/// One snippet's comparison.
#[derive(Clone, Debug, Serialize)]
pub struct SnippetScore {
    pub total: f64,
    pub parts: Parts,
    /// The candidate's seven qualities minus the target's, in noticeable
    /// steps ([`Attribute::ALL`] order).
    pub qualities: [f32; 7],
    /// Whether the target has a tail here (a clean stop), so `parts.tail`
    /// counts.
    pub tail: bool,
}

/// The match score of a candidate against a target over all snippets.
#[derive(Clone, Debug, Serialize)]
pub struct Score {
    /// Mean of the snippets' totals. Lower is better.
    pub total: f64,
    /// Mean of the snippets' parts (the tail over snippets that have one).
    pub parts: Parts,
    pub per_snippet: Vec<SnippetScore>,
}

impl Score {
    /// The candidate against the target in Tone Lab's words, averaged over
    /// the snippets: "1.5 steps brighter, 2.0 steps less fizz". Differences
    /// under one step are left out.
    pub fn describe(&self) -> String {
        let n = self.per_snippet.len().max(1) as f32;
        let mut words = Vec::new();
        for (i, attribute) in Attribute::ALL.iter().enumerate() {
            let steps = self.per_snippet.iter().map(|s| s.qualities[i]).sum::<f32>() / n;
            if steps.abs() >= 1.0 {
                words.push(format!(
                    "{:.1} steps {}",
                    steps.abs(),
                    quality_word(*attribute, steps > 0.0)
                ));
            }
        }
        if words.is_empty() {
            "the same tone balance".to_owned()
        } else {
            words.join(", ")
        }
    }
}

fn quality_word(attribute: Attribute, more: bool) -> &'static str {
    match (attribute, more) {
        (Attribute::Boom, true) => "boomier",
        (Attribute::Boom, false) => "tighter",
        (Attribute::Body, true) => "thicker",
        (Attribute::Body, false) => "thinner",
        (Attribute::Mud, true) => "muddier",
        (Attribute::Mud, false) => "clearer",
        (Attribute::Honk, true) => "more mid-forward",
        (Attribute::Honk, false) => "more scooped",
        (Attribute::Bite, true) => "more bite",
        (Attribute::Bite, false) => "smoother",
        (Attribute::Fizz, true) => "more fizz",
        (Attribute::Fizz, false) => "less fizz",
        (Attribute::Brightness, true) => "brighter",
        (Attribute::Brightness, false) => "darker",
    }
}

/// Mono mix of stereo frames.
pub fn downmix(frames: &[[f32; 2]]) -> Vec<f32> {
    frames.iter().map(|[l, r]| 0.5 * (l + r)).collect()
}

/// Scores `candidate` against `target` (mono, 48 kHz) over `snippets`.
pub fn score(target: &[f32], candidate: &[f32], snippets: &[Snippet], mode: Mode) -> Score {
    let cut = |audio: &[f32], (start, end): (f32, f32)| {
        let a = ((start.max(0.0) * RATE as f32) as usize).min(audio.len());
        let b = ((end.max(0.0) * RATE as f32) as usize).clamp(a, audio.len());
        Features::analyze(&audio[a..b])
    };
    let pairs: Vec<(Features, Features)> = snippets
        .iter()
        .map(|s| (cut(target, s.target), cut(candidate, s.candidate)))
        .collect();
    score_features(pairs.iter().map(|(t, c)| (t, c)), mode)
}

/// Scores pre-analysed snippets: `(target, candidate)` per snippet.
pub fn score_features<'a>(
    pairs: impl IntoIterator<Item = (&'a Features, &'a Features)>,
    mode: Mode,
) -> Score {
    let per_snippet: Vec<SnippetScore> = pairs
        .into_iter()
        .map(|(t, c)| compare(t, c, mode))
        .collect();
    let n = per_snippet.len().max(1) as f64;
    let mut sum = [0.0; 7];
    for s in &per_snippet {
        for (total, part) in sum.iter_mut().zip(s.parts.to_array()) {
            *total += part;
        }
    }
    let tails = per_snippet.iter().filter(|s| s.tail).count();
    let mut mean = sum.map(|v| v / n);
    // The tail is averaged over the snippets that have one.
    mean[5] = if tails > 0 {
        sum[5] / tails as f64
    } else {
        0.0
    };
    let total = per_snippet.iter().map(|s| s.total).sum::<f64>() / n;
    Score {
        total,
        parts: Parts::from_array(mean),
        per_snippet,
    }
}

// ------------------------------------------------------------- features

/// Loudness every snippet is normalized to before analysis (LUFS).
const REFERENCE_LUFS: f64 = -23.0;
/// Lowest centre of the 1/6-octave bands, and their count (60 Hz to 12 kHz).
const BAND_LOW_HZ: f64 = 60.0;
const BANDS: usize = 47;
const STFT_SIZES: [usize; 3] = [512, 1024, 2048];
const STFT_LOW_HZ: f64 = 30.0;
const STFT_HIGH_HZ: f64 = 16_000.0;
/// Floor for log magnitudes (dB re full scale) after loudness normalization.
const FLOOR_DB: f32 = -90.0;
/// Distortion-profile frame (about 43 ms) and hop.
const PROFILE_FRAME: usize = 2048;
const PROFILE_HOP: usize = 1024;
const LEVEL_BIN_DB: f32 = 6.0;
const LEVEL_BINS: usize = 7;
/// A level bin counts when it holds at least this many frames.
const MIN_BIN_FRAMES: usize = 2;
const RICH_ABOVE_HZ: f64 = 1_500.0;
/// Envelope: 5 ms smoothing, one value per millisecond.
const ENVELOPE_STEP: usize = 48;
const ENVELOPE_SMOOTHING_SECONDS: f64 = 0.005;
const ENVELOPE_FLOOR_DB: f32 = -60.0;
/// A tail needs the level to fall this far below the note.
const TAIL_DROP_DB: f32 = 20.0;
/// Tail level is read at these times after the stop (ms).
const TAIL_LAGS_MS: [usize; 6] = [50, 100, 200, 400, 800, 1200];
/// In Replayed mode the candidate's stop is searched for this far either side
/// of the target's.
pub const OFFSET_SEARCH_SECONDS: f32 = 0.25;
/// Echo search: delays between these (ms); an echo counts above this
/// normalized autocorrelation.
const ECHO_MIN_MS: usize = 40;
const ECHO_MAX_MS: usize = 1_200;
const ECHO_THRESHOLD: f32 = 0.3;

/// What a snippet's attack and sustain look like, without its timing.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Dynamics {
    /// Peak (99.9th percentile of the magnitude) over RMS, dB.
    pub crest_db: f32,
    /// 10th, 50th and 90th percentiles of the envelope (dB re its peak) over
    /// the parts above −50 dB.
    pub percentiles_db: [f32; 3],
    /// Median time from 15 dB below a note's peak to 3 dB below it, ms.
    pub attack_ms: Option<f32>,
    /// Median slope of the envelope 50–300 ms after a note's peak, dB/s.
    pub sustain_db_per_s: Option<f32>,
}

/// A clean stop and what follows it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Tail {
    /// Where the level falls (seconds into the snippet).
    pub offset_seconds: f32,
    /// Envelope at [`TAIL_LAGS_MS`] after the stop relative to the note
    /// (dB); `None` past the end of the tail.
    pub levels_db: Vec<Option<f32>>,
    /// Slope of a line fitted to the tail's envelope, dB/s.
    pub decay_db_per_s: f32,
    /// Strongest repeat in the tail's envelope: (delay in seconds, normalized
    /// autocorrelation), if above [`ECHO_THRESHOLD`].
    pub echo: Option<(f32, f32)>,
}

/// Everything compared about one snippet (computed once, compared with many).
#[derive(Clone, Debug)]
pub struct Features {
    /// Loudness before normalization.
    pub lufs: f64,
    bands_db: Vec<f32>,
    attributes: Attributes,
    /// Per STFT size: frames × bins of dB magnitude.
    stft_frames: Vec<Vec<Vec<f32>>>,
    /// Per STFT size: time-averaged power per bin, dB.
    stft_mean: Vec<Vec<f32>>,
    /// Richness (dB) per level bin, if the bin has frames: brightness, flatness.
    profile_hf: [Option<f32>; LEVEL_BINS],
    profile_flatness: [Option<f32>; LEVEL_BINS],
    /// Envelope in dB re its peak, one value per millisecond.
    envelope_db: Vec<f32>,
    pub dynamics: Dynamics,
    pub tail: Option<Tail>,
}

impl Features {
    /// Analyses one snippet (mono, 48 kHz), normalized to [`REFERENCE_LUFS`].
    pub fn analyze(audio: &[f32]) -> Self {
        let stereo: Vec<[f32; 2]> = audio.iter().map(|s| [*s, *s]).collect();
        let lufs = tone_lab::loudness_lufs(&stereo);
        let gain = if lufs > -120.0 {
            10f64.powf((REFERENCE_LUFS - lufs) / 20.0) as f32
        } else {
            1.0
        };
        let x: Vec<f32> = audio.iter().map(|s| s * gain).collect();
        let power = tone_lab::power_spectrum(&x);
        let mut planner = FftPlanner::<f32>::new();
        let mut stft_frames = Vec::new();
        let mut stft_mean = Vec::new();
        for size in STFT_SIZES {
            let (frames, mean) = stft(&mut planner, &x, size);
            stft_frames.push(frames);
            stft_mean.push(mean);
        }
        let (profile_hf, profile_flatness) = distortion_profile(&mut planner, &x);
        let envelope_db = envelope(&x);
        let dynamics = dynamics(&x, &envelope_db);
        let tail = find_offset(&envelope_db).map(|t| tail_at(&envelope_db, t));
        Self {
            lufs,
            bands_db: bands(&power),
            attributes: tone_lab::attributes(&power),
            stft_frames,
            stft_mean,
            profile_hf,
            profile_flatness,
            envelope_db,
            dynamics,
            tail,
        }
    }

    /// The features without their frame-by-frame parts (STFT frames,
    /// envelope, tail): enough for [`Mode::Replayed`] comparisons, a small
    /// fraction of the memory.
    pub(crate) fn compact(mut self) -> Self {
        self.stft_frames = Vec::new();
        self.envelope_db = Vec::new();
        self.tail = None;
        self
    }

    /// Richness (share of energy above 1.5 kHz, dB) per 6 dB level bin from
    /// the loudest down, where the bin has frames.
    pub fn richness(&self) -> &[Option<f32>] {
        &self.profile_hf
    }

    /// Spectral flatness (dB) per level bin, as [`Features::richness`].
    pub fn flatness(&self) -> &[Option<f32>] {
        &self.profile_flatness
    }
}

/// Compares one snippet's features.
pub fn compare(target: &Features, candidate: &Features, mode: Mode) -> SnippetScore {
    let spectrum = mean_abs(&target.bands_db, &candidate.bands_db);
    let stft = (0..STFT_SIZES.len())
        .map(|i| match mode {
            Mode::Exact => {
                let (a, b) = (&target.stft_frames[i], &candidate.stft_frames[i]);
                let n = a.len().min(b.len());
                if n == 0 {
                    return 0.0;
                }
                a.iter().zip(b).map(|(x, y)| mean_abs(x, y)).sum::<f64>() / n as f64
            }
            Mode::Replayed => mean_abs(&target.stft_mean[i], &candidate.stft_mean[i]),
        })
        .sum::<f64>()
        / STFT_SIZES.len() as f64;
    let distortion = profile_distance(&target.profile_hf, &candidate.profile_hf);
    let flatness = profile_distance(&target.profile_flatness, &candidate.profile_flatness);
    let envelope = match mode {
        Mode::Exact => {
            let floor = |v: &f32| v.max(ENVELOPE_FLOOR_DB);
            let (a, b) = (&target.envelope_db, &candidate.envelope_db);
            let n = a.len().min(b.len()).max(1);
            a.iter()
                .zip(b)
                .map(|(x, y)| f64::from((floor(x) - floor(y)).abs()))
                .sum::<f64>()
                / n as f64
        }
        Mode::Replayed => dynamics_distance(&target.dynamics, &candidate.dynamics),
    };
    let (tail, has_tail) = match &target.tail {
        Some(t) => {
            let search = match mode {
                Mode::Exact => 0.0,
                Mode::Replayed => OFFSET_SEARCH_SECONDS,
            };
            let c = candidate_tail(&candidate.envelope_db, t.offset_seconds, search);
            (tail_distance(t, &c), true)
        }
        None => (0.0, false),
    };
    let steps: Vec<f32> = Attribute::ALL
        .iter()
        .map(|a| a.steps(&target.attributes, &candidate.attributes))
        .collect();
    let qualities = steps.iter().map(|s| f64::from(s.abs())).sum::<f64>() / 7.0;
    let parts = Parts {
        spectrum,
        stft,
        distortion,
        flatness,
        envelope,
        tail,
        qualities,
    };
    SnippetScore {
        total: parts.total(mode),
        parts,
        qualities: std::array::from_fn(|i| steps[i]),
        tail: has_tail,
    }
}

fn mean_abs(a: &[f32], b: &[f32]) -> f64 {
    let n = a.len().min(b.len());
    if n == 0 {
        return 0.0;
    }
    a.iter()
        .zip(b)
        .map(|(x, y)| f64::from((x - y).abs()))
        .sum::<f64>()
        / n as f64
}

fn db(power: f64) -> f32 {
    (10.0 * power.max(1e-30).log10()) as f32
}

/// a. 1/6-octave band levels (dB) from 60 Hz, minus the curve's mean (see
/// [`band_levels`]).
fn bands(power: &[f64]) -> Vec<f32> {
    let mut levels = band_levels(power);
    let mean = levels.iter().sum::<f32>() / levels.len() as f32;
    levels.iter_mut().for_each(|l| *l -= mean);
    levels
}

/// 1/6-octave band levels (dB) from 60 Hz, each band the mean of the power
/// spectrum sampled across it (linear interpolation between bins, so narrow
/// low bands still get a value).
fn band_levels(power: &[f64]) -> Vec<f32> {
    let bins = power.len();
    let fft = 2 * (bins - 1);
    let at = |hz: f64| {
        let position = (hz * fft as f64 / HZ).clamp(0.0, (bins - 1) as f64);
        let k = position.floor() as usize;
        let next = (k + 1).min(bins - 1);
        let frac = position - k as f64;
        power[k] * (1.0 - frac) + power[next] * frac
    };
    const POINTS: usize = 16;
    (0..BANDS)
        .map(|i| {
            let centre = BAND_LOW_HZ * 2f64.powf(i as f64 / 6.0);
            let (low, high) = (
                centre * 2f64.powf(-1.0 / 12.0),
                centre * 2f64.powf(1.0 / 12.0),
            );
            let sum: f64 = (0..POINTS)
                .map(|j| at(low * (high / low).powf((j as f64 + 0.5) / POINTS as f64)))
                .sum();
            db(sum / POINTS as f64)
        })
        .collect()
}

fn hann(size: usize) -> Vec<f32> {
    (0..size)
        .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / size as f32).cos())
        .collect()
}

/// b. Frames of dB magnitude (30 Hz–16 kHz, amplitude re a full-scale sine,
/// floored) and the time-averaged power per bin in dB.
fn stft(planner: &mut FftPlanner<f32>, x: &[f32], size: usize) -> (Vec<Vec<f32>>, Vec<f32>) {
    let fft = planner.plan_fft_forward(size);
    let window = hann(size);
    let hop = size / 4;
    let low = (STFT_LOW_HZ * size as f64 / HZ).ceil() as usize;
    let high = (STFT_HIGH_HZ * size as f64 / HZ).floor() as usize;
    let scale = 2.0 / (size as f32 * 0.5);
    let floor = 10f32.powf(FLOOR_DB / 20.0);
    let mut buffer = vec![Complex32::new(0.0, 0.0); size];
    let mut frames = Vec::new();
    let mut mean = vec![0.0f64; high - low];
    let mut start = 0;
    while start + size <= x.len() {
        for (b, (s, w)) in buffer.iter_mut().zip(x[start..].iter().zip(&window)) {
            *b = Complex32::new(s * w, 0.0);
        }
        fft.process(&mut buffer);
        let frame: Vec<f32> = buffer[low..high]
            .iter()
            .zip(mean.iter_mut())
            .map(|(c, m)| {
                let magnitude = c.norm() * scale;
                *m += f64::from(magnitude * magnitude);
                20.0 * (magnitude + floor).log10()
            })
            .collect();
        frames.push(frame);
        start += hop;
    }
    let n = frames.len().max(1) as f64;
    let floor_power = f64::from(floor * floor);
    let mean = mean.iter().map(|p| db(p / n + floor_power)).collect();
    (frames, mean)
}

/// c. Richness against level: (share of energy above 1.5 kHz, spectral
/// flatness 100 Hz–8 kHz), both in dB, averaged per 6 dB level bin.
type Profile = [Option<f32>; LEVEL_BINS];
fn distortion_profile(planner: &mut FftPlanner<f32>, x: &[f32]) -> (Profile, Profile) {
    let fft = planner.plan_fft_forward(PROFILE_FRAME);
    let window = hann(PROFILE_FRAME);
    let bin = |hz: f64| (hz * PROFILE_FRAME as f64 / HZ).round() as usize;
    let (rich, low, high) = (bin(RICH_ABOVE_HZ), bin(100.0), bin(8_000.0));
    let top = bin(16_000.0);
    let mut buffer = vec![Complex32::new(0.0, 0.0); PROFILE_FRAME];
    let mut frames = Vec::new(); // (level dB, hf dB, flatness dB)
    let mut start = 0;
    while start + PROFILE_FRAME <= x.len() {
        let chunk = &x[start..start + PROFILE_FRAME];
        let energy: f64 = chunk.iter().map(|s| f64::from(*s) * f64::from(*s)).sum();
        for (b, (s, w)) in buffer.iter_mut().zip(chunk.iter().zip(&window)) {
            *b = Complex32::new(s * w, 0.0);
        }
        fft.process(&mut buffer);
        let power: Vec<f64> = buffer[..top]
            .iter()
            .map(|c| f64::from(c.norm_sqr()) + 1e-12)
            .collect();
        let total: f64 = power[low.min(top)..].iter().sum();
        let above: f64 = power[rich..].iter().sum();
        let band = &power[low..high];
        let log_mean = band.iter().map(|p| p.ln()).sum::<f64>() / band.len() as f64;
        let arithmetic = band.iter().sum::<f64>() / band.len() as f64;
        frames.push((
            db(energy),
            db(above / total),
            db(log_mean.exp() / arithmetic),
        ));
        start += PROFILE_HOP;
    }
    let peak = frames.iter().map(|f| f.0).fold(f32::NEG_INFINITY, f32::max);
    let mut sums = [(0.0f32, 0.0f32, 0usize); LEVEL_BINS];
    for (level, hf, flat) in frames {
        let index = ((peak - level) / LEVEL_BIN_DB) as usize;
        if index < LEVEL_BINS {
            sums[index].0 += hf;
            sums[index].1 += flat;
            sums[index].2 += 1;
        }
    }
    let pick = |f: fn(&(f32, f32, usize)) -> f32| {
        sums.map(|s| (s.2 >= MIN_BIN_FRAMES).then(|| f(&s) / s.2 as f32))
    };
    (pick(|s| s.0), pick(|s| s.1))
}

fn profile_distance(a: &Profile, b: &Profile) -> f64 {
    let both: Vec<f64> = a
        .iter()
        .zip(b)
        .filter_map(|(x, y)| Some(f64::from((x.as_ref()? - y.as_ref()?).abs())))
        .collect();
    if both.is_empty() {
        0.0
    } else {
        both.iter().sum::<f64>() / both.len() as f64
    }
}

/// d. RMS envelope: x² smoothed with a 5 ms one-pole, one value per
/// millisecond, in dB re its peak (floored at −100 dB).
fn envelope(x: &[f32]) -> Vec<f32> {
    let coefficient = (-1.0 / (ENVELOPE_SMOOTHING_SECONDS * HZ)).exp();
    let mut state = 0.0f64;
    let mut values = Vec::with_capacity(x.len() / ENVELOPE_STEP + 1);
    for (i, s) in x.iter().enumerate() {
        state = coefficient * state + (1.0 - coefficient) * f64::from(*s) * f64::from(*s);
        if i % ENVELOPE_STEP == ENVELOPE_STEP - 1 {
            values.push(state);
        }
    }
    let peak = values.iter().copied().fold(1e-30, f64::max);
    values.iter().map(|v| db(v / peak).max(-100.0)).collect()
}

fn percentile(sorted: &[f32], p: f32) -> f32 {
    if sorted.is_empty() {
        return 0.0;
    }
    sorted[((sorted.len() - 1) as f32 * p).round() as usize]
}

fn median(mut values: Vec<f32>) -> Option<f32> {
    if values.is_empty() {
        return None;
    }
    values.sort_by(f32::total_cmp);
    Some(values[values.len() / 2])
}

/// Notes in the envelope: local maxima (over ±100 ms) within 20 dB of the
/// peak that rise at least 10 dB within the 150 ms before.
fn note_peaks(env: &[f32]) -> Vec<usize> {
    let mut peaks = Vec::new();
    let mut i = 0;
    while i < env.len() {
        let (a, b) = (i.saturating_sub(100), (i + 100).min(env.len()));
        let is_max = env[a..b].iter().all(|v| *v <= env[i]);
        let before = env[i.saturating_sub(150)..=i]
            .iter()
            .copied()
            .fold(f32::INFINITY, f32::min);
        if is_max && env[i] >= -20.0 && env[i] - before >= 10.0 {
            peaks.push(i);
            i += 100;
        } else {
            i += 1;
        }
    }
    peaks
}

/// d. The snippet's dynamics (see [`Dynamics`]).
fn dynamics(x: &[f32], env: &[f32]) -> Dynamics {
    // The 99.9th percentile of |x| rather than the single highest sample, so
    // one stray transient at a snippet's edge does not decide it.
    let mut magnitudes: Vec<f32> = x.iter().map(|s| s.abs()).collect();
    magnitudes.sort_by(f32::total_cmp);
    let peak = percentile(&magnitudes, 0.999);
    let rms = (x.iter().map(|s| f64::from(*s).powi(2)).sum::<f64>() / x.len().max(1) as f64).sqrt()
        as f32;
    let mut loud: Vec<f32> = env.iter().copied().filter(|v| *v > -50.0).collect();
    loud.sort_by(f32::total_cmp);
    let peaks = note_peaks(env);
    let attack = peaks
        .iter()
        .filter_map(|&p| {
            let start = (0..p).rev().take(300).find(|&j| env[j] <= env[p] - 15.0)?;
            let end = (start..=p).find(|&j| env[j] >= env[p] - 3.0)?;
            Some((end - start) as f32)
        })
        .collect();
    let sustain = peaks
        .iter()
        .filter_map(|&p| {
            let (a, b) = (p + 50, p + 300);
            if b > env.len() {
                return None;
            }
            // Stop at the next note.
            let b = peaks.iter().find(|&&q| q > p).map_or(b, |&q| b.min(q));
            (b > a + 50).then(|| slope(&env[a..b]))
        })
        .collect();
    Dynamics {
        crest_db: 20.0 * (peak.max(1e-9) / rms.max(1e-9)).log10(),
        percentiles_db: [0.1, 0.5, 0.9].map(|p| percentile(&loud, p)),
        attack_ms: median(attack),
        sustain_db_per_s: median(sustain),
    }
}

/// Least-squares slope of a 1 kHz series, per second.
fn slope(values: &[f32]) -> f32 {
    let n = values.len() as f64;
    let mean_t = (n - 1.0) / 2.0;
    let mean_v = values.iter().map(|v| f64::from(*v)).sum::<f64>() / n;
    let (mut num, mut den) = (0.0, 0.0);
    for (i, v) in values.iter().enumerate() {
        let dt = i as f64 - mean_t;
        num += dt * (f64::from(*v) - mean_v);
        den += dt * dt;
    }
    (num / den.max(1e-9) * 1000.0) as f32
}

fn dynamics_distance(a: &Dynamics, b: &Dynamics) -> f64 {
    let mut sum = f64::from((a.crest_db - b.crest_db).abs());
    sum += a
        .percentiles_db
        .iter()
        .zip(&b.percentiles_db)
        .map(|(x, y)| f64::from((x - y).abs()))
        .sum::<f64>()
        / 3.0;
    // An attack twice as long reads as 2 dB (attack times of a few notes
    // vary from one performance to the next, so it counts gently).
    if let (Some(x), Some(y)) = (a.attack_ms, b.attack_ms) {
        sum += 2.0 * f64::from(((x + 2.0) / (y + 2.0)).log2().abs());
    }
    // 20 dB/s of sustain slope reads as 1 dB.
    if let (Some(x), Some(y)) = (a.sustain_db_per_s, b.sustain_db_per_s) {
        sum += f64::from((x - y).abs()) / 20.0;
    }
    sum
}

/// e. The snippet's first clean stop in `start..end` (ms indices): a point
/// within 12 dB of the peak where the envelope falls at least 10 dB over the
/// next 100 ms, after which it never comes back within 6 dB of the note and
/// at some point falls [`TAIL_DROP_DB`] below it. Echoes of the note come
/// back quieter, so the stop is the note's, not an echo's. Returns the
/// steepest 100 ms fall at that stop (ms index).
fn find_stop(env: &[f32], start: usize, end: usize) -> Option<usize> {
    let n = env.len();
    if n < 400 {
        return None;
    }
    let mut suffix_max = vec![f32::NEG_INFINITY; n + 1];
    let mut suffix_min = vec![f32::INFINITY; n + 1];
    for i in (0..n).rev() {
        suffix_max[i] = suffix_max[i + 1].max(env[i]);
        suffix_min[i] = suffix_min[i + 1].min(env[i]);
    }
    let first = (start..end.min(n - 300)).find(|&i| {
        let note = env[i.saturating_sub(50)..=i]
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        env[i] >= -12.0
            && env[i] - env[i + 100] >= 10.0
            && suffix_max[i + 100] <= note - 6.0
            && suffix_min[i] <= note - TAIL_DROP_DB
    })?;
    steepest_fall(env, first, first + 100)
}

fn find_offset(env: &[f32]) -> Option<usize> {
    find_stop(env, 0, env.len())
}

/// The index in `start..end` where the envelope falls most over 20 ms, among
/// points within 30 dB of the peak.
fn steepest_fall(env: &[f32], start: usize, end: usize) -> Option<usize> {
    const SPAN: usize = 20;
    (start..end.min(env.len().saturating_sub(SPAN)))
        .filter(|&i| env[i] >= -30.0)
        .max_by(|&a, &b| (env[a] - env[a + SPAN]).total_cmp(&(env[b] - env[b + SPAN])))
}

/// The tail that starts at `offset` (ms index).
fn tail_at(env: &[f32], offset: usize) -> Tail {
    let reference = env[offset.saturating_sub(50)..=offset]
        .iter()
        .copied()
        .fold(f32::NEG_INFINITY, f32::max);
    // The tail ends at the next note (a rise of 10 dB over its lowest point).
    let mut low = f32::INFINITY;
    let mut end = env.len();
    for (i, v) in env.iter().enumerate().skip(offset) {
        low = low.min(*v);
        if *v > low + 10.0 {
            end = i;
            break;
        }
    }
    let level = |ms: usize| {
        let i = offset + ms;
        (i + 10 <= end).then(|| env[i - 10..i + 10].iter().sum::<f32>() / 20.0 - reference)
    };
    let region = &env[(offset + 50).min(end)..end];
    let decay = if region.len() > 50 {
        slope(region)
    } else {
        0.0
    };
    Tail {
        offset_seconds: offset as f32 / 1000.0,
        levels_db: TAIL_LAGS_MS.iter().map(|ms| level(*ms)).collect(),
        decay_db_per_s: decay,
        echo: echo(&env[offset.min(end)..end]),
    }
}

/// Strongest repeat in a tail's envelope: the highest local maximum of its
/// normalized autocorrelation (after removing the decay's straight line).
fn echo(tail: &[f32]) -> Option<(f32, f32)> {
    let n = tail.len();
    if n < 2 * ECHO_MIN_MS {
        return None;
    }
    let s = slope(tail) / 1000.0;
    let mean = tail.iter().sum::<f32>() / n as f32;
    let mid = (n as f32 - 1.0) / 2.0;
    let d: Vec<f32> = tail
        .iter()
        .enumerate()
        .map(|(i, v)| v.max(ENVELOPE_FLOOR_DB) - mean - s * (i as f32 - mid))
        .collect();
    let r = |lag: usize| {
        let (mut num, mut a, mut b) = (0.0f64, 0.0f64, 0.0f64);
        for i in 0..n - lag {
            num += f64::from(d[i] * d[i + lag]);
            a += f64::from(d[i] * d[i]);
            b += f64::from(d[i + lag] * d[i + lag]);
        }
        (num / (a * b).sqrt().max(1e-9)) as f32
    };
    let max_lag = ECHO_MAX_MS.min(n / 2);
    if max_lag <= ECHO_MIN_MS + 2 {
        return None;
    }
    let values: Vec<f32> = (ECHO_MIN_MS - 1..=max_lag + 1).map(r).collect();
    let mut best: Option<(f32, f32)> = None;
    for i in 1..values.len() - 1 {
        if values[i] > values[i - 1] && values[i] >= values[i + 1] && values[i] >= ECHO_THRESHOLD {
            let lag = (ECHO_MIN_MS - 1 + i) as f32 / 1000.0;
            if best.is_none_or(|(_, v)| values[i] > v) {
                best = Some((lag, values[i]));
            }
        }
    }
    best
}

/// The candidate's tail matching a target stop at `offset` seconds: its
/// steepest fall within ±`search` seconds (exactly there in Exact mode).
fn candidate_tail(env: &[f32], offset: f32, search: f32) -> Tail {
    let at = (offset * 1000.0).round() as usize;
    let reach = (search * 1000.0).round() as usize;
    let found = if reach == 0 {
        Some(at.min(env.len().saturating_sub(1)))
    } else {
        let (a, b) = (at.saturating_sub(reach), at + reach + 1);
        find_stop(env, a, b).or_else(|| steepest_fall(env, a, b))
    };
    tail_at(env, found.unwrap_or(at.min(env.len().saturating_sub(1))))
}

/// e. Tail distance: mean level difference (dB) at the lags both have, plus
/// the decay rate (10 dB/s reads as 1 dB), plus the echo: delay (a factor of
/// two reads as 6 dB) and strength (a missing or extra echo costs 10 dB per
/// unit of correlation).
fn tail_distance(a: &Tail, b: &Tail) -> f64 {
    let both: Vec<f64> = a
        .levels_db
        .iter()
        .zip(&b.levels_db)
        .filter_map(|(x, y)| Some(f64::from((x.as_ref()? - y.as_ref()?).abs())))
        .collect();
    let mut sum = if both.is_empty() {
        0.0
    } else {
        both.iter().sum::<f64>() / both.len() as f64
    };
    sum += f64::from((a.decay_db_per_s - b.decay_db_per_s).abs()) / 10.0;
    sum += match (a.echo, b.echo) {
        (Some((la, ra)), Some((lb, rb))) => {
            6.0 * f64::from((la / lb).log2().abs()) + 10.0 * f64::from((ra - rb).abs())
        }
        (Some((_, r)), None) | (None, Some((_, r))) => 10.0 * f64::from(r - ECHO_THRESHOLD * 0.5),
        (None, None) => 0.0,
    };
    sum
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A plucked-note test signal: decaying harmonic tones with a little
    /// noise, notes every `spacing` seconds.
    fn plucks(seconds: f32, spacing: f32, seed: u32) -> Vec<f32> {
        let n = (seconds * RATE as f32) as usize;
        let mut out = vec![0.0f32; n];
        let freqs = [110.0f32, 146.8, 196.0, 164.8, 220.0];
        let mut state = seed.max(1);
        let mut start = 0.0;
        let mut k = 0;
        while start < seconds {
            let f = freqs[k % freqs.len()];
            let s0 = (start * RATE as f32) as usize;
            for (j, o) in out[s0..].iter_mut().enumerate() {
                let t = j as f32 / RATE as f32;
                let mut v = 0.0;
                for h in 1..12 {
                    v += (std::f32::consts::TAU * f * h as f32 * t).sin() / h as f32;
                }
                *o += 0.3 * v * (-t * 2.5).exp();
            }
            start += spacing;
            k += 1;
        }
        for o in &mut out {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            *o += 1e-4 * (state as f32 / u32::MAX as f32 - 0.5);
        }
        out
    }

    /// RBJ peaking EQ.
    fn peaking(x: &[f32], hz: f32, gain_db: f32, q: f32) -> Vec<f32> {
        let a = 10f32.powf(gain_db / 40.0);
        let w = std::f32::consts::TAU * hz / RATE as f32;
        let alpha = w.sin() / (2.0 * q);
        let (b0, b1, b2) = (1.0 + alpha * a, -2.0 * w.cos(), 1.0 - alpha * a);
        let (a0, a1, a2) = (1.0 + alpha / a, -2.0 * w.cos(), 1.0 - alpha / a);
        let (mut x1, mut x2, mut y1, mut y2) = (0.0, 0.0, 0.0, 0.0);
        x.iter()
            .map(|&v| {
                let y = (b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0;
                (x2, x1, y2, y1) = (x1, v, y1, y);
                y
            })
            .collect()
    }

    fn whole(x: &[f32]) -> Vec<Snippet> {
        vec![Snippet::same(0.0, x.len() as f32 / RATE as f32)]
    }

    #[test]
    fn identical_audio_scores_zero() {
        let x = plucks(3.0, 0.5, 1);
        for mode in [Mode::Exact, Mode::Replayed] {
            let s = score(&x, &x, &whole(&x), mode);
            assert!(s.total.abs() < 1e-9, "{mode:?}: {}", s.total);
        }
    }

    #[test]
    fn loudness_alone_scores_about_zero() {
        let x = plucks(3.0, 0.5, 2);
        let quieter: Vec<f32> = x.iter().map(|v| v * 0.3).collect();
        for mode in [Mode::Exact, Mode::Replayed] {
            let s = score(&x, &quieter, &whole(&x), mode);
            assert!(s.total < 0.02, "{mode:?}: {:?}", s.parts);
        }
    }

    #[test]
    fn a_bigger_eq_change_scores_worse() {
        let x = plucks(3.0, 0.5, 3);
        let small = peaking(&x, 1_000.0, 1.0, 1.0);
        let big = peaking(&x, 1_000.0, 6.0, 1.0);
        for mode in [Mode::Exact, Mode::Replayed] {
            let s1 = score(&x, &small, &whole(&x), mode);
            let s6 = score(&x, &big, &whole(&x), mode);
            assert!(
                s6.total > 2.0 * s1.total,
                "{mode:?}: {} vs {}",
                s6.total,
                s1.total
            );
            assert!(s6.parts.spectrum > s1.parts.spectrum);
        }
    }

    #[test]
    fn a_delay_tail_is_found_at_the_right_time() {
        // A sustained chord for 1 s that stops dead, then a 300 ms echo at
        // −8 dB with feedback.
        let dry: Vec<f32> = plucks(1.0, 0.25, 4)
            .into_iter()
            .chain(std::iter::repeat_n(0.0, RATE as usize * 2))
            .collect();
        let delay = (0.3 * RATE as f32) as usize;
        let mut wet = dry.clone();
        for i in delay..wet.len() {
            wet[i] += 0.4 * wet[i - delay];
        }
        let f = Features::analyze(&wet);
        let tail = f.tail.as_ref().expect("a tail");
        assert!((tail.offset_seconds - 1.0).abs() < 0.05, "{tail:?}");
        let (lag, _) = tail.echo.expect("an echo");
        assert!((lag - 0.3).abs() < 0.01, "{tail:?}");
        // Without the echo there is a tail but no echo, and the tail part
        // separates them.
        let plain = Features::analyze(&dry);
        assert!(plain.tail.as_ref().expect("a tail").echo.is_none());
        let s = compare(&f, &plain, Mode::Replayed);
        assert!(s.tail && s.parts.tail > 2.0, "{:?}", s.parts);
    }

    #[test]
    fn more_gain_reads_as_richer() {
        let x = plucks(3.0, 1.0, 5);
        let drive = |g: f32| -> Vec<f32> { x.iter().map(|v| (g * v).tanh()).collect() };
        let (low, high) = (
            Features::analyze(&drive(1.0)),
            Features::analyze(&drive(30.0)),
        );
        let mean = |f: &Features| {
            let v: Vec<f32> = f.richness().iter().flatten().copied().collect();
            v.iter().sum::<f32>() / v.len() as f32
        };
        assert!(
            mean(&high) > mean(&low) + 3.0,
            "{} vs {}",
            mean(&high),
            mean(&low)
        );
        // And the score tells the two apart far more than a small change.
        let slightly = Features::analyze(&drive(1.2));
        let base = Features::analyze(&drive(1.0));
        assert!(
            compare(&base, &high, Mode::Replayed).parts.distortion
                > 3.0 * compare(&base, &slightly, Mode::Replayed).parts.distortion
        );
    }
}
