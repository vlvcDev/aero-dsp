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
//! 2. **Captures**: every amp capture at two input levels, lite size, with a
//!    neutral cab, each snippet's first [`SearchOptions::screen_seconds`]. The
//!    render is EQ-matched to the target before scoring, so the score asks
//!    "how close can this capture get once cab and EQ are fitted?"
//!    (distortion, flatness, dynamics, fine spectrum), plus a little of the
//!    raw spectrum. Near-identical captures are grouped into **families**
//!    ([`cluster`], on these renders). The best families' best members are
//!    screened with the front of the rig (other levels, TIGHT, a compressor),
//!    drive captures go in front of the best (full or blended) and are kept
//!    when they clearly beat the amp alone, and every member of the best
//!    families is tried at its family's best settings. One capture per
//!    family is kept.
//! 3. **Cab + EQ**: each kept capture is recorded once (Tone Lab's capture
//!    views). For every cab, the tone stack, cab cuts and amp EQ are fitted on
//!    the stored capture output's spectrum (all linear), and the best cabs are
//!    rendered exactly from the view.
//! 4. **Refine**: reverb and delay only on evidence ([`super::evidence`]);
//!    then, for the finalists, the settings before the capture (input trim,
//!    TIGHT, compressor threshold, ratio, attack and release, and the drive's
//!    gain, blend and level) **jointly**, by a pattern search on a lattice of
//!    cached screening renders, the best points verified by full recordings;
//!    then CMA-ES over the settings after the capture (tone stack, amp EQ,
//!    cab cuts, reverb, delay), every evaluation a replay of the stored
//!    output. Extreme trims and drive gains carry a cost ([`Pre::prior`]).
//! 5. **Choose**: the best few, each from a different family.
//!
//! Every render here uses the offline convolver layout
//! ([`crate::convolution::offline`]): the same audio to float rounding, at a
//! fraction of the cost for long cab IRs.

use super::{
    BANDS, Features, Mode, Parts, RATE, Score, Snippet, WEIGHTS_EXACT, WEIGHTS_REPLAYED,
    band_levels, bands, candidate_tail,
    cmaes::Cmaes,
    evidence::{EffectEvidence, TAIL_EXCESS_DB, effect_evidence},
    prerender::{self, BandResponse, PrerenderCache, Signature, TargetView},
    score_features, tail_distance,
};
use crate::{
    EngineState, capture_info,
    nam_eq::NamEqSettings,
    tone_lab::{self, Capture, Views},
};
use rustfft::{FftPlanner, num_complex::Complex32};
use serde::Serialize;
use std::collections::HashMap;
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

    pub(crate) fn amps(&self) -> Vec<usize> {
        (0..self.captures.len())
            .filter(|&i| !self.captures[i].drive)
            .collect()
    }

    pub(crate) fn drives(&self) -> Vec<usize> {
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
    /// Every drive is tried in front of this many of the best families'
    /// best members (0: no drives).
    pub drive_amps: usize,
    /// The best drive settings found there are also tried in front of the
    /// next this many families' best members.
    pub drive_spread: usize,
    /// A drive is kept when it beats its amp alone by this much (stage 2
    /// score), and by [`SearchOptions::drive_margin_share`] of it.
    pub drive_margin: f64,
    pub drive_margin_share: f64,
    /// Cabs rendered exactly per capture in stage 3, after the estimate.
    pub cabs_verified: usize,
    /// CMA-ES evaluations per candidate: every kept capture gets
    /// `refine_first` (0: none), the best [`SearchOptions::results`] then get
    /// the rest of `refine_evaluations`.
    pub refine_first: usize,
    pub refine_evaluations: usize,
    /// CMA-ES's starting step, as a share of each control's range.
    pub refine_sigma: f64,
    /// CMA-ES evaluates with the short (64 ms) cab IR, twice as fast; its
    /// best point is then rendered exactly.
    pub fast_refine: bool,
    /// Stage 2 tries the best member of this many of the best families again
    /// at its level ±4.5 dB, with TIGHT, and with a compressor.
    pub level_refine: usize,
    /// Two captures are in the same family when their stage 2 renders are
    /// within this share of the median distance between two captures (the
    /// score without its tail, after EQ matching, averaged over the levels;
    /// complete linkage). Relative, as the distances scale with the take.
    pub family_distance: f64,
    /// Rounds of the joint search of the settings before the capture (each
    /// round tries the best point's neighbours on the lattice).
    pub front_rounds: usize,
    /// The best points of that search verified by full recordings.
    pub front_verified: usize,
    /// Candidates returned, each from a different family.
    pub results: usize,
    /// Keep the base state's gate, DE-MUD and DEHISS (the player's cleanup
    /// for their own guitar); otherwise they are switched off.
    pub keep_cleanup: bool,
    pub seed: u64,
    /// The pre-render cache ([`prerender`]). With one, stage 2 shortlists
    /// from it (every amp alone and every drive → amp pair, the cab
    /// applied analytically) and renders only the shortlist; without, it
    /// screens by rendering as before.
    #[serde(skip)]
    pub prerender: Option<Arc<PrerenderCache>>,
    /// With the cache: the families whose best members are then rendered
    /// (their front of the rig and best drives), and how many of them are
    /// chosen by their best drive pair rather than their amp alone.
    pub cache_families: usize,
    pub cache_drive_families: usize,
    /// With the cache: each rendered family's best drive pairs (distinct
    /// drives) tried by real renders.
    pub cache_pairs: usize,
}

