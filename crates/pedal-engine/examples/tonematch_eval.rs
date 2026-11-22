//! Tone Match, milestone 1: does the match score rank the true rig first?
//!
//! For each Riff Vault clean take, two true rigs (one of your presets and a
//! random rig) render the take's DI into a **target**. Near-miss rigs (one
//! thing changed) render the same DI, and each is scored against the target
//! with `tone_match::score`, as is the true rig:
//! - **Exact:** candidates from the same DI (the true rig scores 0).
//! - **Replayed:** candidates from a perturbed DI that mimics a second
//!   performance (±2 dB gain, 10–40 ms later, each snippet's window ±150 ms).
//!
//! Prints win rates (true rig better than the near miss) per class and per
//! feature, and writes `summary.json` and `records.jsonl` to the output dir.
//!
//! cargo run --release --example tonematch_eval -- [--quick] [--takes N] [--out DIR]
use pedal_engine::{
    EngineState,
    audio_file::{AudioFile, resample},
    capture_info,
    dsp::{MonoProcessor, RealtimeTelemetry},
    pedalboard,
    tone_match::{self, Features, Mode, PART_NAMES},
};
use serde_json::json;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

const RATE: u32 = 48_000;
const HZ: f32 = RATE as f32;
const THREADS: usize = 16;
const MAX_SECONDS: f32 = 60.0;
/// Audio rendered before each snippet so the rig settles.
const PREROLL_SECONDS: f32 = 1.0;
const SNIPPETS: usize = 4;
const LOUD_SECONDS: f32 = 2.0;
const BLOCK: usize = 64;

/// SplitMix64: a small seeded generator (no crate needed).
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    fn range(&mut self, low: f32, high: f32) -> f32 {
        low + (high - low) * self.unit()
    }
    fn chance(&mut self, p: f32) -> bool {
        self.unit() < p
    }
    fn index(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
}

struct Library {
    amps: Vec<String>,
    drives: Vec<String>,
    irs: Vec<String>,
}

