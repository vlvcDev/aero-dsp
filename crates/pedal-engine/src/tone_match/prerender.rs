//! Tone Match, milestone 2c: the pre-render cache (docs/tone-match-plan.md,
//! "Milestone 2c: pre-render cache").
//!
//! Stage 2 of the search spends most of its time running NAM captures on
//! short excerpts. The captures are the expensive, non-linear part; cabs and
//! EQ after them are linear and cheap. So the cache runs one standard clean
//! DI (the app's test clip, `data/test-audio/guitarjam-184.wav`) through
//! every amp capture at a few input levels, and through every drive → amp
//! pair at a few levels and blends, once, **without a cab**, and keeps a
//! compact description of each output from which the screening features
//! for *any* cab can be computed at search time:
//!
//! - **Per-frame band spectra** ([`Frames`]): frames of [`FRAME`] samples
//!   (no overlap, Hann), the FFT bins grouped into about 1/6-octave bands
//!   ([`band_edges`]), and per band two numbers: the band's power (dB) and
//!   the mean of its bins' log power (dB). A cab (or any linear filter) is
//!   applied analytically: the log-mean shifts by the mean of the cab's log
//!   power response over the band's bins (exact per bin), the power by the
//!   log of the cab's mean power over the band (exact when the band's
//!   spectrum is flat; [`BandResponse`]). Quantized to 0.5 dB in a byte.
//! - **Dynamics** of the output (crest factor, envelope percentiles, attack,
//!   sustain; [`super::Dynamics`]), compared as the change from the DI's.
//!
//! One file per amp (its levels) and per drive → amp pair (its levels and
//! blends), named by the capture paths, holding its key: the format
//! version, the analysis layout, the render settings, the DI's hash, and
//! each capture's canonical path, size and modification time. A file whose
//! key differs is stale and rebuilt; adding a capture renders only its own
//! files. Files are written to a temporary name and renamed.
//!
//! [`TargetView`] and [`score_entry`] are the search's side: the target's
//! features on the same analysis, and a cached render's distance from them
//! with a cab applied analytically, after matching its long-term spectrum
//! to the target's (as stage 2's renders are EQ-matched).

use super::search::{Library, LibraryCapture, cab_response_with, neutral_state, parallel};
use super::{Dynamics, RATE, dynamics, envelope};
use crate::{
    EngineState,
    tone_lab::{self, View},
};
use rustfft::{FftPlanner, num_complex::Complex32};
use serde::{Deserialize, Serialize};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

/// Bumped whenever the analysis, the file layout or what is rendered
/// changes: every file is then stale.
pub const FORMAT_VERSION: u32 = 1;
/// Analysis frame and hop (samples at 48 kHz, about 43 ms).
pub const FRAME: usize = 2048;
/// Quantization step of the stored band levels (dB).
pub const STEP_DB: f32 = 0.5;
const HZ: f64 = RATE as f64;
const MAGIC: &[u8; 4] = b"TMPC";
const BAND_LOW_HZ: f64 = 50.0;
const BAND_HIGH_HZ: f64 = 16_000.0;
/// Edges that the features need exactly (Hz): the richness and flatness
/// ranges.
const FORCED_EDGES_HZ: [f64; 3] = [100.0, 1_500.0, 8_000.0];
const POWER_FLOOR: f64 = 1e-14;

// ------------------------------------------------------------------ bands

fn bin(hz: f64) -> usize {
    (hz * FRAME as f64 / HZ).round() as usize
}

/// The bands, as FFT-bin edges: band `b` is bins `edges[b]..edges[b + 1]`
/// of a [`FRAME`]-point FFT. About 1/6 octave from 50 Hz to 16 kHz, merged
/// where a band would hold no bin, with edges at 100 Hz, 1.5 kHz and 8 kHz.
pub fn band_edges() -> &'static [usize] {
    static EDGES: OnceLock<Vec<usize>> = OnceLock::new();
    EDGES.get_or_init(|| {
        let mut edges: Vec<usize> = (0..)
            .map(|i| BAND_LOW_HZ * 2f64.powf(f64::from(i) / 6.0))
            .take_while(|hz| *hz < BAND_HIGH_HZ)
            .chain(FORCED_EDGES_HZ)
            .chain([BAND_HIGH_HZ])
            .map(bin)
            .collect();
        edges.sort_unstable();
        edges.dedup();
        edges
    })
}

pub fn band_count() -> usize {
    band_edges().len() - 1
}

/// The bands the long-term spectrum is compared over: 60 Hz to 12 kHz, as
/// the score's spectrum. Beyond, a cab's response is far down and a render's
/// floor, not the cab, sets the level.
pub fn spectrum_bands() -> std::ops::Range<usize> {
    band_from(60.0)..band_from(12_000.0)
}

/// `long_term` over [`spectrum_bands`], minus its mean.
fn spectrum(long_term: &[f32]) -> Vec<f32> {
    centred(&long_term[spectrum_bands()])
}

/// The first band at or above `hz` (an edge).
fn band_from(hz: f64) -> usize {
    let b = bin(hz);
    band_edges().iter().position(|&e| e >= b).unwrap_or(0)
}

// ------------------------------------------------------------------ frames

/// Per-frame band spectra of one signal: `sum_db[f * bands + b]` is band
/// `b`'s power in frame `f` (dB), `log_db` the mean of its bins' log power.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Frames {
    pub count: usize,
    pub sum_db: Vec<f32>,
    pub log_db: Vec<f32>,
}

