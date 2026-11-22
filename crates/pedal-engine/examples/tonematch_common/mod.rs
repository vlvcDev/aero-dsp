//! Shared by `tonematch_eval` (milestone 1) and `tonematch_search`
//! (milestone 2): the Riff Vault takes, their snippets, and the seeded true
//! rigs, so both judge the same cases.
#![allow(dead_code)]
use pedal_engine::{
    EngineState,
    audio_file::{AudioFile, resample},
    capture_info,
    dsp::{MonoProcessor, RealtimeTelemetry},
    pedalboard,
    presets::PresetStore,
    tone_match,
};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

pub const RATE: u32 = 48_000;
pub const HZ: f32 = RATE as f32;
pub const THREADS: usize = 16;
pub const MAX_SECONDS: f32 = 60.0;
/// Audio rendered before each snippet so the rig settles.
pub const PREROLL_SECONDS: f32 = 1.0;
pub const SNIPPETS: usize = 4;
pub const LOUD_SECONDS: f32 = 2.0;
pub const BLOCK: usize = 64;

/// SplitMix64: a small seeded generator (no crate needed).
pub struct Rng(pub u64);
impl Rng {
    pub fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    pub fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    pub fn range(&mut self, low: f32, high: f32) -> f32 {
        low + (high - low) * self.unit()
    }
    pub fn chance(&mut self, p: f32) -> bool {
        self.unit() < p
    }
    pub fn index(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
}

pub struct Library {
    pub amps: Vec<String>,
    pub drives: Vec<String>,
    pub irs: Vec<String>,
}

pub fn sorted_files(dir: &Path, extension: &str) -> Vec<String> {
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

pub fn short(path: &Option<String>) -> String {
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
pub fn random_rig(base: &EngineState, lib: &Library, rng: &mut Rng) -> EngineState {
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
pub type NearMiss = (&'static str, String, EngineState);

pub fn near_misses(truth: &EngineState, lib: &Library, rng: &mut Rng) -> Vec<NearMiss> {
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
pub fn levels(di: &[f32]) -> Vec<f32> {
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
pub fn choose_snippets(di: &[f32]) -> Vec<(f32, f32)> {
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
pub fn render(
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
pub struct Perturbation {
    pub gain_db: f32,
    pub delay_ms: f32,
    pub jitter_ms: Vec<f32>,
}

pub fn load_take(path: &Path) -> Result<Vec<f32>, String> {
    let audio = AudioFile::load(path)?;
    let mut mono = audio.mono();
    if audio.sample_rate != RATE {
        mono = resample(&mono, 1, audio.sample_rate, RATE)?;
    }
    mono.truncate((MAX_SECONDS * HZ) as usize);
    Ok(mono)
}

pub fn parallel<T: Send>(count: usize, job: impl Fn(usize) -> T + Sync) -> Vec<T> {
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

/// The library milestone 1 draws true rigs from: amps and drives from
/// data/models (drives by NAM metadata), cabs from data/irs (top level).
pub fn library(root: &Path) -> Library {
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
    lib
}

/// The base state milestone 1 renders over.
pub fn base_state(root: &Path) -> EngineState {
    let mut base: EngineState = std::fs::read_to_string(root.join(".pedal-dev/engine-state.json"))
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    base.sample_rate = RATE;
    base.tuner_enabled = false;
    base.metronome_enabled = false;
    base
}

/// The Riff Vault clean takes (all, or `limit` spread evenly).
pub fn takes(root: &Path, limit: usize) -> Vec<PathBuf> {
    takes_indexed(root, limit)
        .into_iter()
        .map(|(_, p)| p)
        .collect()
}

/// [`takes`], each with its index among all the takes.
pub fn takes_indexed(root: &Path, limit: usize) -> Vec<(usize, PathBuf)> {
    let takes: Vec<PathBuf> = sorted_files(&root.join(".pedal-dev/riffs"), "wav")
        .into_iter()
        .filter(|p| p.ends_with("-clean.wav"))
        .map(PathBuf::from)
        .collect();
    if limit < takes.len() {
        let step = takes.len() as f32 / limit as f32;
        (0..limit)
            .map(|i| {
                let k = (i as f32 * step) as usize;
                (k, takes[k].clone())
            })
            .collect()
    } else {
        takes.into_iter().enumerate().collect()
    }
}

/// One true rig of a take, with its near misses and the replayed
/// performance's perturbation (drawn in milestone 1's order).
pub struct TrueRig {
    pub kind: &'static str,
    pub name: String,
    pub truth: EngineState,
    pub near: Vec<NearMiss>,
    pub perturbation: Perturbation,
    pub replayed_di: Vec<f32>,
    pub replayed_windows: Vec<(f32, f32)>,
}

/// Take `t`'s two true rigs: preset `t` (mod the number of presets) and a
/// seeded random rig.
pub fn true_rigs(
    t: usize,
    base: &EngineState,
    store: &PresetStore,
    lib: &Library,
    di: &[f32],
    snippets: &[(f32, f32)],
) -> Vec<TrueRig> {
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
    let random_state = random_rig(base, lib, &mut rng);
    let mut out = Vec::new();
    for (kind, name, truth) in [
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
        let near = near_misses(&truth, lib, &mut rng);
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
        out.push(TrueRig {
            kind,
            name,
            truth,
            near,
            perturbation,
            replayed_di,
            replayed_windows,
        });
    }
    out
}