fn sorted_files(dir: &Path, extension: &str) -> Vec<String> {
    let mut files: Vec<String> = std::fs::read_dir(dir)
        .map(|entries| {
            entries
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|e| e == extension))
                .map(|p| p.to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    files.sort();
    files
}

fn short(path: &Option<String>) -> String {
    path.as_ref()
        .and_then(|p| {
            Path::new(p)
                .file_stem()
                .map(|s| s.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| "none".into())
}

// ---------------------------------------------------------------- rigs

/// A random rig over `base`: amp, optional drive, cab, tone stack, trim, and
/// compressor / reverb / delay each on with 40 % chance.
fn random_rig(base: &EngineState, lib: &Library, rng: &mut Rng) -> EngineState {
    let mut s = base.clone();
    s.model = Some(lib.amps[rng.index(lib.amps.len())].clone());
    s.amp_bypassed = false;
    s.pre_model = rng
        .chance(0.3)
        .then(|| lib.drives[rng.index(lib.drives.len())].clone());
    s.pre_bypassed = false;
    s.pedal_drive_db = rng.range(-6.0, 12.0);
    s.pedal_mix = 1.0;
    s.cabinet_ir = Some(lib.irs[rng.index(lib.irs.len())].clone());
    s.cabinet_enabled = true;
    s.cabinet_low_cut_hz = 0.0;
    s.cabinet_high_cut_hz = 0.0;
    s.amp_bass_db = rng.range(-6.0, 6.0);
    s.amp_mid_db = rng.range(-6.0, 6.0);
    s.amp_treble_db = rng.range(-6.0, 6.0);
    s.input_trim_db = rng.range(-6.0, 6.0);
    s.compressor_enabled = rng.chance(0.4);
    s.compressor_visible = s.compressor_enabled;
    s.compressor_threshold_db = rng.range(-40.0, -10.0);
    s.compressor_ratio = rng.range(2.0, 10.0);
    s.compressor_attack_ms = rng.range(1.0, 30.0);
    s.compressor_release_ms = rng.range(50.0, 300.0);
    s.reverb_enabled = rng.chance(0.4);
    s.reverb_visible = s.reverb_enabled;
    s.reverb_decay_seconds = rng.range(0.5, 6.0);
    s.reverb_mix = rng.range(0.1, 0.5);
    s.delay_enabled = rng.chance(0.4);
    s.delay_visible = s.delay_enabled;
    s.delay_time_ms = rng.range(80.0, 800.0);
    s.delay_feedback = rng.range(0.0, 0.6);
    s.delay_mix = rng.range(0.1, 0.5);
    // Adaptive cleanup and time-varying effects stay off.
    s.demud_enabled = false;
    s.dehiss_enabled = false;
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
    s
}

/// One near miss: (class, label, rig).
type NearMiss = (&'static str, String, EngineState);

fn near_misses(truth: &EngineState, lib: &Library, rng: &mut Rng) -> Vec<NearMiss> {
    let mut out: Vec<NearMiss> = Vec::new();
    let mut with = |class: &'static str, label: String, change: &dyn Fn(&mut EngineState)| {
        let mut s = truth.clone();
        change(&mut s);
        out.push((class, label, s));
    };
    if truth.model.is_some() {
        let mut others: Vec<&String> = lib
            .amps
            .iter()
            .filter(|a| Some(*a) != truth.model.as_ref())
            .collect();
        for _ in 0..8.min(others.len()) {
            let amp = others.swap_remove(rng.index(others.len())).clone();
            with("amp", short(&Some(amp.clone())), &|s| {
                s.model = Some(amp.clone())
            });
        }
    }
    if truth.cabinet_ir.is_some() {
        for ir in lib
            .irs
            .iter()
            .filter(|i| Some(*i) != truth.cabinet_ir.as_ref())
        {
            with("cab", short(&Some(ir.clone())), &|s| {
                s.cabinet_ir = Some(ir.clone())
            });
        }
    }
    for delta in [-3.0f32, 3.0] {
        with("tone_bass", format!("bass {delta:+}"), &|s| {
            s.amp_bass_db += delta
        });
        with("tone_mid", format!("mid {delta:+}"), &|s| {
            s.amp_mid_db += delta
        });
        with("tone_treble", format!("treble {delta:+}"), &|s| {
            s.amp_treble_db += delta
        });
    }
    for delta in [-6.0f32, -3.0, 3.0, 6.0] {
        let class = if delta.abs() < 4.0 { "trim3" } else { "trim6" };
        with(class, format!("trim {delta:+}"), &|s| {
            s.input_trim_db += delta
        });
    }
    if truth.pre_model.is_some() {
        with("drive", "drive removed".into(), &|s| s.pre_model = None);
    } else {
        let drive = lib.drives[rng.index(lib.drives.len())].clone();
        with(
            "drive",
            format!("drive added {}", short(&Some(drive.clone()))),
            &|s| {
                s.pre_model = Some(drive.clone());
                s.pre_bypassed = false;
                s.pedal_drive_db = 0.0;
                s.pedal_mix = 1.0;
            },
        );
    }
    with("compressor", "compressor toggled".into(), &|s| {
        if s.compressor_enabled {
            s.compressor_enabled = false;
        } else {
            s.compressor_enabled = true;
            s.compressor_visible = true;
            s.compressor_threshold_db = -30.0;
            s.compressor_ratio = 4.0;
            s.compressor_attack_ms = 5.0;
            s.compressor_release_ms = 150.0;
        }
    });
    if truth.reverb_enabled {
        for delta in [-0.15f32, 0.15] {
            let mix = (truth.reverb_mix + delta).clamp(0.0, 1.0);
            if (mix - truth.reverb_mix).abs() > 0.05 {
                with("reverb_mix", format!("reverb mix {mix:.2}"), &|s| {
                    s.reverb_mix = mix
                });
            }
        }
        with("reverb_toggle", "reverb off".into(), &|s| {
            s.reverb_enabled = false
        });
    } else {
        with("reverb_toggle", "reverb on".into(), &|s| {
            s.reverb_enabled = true;
            s.reverb_visible = true;
            s.reverb_decay_seconds = 2.5;
            s.reverb_mix = 0.25;
        });
    }
    if truth.delay_enabled {
        with("delay_toggle", "delay off".into(), &|s| {
            s.delay_enabled = false
        });
        with("delay_time", "delay time x1.5".into(), &|s| {
            s.delay_time_ms = (s.delay_time_ms * 1.5).min(1_800.0)
        });
    } else {
        with("delay_toggle", "delay on".into(), &|s| {
            s.delay_enabled = true;
            s.delay_visible = true;
            s.delay_time_ms = 360.0;
            s.delay_feedback = 0.35;
            s.delay_mix = 0.25;
        });
    }
    if truth.cabinet_ir.is_some() {
        with("cab_cut", "low cut moved".into(), &|s| {
            s.cabinet_low_cut_hz = if s.cabinet_low_cut_hz > 0.0 {
                (s.cabinet_low_cut_hz * 1.5).min(500.0)
            } else {
                120.0
            }
        });
        with("cab_cut", "high cut moved".into(), &|s| {
            s.cabinet_high_cut_hz = if s.cabinet_high_cut_hz > 0.0 {
                (s.cabinet_high_cut_hz * 0.7).max(1_000.0)
            } else {
                6_000.0
            }
        });
    }
    out
}

// ---------------------------------------------------------------- snippets

/// RMS level (dB) per 50 ms.
fn levels(di: &[f32]) -> Vec<f32> {
    di.chunks(RATE as usize / 20)
        .map(|c| {
            let p = c.iter().map(|s| f64::from(*s).powi(2)).sum::<f64>() / c.len() as f64;
            (10.0 * p.max(1e-20).log10()) as f32
        })
        .collect()
}

/// Temporary snippet choice (until milestone 3): the loudest note that stops
/// (falls 20 dB and stays down 1 s) as a tail snippet if there is one, then
/// the loudest non-overlapping 2 s windows; skips silence. Deterministic.
fn choose_snippets(di: &[f32]) -> Vec<(f32, f32)> {
    let hop = 0.05;
    let env = levels(di);
    let length = di.len() as f32 / HZ;
    let peak = env.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let mut chosen: Vec<(f32, f32)> = Vec::new();
    let mut best: Option<(f32, f32)> = None; // (level, stop time)
    for i in 10..env.len().saturating_sub(24) {
        let note = env[i - 10..=i]
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        let after = env[i + 2..i + 22]
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        let stop = (i + 1) as f32 * hop;
        if note >= peak - 15.0
            && after <= note - 20.0
            && stop - 1.5 >= 0.4
            && stop + 1.2 <= length
            && best.is_none_or(|(l, _)| note > l + 0.5)
        {
            best = Some((note, stop));
        }
    }
    if let Some((_, stop)) = best {
        chosen.push((stop - 1.5, stop + 1.2));
    }
    let per = (LOUD_SECONDS / hop) as usize;
    let mut windows: Vec<(f32, usize)> = (0..env.len().saturating_sub(per))
        .step_by(5)
        .filter(|&i| i as f32 * hop >= 0.4 && (i + per) as f32 * hop <= length - 0.4)
        .map(|i| {
            let p = env[i..i + per]
                .iter()
                .map(|l| 10f32.powf(l / 10.0))
                .sum::<f32>()
                / per as f32;
            (10.0 * p.max(1e-20).log10(), i)
        })
        .collect();
    windows.sort_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1)));
    for (level, i) in windows {
        if chosen.len() >= SNIPPETS || level < peak - 30.0 {
            break;
        }
        let (a, b) = (i as f32 * hop, i as f32 * hop + LOUD_SECONDS);
        if chosen.iter().all(|(c, d)| b <= *c || a >= *d) {
            chosen.push((a, b));
        }
    }
    chosen.sort_by(|a, b| a.0.total_cmp(&b.0));
    chosen
}