impl Frames {
    /// Analyses `x` (mono, 48 kHz) in [`FRAME`]-sample frames without overlap.
    pub fn analyze(x: &[f32]) -> Self {
        let edges = band_edges();
        let bands = band_count();
        let fft = FftPlanner::<f32>::new().plan_fft_forward(FRAME);
        let window: Vec<f32> = (0..FRAME)
            .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / FRAME as f32).cos())
            .collect();
        let mut buffer = vec![Complex32::new(0.0, 0.0); FRAME];
        let mut out = Self::default();
        let mut start = 0;
        while start + FRAME <= x.len() {
            for (b, (s, w)) in buffer.iter_mut().zip(x[start..].iter().zip(&window)) {
                *b = Complex32::new(s * w, 0.0);
            }
            fft.process(&mut buffer);
            for band in 0..bands {
                let bins = &buffer[edges[band]..edges[band + 1]];
                let (mut sum, mut log) = (0.0f64, 0.0f64);
                for c in bins {
                    let p = f64::from(c.norm_sqr()) + POWER_FLOOR;
                    sum += p;
                    log += p.log10();
                }
                out.sum_db.push((10.0 * sum.log10()) as f32);
                out.log_db.push((10.0 * log / bins.len() as f64) as f32);
            }
            out.count += 1;
            start += FRAME;
        }
        out
    }

    /// Appends `other`'s frames (snippets pooled into one analysis).
    pub fn extend(&mut self, other: &Frames) {
        self.count += other.count;
        self.sum_db.extend_from_slice(&other.sum_db);
        self.log_db.extend_from_slice(&other.log_db);
    }

    /// The frames through a filter with this band response (analytic).
    pub fn filtered(&self, response: &BandResponse) -> Self {
        let bands = band_count();
        let add = |values: &[f32], gains: &[f32]| -> Vec<f32> {
            values
                .iter()
                .enumerate()
                .map(|(i, v)| v + gains[i % bands])
                .collect()
        };
        Self {
            count: self.count,
            sum_db: add(&self.sum_db, &response.sum_db),
            log_db: add(&self.log_db, &response.log_db),
        }
    }

    /// Long-term spectrum: mean power per band over the frames, as a
    /// density (per bin), dB.
    pub fn long_term(&self) -> Vec<f32> {
        let edges = band_edges();
        let bands = band_count();
        let n = self.count.max(1) as f64;
        (0..bands)
            .map(|b| {
                let sum: f64 = (0..self.count)
                    .map(|f| 10f64.powf(f64::from(self.sum_db[f * bands + b]) / 10.0))
                    .sum();
                let width = (edges[b + 1] - edges[b]) as f64;
                (10.0 * (sum / n / width).max(1e-30).log10()) as f32
            })
            .collect()
    }

    /// Richness and flatness against level: per frame its level (all
    /// bands), the share of power above 1.5 kHz among the bands from 100 Hz,
    /// and the spectral flatness from 100 Hz to 8 kHz (the bins' geometric
    /// over arithmetic mean, from the bands' log-means and powers), both in
    /// dB, averaged per 6 dB level bin below the loudest frame (bins with at
    /// least two frames), as [`super::Features`]'s distortion profile.
    pub fn profile(&self) -> Profile {
        let edges = band_edges();
        let bands = band_count();
        let (low, rich, high) = (band_from(100.0), band_from(1_500.0), band_from(8_000.0));
        let flat_bins = (edges[high] - edges[low]) as f64;
        let mut frames = Vec::with_capacity(self.count);
        for f in 0..self.count {
            let s = &self.sum_db[f * bands..(f + 1) * bands];
            let l = &self.log_db[f * bands..(f + 1) * bands];
            let power = |b: usize| 10f64.powf(f64::from(s[b]) / 10.0);
            let level: f64 = (0..bands).map(power).sum();
            let total: f64 = (low..bands).map(power).sum();
            let above: f64 = (rich..bands).map(power).sum();
            let arithmetic: f64 = (low..high).map(power).sum::<f64>() / flat_bins;
            let geometric_db: f64 = (low..high)
                .map(|b| f64::from(l[b]) * (edges[b + 1] - edges[b]) as f64)
                .sum::<f64>()
                / flat_bins;
            frames.push((
                (10.0 * level.max(1e-30).log10()) as f32,
                (10.0 * (above / total.max(1e-30)).max(1e-30).log10()) as f32,
                (geometric_db - 10.0 * arithmetic.max(1e-30).log10()) as f32,
            ));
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
        let pick =
            |f: fn(&(f32, f32, usize)) -> f32| sums.map(|s| (s.2 >= 2).then(|| f(&s) / s.2 as f32));
        Profile {
            richness: pick(|s| s.0),
            flatness: pick(|s| s.1),
        }
    }
}

const LEVEL_BINS: usize = 7;
const LEVEL_BIN_DB: f32 = 6.0;

/// Richness and flatness (dB) per level bin; see [`Frames::profile`].
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Profile {
    pub richness: [Option<f32>; LEVEL_BINS],
    pub flatness: [Option<f32>; LEVEL_BINS],
}

fn profile_distance(a: &[Option<f32>; LEVEL_BINS], b: &[Option<f32>; LEVEL_BINS]) -> f64 {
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

/// A linear filter's response on the bands: the log of its mean power over
/// each band's bins (applied to the band powers) and the mean of its log
/// power (applied to the log-means), dB.
#[derive(Clone, Debug, PartialEq)]
pub struct BandResponse {
    pub sum_db: Vec<f32>,
    pub log_db: Vec<f32>,
}

impl BandResponse {
    pub fn flat() -> Self {
        Self {
            sum_db: vec![0.0; band_count()],
            log_db: vec![0.0; band_count()],
        }
    }

    /// From a power response on Tone Lab's 4096-point grid (2049 bins, as
    /// the search measures cabs): bin `k` of the [`FRAME`] grid is bin `2k`
    /// there, and each band takes every fine bin from its first edge up to
    /// its last.
    pub fn from_power(power: &[f64]) -> Self {
        let edges = band_edges();
        let ratio = (power.len() - 1) / (FRAME / 2);
        let (mut sum_db, mut log_db) = (Vec::new(), Vec::new());
        for b in 0..band_count() {
            let fine = &power[edges[b] * ratio..(edges[b + 1] * ratio).min(power.len())];
            let n = fine.len().max(1) as f64;
            let mean = fine.iter().sum::<f64>() / n;
            let log = fine.iter().map(|p| p.max(1e-30).log10()).sum::<f64>() / n;
            sum_db.push((10.0 * mean.max(1e-30).log10()) as f32);
            log_db.push((10.0 * log) as f32);
        }
        Self { sum_db, log_db }
    }

    /// A gain per band (dB) applied to both.
    pub fn gains(gain_db: &[f32]) -> Self {
        Self {
            sum_db: gain_db.to_vec(),
            log_db: gain_db.to_vec(),
        }
    }

    pub fn plus(&self, other: &BandResponse) -> Self {
        let add = |a: &[f32], b: &[f32]| a.iter().zip(b).map(|(x, y)| x + y).collect();
        Self {
            sum_db: add(&self.sum_db, &other.sum_db),
            log_db: add(&self.log_db, &other.log_db),
        }
    }
}

// ------------------------------------------------------------------ stored

/// One cached render: the DI at `level_db` of input trim, through the
/// capture(s), a drive blended at `mix` (1 for an amp alone).
#[derive(Clone, Debug, PartialEq)]
pub struct CachedRender {
    pub level_db: f32,
    pub mix: f32,
    /// Of the capture output (before any cab).
    pub dynamics: Dynamics,
    frames: usize,
    reference_db: f32,
    /// Band powers, then band log-means, frame by frame, quantized.
    codes: Vec<u8>,
}

impl CachedRender {
    fn new(level_db: f32, mix: f32, output: &[f32]) -> Self {
        let frames = Frames::analyze(output);
        let dynamics = dynamics(output, &envelope(output));
        let reference_db = frames
            .sum_db
            .iter()
            .chain(&frames.log_db)
            .copied()
            .fold(-300.0f32, f32::max);
        let code = |v: &f32| {
            ((v - reference_db) / STEP_DB + 255.0)
                .round()
                .clamp(0.0, 255.0) as u8
        };
        let codes = frames
            .sum_db
            .iter()
            .map(code)
            .chain(frames.log_db.iter().map(code))
            .collect();
        Self {
            level_db,
            mix,
            dynamics,
            frames: frames.count,
            reference_db,
            codes,
        }
    }

    /// The stored frames, decoded.
    pub fn frames(&self) -> Frames {
        let n = self.frames * band_count();
        let decode = |c: &u8| self.reference_db + (f32::from(*c) - 255.0) * STEP_DB;
        Frames {
            count: self.frames,
            sum_db: self.codes[..n].iter().map(decode).collect(),
            log_db: self.codes[n..2 * n].iter().map(decode).collect(),
        }
    }

    pub fn bytes(&self) -> usize {
        self.codes.len() + 48
    }
}

/// One file of the cache: an amp alone, or a drive → amp pair.
#[derive(Clone, Debug, PartialEq)]
pub struct Unit {
    pub key: String,
    pub renders: Vec<CachedRender>,
}

fn put_f32(out: &mut Vec<u8>, v: f32) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn take(&mut self, n: usize) -> Result<&[u8], String> {
        if self.0.len() < n {
            return Err("truncated cache file".into());
        }
        let (a, b) = self.0.split_at(n);
        self.0 = b;
        Ok(a)
    }
    fn u32(&mut self) -> Result<u32, String> {
        Ok(u32::from_le_bytes(
            self.take(4)?.try_into().expect("4 bytes"),
        ))
    }
    fn f32(&mut self) -> Result<f32, String> {
        Ok(f32::from_le_bytes(
            self.take(4)?.try_into().expect("4 bytes"),
        ))
    }
}