impl Default for SearchOptions {
    fn default() -> Self {
        Self {
            mode: Mode::Replayed,
            threads: 6,
            preroll_seconds: 1.0,
            screen_seconds: 1.5,
            screen_preroll_seconds: 0.25,
            screen_levels_db: vec![-6.0, 6.0],
            keep: 6,
            drive_amps: 2,
            drive_spread: 20,
            drive_margin: 0.3,
            drive_margin_share: 0.08,
            cabs_verified: 3,
            refine_first: 0,
            refine_evaluations: 200,
            refine_sigma: 0.04,
            fast_refine: true,
            level_refine: 20,
            family_distance: FAMILY_DISTANCE,
            front_rounds: 3,
            front_verified: 2,
            results: 3,
            keep_cleanup: true,
            seed: 0x70AE_3A7C,
            prerender: None,
            cache_families: 20,
            cache_drive_families: 8,
            cache_pairs: 2,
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

/// One stage 2 result: an amp capture at its best settings.
#[derive(Clone, Debug, Serialize)]
pub struct Screened {
    pub capture: String,
    pub drive: Option<String>,
    pub trim_db: f32,
    /// The settings before the amp in a line ("TIGHT 180 Hz, compressor
    /// ...", empty if none).
    pub front: String,
    /// Stage 2 score plus [`Pre::prior`].
    pub score: f64,
    /// Index into [`SearchReport::families`].
    pub family: usize,
}

/// A family of near-identical captures (stage 2).
#[derive(Clone, Debug, Serialize)]
pub struct Family {
    /// Capture names, best first.
    pub members: Vec<String>,
    /// Its best member's stage 2 score.
    pub score: f64,
    /// Kept for stage 3.
    pub shortlisted: bool,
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
    /// Index into [`SearchReport::families`].
    pub family: usize,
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

/// One amp's best cached render (stage 2 with the cache).
#[derive(Clone, Debug, Serialize)]
pub struct CacheRanked {
    pub capture: String,
    pub drive: Option<String>,
    /// On the search's DI.
    pub trim_db: f32,
    pub mix: f32,
    /// Cache screen cost plus [`Pre::prior`].
    pub cost: f64,
    /// [`prerender::EntryScore::parts`].
    pub parts: [f64; 5],
    /// Its amp alone (best level).
    pub alone_cost: f64,
    /// Index into [`SearchReport::families`].
    pub family: usize,
}

/// Stage 2's use of the pre-render cache.
#[derive(Clone, Debug, Serialize)]
pub struct CacheScreen {
    /// Units (amps alone, drive → amp pairs) found, and missing or stale.
    pub units: usize,
    pub missing: usize,
    /// Trim on the search's DI = the cache's level + this.
    pub level_offset_db: f32,
    /// Every amp at its best cached setting, best first.
    pub ranked: Vec<CacheRanked>,
    /// Families rendered after the cache screen (indices into
    /// [`SearchReport::families`]).
    pub rendered_families: Vec<usize>,
    /// Seconds: scoring the cache (loading included), then the real renders.
    pub cache_seconds: f64,
    pub render_seconds: f64,
}

#[derive(Clone, Debug, Serialize)]
pub struct SearchReport {
    /// Best first.
    pub candidates: Vec<Candidate>,
    pub tails: TailEstimate,
    /// The evidence for reverb and delay (the best rig rendered dry against
    /// the target); effects are only switched on with it.
    pub evidence: EffectEvidence,
    /// Stage 2, best first (each amp capture at its best settings).
    pub screened: Vec<Screened>,
    /// Stage 2's families, best first.
    pub families: Vec<Family>,
    /// Drive + amp pairs that beat the amp alone in stage 2.
    pub drives_kept: usize,
    /// Stage 2 from the pre-render cache, if one was given.
    pub cache: Option<CacheScreen>,
    /// Seconds per stage.
    pub seconds: Vec<(Stage, f64)>,
    pub total_seconds: f64,
    pub counts: Counts,
    /// The best exact score after each step of stages 3 and 4.
    pub trace: Vec<(String, f64)>,
}

// ---------------------------------------------------------------- internals

/// The compressor settings the search controls (its make-up, level and mix
/// stay the base state's).
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Compression {
    pub threshold_db: f32,
    pub ratio: f32,
    pub attack_ms: f32,
    pub release_ms: f32,
}

/// Settings before the captures: changing any of them needs a new recording.
#[derive(Clone, Debug, PartialEq)]
struct Pre {
    amp: usize,
    drive: Option<usize>,
    trim_db: f32,
    /// The drive pedal's gain, blend (1 = all pedal) and output level.
    drive_db: f32,
    drive_mix: f32,
    drive_level_db: f32,
    tight_hz: f32,
    compressor: Option<Compression>,
}

impl Pre {
    fn plain(amp: usize, trim_db: f32) -> Self {
        Self {
            amp,
            drive: None,
            trim_db,
            drive_db: 0.0,
            drive_mix: 1.0,
            drive_level_db: 0.0,
            tight_hz: 0.0,
            compressor: None,
        }
    }

    /// What extreme gains cost (added to the score wherever the search
    /// compares rigs; the reported scores stay exact): input trims beyond
    /// ±[`TRIM_FREE_DB`] and drive gains or levels beyond ±12 dB. A big trim
    /// can imitate compression or a drive; it now has to clearly help.
    fn prior(&self) -> f64 {
        let beyond = |value: f32, free: f32| f64::from((value.abs() - free).max(0.0));
        TRIM_COST_PER_DB * beyond(self.trim_db, TRIM_FREE_DB)
            + if self.drive.is_some() {
                TRIM_COST_PER_DB * (beyond(self.drive_db, 12.0) + beyond(self.drive_level_db, 12.0))
            } else {
                0.0
            }
    }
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

/// A candidate under refinement.
#[derive(Clone)]
struct Work {
    pre: Pre,
    post: Post,
    views: Arc<Views>,
    /// Power spectrum of the amp capture's output per snippet.
    spectra: Arc<Vec<Vec<f64>>>,
    score: Score,
    /// Its stage 2 family.
    family: usize,
}

impl Work {
    /// What the search minimizes: the exact score plus the prior.
    fn cost(&self) -> f64 {
        self.score.total + self.pre.prior()
    }
}

/// One amp capture's best stage 2 result.
#[derive(Clone)]
struct Entry {
    pre: Pre,
    cost: f64,
}

/// Stage 2's outcome.
struct Screening {
    /// Per amp (the order of `Library::amps`).
    entries: Vec<Entry>,
    /// Indices into `entries`, each family best member first, best family
    /// first.
    families: Vec<Vec<usize>>,
    /// Families kept (indices into `families`).
    shortlist: Vec<usize>,
    drives_kept: usize,
    /// Per entry, its cache screen cost (orders what was not rendered);
    /// empty without the cache.
    cache_cost: Vec<f64>,
    cache: Option<CacheScreen>,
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
    /// The target as the cache screen sees it (with a built cache).
    cache_target: Option<TargetView>,
}

const CANCELLED: &str = "cancelled";

/// Default [`SearchOptions::family_distance`]: on the dev takes, 0.2 of the
/// median groups the APP 5153 channels' near-identical settings and the ENGL
/// E530 variants, and nothing across different amps; 0.25 starts to.
pub const FAMILY_DISTANCE: f64 = 0.2;
/// Trims within ±this are free; beyond, each dB costs [`TRIM_COST_PER_DB`].
const TRIM_FREE_DB: f32 = 6.0;
const TRIM_COST_PER_DB: f64 = 0.03;
/// The compressor stage 2 tries (on the lattice of the joint search).
const SCREEN_COMPRESSION: Compression = Compression {
    threshold_db: -30.0,
    ratio: 6.0,
    attack_ms: 4.0,
    release_ms: 120.0,
};
/// What a drive pair costs in the cache screen: there are 38 times as many
/// pairs as amps alone, so without it a pair wins by chance (dev takes).
/// Near the stage 2 margin a drive has to beat its amp alone by.
const CACHE_DRIVE_COST: f64 = 0.5;
/// A blended drive's mix in stage 2.
const SCREEN_DRIVE_MIX: f32 = 0.3;
/// Drive settings spread to the next families in stage 2.
const SPREAD_DRIVES: usize = 3;
/// Default reverb and delay when the evidence shows one but the tails gave
/// no estimate: (decay s, mix), (feedback, mix).
const DEFAULT_REVERB: (f32, f32) = (2.0, 0.2);
const DEFAULT_DELAY: (f32, f32) = (0.3, 0.2);

/// Renders through the rig with the offline convolver layout.
pub(super) fn render(state: &EngineState, input: &[f32]) -> Result<Vec<[f32; 2]>, String> {
    crate::convolution::offline(|| tone_lab::render(state, Capture::Run, Capture::Run, input))
}

fn record(state: &EngineState, input: &[f32]) -> Result<(Views, Vec<[f32; 2]>), String> {
    crate::convolution::offline(|| tone_lab::record(state, input))
}

fn replay(state: &EngineState, views: &Views, input: &[f32]) -> Result<Vec<[f32; 2]>, String> {
    crate::convolution::offline(|| tone_lab::replay_with(state, views, input))
}

/// Complete-linkage clustering of `0..n`: groups in which every two members
/// are within `threshold` (`distance` must be symmetric; NaN counts as
/// infinitely far). Each group sorted, groups in order of their first member.
pub fn cluster(
    n: usize,
    distance: impl Fn(usize, usize) -> f64,
    threshold: f64,
) -> Vec<Vec<usize>> {
    let mut link: Vec<Vec<f64>> = (0..n)
        .map(|i| {
            (0..n)
                .map(|j| {
                    let d = if i == j {
                        0.0
                    } else {
                        distance(i.min(j), i.max(j))
                    };
                    if d.is_nan() { f64::INFINITY } else { d }
                })
                .collect()
        })
        .collect();
    let mut groups: Vec<Vec<usize>> = (0..n).map(|i| vec![i]).collect();
    let mut alive = vec![true; n];
    loop {
        let mut best: Option<(usize, usize, f64)> = None;
        for a in (0..n).filter(|&a| alive[a]) {
            for b in (a + 1..n).filter(|&b| alive[b]) {
                let d = link[a][b];
                if d <= threshold && best.is_none_or(|(_, _, e)| d < e) {
                    best = Some((a, b, d));
                }
            }
        }
        let Some((a, b, _)) = best else { break };
        let moved = std::mem::take(&mut groups[b]);
        groups[a].extend(moved);
        alive[b] = false;
        for c in (0..n).filter(|&c| alive[c] && c != a) {
            let d = link[a][c].max(link[b][c]);
            link[a][c] = d;
            link[c][a] = d;
        }
    }
    let mut out: Vec<Vec<usize>> = groups
        .into_iter()
        .zip(alive)
        .filter(|(_, alive)| *alive)
        .map(|(mut g, _)| {
            g.sort_unstable();
            g
        })
        .collect();
    out.sort_by_key(|g| g[0]);
    out
}

// ------------------------------------------------------------ the lattice

/// The lattice the joint search of the settings before the capture moves on.
/// Dimensions: 0 trim (1.5 dB steps), 1 TIGHT, 2 compressor ratio (0 = off),
/// 3 threshold (3 dB steps from −48), 4 attack, 5 release, 6 drive gain
/// (3 dB steps), 7 drive mix, 8 drive level (3 dB steps).
const LATTICE_TIGHT: [f32; 6] = [0.0, 100.0, 140.0, 180.0, 230.0, 280.0];
const LATTICE_RATIO: [f32; 9] = [1.0, 1.5, 2.0, 3.0, 4.5, 6.0, 9.0, 14.0, 20.0];
const LATTICE_ATTACK: [f32; 7] = [0.5, 1.0, 2.0, 4.0, 8.0, 16.0, 32.0];
const LATTICE_RELEASE: [f32; 5] = [40.0, 70.0, 120.0, 200.0, 350.0];
const LATTICE_MIX: [f32; 6] = [0.1, 0.2, 0.3, 0.5, 0.7, 1.0];
/// Inclusive index ranges per dimension.
const LATTICE_RANGE: [(i32, i32); 9] = [
    (-16, 16),
    (0, LATTICE_TIGHT.len() as i32 - 1),
    (0, LATTICE_RATIO.len() as i32 - 1),
    (0, 14),
    (0, LATTICE_ATTACK.len() as i32 - 1),
    (0, LATTICE_RELEASE.len() as i32 - 1),
    (-8, 8),
    (0, LATTICE_MIX.len() as i32 - 1),
    (-8, 8),
];
/// The compressor and drive dimensions' values when they are off.
const LATTICE_IDLE: [i32; 9] = [0, 0, 0, 6, 3, 2, 0, 5, 0];

fn nearest(table: &[f32], value: f32, log: bool) -> i32 {
    let key = |v: f32| if log { v.max(1e-3).ln() } else { v };
    (0..table.len())
        .min_by(|&a, &b| {
            (key(table[a]) - key(value))
                .abs()
                .total_cmp(&(key(table[b]) - key(value)).abs())
        })
        .unwrap_or(0) as i32
}

/// A point of the lattice for one amp (and drive).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct Point {
    amp: usize,
    drive: Option<usize>,
    x: [i32; 9],
}

impl Point {
    /// The nearest point to `pre`.
    fn snap(pre: &Pre) -> Self {
        let step = |v: f32, s: f32, d: usize| {
            ((v / s).round() as i32).clamp(LATTICE_RANGE[d].0, LATTICE_RANGE[d].1)
        };
        let mut x = LATTICE_IDLE;
        x[0] = step(pre.trim_db, 1.5, 0);
        x[1] = nearest(&LATTICE_TIGHT, pre.tight_hz, false);
        if let Some(c) = pre.compressor {
            x[2] = nearest(&LATTICE_RATIO[1..], c.ratio, true) + 1;
            x[3] = step(c.threshold_db + 48.0, 3.0, 3);
            x[4] = nearest(&LATTICE_ATTACK, c.attack_ms, true);
            x[5] = nearest(&LATTICE_RELEASE, c.release_ms, true);
        }
        if pre.drive.is_some() {
            x[6] = step(pre.drive_db, 3.0, 6);
            x[7] = nearest(&LATTICE_MIX, pre.drive_mix, false);
            x[8] = step(pre.drive_level_db, 3.0, 8);
        }
        Self {
            amp: pre.amp,
            drive: pre.drive,
            x,
        }
        .normalized()
    }

    /// Idle dimensions at their idle values, so equal rigs are equal points.
    fn normalized(mut self) -> Self {
        for (x, (low, high)) in self.x.iter_mut().zip(LATTICE_RANGE) {
            *x = (*x).clamp(low, high);
        }
        if self.x[2] == 0 {
            self.x[3..6].copy_from_slice(&LATTICE_IDLE[3..6]);
        }
        if self.drive.is_none() {
            self.x[6..9].copy_from_slice(&LATTICE_IDLE[6..9]);
        }
        self
    }

    fn pre(&self) -> Pre {
        let x = &self.x;
        Pre {
            amp: self.amp,
            drive: self.drive,
            trim_db: 1.5 * x[0] as f32,
            drive_db: 3.0 * x[6] as f32,
            drive_mix: LATTICE_MIX[x[7] as usize],
            drive_level_db: 3.0 * x[8] as f32,
            tight_hz: LATTICE_TIGHT[x[1] as usize],
            compressor: (x[2] > 0).then(|| Compression {
                threshold_db: -48.0 + 3.0 * x[3] as f32,
                ratio: LATTICE_RATIO[x[2] as usize],
                attack_ms: LATTICE_ATTACK[x[4] as usize],
                release_ms: LATTICE_RELEASE[x[5] as usize],
            }),
        }
    }

    fn moved(&self, changes: &[(usize, i32)]) -> Option<Self> {
        let mut p = *self;
        for &(d, by) in changes {
            p.x[d] += by;
            if !(LATTICE_RANGE[d].0..=LATTICE_RANGE[d].1).contains(&p.x[d]) {
                return None;
            }
        }
        let p = p.normalized();
        (p != *self).then_some(p)
    }

    /// One step along each active dimension, and the coupled steps of the
    /// trim with the compressor's ratio and threshold, and with the drive's
    /// level (each pair trades level into the amp against compression or
    /// drive, so one at a time would stall).
    fn neighbours(&self) -> Vec<Self> {
        let mut dims = vec![0, 1, 2];
        let on = self.x[2] > 0;
        if on {
            dims.extend([3, 4, 5]);
        }
        if self.drive.is_some() {
            dims.extend([6, 7, 8]);
        }
        let mut out: Vec<Self> = Vec::new();
        let mut push = |p: Option<Self>| {
            if let Some(p) = p
                && !out.contains(&p)
            {
                out.push(p);
            }
        };
        for &d in &dims {
            push(self.moved(&[(d, -1)]));
            push(self.moved(&[(d, 1)]));
        }
        for (a, b) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] {
            push(self.moved(&[(2, a), (0, b)]));
            if on {
                push(self.moved(&[(3, a), (0, b)]));
            }
        }
        if self.drive.is_some() {
            push(self.moved(&[(8, 1), (0, -1)]));
            push(self.moved(&[(8, -1), (0, 1)]));
        }
        out
    }

    /// Where the joint search starts: this point, and the compressor off or
    /// at four settings, each with the trim at −3, 0 and +3 dB (compression
    /// changes the level into the amp, so the trim moves with it); without
    /// the drive, if there is one.
    fn seeds(&self) -> Vec<Self> {
        let mut out = vec![*self];
        let mut push = |p: Self| {
            let p = p.normalized();
            if !out.contains(&p) {
                out.push(p);
            }
        };
        for (ratio, threshold) in [(0, 6), (3, 4), (3, 8), (6, 4), (6, 8)] {
            for trim in [0, -2, 2] {
                let mut p = *self;
                p.x[2] = ratio;
                p.x[3] = threshold;
                p.x[0] = (p.x[0] + trim).clamp(LATTICE_RANGE[0].0, LATTICE_RANGE[0].1);
                push(p);
            }
        }
        if self.drive.is_some() {
            for trim in [0, 2] {
                let mut p = *self;
                p.drive = None;
                p.x[0] = (p.x[0] + trim).clamp(LATTICE_RANGE[0].0, LATTICE_RANGE[0].1);
                push(p);
            }
        }
        out
    }
}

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
pub(super) fn parallel<T: Send>(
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
pub(super) fn neutral_state(base: &EngineState, keep_cleanup: bool) -> EngineState {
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

fn weights(mode: Mode) -> [f64; 7] {
    match mode {
        Mode::Exact => WEIGHTS_EXACT,
        Mode::Replayed => WEIGHTS_REPLAYED,
    }
}

/// The score's total without its tail part (stage 2 renders excerpts).
fn total_without_tail(parts: &Parts, mode: Mode) -> f64 {
    let weights = weights(mode);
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
        if std::env::var_os("TONEMATCH_DEBUG").is_some() {
            for w in works {
                eprintln!(
                    "{step}: {} {:.2} (prior {:.2}) parts {:.2?} | {}",
                    self.library.captures[w.pre.amp].name,
                    w.score.total,
                    w.pre.prior(),
                    w.score.parts.to_array(),
                    summary(&self.state(&w.pre, &w.post))
                );
            }
        }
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
            s.pedal_mix = pre.drive_mix;
            s.pedal_level_db = pre.drive_level_db;
        }
        s.input_trim_db = pre.trim_db;
        s.amp_tight_hz = pre.tight_hz;
        if let Some(c) = pre.compressor {
            s.compressor_enabled = true;
            s.compressor_visible = true;
            s.compressor_threshold_db = c.threshold_db;
            s.compressor_ratio = c.ratio;
            s.compressor_attack_ms = c.attack_ms;
            s.compressor_release_ms = c.release_ms;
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
            let output = render(&s, &burst)?;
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
        // Fast: lite captures, the short IR. The cleanup stays as in every
        // exact render: DEHISS and the gate change the tone with the level,
        // which is what the distortion profile measures (milestone 2 screened
        // without them, and the true rig often screened worse than a dozen
        // others).
        s.render_nam_quality = 0;
        s.render_quality_profile = 0;
        s
    }

    /// Stage 2 cost of one rig on the excerpts (score plus [`Pre::prior`]),
    /// and, if `keep`, its EQ-matched features (compact) for the families.
    fn screen(&self, pre: &Pre, neutral_cab: Option<usize>, keep: bool) -> (f64, Vec<Features>) {
        self.screen_rendered(&self.screen_state(pre, neutral_cab), pre.prior(), keep)
    }

    /// [`Self::screen`] for a rendered screening state and its prior.
    fn screen_rendered(&self, state: &EngineState, prior: f64, keep: bool) -> (f64, Vec<Features>) {
        let Ok(output) = render(state, &self.screen_layout.input) else {
            return (f64::INFINITY, Vec::new());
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
        let parts = total_without_tail(&matched.parts, self.options.mode);
        let cost = parts + LOOSE_SPECTRUM * mean(raw) + prior;
        let features = if keep {
            candidate.into_iter().map(Features::compact).collect()
        } else {
            Vec::new()
        };
        (cost, features)
    }

    /// Screens `jobs` in parallel (costs only), reporting stage 2 progress
    /// from `from` to `to`.
    fn screen_all(
        &self,
        jobs: &[Pre],
        neutral_cab: Option<usize>,
        (from, to): (f32, f32),
    ) -> Result<Vec<f64>, String> {
        let done = AtomicUsize::new(0);
        self.parallel(jobs.len(), |j| {
            let cost = self.screen(&jobs[j], neutral_cab, false).0;
            let d = done.fetch_add(1, Ordering::Relaxed) + 1;
            if d.is_multiple_of(16) {
                self.report(
                    Stage::Captures,
                    from + (to - from) * d as f32 / jobs.len() as f32,
                );
            }
            cost
        })
    }

    /// Stage 2: amps alone at the screening levels; families; the best
    /// families' best members with the front of the rig; drives in front of
    /// the best; every member of the best families at its family's best
    /// settings. See the module notes.
    fn screen_captures(
        &self,
        amps: &[usize],
        neutral_cab: Option<usize>,
    ) -> Result<Screening, String> {
        let o = self.options;
        let levels = &o.screen_levels_db;
        let jobs: Vec<Pre> = amps
            .iter()
            .flat_map(|&a| levels.iter().map(move |&l| Pre::plain(a, l)))
            .collect();
        let done = AtomicUsize::new(0);
        let results = self.parallel(jobs.len(), |j| {
            let r = self.screen(&jobs[j], neutral_cab, true);
            let d = done.fetch_add(1, Ordering::Relaxed) + 1;
            if d.is_multiple_of(16) {
                self.report(Stage::Captures, 0.5 * d as f32 / jobs.len() as f32);
            }
            r
        })?;
        // Each amp at its best level, and its renders' features per level.
        let mut entries: Vec<Entry> = Vec::new();
        let mut signatures: Vec<Vec<Vec<Features>>> = Vec::new();
        let mut results = results.into_iter();
        for &amp in amps {
            let mut entry = Entry {
                pre: Pre::plain(amp, levels[0]),
                cost: f64::INFINITY,
            };
            let mut signature = Vec::new();
            for &level in levels {
                let (cost, features) = results.next().expect("one result per job");
                if cost < entry.cost {
                    entry = Entry {
                        pre: Pre::plain(amp, level),
                        cost,
                    };
                }
                signature.push(features);
            }
            entries.push(entry);
            signatures.push(signature);
        }
        // Families: the renders' distance after EQ matching, level by level.
        let n = amps.len();
        let rows = self.parallel(n, |i| {
            (0..n)
                .map(|j| {
                    if j <= i {
                        return 0.0;
                    }
                    let (a, b) = (&signatures[i], &signatures[j]);
                    if a.iter().chain(b).any(|f| f.is_empty()) {
                        return f64::INFINITY;
                    }
                    mean(a.iter().zip(b).map(|(x, y)| {
                        let score = score_features(x.iter().zip(y), Mode::Replayed);
                        total_without_tail(&score.parts, Mode::Replayed)
                    }))
                })
                .collect::<Vec<f64>>()
        })?;
        drop(signatures);
        let mut finite: Vec<f64> = (0..n)
            .flat_map(|i| rows[i][i + 1..].iter().copied())
            .filter(|d| d.is_finite())
            .collect();
        finite.sort_by(f64::total_cmp);
        let typical = finite.get(finite.len() / 2).copied().unwrap_or(0.0);
        let groups = cluster(
            n,
            |i, j| if i < j { rows[i][j] } else { rows[j][i] },
            o.family_distance * typical,
        );
        let order = |entries: &[Entry], groups: Vec<Vec<usize>>| -> Vec<Vec<usize>> {
            let mut groups: Vec<Vec<usize>> = groups
                .into_iter()
                .map(|mut g| {
                    g.sort_by(|&a, &b| entries[a].cost.total_cmp(&entries[b].cost));
                    g
                })
                .collect();
            groups.sort_by(|a, b| entries[a[0]].cost.total_cmp(&entries[b[0]].cost));
            groups
        };
        let mut families = order(&entries, groups);
        if std::env::var_os("TONEMATCH_DEBUG").is_some() {
            let q = |p: f64| {
                finite
                    .get(((finite.len() as f64 - 1.0) * p) as usize)
                    .copied()
            };
            eprintln!(
                "family distances: 1% {:?} 5% {:?} 10% {:?} 50% {:?}",
                q(0.01),
                q(0.05),
                q(0.1),
                q(0.5)
            );
            if let Some(path) = std::env::var_os("TONEMATCH_DEBUG_FAMILIES") {
                let names: Vec<&str> = amps
                    .iter()
                    .map(|&a| self.library.captures[a].name.as_str())
                    .collect();
                let costs: Vec<f64> = entries.iter().map(|e| e.cost).collect();
                let _ = std::fs::write(
                    path,
                    serde_json::json!({"names": names, "rows": rows, "costs": costs}).to_string(),
                );
            }
            for f in &families {
                let names: Vec<String> = f
                    .iter()
                    .map(|&e| self.library.captures[amps[e]].name.clone())
                    .collect();
                eprintln!("family {:.2}: {}", entries[f[0]].cost, names.join(" | "));
            }
        }
        self.check()?;

        // The best families' best members with the front of the rig.
        let reps: Vec<usize> = families.iter().take(o.level_refine).map(|f| f[0]).collect();
        let jobs: Vec<(usize, Pre)> = reps
            .iter()
            .flat_map(|&r| {
                let p = entries[r].pre.clone();
                let tight = SCREEN_TIGHT_HZ;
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
                        tight_hz: tight,
                        ..p.clone()
                    },
                    Pre {
                        compressor: Some(SCREEN_COMPRESSION),
                        ..p.clone()
                    },
                    Pre {
                        compressor: Some(SCREEN_COMPRESSION),
                        tight_hz: tight,
                        ..p
                    },
                ]
                .map(|pre| (r, pre))
            })
            .collect();
        let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
        let costs = self.screen_all(&pres, neutral_cab, (0.5, 0.65))?;
        for ((r, pre), cost) in jobs.into_iter().zip(costs) {
            if cost < entries[r].cost {
                entries[r] = Entry { pre, cost };
            }
        }
        families = order(&entries, families);
        self.check()?;

        // Drives in front of the best families' best members: every drive
        // at full mix (4.5 dB less into it), then the best three blended.
        let drives = self.library.drives();
        let mut drives_kept = 0;
        if o.drive_amps > 0 && !drives.is_empty() {
            let fronts: Vec<(usize, Entry)> = families
                .iter()
                .take(o.drive_amps)
                .map(|f| (f[0], entries[f[0]].clone()))
                .collect();
            let jobs: Vec<(usize, Pre)> = fronts
                .iter()
                .flat_map(|(r, e)| {
                    drives.iter().map(move |&d| {
                        (
                            *r,
                            Pre {
                                drive: Some(d),
                                drive_db: 0.0,
                                drive_mix: 1.0,
                                drive_level_db: 0.0,
                                trim_db: e.pre.trim_db - 4.5,
                                ..e.pre.clone()
                            },
                        )
                    })
                })
                .collect();
            let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
            let costs = self.screen_all(&pres, neutral_cab, (0.65, 0.8))?;
            let mut tried: Vec<(usize, Pre, f64)> = jobs
                .into_iter()
                .zip(costs)
                .map(|((r, p), c)| (r, p, c))
                .collect();
            let blends: Vec<(usize, Pre)> = fronts
                .iter()
                .flat_map(|(r, e)| {
                    let mut mine: Vec<&(usize, Pre, f64)> =
                        tried.iter().filter(|(q, _, _)| q == r).collect();
                    mine.sort_by(|a, b| a.2.total_cmp(&b.2));
                    mine.into_iter()
                        .take(3)
                        .map(|(_, p, _)| {
                            (
                                *r,
                                Pre {
                                    drive_mix: SCREEN_DRIVE_MIX,
                                    trim_db: e.pre.trim_db,
                                    ..p.clone()
                                },
                            )
                        })
                        .collect::<Vec<_>>()
                })
                .collect();
            let pres: Vec<Pre> = blends.iter().map(|(_, p)| p.clone()).collect();
            let costs = self.screen_all(&pres, neutral_cab, (0.8, 0.85))?;
            tried.extend(blends.into_iter().zip(costs).map(|((r, p), c)| (r, p, c)));
            // The best drive settings found so far (drive, blend, gain into
            // it relative to the amp's level), also in front of the next
            // families' best members: an amp that needs a drive in front
            // screens badly alone.
            tried.sort_by(|a, b| a.2.total_cmp(&b.2));
            let mut spread: Vec<(Option<usize>, f32, f32)> = Vec::new();
            for (r, p, _) in &tried {
                let offset = p.trim_db - entries[*r].pre.trim_db;
                let key = (p.drive, p.drive_mix, offset);
                if !spread.contains(&key) {
                    spread.push(key);
                }
                if spread.len() >= SPREAD_DRIVES {
                    break;
                }
            }
            let others: Vec<(usize, Entry)> = families
                .iter()
                .skip(o.drive_amps)
                .take(o.drive_spread)
                .map(|f| (f[0], entries[f[0]].clone()))
                .collect();
            let jobs: Vec<(usize, Pre)> = others
                .iter()
                .flat_map(|(r, e)| {
                    spread.iter().map(move |&(drive, mix, offset)| {
                        (
                            *r,
                            Pre {
                                drive,
                                drive_db: 0.0,
                                drive_mix: mix,
                                drive_level_db: 0.0,
                                trim_db: e.pre.trim_db + offset,
                                ..e.pre.clone()
                            },
                        )
                    })
                })
                .collect();
            let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
            let costs = self.screen_all(&pres, neutral_cab, (0.85, 0.9))?;
            tried.extend(jobs.into_iter().zip(costs).map(|((r, p), c)| (r, p, c)));
            for (r, alone) in fronts.iter().chain(&others) {
                let best = tried
                    .iter()
                    .filter(|(q, _, _)| q == r)
                    .min_by(|a, b| a.2.total_cmp(&b.2));
                if let Some((_, pre, cost)) = best
                    && *cost < alone.cost - o.drive_margin.max(o.drive_margin_share * alone.cost)
                {
                    entries[*r] = Entry {
                        pre: pre.clone(),
                        cost: *cost,
                    };
                    drives_kept += 1;
                }
            }
            families = order(&entries, families);
        }
        self.check()?;

        // Every member of the best families at its family's best settings.
        let jobs: Vec<(usize, Pre)> = families
            .iter()
            .take(o.keep)
            .flat_map(|f| {
                let best = entries[f[0]].pre.clone();
                f[1..]
                    .iter()
                    .map(move |&m| {
                        (
                            m,
                            Pre {
                                amp: amps[m],
                                ..best.clone()
                            },
                        )
                    })
                    .collect::<Vec<_>>()
            })
            .filter(|(m, p)| *p != entries[*m].pre)
            .collect();
        let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
        let costs = self.screen_all(&pres, neutral_cab, (0.9, 1.0))?;
        for ((m, pre), cost) in jobs.into_iter().zip(costs) {
            if cost < entries[m].cost {
                entries[m] = Entry { pre, cost };
            }
        }
        families = order(&entries, families);
        let shortlist = (0..families.len().min(o.keep)).collect();
        Ok(Screening {
            entries,
            families,
            shortlist,
            drives_kept,
            cache_cost: Vec::new(),
            cache: None,
        })
    }

    /// Stage 2 with the pre-render cache ([`prerender`]): every amp alone
    /// and every drive → amp pair scored from the cache (the neutral cab
    /// applied analytically, the long-term spectrum matched to the target,
    /// then richness and flatness against level, the change in dynamics,
    /// and the raw spectrum with the best library cab); families from the
    /// cached renders; then real renders only for the best
    /// [`SearchOptions::cache_families`] families' best members (their
    /// level ±4.5 dB, TIGHT, a compressor, and their best cached drive
    /// pairs), and every member of the best families at its family's best
    /// settings, as [`Self::screen_captures`] does.
    fn screen_cached(
        &self,
        amps: &[usize],
        neutral_cab: Option<usize>,
        responses: &[Vec<f64>],
        cache: &PrerenderCache,
        view: &TargetView,
    ) -> Result<Screening, String> {
        let o = self.options;
        let started = Instant::now();
        let manifest = cache
            .manifest()
            .ok_or("the pre-render cache is not built")?;
        let cache_di = manifest.di_dynamics();
        let lib = &self.library.captures;
        let neutral = neutral_cab.map_or_else(BandResponse::flat, |c| {
            BandResponse::from_power(&responses[c])
        });
        let cabs: Vec<BandResponse> = responses
            .iter()
            .map(|r| BandResponse::from_power(r))
            .collect();
        let flat = BandResponse::flat();
        let drives = o.drive_amps > 0 && !self.library.drives().is_empty();
        let units = prerender::load_all(cache, self.library, drives, o.threads, self.cancel)
            .ok_or(CANCELLED)?;
        let expected = amps.len()
            * (1 + if drives {
                self.library.drives().len()
            } else {
                0
            });
        self.report(Stage::Captures, 0.1);
        let position: HashMap<usize, usize> =
            amps.iter().enumerate().map(|(e, &a)| (a, e)).collect();
        let offset = view.level_offset_db;
        // Every cached render: (entry, its rig, cache cost + prior, parts).
        let scored = self.parallel(units.len(), |u| {
            let (drive, amp, unit) = &units[u];
            let own_cab = lib[*amp].includes_cab;
            let (n, c): (&BandResponse, &[BandResponse]) = if own_cab {
                (&flat, &[])
            } else {
                (&neutral, &cabs)
            };
            let signature = drive.is_none().then(|| Signature::of(unit, &cache_di, n));
            let rows: Vec<(Pre, f64, [f64; 5])> = unit
                .renders
                .iter()
                .map(|r| {
                    let score = prerender::score_entry(view, r, &cache_di, n, c);
                    let pre = Pre {
                        drive: *drive,
                        drive_mix: r.mix,
                        trim_db: (r.level_db + offset).clamp(-24.0, 24.0),
                        ..Pre::plain(*amp, 0.0)
                    };
                    let cost = score.cost
                        + pre.prior()
                        + if drive.is_some() {
                            CACHE_DRIVE_COST
                        } else {
                            0.0
                        };
                    (pre, cost, score.parts)
                })
                .collect();
            (rows, signature)
        })?;
        // Per entry: the best alone, the best pairs (one per drive).
        let n = amps.len();
        let mut alone: Vec<Option<(Pre, f64, [f64; 5])>> = vec![None; n];
        let mut pairs: Vec<Vec<(Pre, f64, [f64; 5])>> = vec![Vec::new(); n];
        let mut signatures: Vec<Option<Signature>> = vec![None; n];
        for ((drive, amp, _), (rows, signature)) in units.iter().zip(scored) {
            let Some(&e) = position.get(amp) else {
                continue;
            };
            let Some(best) = rows.into_iter().min_by(|a, b| a.1.total_cmp(&b.1)) else {
                continue;
            };
            if drive.is_none() {
                signatures[e] = signature;
                alone[e] = Some(best);
            } else {
                pairs[e].push(best);
            }
        }
        for p in &mut pairs {
            p.sort_by(|a, b| a.1.total_cmp(&b.1));
        }
        let best_cached = |e: usize| -> Option<(Pre, f64, [f64; 5])> {
            alone[e]
                .iter()
                .chain(pairs[e].first())
                .min_by(|a, b| a.1.total_cmp(&b.1))
                .cloned()
        };
        let cache_cost: Vec<f64> = (0..n)
            .map(|e| best_cached(e).map_or(f64::INFINITY, |b| b.1))
            .collect();
        let alone_cost = |e: usize| alone[e].as_ref().map_or(f64::INFINITY, |a| a.1);
        let pair_cost = |e: usize| pairs[e].first().map_or(f64::INFINITY, |a| a.1);
        self.check()?;

        // Families: the cached renders of the amps alone, level by level.
        let rows = self.parallel(n, |i| {
            (0..n)
                .map(|j| match (&signatures[i], &signatures[j]) {
                    _ if j <= i => 0.0,
                    (Some(a), Some(b)) => a.distance(b),
                    _ => f64::INFINITY,
                })
                .collect::<Vec<f64>>()
        })?;
        let mut finite: Vec<f64> = (0..n)
            .flat_map(|i| rows[i][i + 1..].iter().copied())
            .filter(|d| d.is_finite())
            .collect();
        finite.sort_by(f64::total_cmp);
        let typical = finite.get(finite.len() / 2).copied().unwrap_or(0.0);
        let groups = cluster(
            n,
            |i, j| if i < j { rows[i][j] } else { rows[j][i] },
            o.family_distance * typical,
        );
        drop(rows);
        let cache_seconds = started.elapsed().as_secs_f64();
        let render_started = Instant::now();

        // Entries start at their best cached rig, not yet rendered.
        let mut entries: Vec<Entry> = (0..n)
            .map(|e| Entry {
                pre: best_cached(e).map_or_else(|| Pre::plain(amps[e], offset), |b| b.0),
                cost: f64::INFINITY,
            })
            .collect();
        let order = |entries: &[Entry], groups: Vec<Vec<usize>>| -> Vec<Vec<usize>> {
            let key = |e: usize| (entries[e].cost, cache_cost[e]);
            let before = |a: usize, b: usize| {
                let (x, y) = (key(a), key(b));
                x.0.total_cmp(&y.0).then(x.1.total_cmp(&y.1))
            };
            let mut groups: Vec<Vec<usize>> = groups
                .into_iter()
                .map(|mut g| {
                    g.sort_by(|&a, &b| before(a, b));
                    g
                })
                .collect();
            groups.sort_by(|a, b| before(a[0], b[0]));
            groups
        };
        let mut families = order(&entries, groups);
        if std::env::var_os("TONEMATCH_DEBUG").is_some() {
            eprintln!(
                "cache: {} of {expected} units, offset {offset:+.1} dB, {} families, {cache_seconds:.1} s",
                units.len(),
                families.len()
            );
            let mut ranked: Vec<usize> = (0..n).collect();
            ranked.sort_by(|&a, &b| cache_cost[a].total_cmp(&cache_cost[b]));
            for &e in ranked.iter().take(25) {
                if let Some((p, c, parts)) = best_cached(e) {
                    eprintln!(
                        "  {:.2} {:?} {} {} trim {:+.1} mix {:.1}",
                        c,
                        parts.map(|v| (v * 100.0).round() / 100.0),
                        lib[amps[e]].name,
                        p.drive.map_or("-".into(), |d| lib[d].name.clone()),
                        p.trim_db,
                        p.drive_mix
                    );
                }
            }
        }

        // The families rendered: the best by their amp alone, then by
        // their best drive pair.
        let by = |cost: &dyn Fn(usize) -> f64| -> Vec<usize> {
            let mut f: Vec<usize> = (0..families.len()).collect();
            let best = |i: usize| {
                families[i]
                    .iter()
                    .map(|&e| cost(e))
                    .fold(f64::INFINITY, f64::min)
            };
            f.sort_by(|&a, &b| best(a).total_cmp(&best(b)));
            f.retain(|&i| best(i).is_finite());
            f
        };
        let mut chosen: Vec<usize> = by(&alone_cost)
            .into_iter()
            .take(o.cache_families.saturating_sub(o.cache_drive_families))
            .collect();
        if drives {
            for f in by(&pair_cost) {
                if chosen.len() >= o.cache_families {
                    break;
                }
                if !chosen.contains(&f) {
                    chosen.push(f);
                }
            }
        }
        for f in by(&|e| cache_cost[e]) {
            if chosen.len() >= o.cache_families {
                break;
            }
            if !chosen.contains(&f) {
                chosen.push(f);
            }
        }
        let reps: Vec<usize> = chosen.iter().map(|&f| families[f][0]).collect();
        // Each one alone with the front of the rig, and its best pairs.
        let mut jobs: Vec<(usize, Pre)> = Vec::new();
        for &r in &reps {
            let p = alone[r]
                .as_ref()
                .map_or_else(|| Pre::plain(amps[r], offset), |a| a.0.clone());
            for pre in [
                p.clone(),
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
                Pre {
                    compressor: Some(SCREEN_COMPRESSION),
                    ..p.clone()
                },
                Pre {
                    compressor: Some(SCREEN_COMPRESSION),
                    tight_hz: SCREEN_TIGHT_HZ,
                    ..p.clone()
                },
            ] {
                jobs.push((r, pre));
            }
            for (pre, _, _) in pairs[r].iter().take(o.cache_pairs) {
                jobs.push((r, pre.clone()));
            }
        }
        let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
        let costs = self.screen_all(&pres, neutral_cab, (0.15, 0.85))?;
        let mut drives_kept = 0;
        for &r in &reps {
            let mine = || {
                jobs.iter()
                    .zip(&costs)
                    .filter(move |((e, _), _)| *e == r)
                    .map(|((_, p), c)| (p, *c))
            };
            let best_of = |drive: bool| {
                mine()
                    .filter(|(p, _)| p.drive.is_some() == drive)
                    .min_by(|a, b| a.1.total_cmp(&b.1))
            };
            if let Some((pre, cost)) = best_of(false) {
                entries[r] = Entry {
                    pre: pre.clone(),
                    cost,
                };
            }
            if let Some((pre, cost)) = best_of(true) {
                let alone = entries[r].cost;
                if !alone.is_finite()
                    || cost < alone - o.drive_margin.max(o.drive_margin_share * alone)
                {
                    entries[r] = Entry {
                        pre: pre.clone(),
                        cost,
                    };
                    drives_kept += 1;
                }
            }
        }
        families = order(&entries, families);
        self.check()?;

        // Every member of the best families at its family's best settings.
        let jobs: Vec<(usize, Pre)> = families
            .iter()
            .take(o.keep)
            .filter(|f| entries[f[0]].cost.is_finite())
            .flat_map(|f| {
                let best = entries[f[0]].pre.clone();
                f[1..]
                    .iter()
                    .map(move |&m| {
                        (
                            m,
                            Pre {
                                amp: amps[m],
                                ..best.clone()
                            },
                        )
                    })
                    .collect::<Vec<_>>()
            })
            .collect();
        let pres: Vec<Pre> = jobs.iter().map(|(_, p)| p.clone()).collect();
        let costs = self.screen_all(&pres, neutral_cab, (0.85, 1.0))?;
        for ((m, pre), cost) in jobs.into_iter().zip(costs) {
            if cost < entries[m].cost {
                entries[m] = Entry { pre, cost };
            }
        }
        families = order(&entries, families);
        let shortlist = (0..families.len().min(o.keep))
            .filter(|&f| entries[families[f][0]].cost.is_finite())
            .collect();
        let family_of = |e: usize| families.iter().position(|f| f.contains(&e)).unwrap_or(0);
        let mut ranked: Vec<CacheRanked> = (0..n)
            .filter_map(|e| {
                let (p, cost, parts) = best_cached(e)?;
                Some(CacheRanked {
                    capture: lib[amps[e]].name.clone(),
                    drive: p.drive.map(|d| lib[d].name.clone()),
                    trim_db: p.trim_db,
                    mix: p.drive_mix,
                    cost,
                    parts,
                    alone_cost: alone_cost(e),
                    family: family_of(e),
                })
            })
            .collect();
        ranked.sort_by(|a, b| a.cost.total_cmp(&b.cost));
        let rendered_families = reps.iter().map(|&r| family_of(r)).collect();
        Ok(Screening {
            entries,
            families,
            shortlist,
            drives_kept,
            cache_cost,
            cache: Some(CacheScreen {
                units: units.len(),
                missing: expected.saturating_sub(units.len()),
                level_offset_db: offset,
                ranked,
                rendered_families,
                cache_seconds,
                render_seconds: render_started.elapsed().as_secs_f64(),
            }),
        })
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
        let (views, output) = record(&self.state(pre, post), &self.layout.input)?;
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
        let output = replay(&state, views, &self.layout.input)?;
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
        // The delay time stays where the evidence measured it.
        if let Some((_, feedback, mix)) = post.effects.delay {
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
        if let Some((time, _, _)) = post.effects.delay {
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
                family: work.family,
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
            if candidate.cost() < works[*w].cost() {
                works[*w] = candidate;
            }
        }
        Ok(())
    }

    /// [`Self::replay`], with the render's features per snippet.
    fn replay_features(
        &self,
        pre: &Pre,
        post: &Post,
        views: &Views,
    ) -> Result<(Score, Vec<Features>), String> {
        let output = replay(&self.state(pre, post), views, &self.layout.input)?;
        self.count(|c| c.replays += 1);
        let features: Vec<Features> = self
            .layout
            .mono_segments(&output)
            .iter()
            .map(|a| Features::analyze(a))
            .collect();
        let score = score_features(self.targets.iter().zip(&features), self.options.mode);
        Ok((score, features))
    }

    /// Reverb and delay on evidence only. The best work is rendered dry and
    /// compared with the target ([`effect_evidence`]). An effect the evidence
    /// shows is switched on (from stage 1's tail estimate, the delay at the
    /// measured time) where that beats the dry rig's score by
    /// [`EFFECT_MARGIN`] and improves its spectrum, STFT and tail parts, not
    /// only the dynamics; every other effect stays off.
    fn decide_effects(
        &self,
        works: &mut [Work],
        tails: &TailEstimate,
    ) -> Result<EffectEvidence, String> {
        // Works arrive dry (stage 3 fits cabs without effects).
        let Some(best) =
            (0..works.len()).min_by(|&a, &b| works[a].cost().total_cmp(&works[b].cost()))
        else {
            return Ok(EffectEvidence::default());
        };
        let (_, dry) =
            self.replay_features(&works[best].pre, &works[best].post, &works[best].views)?;
        let evidence = effect_evidence(&self.targets, &dry);
        let tail_effect = evidence.tail_excess_db.is_some_and(|e| e >= TAIL_EXCESS_DB);
        let reverb = (evidence.reverb || tail_effect && tails.effects.reverb.is_some())
            .then(|| tails.effects.reverb.unwrap_or(DEFAULT_REVERB));
        let delay = evidence.delay_ms.map(|time| {
            let (feedback, mix) = tails
                .effects
                .delay
                .map_or(DEFAULT_DELAY, |(_, f, m)| (f, m));
            (time, feedback, mix)
        });
        let mut options: Vec<Effects> = Vec::new();
        if reverb.is_some() {
            options.push(Effects {
                reverb,
                delay: None,
            });
        }
        if delay.is_some() {
            options.push(Effects {
                reverb: None,
                delay,
            });
        }
        if reverb.is_some() && delay.is_some() {
            options.push(Effects { reverb, delay });
        }
        if options.is_empty() {
            return Ok(evidence);
        }
        let mut jobs: Vec<(usize, Post)> = Vec::new();
        for (w, work) in works.iter().enumerate() {
            for effects in &options {
                jobs.push((
                    w,
                    Post {
                        effects: *effects,
                        ..work.post.clone()
                    },
                ));
            }
        }
        let results = self.parallel(jobs.len(), |j| {
            let (w, post) = &jobs[j];
            self.replay(&works[*w].pre, post, &works[*w].views)
        })?;
        let weights = weights(self.options.mode);
        let shown = |p: &Parts| p.spectrum * weights[0] + p.stft * weights[1] + p.tail * weights[5];
        let mut best_of: Vec<Option<(Post, Score)>> = vec![None; works.len()];
        for ((w, post), score) in jobs.into_iter().zip(results) {
            let score = score?;
            self.note_best(score.total);
            let current = best_of[w].as_ref().map_or(&works[w].score, |(_, s)| s);
            if score.total < current.total - EFFECT_MARGIN
                && shown(&score.parts) < shown(&works[w].score.parts)
            {
                best_of[w] = Some((post, score));
            }
        }
        for (w, found) in best_of.into_iter().enumerate() {
            if let Some((post, score)) = found {
                works[w].post = post;
                works[w].score = score;
            }
        }
        Ok(evidence)
    }

    /// The joint search of the settings before the capture, for each work:
    /// a pattern search on the lattice ([`Point`]) from its current settings
    /// and the seeds, scored by stage 2's screening renders (cached by
    /// point), then the best [`SearchOptions::front_verified`] points
    /// recorded at full size, refitted and scored exactly.
    fn front_search(
        &self,
        works: &mut [Work],
        neutral_cab: Option<usize>,
        tables: &Tables,
        responses: &[Vec<f64>],
        report: impl Fn(f32),
    ) -> Result<(), String> {
        let mut cache: HashMap<Point, f64> = HashMap::new();
        let evaluate =
            |cache: &mut HashMap<Point, f64>, points: Vec<Point>| -> Result<(), String> {
                let mut fresh: Vec<Point> = Vec::new();
                for p in points {
                    if !cache.contains_key(&p) && !fresh.contains(&p) {
                        fresh.push(p);
                    }
                }
                let costs = self.parallel(fresh.len(), |j| {
                    self.screen(&fresh[j].pre(), neutral_cab, false).0
                })?;
                cache.extend(fresh.into_iter().zip(costs));
                Ok(())
            };
        let starts: Vec<Point> = works.iter().map(|w| Point::snap(&w.pre)).collect();
        evaluate(&mut cache, starts.iter().flat_map(Point::seeds).collect())?;
        let best_near = |cache: &HashMap<Point, f64>, points: &[Point]| -> Point {
            *points
                .iter()
                .min_by(|a, b| cache[a].total_cmp(&cache[b]))
                .expect("a point")
        };
        let mut best: Vec<Point> = starts
            .iter()
            .map(|p| best_near(&cache, &p.seeds()))
            .collect();
        let mut moving = vec![true; works.len()];
        for round in 0..self.options.front_rounds {
            report(round as f32 / (self.options.front_rounds + 1) as f32);
            let neighbours: Vec<Vec<Point>> = best.iter().map(Point::neighbours).collect();
            evaluate(
                &mut cache,
                neighbours
                    .iter()
                    .zip(&moving)
                    .filter(|(_, m)| **m)
                    .flat_map(|(n, _)| n.iter().copied())
                    .collect(),
            )?;
            for (i, n) in neighbours.iter().enumerate() {
                if !moving[i] {
                    continue;
                }
                let candidate = best_near(&cache, n);
                if cache[&candidate] < cache[&best[i]] - 1e-9 {
                    best[i] = candidate;
                } else {
                    moving[i] = false;
                }
            }
            if !moving.iter().any(|m| *m) {
                break;
            }
        }
        // The best points of each work, verified by full recordings.
        let verify: Vec<Vec<Pre>> = works
            .iter()
            .zip(&starts)
            .map(|(w, start)| {
                let mut mine: Vec<(&Point, &f64)> = cache
                    .iter()
                    .filter(|(p, _)| p.amp == start.amp && **p != *start)
                    .collect();
                mine.sort_by(|a, b| a.1.total_cmp(b.1).then(a.0.x.cmp(&b.0.x)));
                mine.into_iter()
                    .take(self.options.front_verified)
                    .map(|(p, _)| p.pre())
                    .filter(|p| *p != w.pre)
                    .collect()
            })
            .collect();
        report(self.options.front_rounds as f32 / (self.options.front_rounds + 1) as f32);
        let verify: Vec<(usize, Vec<Pre>)> = works.iter().map(|w| w.pre.amp).zip(verify).collect();
        self.try_pre(
            works,
            |w| {
                verify
                    .iter()
                    .find(|(amp, _)| *amp == w.pre.amp)
                    .map_or_else(Vec::new, |(_, v)| v.clone())
            },
            tables,
            responses,
        )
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

impl<'a> Search<'a> {
    #[allow(clippy::too_many_arguments)]
    fn new(
        target: &[f32],
        di: &[f32],
        snippets: &[Snippet],
        base: &EngineState,
        library: &'a Library,
        options: &'a SearchOptions,
        progress: &'a (dyn Fn(&Progress) + Sync),
        cancel: &'a AtomicBool,
    ) -> Self {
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
        let cache_target = options
            .prerender
            .as_ref()
            .and_then(|c| c.manifest())
            .map(|manifest| {
                let target: Vec<Vec<f32>> =
                    snippets.iter().map(|s| cut(target, s.target)).collect();
                let di: Vec<Vec<f32>> = snippets.iter().map(|s| cut(di, s.candidate)).collect();
                TargetView::new(&target, &di, &manifest)
            });
        Search {
            cache_target,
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
        }
    }
}

/// The stage 2 cost (score after EQ matching, on the excerpts, lite
/// captures, neutral cab, plus the trim prior) of `rig`'s settings before
/// the amp, as the search screens a capture: for diagnosing why a capture
/// was not shortlisted. With `effects`, the rig's reverb and delay are kept
/// too (stage 2 never has them).
#[allow(clippy::too_many_arguments)]
pub fn screen_cost(
    target: &[f32],
    di: &[f32],
    snippets: &[Snippet],
    base: &EngineState,
    library: &Library,
    options: &SearchOptions,
    rig: &EngineState,
    effects: bool,
) -> Result<f64, String> {
    let never = AtomicBool::new(false);
    let s = Search::new(
        target,
        di,
        snippets,
        base,
        library,
        options,
        &|_| {},
        &never,
    );
    let responses = s.cab_responses()?;
    let neutral_cab = s.neutral_cab(&responses);
    let mut state = s.screen_state(&Pre::plain(0, 0.0), neutral_cab);
    let includes_cab = rig
        .model
        .as_deref()
        .is_some_and(|m| capture_info::includes_cab(Path::new(m)));
    if includes_cab {
        state.cabinet_enabled = false;
        state.cabinet_ir = None;
    }
    state.model = rig.model.clone();
    state.pre_model = rig.pre_model.clone().filter(|_| !rig.pre_bypassed);
    state.pedal_drive_db = rig.pedal_drive_db;
    state.pedal_mix = rig.pedal_mix;
    state.pedal_level_db = rig.pedal_level_db;
    state.pedal_normalize_enabled = rig.pedal_normalize_enabled;
    state.pedal_align_enabled = rig.pedal_align_enabled;
    state.pedal_eq = rig.pedal_eq;
    state.input_trim_db = rig.input_trim_db;
    state.amp_tight_hz = rig.amp_tight_hz;
    state.compressor_enabled = rig.compressor_enabled;
    state.compressor_visible = rig.compressor_enabled;
    state.compressor_threshold_db = rig.compressor_threshold_db;
    state.compressor_ratio = rig.compressor_ratio;
    state.compressor_attack_ms = rig.compressor_attack_ms;
    state.compressor_release_ms = rig.compressor_release_ms;
    state.compressor_level_db = rig.compressor_level_db;
    state.compressor_auto_makeup = rig.compressor_auto_makeup;
    state.compressor_mix = rig.compressor_mix;
    if effects {
        let reverb = rig
            .reverb_enabled
            .then_some((rig.reverb_decay_seconds, rig.reverb_mix));
        let delay =
            rig.delay_enabled
                .then_some((rig.delay_time_ms, rig.delay_feedback, rig.delay_mix));
        apply_effects(&mut state, &Effects { reverb, delay });
    }
    Ok(s.screen_rendered(&state, 0.0, false).0)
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
    let s = Search::new(
        target, di, snippets, base, library, options, progress, cancel,
    );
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

    // Stage 2: captures, families and the front of the rig.
    s.report(Stage::Captures, 0.0);
    let responses = s.cab_responses()?;
    let neutral_cab = s.neutral_cab(&responses);
    let screening = match (&options.prerender, &s.cache_target) {
        (Some(cache), Some(view)) => {
            s.screen_cached(&amps, neutral_cab, &responses, cache, view)?
        }
        _ => s.screen_captures(&amps, neutral_cab)?,
    };
    s.check()?;
    lap(Stage::Captures, &mut clock);

    // Stage 3: cab and EQ, fitted on each kept capture's stored output.
    s.report(Stage::Cabs, 0.0);
    let kept: Vec<(Pre, usize)> = screening
        .shortlist
        .iter()
        .map(|&f| (screening.entries[screening.families[f][0]].pre.clone(), f))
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
    // Dry: reverb and delay are decided in stage 4, on evidence.
    let start_post = Post {
        cab: neutral_cab,
        tone: [0.0; 3],
        eq: [0.0; 6],
        low_cut_hz: 0.0,
        high_cut_hz: 0.0,
        effects: Effects::default(),
    };
    let recorded = s.parallel(kept.len(), |k| s.record(&kept[k].0, &start_post))?;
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
        s.replay(&kept[*k].0, post, &views[*k].0)
    })?;
    let mut works: Vec<Work> = Vec::new();
    for ((k, post), score) in cab_jobs.into_iter().zip(cab_scores) {
        let score = score?;
        s.note_best(score.total);
        match works.iter_mut().find(|w| w.pre == kept[k].0) {
            Some(w) if score.total < w.score.total => {
                w.post = post;
                w.score = score;
            }
            Some(_) => {}
            None => works.push(Work {
                pre: kept[k].0.clone(),
                post,
                views: Arc::clone(&views[k].0),
                spectra: Arc::clone(&views[k].1),
                score,
                family: kept[k].1,
            }),
        }
    }
    s.check()?;
    s.mark("cab + EQ fit", &works);
    lap(Stage::Cabs, &mut clock);

    // Stage 4: refine. Effects on evidence only.
    s.report(Stage::Refine, 0.0);
    let evidence = s.decide_effects(&mut works, &tails)?;
    s.mark("effects on evidence", &works);
    let first = options.refine_first.min(options.refine_evaluations);
    if first > 0 {
        s.refine(&mut works, first, options.seed, |f| {
            s.report(Stage::Refine, 0.05 + 0.05 * f)
        })?;
        s.mark("CMA-ES, all", &works);
    }
    // The finalists (each from a different family): the settings before
    // the capture, jointly.
    works.sort_by(|a, b| a.cost().total_cmp(&b.cost()));
    works.truncate(options.results.max(1).min(works.len()));
    s.front_search(&mut works, neutral_cab, &tables, &responses, |f| {
        s.report(Stage::Refine, 0.1 + 0.4 * f)
    })?;
    s.mark("front of the rig (joint)", &works);
    s.refine(
        &mut works,
        options.refine_evaluations - first,
        options.seed ^ 0xF1,
        |f| s.report(Stage::Refine, 0.5 + 0.5 * f),
    )?;
    s.mark("CMA-ES", &works);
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
    s.mark("effects off check", &works);
    s.check()?;
    lap(Stage::Refine, &mut clock);

    // Stage 5: the best, each from a different family (they already are:
    // stage 2 keeps one capture per family).
    s.report(Stage::Choose, 0.0);
    works.sort_by(|a, b| a.cost().total_cmp(&b.cost()));
    let mut candidates: Vec<Candidate> = Vec::new();
    for w in &works {
        if candidates.len() >= options.results {
            break;
        }
        if candidates.iter().any(|c| c.family == w.family) {
            continue;
        }
        let state = s.state(&w.pre, &w.post);
        candidates.push(Candidate {
            summary: summary(&state),
            comparison: w.score.describe(),
            drive: w.pre.drive.map(|d| library.captures[d].path.clone()),
            cab: w.post.cab.map(|c| library.cabs[c].clone()),
            capture: library.captures[w.pre.amp].path.clone(),
            family: w.family,
            score: w.score.clone(),
            state,
        });
    }
    lap(Stage::Choose, &mut clock);
    s.report(Stage::Choose, 1.0);
    let name = |i: usize| library.captures[i].name.clone();
    let family_of = |e: usize| {
        screening
            .families
            .iter()
            .position(|f| f.contains(&e))
            .unwrap_or(0)
    };
    let mut screened: Vec<(usize, &Entry)> = screening.entries.iter().enumerate().collect();
    let cache_cost = |e: usize| screening.cache_cost.get(e).copied().unwrap_or(0.0);
    screened.sort_by(|a, b| {
        a.1.cost
            .total_cmp(&b.1.cost)
            .then(cache_cost(a.0).total_cmp(&cache_cost(b.0)))
    });
    Ok(SearchReport {
        candidates,
        tails,
        evidence,
        screened: screened
            .into_iter()
            .map(|(e, entry)| {
                let p = &entry.pre;
                Screened {
                    capture: name(p.amp),
                    drive: p.drive.map(name),
                    trim_db: p.trim_db,
                    front: front_summary(&s.state(p, &start_post)),
                    score: entry.cost,
                    family: family_of(e),
                }
            })
            .collect(),
        families: screening
            .families
            .iter()
            .enumerate()
            .map(|(f, members)| Family {
                members: members.iter().map(|&e| name(amps[e])).collect(),
                score: screening.entries[members[0]].cost,
                shortlisted: screening.shortlist.contains(&f),
            })
            .collect(),
        drives_kept: screening.drives_kept,
        cache: screening.cache.clone(),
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

pub(super) fn cab_response_with(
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
    let output = render(&s, &input)?;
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
    let output = render(state, &layout.input)?;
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

/// The settings before the amp in a line (drive, TIGHT, compressor).
fn front_parts(s: &EngineState) -> Vec<String> {
    let name = |p: &Option<String>| p.as_deref().map(stem).unwrap_or_else(|| "none".into());
    let mut parts = Vec::new();
    if s.pre_model.is_some() && !s.pre_bypassed {
        let mut drive = format!("drive {} {:+.1} dB", name(&s.pre_model), s.pedal_drive_db);
        if s.pedal_mix < 0.995 {
            drive.push_str(&format!(" mix {:.0} %", 100.0 * s.pedal_mix));
        }
        if s.pedal_level_db.abs() >= 0.05 {
            drive.push_str(&format!(" level {:+.1} dB", s.pedal_level_db));
        }
        parts.push(drive);
    }
    if s.amp_tight_hz > 0.0 {
        parts.push(format!("TIGHT {:.0} Hz", s.amp_tight_hz));
    }
    if s.compressor_enabled {
        parts.push(format!(
            "compressor {:.0} dB {:.1}:1 attack {:.1} ms release {:.0} ms",
            s.compressor_threshold_db,
            s.compressor_ratio,
            s.compressor_attack_ms,
            s.compressor_release_ms
        ));
    }
    parts
}

fn front_summary(s: &EngineState) -> String {
    front_parts(s).join(", ")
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
    parts.extend(front_parts(s));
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

    /// Stage 2 through the pre-render cache on a tiny library (three amps,
    /// two drives, two cabs): the target is the DI through a hidden amp,
    /// drive and cab, and the cache screen ranks that amp first, with that
    /// drive. Skips without the local captures.
    #[test]
    fn a_tiny_cached_screen_finds_the_amp_and_drive() {
        let data = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../data");
        let models = data.join("models");
        let names = [
            "Roland-JC120_CLEAN-758596.nam",
            "ENGL-SAVAGE-RED-RHYTHM-2-383696.nam",
            "Fender-65-Deluxe-Reverb---Vol-B-T---5-5-6---Take-1-806243.nam",
            "IBANEZ-TUBESCREAMER-808-BOOST-773720.nam",
            "BIG-MUFF_LOW_S3_T5_L6-755711.nam",
        ];
        let cabs = [
            data.join("irs/Mesa_OS_4x12_57_m160-81565.wav"),
            data.join("irs/1970-Bassman-Cabinet-CTS---SM57-Upper---Cone-352845.wav"),
        ];
        if !names.iter().all(|n| models.join(n).exists()) || !cabs.iter().all(|c| c.exists()) {
            return;
        }
        let library = Library {
            captures: names
                .iter()
                .map(|n| Library::capture(&models.join(n).to_string_lossy()))
                .collect(),
            cabs: cabs
                .iter()
                .map(|c| c.to_string_lossy().into_owned())
                .collect(),
        };
        assert_eq!(library.drives().len(), 2, "two drives by metadata");
        let dir =
            std::env::temp_dir().join(format!("tonematch-tiny-screen-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let cache = Arc::new(PrerenderCache::open(&dir).unwrap());
        let take = data.join("test-audio/guitarjam-184.wav");
        let mut build = prerender::BuildOptions::new(&take);
        build.settings = prerender::Settings {
            amp_levels_db: vec![-6.0, 0.0, 6.0],
            drive_levels_db: vec![0.0],
            drive_mixes: vec![1.0],
            nam_quality: 0,
        };
        build.threads = 2;
        let never = AtomicBool::new(false);
        cache.build(&library, &build, &|_| {}, &never).unwrap();
        // The hidden rig: JC120 behind the Big Muff, the Bassman cab.
        let audio = crate::audio_file::AudioFile::load(&take).unwrap();
        let di = crate::audio_file::resample(&audio.mono(), 1, audio.sample_rate, RATE).unwrap();
        let mut truth = neutral_state(&EngineState::default(), true);
        truth.model = Some(library.captures[0].path.clone());
        truth.pre_model = Some(library.captures[4].path.clone());
        truth.cabinet_enabled = true;
        truth.cabinet_ir = Some(library.cabs[1].clone());
        truth.amp_bass_db = 2.0;
        truth.amp_treble_db = -3.0;
        let target = super::super::downmix(&render(&truth, &di).unwrap());
        let snippets = [Snippet::same(0.5, 2.8), Snippet::same(3.0, 5.8)];
        let options = SearchOptions {
            mode: Mode::Exact,
            threads: 2,
            prerender: Some(Arc::clone(&cache)),
            ..SearchOptions::default()
        };
        let s = Search::new(
            &target,
            &di,
            &snippets,
            &EngineState::default(),
            &library,
            &options,
            &|_| {},
            &never,
        );
        let responses = s.cab_responses().unwrap();
        let neutral_cab = s.neutral_cab(&responses);
        let amps = library.amps();
        let view = s.cache_target.clone().expect("a built cache");
        let screening = s
            .screen_cached(&amps, neutral_cab, &responses, &cache, &view)
            .unwrap();
        let report = screening.cache.as_ref().unwrap();
        eprintln!("{:#?}", report.ranked);
        assert_eq!(report.missing, 0);
        assert_eq!(report.units, 3 + 3 * 2);
        let top = &report.ranked[0];
        assert_eq!(
            top.capture, library.captures[0].name,
            "true amp first in the cache"
        );
        assert_eq!(
            top.drive.as_deref(),
            Some(library.captures[4].name.as_str())
        );
        let best = &screening.entries[screening.families[screening.shortlist[0]][0]];
        assert_eq!(best.pre.amp, 0, "true amp first after the renders");
        assert_eq!(best.pre.drive, Some(4), "with the true drive");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn families_are_complete_linkage_groups() {
        let at = [0.0, 0.1, 0.15, 5.0, 5.2, 10.0];
        let d = |i: usize, j: usize| f64::abs(at[i] - at[j]);
        assert_eq!(
            cluster(at.len(), d, 0.5),
            vec![vec![0, 1, 2], vec![3, 4], vec![5]]
        );
        // A chain is not one family: every two members must be close.
        let chain = [0.0, 0.4, 0.8];
        let d = |i: usize, j: usize| f64::abs(chain[i] - chain[j]);
        assert_eq!(cluster(3, d, 0.5), vec![vec![0, 1], vec![2]]);
        // Unknown distances never join.
        assert_eq!(cluster(2, |_, _| f64::NAN, 1.0), vec![vec![0], vec![1]]);
        assert_eq!(cluster(4, |_, _| 0.0, 0.0), vec![vec![0, 1, 2, 3]]);
        assert!(cluster(0, |_, _| 0.0, 1.0).is_empty());
    }

    #[test]
    fn the_lattice_round_trips_and_steps_jointly() {
        let mut pre = Pre::plain(3, -4.5);
        assert_eq!(Point::snap(&pre).pre(), pre);
        pre.tight_hz = 180.0;
        pre.compressor = Some(SCREEN_COMPRESSION);
        pre.drive = Some(7);
        pre.drive_mix = SCREEN_DRIVE_MIX;
        pre.drive_db = -3.0;
        pre.drive_level_db = 6.0;
        let point = Point::snap(&pre);
        assert_eq!(point.pre(), pre);
        let neighbours = point.neighbours();
        // Nine dimensions both ways, the trim with ratio and threshold
        // (4 + 4) and with the drive level (2).
        assert_eq!(neighbours.len(), 18 + 8 + 2);
        assert!(
            neighbours
                .iter()
                .all(|n| *n != point && n.normalized() == *n)
        );
        // Compressor off: its settings fold into one point.
        let mut off = point;
        off.x[2] = 0;
        off.x[3] = 0;
        assert_eq!(off.normalized().pre().compressor, None);
        assert_eq!(off.normalized(), {
            let mut o = point;
            o.x[2] = 0;
            o.normalized()
        });
        let seeds = point.seeds();
        assert_eq!(seeds[0], point);
        assert!(seeds.iter().any(|p| p.x[2] == 0));
        assert!(seeds.iter().any(|p| p.drive.is_none()));
        // Extreme trims cost; moderate ones are free.
        assert_eq!(Pre::plain(0, 6.0).prior(), 0.0);
        assert!((Pre::plain(0, -16.0).prior() - 10.0 * TRIM_COST_PER_DB).abs() < 1e-9);
    }

    /// The search renders with the offline convolver layout: the same audio
    /// as the live renderer to float rounding, for a long stereo IR and a
    /// long mono IR (with cuts, reverb and the base's cleanup). A mono IR
    /// plays both channels identically. Skips without the local IRs.
    #[test]
    fn offline_renders_match_the_live_renderer() {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../data/irs");
        let cabs = [
            root.join("Megabite-669726.wav"),
            root.join("Modern-HIGH-GAIN---Mix-Ready-174178.wav"),
        ];
        if !cabs.iter().all(|c| c.exists()) {
            return;
        }
        let n = (3.0 * HZ) as usize;
        let input: Vec<f32> = (0..n)
            .map(|i| {
                let t = (i % (HZ as usize / 2)) as f32 / HZ;
                0.2 * (std::f32::consts::TAU * 110.0 * t).sin() * (-t * 4.0).exp()
            })
            .collect();
        for (k, cab) in cabs.iter().enumerate() {
            let state = EngineState {
                cabinet_enabled: true,
                cabinet_ir: Some(cab.to_string_lossy().into_owned()),
                cabinet_low_cut_hz: 90.0,
                cabinet_high_cut_hz: 9000.0,
                reverb_enabled: true,
                reverb_visible: true,
                ..EngineState::default()
            };
            let live = tone_lab::render(&state, Capture::Run, Capture::Run, &input).unwrap();
            let offline = render(&state, &input).unwrap();
            let peak = live.iter().flatten().fold(0.0f32, |p, v| p.max(v.abs()));
            let worst = live
                .iter()
                .flatten()
                .zip(offline.iter().flatten())
                .fold(0.0f32, |w, (a, b)| w.max((a - b).abs()));
            assert!(peak > 1e-3, "cab {k}: silent render");
            assert!(
                worst <= 1e-5 * peak.max(1.0),
                "cab {k}: worst {worst}, peak {peak}"
            );
            if k == 1 {
                let mut dry = state.clone();
                dry.reverb_enabled = false;
                dry.reverb_visible = false;
                let out = render(&dry, &input).unwrap();
                assert!(out.iter().all(|[l, r]| l == r), "mono IR: channels differ");
            }
        }
    }
}