// ---------------------------------------------------------------- render

/// Renders each window of `di` (seconds) with [`PREROLL_SECONDS`] before it,
/// all through one rig instance in turn; returns the windows' output (mono).
fn render(
    state: &EngineState,
    di: &[f32],
    windows: &[(f32, f32)],
) -> Result<Vec<Vec<f32>>, String> {
    let mut rig = pedalboard::rig(
        &pedalboard::render_state(state),
        RATE,
        Arc::new(RealtimeTelemetry::default()),
    )?;
    let mut out = Vec::new();
    for &(start, end) in windows {
        let a = ((start * HZ) as usize).min(di.len());
        let b = ((end * HZ) as usize).clamp(a, di.len());
        let from = a.saturating_sub((PREROLL_SECONDS * HZ) as usize);
        let mut input = di[from..b].to_vec();
        let mut frames = vec![[0.0f32; 2]; input.len()];
        for (block, o) in input.chunks_mut(BLOCK).zip(frames.chunks_mut(BLOCK)) {
            rig.process_stereo(block, o);
        }
        out.push(tone_match::downmix(&frames[a - from..]));
    }
    Ok(out)
}

// ---------------------------------------------------------------- units

/// A replayed performance: the DI `gain_db` louder and `delay_ms` later, and
/// each snippet's window moved by its jitter.
struct Perturbation {
    gain_db: f32,
    delay_ms: f32,
    jitter_ms: Vec<f32>,
}