fn optional(v: Option<f32>) -> f32 {
    v.unwrap_or(f32::NAN)
}

fn present(v: f32) -> Option<f32> {
    (!v.is_nan()).then_some(v)
}

impl Unit {
    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(MAGIC);
        put_u32(&mut out, FORMAT_VERSION);
        put_u32(&mut out, self.key.len() as u32);
        out.extend_from_slice(self.key.as_bytes());
        put_u32(&mut out, band_count() as u32);
        put_u32(&mut out, self.renders.len() as u32);
        for r in &self.renders {
            put_f32(&mut out, r.level_db);
            put_f32(&mut out, r.mix);
            let d = &r.dynamics;
            put_f32(&mut out, d.crest_db);
            for p in d.percentiles_db {
                put_f32(&mut out, p);
            }
            put_f32(&mut out, optional(d.attack_ms));
            put_f32(&mut out, optional(d.sustain_db_per_s));
            put_u32(&mut out, r.frames as u32);
            put_f32(&mut out, r.reference_db);
            out.extend_from_slice(&r.codes);
        }
        out
    }

    /// The key at the head of a file (`None` if it is not a cache file of
    /// this format).
    fn read_key(bytes: &[u8]) -> Option<String> {
        let mut r = Reader(bytes);
        if r.take(4).ok()? != MAGIC || r.u32().ok()? != FORMAT_VERSION {
            return None;
        }
        let n = r.u32().ok()? as usize;
        String::from_utf8(r.take(n).ok()?.to_vec()).ok()
    }

    fn decode(bytes: &[u8]) -> Result<Self, String> {
        let key = Self::read_key(bytes).ok_or("not a cache file of this format")?;
        let mut r = Reader(bytes);
        r.take(12 + key.len())?;
        if r.u32()? as usize != band_count() {
            return Err("band layout differs".into());
        }
        let count = r.u32()? as usize;
        let mut renders = Vec::with_capacity(count);
        for _ in 0..count {
            let level_db = r.f32()?;
            let mix = r.f32()?;
            let crest_db = r.f32()?;
            let percentiles_db = [r.f32()?, r.f32()?, r.f32()?];
            let attack_ms = present(r.f32()?);
            let sustain_db_per_s = present(r.f32()?);
            let frames = r.u32()? as usize;
            let reference_db = r.f32()?;
            let codes = r.take(2 * frames * band_count())?.to_vec();
            renders.push(CachedRender {
                level_db,
                mix,
                dynamics: Dynamics {
                    crest_db,
                    percentiles_db,
                    attack_ms,
                    sustain_db_per_s,
                },
                frames,
                reference_db,
                codes,
            });
        }
        Ok(Self { key, renders })
    }
}

// ------------------------------------------------------------------ keys

/// FNV-1a, 64 bits (file names and the DI's fingerprint).
fn fnv(bytes: impl IntoIterator<Item = u8>) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in bytes {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    h
}

/// A capture file's part of a key: canonical path, size, modification time.
fn stamp(path: &str) -> String {
    let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| PathBuf::from(path));
    let meta = std::fs::metadata(&canonical).ok();
    let size = meta.as_ref().map_or(0, std::fs::Metadata::len);
    let modified = meta
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_nanos());
    format!("{}|{size}|{modified}", canonical.display())
}

fn canonical(path: &str) -> String {
    std::fs::canonicalize(path)
        .unwrap_or_else(|_| PathBuf::from(path))
        .to_string_lossy()
        .into_owned()
}

// ------------------------------------------------------------------ build

/// What the cache renders; changing any of these makes every file stale
/// (they are in the manifest and the keys).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Settings {
    /// Input trims for each amp alone (dB).
    pub amp_levels_db: Vec<f32>,
    /// Input trims for each drive → amp pair (dB; the drive at its default
    /// gain and level).
    pub drive_levels_db: Vec<f32>,
    /// The drive's blends (1 = all pedal).
    pub drive_mixes: Vec<f32>,
    /// Capture size for the renders: 0 lite, 1 full.
    pub nam_quality: u8,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            amp_levels_db: vec![-12.0, -6.0, 0.0, 6.0, 12.0],
            drive_levels_db: vec![-6.0, 3.0, 12.0],
            drive_mixes: vec![1.0, 0.3],
            nam_quality: 0,
        }
    }
}

#[derive(Clone, Debug)]
pub struct BuildOptions {
    /// The DI (any rate; mono mix).
    pub di: PathBuf,
    pub settings: Settings,
    /// Also every drive → amp pair (otherwise amps alone).
    pub drives: bool,
    pub threads: usize,
}

impl BuildOptions {
    pub fn new(di: impl Into<PathBuf>) -> Self {
        Self {
            di: di.into(),
            settings: Settings::default(),
            drives: true,
            threads: 6,
        }
    }
}

/// The DI's description, kept in `manifest.json`.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Manifest {
    pub version: u32,
    pub di: String,
    pub di_hash: String,
    pub di_seconds: f32,
    /// [`playing_level_db`] of the DI.
    pub di_level_db: f32,
    /// The DI's dynamics: crest, percentiles (3), attack, sustain (NaN =
    /// none).
    pub di_dynamics: [f32; 6],
    pub settings: Settings,
    /// Fingerprint of the engine state the renders use.
    pub render_state: String,
}

impl Manifest {
    pub fn di_dynamics(&self) -> Dynamics {
        let d = self.di_dynamics;
        Dynamics {
            crest_db: d[0],
            percentiles_db: [d[1], d[2], d[3]],
            attack_ms: present(d[4]),
            sustain_db_per_s: present(d[5]),
        }
    }

    fn base_key(&self) -> String {
        format!(
            "v{}|frame {FRAME}|bands {}|step {STEP_DB}|rate {RATE}|di {}|state {}|{}",
            self.version,
            band_count(),
            self.di_hash,
            self.render_state,
            serde_json::to_string(&self.settings).unwrap_or_default()
        )
    }
}

/// How loudly the guitar is played (dB re full scale): the 90th percentile
/// of the RMS levels of [`FRAME`]-sample frames. The cache's levels are
/// relative to its DI's; a search's DI that plays 4 dB quieter needs 4 dB
/// more trim for the same drive.
pub fn playing_level_db(x: &[f32]) -> f32 {
    let mut levels: Vec<f32> = x
        .as_chunks::<FRAME>()
        .0
        .iter()
        .map(|c| {
            let p = c.iter().map(|s| f64::from(*s).powi(2)).sum::<f64>() / FRAME as f64;
            (10.0 * p.max(1e-20).log10()) as f32
        })
        .collect();
    if levels.is_empty() {
        return -100.0;
    }
    levels.sort_by(f32::total_cmp);
    levels[((levels.len() - 1) as f32 * 0.9).round() as usize]
}

/// The state the cache renders through: the engine's defaults with every
/// setting the search controls neutral, no cab and no cleanup.
fn render_state(settings: &Settings) -> EngineState {
    let mut s = neutral_state(&EngineState::default(), false);
    s.render_nam_quality = settings.nam_quality.min(1);
    s.render_quality_profile = 0;
    s
}

/// Build progress: units done (rendered or found fresh) of all.
#[derive(Clone, Debug, Serialize)]
pub struct BuildProgress {
    pub done: usize,
    pub total: usize,
    pub rendered: usize,
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct BuildReport {
    pub units: usize,
    /// Units rendered now, and found fresh.
    pub rendered: usize,
    pub fresh: usize,
    pub renders: usize,
    pub seconds: f64,
    /// Size of the cache's files (bytes).
    pub bytes: u64,
}

/// The pre-render cache in one folder (`manifest.json` and `units/`).
pub struct PrerenderCache {
    dir: PathBuf,
    manifest: Mutex<Option<Manifest>>,
}

impl std::fmt::Debug for PrerenderCache {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "PrerenderCache({})", self.dir.display())
    }
}

/// What one unit renders: (drive, amp) as library indices.
type UnitId = (Option<usize>, usize);

impl PrerenderCache {
    /// Opens (creating) the cache in `dir`.
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self, String> {
        let dir = dir.into();
        std::fs::create_dir_all(dir.join("units"))
            .map_err(|e| format!("{}: {e}", dir.display()))?;
        let manifest = std::fs::read_to_string(dir.join("manifest.json"))
            .ok()
            .and_then(|s| serde_json::from_str::<Manifest>(&s).ok())
            .filter(|m| m.version == FORMAT_VERSION);
        Ok(Self {
            dir,
            manifest: Mutex::new(manifest),
        })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The manifest of the last build (None before one).
    pub fn manifest(&self) -> Option<Manifest> {
        self.manifest.lock().expect("manifest").clone()
    }

    fn path(&self, drive: Option<&LibraryCapture>, amp: &LibraryCapture) -> PathBuf {
        let identity = match drive {
            Some(d) => format!("pair|{}|{}", canonical(&d.path), canonical(&amp.path)),
            None => format!("amp|{}", canonical(&amp.path)),
        };
        self.dir
            .join("units")
            .join(format!("{:016x}.tmpc", fnv(identity.bytes())))
    }

    fn key(manifest: &Manifest, drive: Option<&LibraryCapture>, amp: &LibraryCapture) -> String {
        let mut key = manifest.base_key();
        if let Some(d) = drive {
            key.push_str(&format!("|drive {}", stamp(&d.path)));
        }
        key.push_str(&format!("|amp {}", stamp(&amp.path)));
        key
    }

    /// The cached renders of `amp` alone, or behind `drive`; None when
    /// missing or stale.
    pub fn unit(&self, drive: Option<&LibraryCapture>, amp: &LibraryCapture) -> Option<Unit> {
        let manifest = self.manifest()?;
        let bytes = std::fs::read(self.path(drive, amp)).ok()?;
        let unit = Unit::decode(&bytes).ok()?;
        (unit.key == Self::key(&manifest, drive, amp)).then_some(unit)
    }

    /// Whether the unit's file is there and fresh (reads only its key).
    fn fresh(
        &self,
        manifest: &Manifest,
        drive: Option<&LibraryCapture>,
        amp: &LibraryCapture,
    ) -> bool {
        let Ok(mut file) = std::fs::File::open(self.path(drive, amp)) else {
            return false;
        };
        let mut head = vec![0u8; 12];
        if file.read_exact(&mut head).is_err() {
            return false;
        }
        let n = u32::from_le_bytes(head[8..12].try_into().expect("4 bytes")) as usize;
        let mut rest = vec![0u8; n];
        if n > 1 << 20 || file.read_exact(&mut rest).is_err() {
            return false;
        }
        head.extend(rest);
        Unit::read_key(&head).is_some_and(|k| k == Self::key(manifest, drive, amp))
    }

    fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
        static SERIAL: AtomicUsize = AtomicUsize::new(0);
        let tmp = path.with_extension(format!(
            "tmp{}-{}",
            std::process::id(),
            SERIAL.fetch_add(1, Ordering::Relaxed)
        ));
        let mut file =
            std::fs::File::create(&tmp).map_err(|e| format!("{}: {e}", tmp.display()))?;
        file.write_all(bytes)
            .and_then(|()| file.sync_all())
            .map_err(|e| format!("{}: {e}", tmp.display()))?;
        std::fs::rename(&tmp, path).map_err(|e| format!("{}: {e}", path.display()))
    }

    /// Total size of the cache's files (bytes).
    pub fn bytes(&self) -> u64 {
        let size = |p: PathBuf| std::fs::metadata(p).map_or(0, |m| m.len());
        size(self.dir.join("manifest.json"))
            + std::fs::read_dir(self.dir.join("units"))
                .map(|d| d.flatten().map(|e| size(e.path())).sum())
                .unwrap_or(0)
    }