struct Unit {
    take: String,
    rig_kind: &'static str,
    rig_name: String,
    truth: EngineState,
    near: Vec<NearMiss>,
    di: Arc<Vec<f32>>,
    replayed_di: Arc<Vec<f32>>,
    snippets: Vec<(f32, f32)>,
    replayed_windows: Vec<(f32, f32)>,
    perturbation: Perturbation,
    /// The true rig's render of the snippets (rendered first, in parallel).
    target_audio: Vec<Vec<f32>>,
    /// Its features while the unit's jobs run.
    target: Mutex<Option<Arc<Vec<Features>>>>,
    remaining: AtomicUsize,
}

#[derive(Clone)]
struct Outcome {
    unit: usize,
    /// None = the true rig.
    near: Option<usize>,
    mode: Mode,
    total: f64,
    parts: [f64; 7],
}

fn load_take(path: &Path) -> Result<Vec<f32>, String> {
    let audio = AudioFile::load(path)?;
    let mut mono = audio.mono();
    if audio.sample_rate != RATE {
        mono = resample(&mono, 1, audio.sample_rate, RATE)?;
    }
    mono.truncate((MAX_SECONDS * HZ) as usize);
    Ok(mono)
}

fn parallel<T: Send>(count: usize, job: impl Fn(usize) -> T + Sync) -> Vec<T> {
    let next = AtomicUsize::new(0);
    let results: Mutex<Vec<Option<T>>> = Mutex::new((0..count).map(|_| None).collect());
    std::thread::scope(|scope| {
        for _ in 0..THREADS.min(count) {
            scope.spawn(|| {
                loop {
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
    results
        .into_inner()
        .expect("results")
        .into_iter()
        .map(|r| r.expect("every job ran"))
        .collect()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let quick = args.iter().any(|a| a == "--quick");
    // Per-snippet features of each replayed true rig, for diagnosis.
    let detail = args.iter().any(|a| a == "--detail");
    let value = |flag: &str| {
        args.iter()
            .position(|a| a == flag)
            .and_then(|i| args.get(i + 1).cloned())
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let out_dir = PathBuf::from(value("--out").unwrap_or_else(|| {
        "/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch".into()
    }));
    std::fs::create_dir_all(&out_dir).expect("output dir");
    let started = Instant::now();

    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let mut base: EngineState = std::fs::read_to_string(root.join(".pedal-dev/engine-state.json"))
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    base.sample_rate = RATE;
    base.tuner_enabled = false;
    base.metronome_enabled = false;

    let mut lib = Library {
        amps: Vec::new(),
        drives: Vec::new(),
        irs: sorted_files(&root.join("data/irs"), "wav"),
    };
    for model in sorted_files(&root.join("data/models"), "nam") {
        if capture_info::gear_type(Path::new(&model)).as_deref() == Some("pedal") {
            lib.drives.push(model);
        } else {
            lib.amps.push(model);
        }
    }
    println!(
        "library: {} amps, {} drives, {} cabs; {} presets",
        lib.amps.len(),
        lib.drives.len(),
        lib.irs.len(),
        store.presets.len()
    );

    let mut takes: Vec<PathBuf> = sorted_files(&root.join(".pedal-dev/riffs"), "wav")
        .into_iter()
        .filter(|p| p.ends_with("-clean.wav"))
        .map(PathBuf::from)
        .collect();
    let limit = value("--takes")
        .and_then(|v| v.parse().ok())
        .unwrap_or(if quick { 8 } else { usize::MAX });
    if limit < takes.len() {
        let step = takes.len() as f32 / limit as f32;
        takes = (0..limit)
            .map(|i| takes[(i as f32 * step) as usize].clone())
            .collect();
    }

    // Phase 1: takes, snippets, rigs, near misses.
    let mut failed = Vec::new();
    let mut units: Vec<Unit> = Vec::new();
    for (t, path) in takes.iter().enumerate() {
        let name = path
            .file_name()
            .unwrap()
            .to_string_lossy()
            .replace("-clean.wav", "");
        let di = match load_take(path) {
            Ok(di) => Arc::new(di),
            Err(e) => {
                failed.push(format!("{name}: {e}"));
                continue;
            }
        };
        let snippets = choose_snippets(&di);
        if snippets.is_empty() {
            failed.push(format!("{name}: no playing found"));
            continue;
        }
        let mut rng = Rng(0x70AE_5EED ^ (t as u64 * 7919));
        let mut preset_state = base.clone();
        let preset = &store.presets[t % store.presets.len()];
        preset.rig.apply_to(&mut preset_state);
        preset_state.sample_rate = RATE;
        for p in [
            &mut preset_state.pre_model,
            &mut preset_state.model,
            &mut preset_state.cabinet_ir,
        ] {
            if p.as_ref().is_some_and(|p| !Path::new(p).exists()) {
                *p = None;
            }
        }
        let random_state = random_rig(&base, &lib, &mut rng);
        for (kind, rig_name, truth) in [
            ("preset", preset.name.clone(), preset_state),
            (
                "random",
                format!(
                    "{} / {}",
                    short(&random_state.model),
                    short(&random_state.cabinet_ir)
                ),
                random_state,
            ),
        ] {
            let near = near_misses(&truth, &lib, &mut rng);
            let perturbation = Perturbation {
                gain_db: rng.range(-2.0, 2.0),
                delay_ms: rng.range(10.0, 40.0),
                jitter_ms: snippets.iter().map(|_| rng.range(-150.0, 150.0)).collect(),
            };
            let gain = 10f32.powf(perturbation.gain_db / 20.0);
            let delay = (perturbation.delay_ms / 1000.0 * HZ) as usize;
            let replayed_di: Vec<f32> = std::iter::repeat_n(0.0, delay)
                .chain(di.iter().map(|s| s * gain))
                .collect();
            let replayed_windows = snippets
                .iter()
                .zip(&perturbation.jitter_ms)
                .map(|((a, b), j)| ((a + j / 1000.0).max(0.0), (b + j / 1000.0).max(0.0)))
                .collect();
            let jobs = 2 * (near.len() + 1);
            units.push(Unit {
                take: name.clone(),
                rig_kind: kind,
                rig_name,
                truth,
                near,
                di: Arc::clone(&di),
                replayed_di: Arc::new(replayed_di),
                snippets: snippets.clone(),
                replayed_windows,
                perturbation,
                target_audio: Vec::new(),
                target: Mutex::new(None),
                remaining: AtomicUsize::new(jobs),
            });
        }
    }
    for f in &failed {
        println!("skipped {f}");
    }

    // Phase 2: one job per (unit, candidate, mode), unit by unit, so only a
    // few targets are held at once.
    let mut jobs: Vec<(usize, Option<usize>, Mode)> = Vec::new();
    for (u, unit) in units.iter().enumerate() {
        for near in std::iter::once(None).chain((0..unit.near.len()).map(Some)) {
            for mode in [Mode::Exact, Mode::Replayed] {
                jobs.push((u, near, mode));
            }
        }
    }
    println!(
        "{} takes, {} true rigs, {} renders",
        takes.len() - failed.len(),
        units.len(),
        jobs.len() + units.len()
    );
    let renders = AtomicUsize::new(0);
    let done = AtomicUsize::new(0);
    let render_started = Instant::now();
    let targets = parallel(units.len(), |u| {
        renders.fetch_add(1, Ordering::Relaxed);
        render(&units[u].truth, &units[u].di, &units[u].snippets)
    });
    for (unit, target) in units.iter_mut().zip(targets) {
        match target {
            Ok(audio) => unit.target_audio = audio,
            Err(e) => eprintln!("{} {}: target failed: {e}", unit.take, unit.rig_name),
        }
    }
    eprintln!(
        "  targets rendered in {:.1} s",
        render_started.elapsed().as_secs_f64()
    );
    let outcomes: Vec<Option<Outcome>> = parallel(jobs.len(), |j| {
        let (u, near, mode) = jobs[j];
        let unit = &units[u];
        let target = {
            let mut slot = unit.target.lock().expect("target");
            if unit.target_audio.is_empty() {
                return None;
            }
            if slot.is_none() {
                *slot = Some(Arc::new(
                    unit.target_audio
                        .iter()
                        .map(|a| Features::analyze(a))
                        .collect(),
                ));
            }
            Arc::clone(slot.as_ref().unwrap())
        };
        let state = near.map_or(&unit.truth, |n| &unit.near[n].2);
        let (di, windows) = match mode {
            Mode::Exact => (&unit.di, &unit.snippets),
            Mode::Replayed => (&unit.replayed_di, &unit.replayed_windows),
        };
        let result = render(state, di, windows);
        renders.fetch_add(1, Ordering::Relaxed);
        let outcome = result.ok().map(|audio| {
            let candidate: Vec<Features> = audio.iter().map(|a| Features::analyze(a)).collect();
            let s = tone_match::score_features(target.iter().zip(&candidate), mode);
            if detail && near.is_none() && mode == Mode::Replayed {
                let mut text = format!("{} / {}\n", unit.take, unit.rig_name);
                for ((t, c), p) in target.iter().zip(&candidate).zip(&s.per_snippet) {
                    text.push_str(&format!(
                        "  parts {:?}\n   target {:?} tail {:?}\n   replay {:?} tail {:?}\n",
                        p.parts.to_array().map(|v| (v * 100.0).round() / 100.0),
                        t.dynamics,
                        t.tail.as_ref().map(|t| (t.offset_seconds, t.echo)),
                        c.dynamics,
                        c.tail.as_ref().map(|t| (t.offset_seconds, t.echo)),
                    ));
                }
                eprint!("{text}");
            }
            Outcome {
                unit: u,
                near,
                mode,
                total: s.total,
                parts: s.parts.to_array(),
            }
        });
        if unit.remaining.fetch_sub(1, Ordering::AcqRel) == 1 {
            *unit.target.lock().expect("target") = None;
        }
        let d = done.fetch_add(1, Ordering::Relaxed) + 1;
        if d.is_multiple_of(200) {
            eprintln!(
                "  {d}/{} jobs, {:.1} renders/s",
                jobs.len(),
                renders.load(Ordering::Relaxed) as f64 / render_started.elapsed().as_secs_f64()
            );
        }
        outcome
    });
    let render_seconds = render_started.elapsed().as_secs_f64();
    let total_renders = renders.load(Ordering::Relaxed);

    // Pair each near miss with the true rig of its unit and mode.
    let mut truth: BTreeMap<(usize, &str), Outcome> = BTreeMap::new();
    let mode_name = |m: Mode| match m {
        Mode::Exact => "exact",
        Mode::Replayed => "replayed",
    };
    for o in outcomes.iter().flatten() {
        if o.near.is_none() {
            truth.insert((o.unit, mode_name(o.mode)), o.clone());
        }
    }
    let mut records = String::new();
    // (class, mode) -> [n, wins, ties, per-feature wins x7, per-feature ties x7, margins]
    #[derive(Default)]
    struct Tally {
        n: usize,
        wins: usize,
        ties: usize,
        feature_wins: [usize; 7],
        feature_ties: [usize; 7],
        margins: Vec<f64>,
    }
    let mut tallies: BTreeMap<(String, &str), Tally> = BTreeMap::new();
    let mut exact_true_max = 0.0f64;
    // A near miss that renders exactly like the truth from the same DI (a
    // change with no effect, such as a compressor that never engages, or a
    // cab change on a rig with the cab off) is not a near miss: left out.
    let no_ops: std::collections::BTreeSet<(usize, usize)> = outcomes
        .iter()
        .flatten()
        .filter(|o| o.mode == Mode::Exact && o.parts.iter().all(|p| *p == 0.0))
        .filter_map(|o| Some((o.unit, o.near?)))
        .collect();
    let mut no_op_labels: Vec<String> = no_ops
        .iter()
        .map(|(u, n)| {
            format!(
                "{} / {}: {}",
                units[*u].take, units[*u].rig_name, units[*u].near[*n].1
            )
        })
        .collect();
    no_op_labels.sort();
    for o in outcomes.iter().flatten() {
        if o.near.is_some_and(|n| no_ops.contains(&(o.unit, n))) {
            continue;
        }
        let Some(n) = o.near else {
            if o.mode == Mode::Exact {
                exact_true_max = exact_true_max.max(o.total);
            }
            continue;
        };
        let mode = mode_name(o.mode);
        let Some(t) = truth.get(&(o.unit, mode)) else {
            continue;
        };
        let unit = &units[o.unit];
        let (class, label, _) = &unit.near[n];
        // A trim near miss whose net input level is closer to the target's
        // than the replayed truth's (the replay's gain moved the other way).
        let mut class = class.to_string();
        if mode == "replayed" && class.starts_with("trim") {
            let delta: f32 = label.trim_start_matches("trim ").parse().unwrap_or(0.0);
            let g = unit.perturbation.gain_db;
            if (g + delta).abs() < g.abs() {
                class.push_str("_closer");
            }
        }
        records.push_str(
            &json!({
                "take": unit.take, "rig_kind": unit.rig_kind, "rig": unit.rig_name,
                "class": class, "label": label, "mode": mode,
                "gain_db": unit.perturbation.gain_db,
                "true_total": t.total, "true_parts": t.parts,
                "near_total": o.total, "near_parts": o.parts,
            })
            .to_string(),
        );
        records.push('\n');
        for key in [class.clone(), "ALL".to_string()] {
            let tally = tallies.entry((key, mode)).or_default();
            tally.n += 1;
            if o.total > t.total {
                tally.wins += 1;
            } else if o.total == t.total {
                tally.ties += 1;
            }
            for f in 0..7 {
                if o.parts[f] > t.parts[f] {
                    tally.feature_wins[f] += 1;
                } else if o.parts[f] == t.parts[f] {
                    tally.feature_ties[f] += 1;
                }
            }
            tally.margins.push(o.total - t.total);
        }
    }

    let pct = |a: usize, n: usize| 100.0 * a as f64 / n.max(1) as f64;
    let median = |v: &[f64]| {
        let mut v = v.to_vec();
        v.sort_by(f64::total_cmp);
        v.get(v.len() / 2).copied().unwrap_or(0.0)
    };
    let mut summary = Vec::new();
    for mode in ["exact", "replayed"] {
        println!(
            "\n== {mode}: win rate of the true rig; each feature alone (over the pairs it separates) =="
        );
        print!(
            "{:22} {:>5} {:>7} {:>6} {:>8}",
            "class", "n", "win%", "tie%", "margin"
        );
        for name in PART_NAMES {
            print!(" {:>9}", &name[..name.len().min(9)]);
        }
        println!();
        for ((class, m), t) in &tallies {
            if *m != mode {
                continue;
            }
            print!(
                "{:22} {:>5} {:>7.1} {:>6.1} {:>8.3}",
                class,
                t.n,
                pct(t.wins, t.n),
                pct(t.ties, t.n),
                median(&t.margins)
            );
            // Each feature alone, over the pairs it tells apart (the tail
            // only exists where the target has a clean stop).
            for f in 0..7 {
                print!(" {:>9.1}", pct(t.feature_wins[f], t.n - t.feature_ties[f]));
            }
            println!();
            summary.push(json!({
                "mode": mode, "class": class, "n": t.n,
                "win_rate": pct(t.wins, t.n), "tie_rate": pct(t.ties, t.n),
                "median_margin": median(&t.margins),
                "feature_win_rates": PART_NAMES.iter().enumerate()
                    .map(|(f, name)| (name.to_string(), json!(pct(t.feature_wins[f], t.n - t.feature_ties[f]))))
                    .collect::<serde_json::Map<_, _>>(),
                "feature_tie_rates": PART_NAMES.iter().enumerate()
                    .map(|(f, name)| (name.to_string(), json!(pct(t.feature_ties[f], t.n))))
                    .collect::<serde_json::Map<_, _>>(),
            }));
        }
    }
    let total_seconds = started.elapsed().as_secs_f64();
    println!(
        "\n{} renders in {:.1} s ({:.2} renders/s on {} threads); total {:.1} s; \
         largest exact true-rig score {:.2e}",
        total_renders,
        render_seconds,
        total_renders as f64 / render_seconds,
        THREADS,
        total_seconds,
        exact_true_max
    );
    let snippet_seconds: f32 = units
        .iter()
        .map(|u| {
            u.snippets
                .iter()
                .map(|(a, b)| b - a + PREROLL_SECONDS)
                .sum::<f32>()
        })
        .sum::<f32>()
        / units.len().max(1) as f32;
    let doc = json!({
        "takes": takes.len() - failed.len(),
        "skipped": failed,
        "true_rigs": units.len(),
        "renders": total_renders,
        "render_seconds": render_seconds,
        "renders_per_second": total_renders as f64 / render_seconds,
        "rendered_seconds_per_render": snippet_seconds,
        "threads": THREADS,
        "total_seconds": total_seconds,
        "exact_true_max": exact_true_max,
        "no_op_near_misses": no_op_labels,
        "weights_exact": tone_match::WEIGHTS_EXACT,
        "weights_replayed": tone_match::WEIGHTS_REPLAYED,
        "parts": PART_NAMES,
        "results": summary,
        "units": units.iter().map(|u| json!({
            "take": u.take, "kind": u.rig_kind, "rig": u.rig_name,
            "snippets": u.snippets, "near_misses": u.near.len(),
            "gain_db": u.perturbation.gain_db, "delay_ms": u.perturbation.delay_ms,
            "jitter_ms": u.perturbation.jitter_ms,
            "drive": short(&u.truth.pre_model), "compressor": u.truth.compressor_enabled,
            "reverb": u.truth.reverb_enabled, "delay": u.truth.delay_enabled,
        })).collect::<Vec<_>>(),
    });
    std::fs::write(
        out_dir.join("summary.json"),
        serde_json::to_string_pretty(&doc).unwrap(),
    )
    .expect("summary");
    std::fs::write(out_dir.join("records.jsonl"), records).expect("records");
    println!(
        "{} near misses had no effect and were left out",
        no_ops.len()
    );
    println!("wrote {}", out_dir.display());
}