    /// Renders whatever `library` needs that is missing or stale: every
    /// amp alone, and (with [`BuildOptions::drives`]) every drive → amp
    /// pair. Finished units stay written if cancelled ("cancelled").
    pub fn build(
        &self,
        library: &Library,
        options: &BuildOptions,
        progress: &(dyn Fn(&BuildProgress) + Sync),
        cancel: &AtomicBool,
    ) -> Result<BuildReport, String> {
        let started = Instant::now();
        let audio = crate::audio_file::AudioFile::load(&options.di)?;
        let mut di = audio.mono();
        if audio.sample_rate != RATE {
            di = crate::audio_file::resample(&di, 1, audio.sample_rate, RATE)?;
        }
        let state = render_state(&options.settings);
        let di_dynamics = dynamics(&di, &envelope(&di));
        let manifest = Manifest {
            version: FORMAT_VERSION,
            di: options.di.to_string_lossy().into_owned(),
            di_hash: format!("{:016x}", fnv(di.iter().flat_map(|s| s.to_le_bytes()))),
            di_seconds: di.len() as f32 / RATE as f32,
            di_level_db: playing_level_db(&di),
            di_dynamics: [
                di_dynamics.crest_db,
                di_dynamics.percentiles_db[0],
                di_dynamics.percentiles_db[1],
                di_dynamics.percentiles_db[2],
                optional(di_dynamics.attack_ms),
                optional(di_dynamics.sustain_db_per_s),
            ],
            settings: options.settings.clone(),
            render_state: format!(
                "{:016x}",
                fnv(serde_json::to_string(&state).unwrap_or_default().bytes())
            ),
        };
        if self.manifest().as_ref() != Some(&manifest) {
            Self::write_atomic(
                &self.dir.join("manifest.json"),
                serde_json::to_string_pretty(&manifest)
                    .map_err(|e| e.to_string())?
                    .as_bytes(),
            )?;
            *self.manifest.lock().expect("manifest") = Some(manifest.clone());
        }
        let caps = &library.captures;
        let mut units: Vec<UnitId> = library.amps().into_iter().map(|a| (None, a)).collect();
        if options.drives {
            for d in library.drives() {
                units.extend(library.amps().into_iter().map(|a| (Some(d), a)));
            }
        }
        let total = units.len();
        let missing: Vec<UnitId> = units
            .iter()
            .copied()
            .filter(|&(d, a)| !self.fresh(&manifest, d.map(|d| &caps[d]), &caps[a]))
            .collect();
        let fresh = total - missing.len();
        let done = AtomicUsize::new(fresh);
        let rendered = AtomicUsize::new(0);
        let renders = AtomicUsize::new(0);
        progress(&BuildProgress {
            done: fresh,
            total,
            rendered: 0,
        });
        let settings = &options.settings;
        // Each drive's output at each level, once (shared by its pairs).
        let mut drives: Vec<usize> = missing.iter().filter_map(|u| u.0).collect();
        drives.sort_unstable();
        drives.dedup();
        let pedal_jobs: Vec<(usize, f32)> = drives
            .iter()
            .flat_map(|&d| settings.drive_levels_db.iter().map(move |&l| (d, l)))
            .collect();
        let views = parallel(options.threads, pedal_jobs.len(), cancel, |j| {
            let (d, level) = pedal_jobs[j];
            let mut s = state.clone();
            s.pre_model = Some(caps[d].path.clone());
            s.input_trim_db = level;
            renders.fetch_add(1, Ordering::Relaxed);
            crate::convolution::offline(|| tone_lab::record(&s, &di)).map(|(v, _)| v.pedal)
        })
        .ok_or("cancelled")?;
        let mut pedal: std::collections::HashMap<(usize, u32), View> =
            std::collections::HashMap::new();
        for ((d, level), view) in pedal_jobs.iter().zip(views) {
            pedal.insert((*d, level.to_bits()), view?);
        }
        let failures: Mutex<Vec<String>> = Mutex::new(Vec::new());
        let job = |u: usize| {
            let (d, a) = missing[u];
            let result = (|| -> Result<(), String> {
                let mut list: Vec<(f32, f32)> = Vec::new();
                match d {
                    None => list.extend(settings.amp_levels_db.iter().map(|&l| (l, 1.0))),
                    Some(_) => {
                        for &l in &settings.drive_levels_db {
                            list.extend(settings.drive_mixes.iter().map(|&m| (l, m)));
                        }
                    }
                }
                let mut out = Vec::with_capacity(list.len());
                for (level, mix) in list {
                    if cancel.load(Ordering::Relaxed) {
                        return Err("cancelled".into());
                    }
                    let mut s = state.clone();
                    s.model = Some(caps[a].path.clone());
                    s.input_trim_db = level;
                    let view = d.map(|d| {
                        s.pre_model = Some(caps[d].path.clone());
                        s.pedal_mix = mix;
                        &pedal[&(d, level.to_bits())]
                    });
                    let (views, _) =
                        crate::convolution::offline(|| tone_lab::record_after(&s, view, &di))?;
                    renders.fetch_add(1, Ordering::Relaxed);
                    out.push(CachedRender::new(level, mix, &views.amp.data));
                }
                let unit = Unit {
                    key: Self::key(&manifest, d.map(|d| &caps[d]), &caps[a]),
                    renders: out,
                };
                Self::write_atomic(&self.path(d.map(|d| &caps[d]), &caps[a]), &unit.encode())
            })();
            match result {
                Ok(()) => {
                    rendered.fetch_add(1, Ordering::Relaxed);
                }
                Err(e) if e == "cancelled" => {}
                Err(e) => failures.lock().expect("failures").push(format!(
                    "{}{}: {e}",
                    d.map(|d| format!("{} > ", caps[d].name))
                        .unwrap_or_default(),
                    caps[a].name
                )),
            }
            let n = done.fetch_add(1, Ordering::Relaxed) + 1;
            progress(&BuildProgress {
                done: n,
                total,
                rendered: rendered.load(Ordering::Relaxed),
            });
        };
        let finished = parallel(options.threads, missing.len(), cancel, job);
        if finished.is_none() {
            return Err("cancelled".into());
        }
        let failures = failures.into_inner().expect("failures");
        if !failures.is_empty() {
            return Err(format!(
                "{} units failed, first: {}",
                failures.len(),
                failures[0]
            ));
        }
        Ok(BuildReport {
            units: total,
            rendered: rendered.load(Ordering::Relaxed),
            fresh,
            renders: renders.load(Ordering::Relaxed),
            seconds: started.elapsed().as_secs_f64(),
            bytes: self.bytes(),
        })
    }
}

// ------------------------------------------------------------------ screen

/// The changes a rig makes to its input's dynamics (output minus input):
/// crest factor, the envelope's 10/50/90th percentiles, attack time (log2
/// ratio) and sustain slope. Comparable between performances, where the
/// dynamics themselves are not.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct DynamicsChange {
    pub crest_db: f32,
    pub percentiles_db: [f32; 3],
    pub attack_log2: Option<f32>,
    pub sustain_db_per_s: Option<f32>,
}

impl DynamicsChange {
    pub fn of(output: &Dynamics, input: &Dynamics) -> Self {
        Self {
            crest_db: output.crest_db - input.crest_db,
            percentiles_db: std::array::from_fn(|i| {
                output.percentiles_db[i] - input.percentiles_db[i]
            }),
            attack_log2: output
                .attack_ms
                .zip(input.attack_ms)
                .map(|(o, i)| ((o + 2.0) / (i + 2.0)).log2()),
            sustain_db_per_s: output
                .sustain_db_per_s
                .zip(input.sustain_db_per_s)
                .map(|(o, i)| o - i),
        }
    }

    fn mean(changes: &[Self]) -> Self {
        let n = changes.len().max(1) as f32;
        let some = |f: fn(&Self) -> Option<f32>| {
            let v: Vec<f32> = changes.iter().filter_map(f).collect();
            (!v.is_empty()).then(|| v.iter().sum::<f32>() / v.len() as f32)
        };
        Self {
            crest_db: changes.iter().map(|c| c.crest_db).sum::<f32>() / n,
            percentiles_db: std::array::from_fn(|i| {
                changes.iter().map(|c| c.percentiles_db[i]).sum::<f32>() / n
            }),
            attack_log2: some(|c| c.attack_log2),
            sustain_db_per_s: some(|c| c.sustain_db_per_s),
        }
    }

    /// The difference of the crest factor changes plus the mean of the
    /// envelope's median and 90th percentile changes (dB). The 10th
    /// percentile, the attack and the sustain are left out: on the dev
    /// takes a target's reverb and delay, which the dry cache cannot have,
    /// moved them more than the choice of amp did.
    pub fn distance(&self, other: &Self) -> f64 {
        let crest = f64::from((self.crest_db - other.crest_db).abs());
        let levels = (1..3)
            .map(|i| f64::from((self.percentiles_db[i] - other.percentiles_db[i]).abs()))
            .sum::<f64>()
            / 2.0;
        crest + levels
    }
}

/// The target as the cache screen sees it: its snippets' frames pooled,
/// their long-term spectrum and profile, the change in dynamics from the
/// search's DI to the target, and the trim offset that puts the search's
/// DI at the cache DI's playing level.
#[derive(Clone, Debug)]
pub struct TargetView {
    pub long_term: Vec<f32>,
    pub profile: Profile,
    pub dynamics: DynamicsChange,
    /// Trim on the search's DI = the cache's level + this (dB).
    pub level_offset_db: f32,
}

impl TargetView {
    /// `target` and `di` are the snippets' audio (the same notes, perhaps
    /// another performance); `manifest` the cache's.
    pub fn new(target: &[Vec<f32>], di: &[Vec<f32>], manifest: &Manifest) -> Self {
        let mut frames = Frames::default();
        for t in target {
            frames.extend(&Frames::analyze(t));
        }
        let changes: Vec<DynamicsChange> = target
            .iter()
            .zip(di)
            .map(|(t, d)| {
                DynamicsChange::of(&dynamics(t, &envelope(t)), &dynamics(d, &envelope(d)))
            })
            .collect();
        let pooled: Vec<f32> = di.iter().flatten().copied().collect();
        Self {
            long_term: frames.long_term(),
            profile: frames.profile(),
            dynamics: DynamicsChange::mean(&changes),
            level_offset_db: manifest.di_level_db - playing_level_db(&pooled),
        }
    }
}

fn centred(v: &[f32]) -> Vec<f32> {
    let m = v.iter().sum::<f32>() / v.len().max(1) as f32;
    v.iter().map(|x| x - m).collect()
}

fn mean_abs(a: &[f32], b: &[f32]) -> f64 {
    let n = a.len().min(b.len()).max(1);
    a.iter()
        .zip(b)
        .map(|(x, y)| f64::from((x - y).abs()))
        .sum::<f64>()
        / n as f64
}

/// Weights of the cache screen's parts ([`EntryScore`] order): the
/// long-term spectrum left after EQ matching, richness and flatness
/// against level, the dynamics change, and the raw spectrum with the best
/// library cab after a smooth trend ("loosely", as stage 2).
pub const CACHE_WEIGHTS: [f64; 5] = [2.0, 0.25, 0.25, 0.1, 0.25];

/// Mean absolute difference of `a` and `b` after the best quadratic trend
/// (over the band index) is taken out: what a cab leaves that a tone stack
/// and a broad EQ could not fix.
fn detrended(a: &[f32], b: &[f32]) -> f64 {
    let d: Vec<f64> = a.iter().zip(b).map(|(x, y)| f64::from(x - y)).collect();
    let n = d.len();
    if n < 4 {
        return mean_abs(a, b);
    }
    // Least squares on 1, t, t² with t in [-1, 1] (normal equations).
    let t = |i: usize| 2.0 * i as f64 / (n - 1) as f64 - 1.0;
    let mut m = [[0.0f64; 3]; 3];
    let mut v = [0.0f64; 3];
    for (i, y) in d.iter().enumerate() {
        let basis = [1.0, t(i), t(i) * t(i)];
        for r in 0..3 {
            v[r] += basis[r] * y;
            for c in 0..3 {
                m[r][c] += basis[r] * basis[c];
            }
        }
    }
    // Gaussian elimination (the matrix is well conditioned here).
    for col in 0..3 {
        for row in col + 1..3 {
            let f = m[row][col] / m[col][col];
            let pivot = m[col];
            for (a, p) in m[row][col..].iter_mut().zip(&pivot[col..]) {
                *a -= f * p;
            }
            v[row] -= f * v[col];
        }
    }
    let mut c = [0.0f64; 3];
    for row in (0..3).rev() {
        let rest: f64 = (row + 1..3).map(|k| m[row][k] * c[k]).sum();
        c[row] = (v[row] - rest) / m[row][row];
    }
    d.iter()
        .enumerate()
        .map(|(i, y)| (y - c[0] - c[1] * t(i) - c[2] * t(i) * t(i)).abs())
        .sum::<f64>()
        / n as f64
}

/// A cached render against the target.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct EntryScore {
    /// Weighted sum of the parts (without any prior).
    pub cost: f64,
    /// Spectrum after EQ matching, richness, flatness, dynamics, raw
    /// spectrum with the best cab.
    pub parts: [f64; 5],
    /// That best cab (index into the responses given; None = `neutral`).
    pub cab: Option<usize>,
}

/// A cached render's features through `cab` (analytic), its long-term
/// spectrum EQ-matched to `target` first (a gain per band: the difference,
/// smoothed over three bands, within ±24 dB, as stage 2's renders are).
/// Returns the matched profile and the spectrum left over.
pub fn matched(frames: &Frames, cab: &BandResponse, target: &[f32]) -> (Profile, f64, Vec<f32>) {
    let through = frames.filtered(cab);
    let own = spectrum(&through.long_term());
    let target = spectrum(target);
    let raw: Vec<f32> = target.iter().zip(&own).map(|(t, o)| t - o).collect();
    let n = raw.len();
    let gains: Vec<f32> = (0..n)
        .map(|i| {
            let a = raw[i.saturating_sub(1)];
            let c = raw[(i + 1).min(n - 1)];
            (0.25 * a + 0.5 * raw[i] + 0.25 * c).clamp(-24.0, 24.0)
        })
        .collect();
    let after: Vec<f32> = own.iter().zip(&gains).map(|(o, g)| o + g).collect();
    let residual = mean_abs(&centred(&after), &target);
    // Outside the compared bands, the nearest band's gain.
    let range = spectrum_bands();
    let all: Vec<f32> = (0..band_count())
        .map(|b| gains[b.clamp(range.start, range.end - 1) - range.start])
        .collect();
    let profile = through.filtered(&BandResponse::gains(&all)).profile();
    (profile, residual, own)
}

/// Scores one cached render against the target: through `neutral` (the
/// stage 2 cab, or flat for captures with a cab) for the EQ-matched parts,
/// and the raw spectrum with the best of `cabs` (or `neutral` alone if
/// `cabs` is empty).
pub fn score_entry(
    target: &TargetView,
    render: &CachedRender,
    cache_di: &Dynamics,
    neutral: &BandResponse,
    cabs: &[BandResponse],
) -> EntryScore {
    let frames = render.frames();
    let (profile, residual, own) = matched(&frames, neutral, &target.long_term);
    let target_lt = spectrum(&target.long_term);
    let bare = frames.long_term();
    let raw_with = |r: &BandResponse| {
        let curve: Vec<f32> = bare.iter().zip(&r.sum_db).map(|(a, b)| a + b).collect();
        detrended(&spectrum(&curve), &target_lt)
    };
    let (mut raw, mut cab) = (detrended(&own, &target_lt), None);
    for (c, r) in cabs.iter().enumerate() {
        let d = raw_with(r);
        if d < raw {
            raw = d;
            cab = Some(c);
        }
    }
    let change = DynamicsChange::of(&render.dynamics, cache_di);
    let parts = [
        residual,
        profile_distance(&target.profile.richness, &profile.richness),
        profile_distance(&target.profile.flatness, &profile.flatness),
        target.dynamics.distance(&change),
        raw,
    ];
    EntryScore {
        cost: parts.iter().zip(CACHE_WEIGHTS).map(|(p, w)| p * w).sum(),
        parts,
        cab,
    }
}

/// A capture's description for grouping near-identical captures into
/// families without the target: per cached level, its long-term spectrum
/// and profile through the neutral cab, and its dynamics change.
#[derive(Clone, Debug)]
pub struct Signature {
    pub levels: Vec<(f32, Vec<f32>, Profile, DynamicsChange)>,
}

impl Signature {
    pub fn of(unit: &Unit, cache_di: &Dynamics, neutral: &BandResponse) -> Self {
        Self {
            levels: unit
                .renders
                .iter()
                .map(|r| {
                    let f = r.frames().filtered(neutral);
                    (
                        r.level_db,
                        spectrum(&f.long_term()),
                        f.profile(),
                        DynamicsChange::of(&r.dynamics, cache_di),
                    )
                })
                .collect(),
        }
    }

    /// Mean over the levels both have of the weighted distance (the
    /// spectrum raw, as two captures' renders differ in it first).
    pub fn distance(&self, other: &Self) -> f64 {
        let mut sum = 0.0;
        let mut n = 0usize;
        for (level, lt, profile, change) in &self.levels {
            let Some((_, lt2, p2, c2)) = other.levels.iter().find(|o| o.0 == *level) else {
                continue;
            };
            sum += CACHE_WEIGHTS[0] * mean_abs(lt, lt2)
                + CACHE_WEIGHTS[1] * profile_distance(&profile.richness, &p2.richness)
                + CACHE_WEIGHTS[2] * profile_distance(&profile.flatness, &p2.flatness)
                + CACHE_WEIGHTS[3] * change.distance(c2);
            n += 1;
        }
        if n == 0 {
            f64::INFINITY
        } else {
            sum / n as f64
        }
    }
}

/// A loaded unit: (drive, amp) as library indices, and the unit.
pub type Loaded = (Option<usize>, usize, Arc<Unit>);

/// Loads every unit `library` has in the cache, in parallel: `(drive,
/// amp)` with its unit, missing and stale ones left out.
pub fn load_all(
    cache: &PrerenderCache,
    library: &Library,
    drives: bool,
    threads: usize,
    cancel: &AtomicBool,
) -> Option<Vec<Loaded>> {
    let mut ids: Vec<UnitId> = library.amps().into_iter().map(|a| (None, a)).collect();
    if drives {
        for d in library.drives() {
            ids.extend(library.amps().into_iter().map(|a| (Some(d), a)));
        }
    }
    let caps = &library.captures;
    let units = parallel(threads, ids.len(), cancel, |i| {
        let (d, a) = ids[i];
        cache.unit(d.map(|d| &caps[d]), &caps[a])
    })?;
    Some(
        ids.into_iter()
            .zip(units)
            .filter_map(|((d, a), u)| u.map(|u| (d, a, Arc::new(u))))
            .collect(),
    )
}

/// A cab's band response, measured as the search measures cabs (an
/// impulse through the cab alone over `neutral`); None = no cab.
pub fn cab_band_response(neutral: &EngineState, cab: Option<&str>) -> Result<BandResponse, String> {
    match cab {
        Some(c) => Ok(BandResponse::from_power(&cab_response_with(
            neutral, c, 0.0, 0.0,
        )?)),
        None => Ok(BandResponse::flat()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tone_match::search::render;

    fn root() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../data")
    }

    fn guitarjam(seconds: f32) -> Option<Vec<f32>> {
        let path = root().join("test-audio/guitarjam-184.wav");
        let audio = crate::audio_file::AudioFile::load(&path).ok()?;
        let mut di = crate::audio_file::resample(&audio.mono(), 1, audio.sample_rate, RATE).ok()?;
        di.truncate((seconds * RATE as f32) as usize);
        Some(di)
    }

    #[test]
    fn bands_partition_the_bins() {
        let edges = band_edges();
        assert!(edges.windows(2).all(|w| w[0] < w[1]));
        for hz in FORCED_EDGES_HZ {
            assert!(edges.contains(&bin(hz)), "{hz} Hz is an edge");
        }
        assert!((35..60).contains(&band_count()), "{} bands", band_count());
    }

    #[test]
    fn units_round_trip_and_quantize_to_half_a_db() {
        let x: Vec<f32> = (0..FRAME * 6)
            .map(|i| {
                let t = i as f32 / RATE as f32;
                0.3 * (std::f32::consts::TAU * 220.0 * t).sin() * (-t * 3.0).exp()
                    + 0.01 * ((i * 7919 % 1000) as f32 / 1000.0 - 0.5)
            })
            .collect();
        let render = CachedRender::new(-6.0, 0.3, &x);
        let unit = Unit {
            key: "k".into(),
            renders: vec![render.clone()],
        };
        let back = Unit::decode(&unit.encode()).unwrap();
        assert_eq!(back, unit);
        let exact = Frames::analyze(&x);
        let stored = render.frames();
        let top = render.reference_db;
        for (a, b) in exact.sum_db.iter().zip(&stored.sum_db) {
            if *a > top - 120.0 {
                assert!((a - b).abs() <= STEP_DB / 2.0 + 1e-4, "{a} vs {b}");
            }
        }
    }

    /// The analytic cab against a real render through it: the capture's
    /// output analysed and filtered by the cab's band response, against the
    /// render with the cab analysed directly. Skips without the local
    /// captures (`--nocapture` shows the numbers).
    #[test]
    fn the_analytic_cab_matches_a_render() {
        let amps = [
            root().join("models/ENGL-SAVAGE-RED-RHYTHM-2-383696.nam"),
            root().join("models/Roland-JC120_CLEAN-758596.nam"),
        ];
        let cabs = [
            root().join("irs/Mesa_OS_4x12_57_m160-81565.wav"),
            root().join("irs/Megabite-669726.wav"),
            root().join("irs/1970-Bassman-Cabinet-CTS---SM57-Upper---Cone-352845.wav"),
        ];
        let Some(di) = guitarjam(6.0) else { return };
        if !amps[0].exists() || !cabs.iter().all(|c| c.exists()) {
            return;
        }
        let settings = Settings::default();
        let mut worst = [0.0f64; 4];
        for amp in amps.iter().filter(|a| a.exists()) {
            let mut s = render_state(&settings);
            s.model = Some(amp.to_string_lossy().into_owned());
            let (views, _) = crate::convolution::offline(|| tone_lab::record(&s, &di)).unwrap();
            let bare = Frames::analyze(&views.amp.data);
            for cab in &cabs {
                let c = cab.to_string_lossy().into_owned();
                let mut with = s.clone();
                with.cabinet_enabled = true;
                with.cabinet_ir = Some(c.clone());
                with.render_quality_profile = 3;
                let output = super::super::downmix(&render(&with, &di).unwrap());
                let real = Frames::analyze(&output);
                // Measured at the render's IR length, as the search does.
                let mut long = s.clone();
                long.render_quality_profile = 3;
                let response = cab_band_response(&long, Some(&c)).unwrap();
                let estimate = bare.filtered(&response);
                let lt = mean_abs(
                    &spectrum(&real.long_term()),
                    &spectrum(&estimate.long_term()),
                );
                // Frame by frame, where the frame is within 40 dB of the
                // loudest (quieter frames do not reach the profile).
                let bands = band_count();
                let levels = |f: &Frames, i: usize| {
                    10.0 * (0..bands)
                        .map(|b| 10f64.powf(f64::from(f.sum_db[i * bands + b]) / 10.0))
                        .sum::<f64>()
                        .log10()
                };
                let peak = (0..real.count)
                    .map(|i| levels(&real, i))
                    .fold(-300.0, f64::max);
                let loud: Vec<usize> = (0..real.count.min(estimate.count))
                    .filter(|&i| levels(&real, i) > peak - 40.0)
                    .collect();
                // Over the compared bands; the overall gain is not part of
                // the comparison.
                let range = spectrum_bands();
                let gain = (f64::from(real.long_term()[range.clone()].iter().sum::<f32>())
                    - f64::from(estimate.long_term()[range.clone()].iter().sum::<f32>()))
                    / range.len() as f64;
                let frame_error = loud
                    .iter()
                    .flat_map(|&i| range.clone().map(move |b| i * bands + b))
                    .map(|k| (f64::from(real.sum_db[k] - estimate.sum_db[k]) - gain).abs())
                    .sum::<f64>()
                    / (loud.len() * range.len()).max(1) as f64;
                let (p, q) = (real.profile(), estimate.profile());
                let rich = profile_distance(&p.richness, &q.richness);
                let flat = profile_distance(&p.flatness, &q.flatness);
                eprintln!(
                    "{} through {}: long-term {lt:.2} dB, per frame {frame_error:.2} dB, richness {rich:.2} dB, flatness {flat:.2} dB",
                    amp.file_stem().unwrap().to_string_lossy(),
                    cab.file_stem().unwrap().to_string_lossy()
                );
                for (w, v) in worst.iter_mut().zip([lt, frame_error, rich, flat]) {
                    *w = w.max(v);
                }
            }
        }
        eprintln!("worst: {worst:.2?}");
        // Measured: long-term 0.3 dB (high gain) to 0.7 dB (clean, whose
        // sparse harmonics are not flat within a band), per frame 1.0 to
        // 1.4 dB, richness 0.5 to 0.85 dB, flatness 0.4 to 0.7 dB.
        assert!(worst[0] < 0.8, "long-term spectrum {:.2} dB", worst[0]);
        assert!(worst[1] < 1.6, "per frame {:.2} dB", worst[1]);
        assert!(worst[2] < 1.0, "richness {:.2} dB", worst[2]);
        assert!(worst[3] < 1.0, "flatness {:.2} dB", worst[3]);
    }

    fn tiny_library(dir: &Path) -> Option<Library> {
        let models = root().join("models");
        let pick = [
            "ENGL-SAVAGE-RED-RHYTHM-2-383696.nam",
            "IBANEZ-TUBESCREAMER-808-BOOST-773720.nam",
        ];
        let mut lib = Library::default();
        for p in pick {
            let src = models.join(p);
            if !src.exists() {
                return None;
            }
            let dst = dir.join(p);
            std::fs::copy(&src, &dst).ok()?;
            let json = models.join(format!("{p}.json"));
            if json.exists() {
                std::fs::copy(&json, dir.join(format!("{p}.json"))).ok()?;
            }
            lib.captures.push(Library::capture(&dst.to_string_lossy()));
        }
        Some(lib)
    }

    fn scratch(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("tonematch-prerender-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// Keys: a fresh cache is reused, a touched capture is rebuilt alone,
    /// a new capture renders only its own units; and the stored features
    /// are those of a fresh render. Skips without the local captures.
    #[test]
    fn the_build_is_incremental_and_keys_invalidate() {
        let dir = scratch("build");
        std::fs::create_dir_all(dir.join("models")).unwrap();
        let Some(mut lib) = tiny_library(&dir.join("models")) else {
            let _ = std::fs::remove_dir_all(&dir);
            return;
        };
        let di = root().join("test-audio/guitarjam-184.wav");
        let cache = PrerenderCache::open(dir.join("cache")).unwrap();
        let mut options = BuildOptions::new(&di);
        options.settings = Settings {
            amp_levels_db: vec![0.0],
            drive_levels_db: vec![0.0],
            drive_mixes: vec![1.0],
            nam_quality: 0,
        };
        options.threads = 2;
        let never = AtomicBool::new(false);
        let first = cache.build(&lib, &options, &|_| {}, &never).unwrap();
        // One amp, one drive: the amp alone and the pair.
        assert_eq!((first.units, first.rendered, first.fresh), (2, 2, 0));
        let again = cache.build(&lib, &options, &|_| {}, &never).unwrap();
        assert_eq!((again.rendered, again.fresh), (0, 2));
        // The stored features are a fresh render's.
        let amp = &lib.captures[0];
        let unit = cache.unit(None, amp).unwrap();
        let audio = crate::audio_file::AudioFile::load(&di).unwrap();
        let input = crate::audio_file::resample(&audio.mono(), 1, audio.sample_rate, RATE).unwrap();
        let mut s = render_state(&options.settings);
        s.model = Some(amp.path.clone());
        let (views, _) = crate::convolution::offline(|| tone_lab::record(&s, &input)).unwrap();
        let fresh = Frames::analyze(&views.amp.data);
        let stored = unit.renders[0].frames();
        let top = unit.renders[0].reference_db;
        assert_eq!(fresh.count, stored.count);
        let worst = fresh
            .sum_db
            .iter()
            .zip(&stored.sum_db)
            .filter(|(a, _)| **a > top - 100.0)
            .fold(0.0f32, |w, (a, b)| w.max((a - b).abs()));
        assert!(
            worst <= STEP_DB / 2.0 + 1e-3,
            "stored frames off by {worst} dB"
        );
        let p = fresh.profile();
        let q = stored.profile();
        assert!(profile_distance(&p.richness, &q.richness) < 0.1);
        // Touch the amp: its units are stale, the rest stay.
        std::thread::sleep(std::time::Duration::from_millis(20));
        let bytes = std::fs::read(&amp.path).unwrap();
        std::fs::write(&amp.path, &bytes).unwrap();
        assert!(cache.unit(None, amp).is_none(), "touched capture is stale");
        let touched = cache.build(&lib, &options, &|_| {}, &never).unwrap();
        assert_eq!((touched.rendered, touched.fresh), (2, 0));
        // A new amp renders only its own two units.
        let src = root().join("models/Roland-JC120_CLEAN-758596.nam");
        if src.exists() {
            let dst = dir.join("models").join("jcm.nam");
            std::fs::copy(&src, &dst).unwrap();
            lib.captures.push(Library::capture(&dst.to_string_lossy()));
            let added = cache.build(&lib, &options, &|_| {}, &never).unwrap();
            assert_eq!((added.units, added.rendered, added.fresh), (4, 2, 2));
        }
        // Other settings: everything is stale.
        options.settings.amp_levels_db = vec![0.0, 6.0];
        let changed = cache.build(&lib, &options, &|_| {}, &never).unwrap();
        assert_eq!(changed.fresh, 0);
        assert_eq!(cache.unit(None, &lib.captures[0]).unwrap().renders.len(), 2);
        // A cancelled build keeps nothing half-written.
        let stop = AtomicBool::new(true);
        options.settings.amp_levels_db = vec![-3.0];
        assert!(cache.build(&lib, &options, &|_| {}, &stop).is_err());
        assert!(
            std::fs::read_dir(cache.dir().join("units"))
                .unwrap()
                .flatten()
                .all(|e| e.path().extension().is_some_and(|x| x == "tmpc"))
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
