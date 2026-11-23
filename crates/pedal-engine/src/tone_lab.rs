//! Tone Lab: what-if, explain and shape queries over one recorded take.
//!
//! It is organised as a small query engine (docs/tone-lab.md):
//! - **Base data:** the clean take and the rig settings.
//! - **Materialized views:** the raw output of each NAM capture, recorded once
//!   while rendering the take through the rig as it is.
//! - **Dependency analysis** ([`plan_for`]): a what-if is answered from the
//!   latest view its changes leave valid. That is bit-identical to a full
//!   render but skips the captures, the expensive part.
//! - **Algebraic estimates** ([`ToneLab::estimate_tone_stack`]): the tone stack
//!   is linear, so its effect on the stored output spectrum is computed
//!   directly, in well under a millisecond.
//! - **Explain:** Shapley attribution of each tone attribute to the parts of
//!   the rig, from what-ifs that switch parts off.
//! - **Shape:** a search for settings that move several attributes at once in
//!   the directions asked for, returning a few different candidate tones.
//!   Linear controls (tone stack, amp EQ) are searched on estimated spectra;
//!   the best candidates are then rendered exactly.

use crate::{
    EngineState,
    dsp::{MonoProcessor, RealtimeTelemetry},
    nam_oversampling::OversampledNam,
    pedalboard, rig,
    units::{CustomNam, NamLoader, NamModel},
};
use nam_bridge::{ModelMetadata, alignment::AlignmentEstimate};
use rustfft::{FftPlanner, num_complex::Complex32};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Instant;

pub const RATE: u32 = 48_000;
const BLOCK: usize = 64;
/// Length of the analysed excerpt: the loudest stretch of the take.
pub const WINDOW_SECONDS: f32 = 8.0;
/// Below this RMS (about −60 dBFS) the loudest stretch is taken as silence.
const SILENCE_RMS: f64 = 0.001;
/// Up to this many parts, Explain computes exact Shapley values (2^n what-ifs).
const EXACT_PARTS: usize = 7;

/// How a what-if is answered, cheapest first.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Plan {
    /// Both captures replayed from their stored outputs.
    AmpView,
    /// The pedal capture replayed; the amp capture re-run.
    PedalView,
    /// Everything re-rendered.
    Full,
}

/// Settings that neither capture's input depends on: changing them leaves
/// both stored outputs valid. Anything not listed here or in [`BETWEEN`] forces
/// a full render, so an unknown or new setting is always handled safely.
const AFTER_AMP: &[&str] = &[
    "amp_bass_db",
    "amp_mid_db",
    "amp_treble_db",
    "amp_volume_db",
    "cabinet_enabled",
    "cabinet_ir",
    "cabinet_folder",
    "cabinet_gain_db",
    "cabinet_low_cut_hz",
    "cabinet_high_cut_hz",
    "gate_enabled",
    "gate_threshold_db",
    "gate_hysteresis_db",
    "gate_hold_ms",
    "gate_release_ms",
    "gate_range_db",
    "demud_enabled",
    "demud_visible",
    "demud_threshold_db",
    "demud_frequency_hz",
    "demud_range_db",
    "dehiss_enabled",
    "dehiss_visible",
    "gate_visible",
    "compressor_visible",
    "dehiss_threshold_db",
    "dehiss_frequency_hz",
    "dehiss_range_db",
    "eq_enabled",
    "eq_visible",
    "eq_low_db",
    "eq_mid_db",
    "eq_high_db",
    "chorus_enabled",
    "chorus_visible",
    "chorus_rate_hz",
    "chorus_depth",
    "chorus_mix",
    "flanger_enabled",
    "flanger_visible",
    "flanger_rate_hz",
    "flanger_depth",
    "flanger_feedback",
    "flanger_mix",
    "tremolo_enabled",
    "tremolo_visible",
    "tremolo_rate_hz",
    "tremolo_depth",
    "delay_enabled",
    "delay_visible",
    "delay_time_ms",
    "delay_feedback",
    "delay_mix",
    "delay_duck",
    "reverb_enabled",
    "reverb_visible",
    "reverb_decay_seconds",
    "reverb_mix",
    "reverb_duck",
    "harmonizer_enabled",
    "harmonizer_visible",
    "harmonizer_key",
    "harmonizer_scale",
    "harmonizer_interval",
    "harmonizer_mix",
    "rig_level_db",
    "preset",
    "preset_id",
    "preset_dirty",
    "octaver_visible",
    "looper_mode",
    "looper_visible",
    "looper_bpm",
    "looper_bars",
    "tuner_enabled",
    "metronome_enabled",
    "metronome_bpm",
    "sample_rate",
    "buffer_frames",
];
/// Settings between the pedal and amp captures: the pedal output stays valid.
const BETWEEN: &[&str] = &[
    "pedal_mix",
    "pedal_level_db",
    "pedal_align_enabled",
    "amp_tight_hz",
    "amp_eq",
    "amp_normalize_enabled",
    "model",
    "amp_bypassed",
];

/// The cheapest plan that still returns exactly what a full render would.
pub fn plan_for(base: &EngineState, next: &EngineState) -> Plan {
    let (Ok(a), Ok(b)) = (serde_json::to_value(base), serde_json::to_value(next)) else {
        return Plan::Full;
    };
    let (Some(a), Some(b)) = (a.as_object(), b.as_object()) else {
        return Plan::Full;
    };
    let mut plan = Plan::AmpView;
    for key in a.keys().chain(b.keys()) {
        if a.get(key) == b.get(key) {
            continue;
        }
        let post_eq = |v: &serde_json::Map<String, Value>| {
            v.get("amp_eq")
                .and_then(|e| e.get("pre"))
                .and_then(Value::as_bool)
                == Some(false)
        };
        let needed = if AFTER_AMP.contains(&key.as_str()) {
            Plan::AmpView
        } else if key == "amp_eq" && post_eq(a) && post_eq(b) {
            // A post EQ filters the amp capture's output: its input is unchanged.
            Plan::AmpView
        } else if BETWEEN.contains(&key.as_str()) {
            Plan::PedalView
        } else {
            Plan::Full
        };
        plan = plan.max(needed);
    }
    plan
}

/// `base` with `overrides` (setting name → value) applied.
///
/// Amp EQ controls use their flat control names (`amp_eq_band_2_gain_db`,
/// `amp_eq_enabled`), the same names the UI sends to the engine.
pub fn apply(base: &EngineState, overrides: &Map<String, Value>) -> Result<EngineState, String> {
    let mut value = serde_json::to_value(base).map_err(|e| e.to_string())?;
    let object = value.as_object_mut().ok_or("state is not an object")?;
    let mut amp_eq = Vec::new();
    for (key, v) in overrides {
        if let Some(control) = key.strip_prefix("amp_eq_") {
            let number = v
                .as_f64()
                .or_else(|| v.as_bool().map(|b| f64::from(u8::from(b))))
                .ok_or_else(|| format!("'{key}' needs a number"))?;
            amp_eq.push((control, number as f32));
            continue;
        }
        if !object.contains_key(key) {
            return Err(format!("unknown setting '{key}'"));
        }
        object.insert(key.clone(), v.clone());
    }
    let mut state: EngineState =
        serde_json::from_value(value).map_err(|e| format!("invalid change: {e}"))?;
    for (control, number) in amp_eq {
        state
            .amp_eq
            .set_control(control, number)
            .map_err(|e| format!("amp_eq_{control}: {e}"))?;
    }
    Ok(state)
}

// ---------------------------------------------------------------- attributes

/// Tone attributes measured on the rendered output. Each band attribute
/// compares a band with its own neighbourhood (or, for body, the lows with the
/// mids and highs), so none depends on loudness and an unrelated change cannot
/// move one just by adding energy elsewhere. See docs/tone-lab.md for the
/// words each one stands for and how they were checked.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Attributes {
    /// Lows (40–150 Hz) relative to the core mids (500 Hz–2 kHz), in dB.
    /// Higher = boomier, lower = tighter.
    pub boom_db: f32,
    /// Lows and low mids (80–500 Hz) relative to 500 Hz–5 kHz, in dB.
    /// Higher = thicker / warmer, lower = thinner.
    pub body_db: f32,
    /// Low mids (200–500 Hz) relative to the core mids (500 Hz–2 kHz), in dB.
    /// Higher = muddier.
    pub mud_db: f32,
    /// Middle (600 Hz–1.6 kHz) relative to the bands either side (250–600 Hz
    /// and 1.6–4 kHz), in dB. Higher = honkier / more mid-forward, lower = more
    /// scooped.
    pub honk_db: f32,
    /// Upper mids (2–5 kHz) relative to the core mids (500 Hz–2 kHz), in dB.
    /// Higher = more bite / harsher, lower = smoother.
    pub bite_db: f32,
    /// Upper treble (5–10 kHz) relative to the presence range (1–5 kHz), in dB.
    /// Higher = fizzier.
    pub fizz_db: f32,
    /// Spectral centre of 60 Hz–10 kHz. Higher = brighter.
    pub brightness_hz: f32,
}

impl Attributes {
    pub fn to_array(self) -> [f32; 7] {
        [
            self.boom_db,
            self.body_db,
            self.mud_db,
            self.honk_db,
            self.bite_db,
            self.fizz_db,
            self.brightness_hz,
        ]
    }

    fn from_array(a: [f64; 7]) -> Self {
        Self {
            boom_db: a[0] as f32,
            body_db: a[1] as f32,
            mud_db: a[2] as f32,
            honk_db: a[3] as f32,
            bite_db: a[4] as f32,
            fizz_db: a[5] as f32,
            brightness_hz: a[6] as f32,
        }
    }
}

/// One tone attribute, as named in requests.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Attribute {
    Boom,
    Body,
    Mud,
    Honk,
    Bite,
    Fizz,
    Brightness,
}

impl Attribute {
    pub const ALL: [Attribute; 7] = [
        Attribute::Boom,
        Attribute::Body,
        Attribute::Mud,
        Attribute::Honk,
        Attribute::Bite,
        Attribute::Fizz,
        Attribute::Brightness,
    ];

    /// Which end of the spectrum the attribute leans on: +1 for the lows
    /// (more of it = darker), −1 for the highs, 0 for neither. Crowd-sourced
    /// EQ descriptions (Audealize) move the attributes on one side together,
    /// so a request on one side implies its neighbours move the same way.
    fn tilt(self) -> f32 {
        match self {
            Attribute::Boom | Attribute::Body | Attribute::Mud => 1.0,
            Attribute::Bite | Attribute::Fizz | Attribute::Brightness => -1.0,
            Attribute::Honk => 0.0,
        }
    }

    /// How `other` usually moves when this attribute goes up: +1 together,
    /// −1 opposite, 0 unrelated. More mids reads as relatively less boom, mud
    /// and bite, which are measured against the mids.
    fn implies(self, other: Attribute) -> f32 {
        use Attribute::*;
        match (self, other) {
            (Honk, Boom | Body | Mud | Bite) => -1.0,
            (Honk, _) | (_, Honk) => 0.0,
            _ => self.tilt() * other.tilt(),
        }
    }

    pub fn of(self, a: &Attributes) -> f32 {
        a.to_array()[self as usize]
    }

    /// The change from `before` to `after` in roughly noticeable steps: 1 dB
    /// for a band balance (about the smallest change of a broad spectral
    /// region that listeners notice in music), 6 % for brightness.
    pub fn steps(self, before: &Attributes, after: &Attributes) -> f32 {
        match self {
            Attribute::Brightness => {
                100.0 * (after.brightness_hz / before.brightness_hz.max(1.0)).ln() / 6.0
            }
            _ => self.of(after) - self.of(before),
        }
    }
}

/// One thing to change about the tone: an attribute and a direction.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Goal {
    pub attribute: Attribute,
    /// +1 for more of the attribute, −1 for less.
    pub direction: i8,
}

/// How far to move each goal.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Strength {
    /// About 1.5 noticeable steps.
    #[default]
    Subtle,
    /// About 3 noticeable steps.
    Strong,
}

impl Strength {
    fn steps(self) -> f32 {
        match self {
            Strength::Subtle => 1.5,
            Strength::Strong => 3.0,
        }
    }
}

const FFT: usize = 4096;

/// Average power spectrum (Hann-windowed Welch, 50% overlap) of a mono signal.
pub fn power_spectrum(signal: &[f32]) -> Vec<f64> {
    let fft = FftPlanner::<f32>::new().plan_fft_forward(FFT);
    let window: Vec<f32> = (0..FFT)
        .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / FFT as f32).cos())
        .collect();
    let mut power = vec![0.0f64; FFT / 2 + 1];
    let mut frames = 0;
    let mut buffer = vec![Complex32::new(0.0, 0.0); FFT];
    let mut start = 0;
    while start + FFT <= signal.len() {
        for (b, (s, w)) in buffer
            .iter_mut()
            .zip(signal[start..start + FFT].iter().zip(&window))
        {
            *b = Complex32::new(s * w, 0.0);
        }
        fft.process(&mut buffer);
        for (p, c) in power.iter_mut().zip(&buffer) {
            *p += f64::from(c.norm_sqr());
        }
        frames += 1;
        start += FFT / 2;
    }
    if frames > 0 {
        power.iter_mut().for_each(|p| *p /= frames as f64);
    }
    power
}

fn bin_hz(k: usize) -> f64 {
    k as f64 * f64::from(RATE) / FFT as f64
}

/// First bin at or above `hz`.
fn bin_at(hz: f64, bins: usize) -> usize {
    ((hz * FFT as f64 / f64::from(RATE)).ceil() as usize).min(bins)
}

pub fn attributes(power: &[f64]) -> Attributes {
    // One pass of running sums; each band is then a difference of two.
    let mut cumulative = Vec::with_capacity(power.len() + 1);
    let mut sum = 0.0;
    cumulative.push(0.0);
    for p in power {
        sum += p;
        cumulative.push(sum);
    }
    let bins = power.len();
    let band = |low: f64, high: f64| {
        (cumulative[bin_at(high, bins)] - cumulative[bin_at(low, bins)]).max(1e-30)
    };
    let ratio = |a: (f64, f64), b: (f64, f64)| 10.0 * (band(a.0, a.1) / band(b.0, b.1)).log10();
    let (mut weighted, mut total) = (0.0, 0.0);
    for (k, p) in power
        .iter()
        .enumerate()
        .take(bin_at(10_000.0, bins))
        .skip(bin_at(60.0, bins))
    {
        weighted += bin_hz(k) * p;
        total += p;
    }
    // Boom, mud and bite share one reference, the core mids (500 Hz–2 kHz),
    // so cutting one band never reads as more of a neighbouring one: a low cut
    // that tightens does not make the tone "muddier", and asking for tighter
    // and clearer at once is not a contradiction.
    const CORE: (f64, f64) = (500.0, 2_000.0);
    let honk_around = band(250.0, 600.0) + band(1_600.0, 4_000.0);
    Attributes::from_array([
        ratio((40.0, 150.0), CORE),
        ratio((80.0, 500.0), (500.0, 5_000.0)),
        ratio((200.0, 500.0), CORE),
        10.0 * (band(600.0, 1_600.0) / honk_around).log10(),
        ratio((2_000.0, 5_000.0), CORE),
        ratio((5_000.0, 10_000.0), (1_000.0, 5_000.0)),
        weighted / total.max(1e-30),
    ])
}

/// Integrated loudness in LUFS (ITU-R BS.1770 K-weighting at 48 kHz, both
/// channels, ungated: the excerpt is already the loudest stretch of playing).
pub fn loudness_lufs(output: &[[f32; 2]]) -> f64 {
    // (b0, b1, b2, a1, a2): high shelf, then high pass.
    const STAGES: [[f64; 5]; 2] = [
        [
            1.535_124_859_586_97,
            -2.691_696_189_406_38,
            1.198_392_810_852_85,
            -1.690_659_293_182_41,
            0.732_480_774_215_85,
        ],
        [1.0, -2.0, 1.0, -1.990_047_454_833_98, 0.990_072_250_366_21],
    ];
    let mut sum = 0.0;
    for channel in 0..2 {
        let mut state = [[0.0f64; 4]; 2];
        for frame in output {
            let mut x = f64::from(frame[channel]);
            for (c, z) in STAGES.iter().zip(state.iter_mut()) {
                let y = c[0] * x + c[1] * z[0] + c[2] * z[1] - c[3] * z[2] - c[4] * z[3];
                *z = [x, z[0], y, z[2]];
                x = y;
            }
            sum += x * x;
        }
    }
    -0.691 + 10.0 * (sum / output.len().max(1) as f64).max(1e-20).log10()
}

/// `output` scaled to the loudness of `reference`, for a fair A/B: a louder
/// clip tends to sound fuller or better regardless of its tone. The attributes
/// are level-independent, so only the listening clip is changed.
pub fn match_loudness(output: &[[f32; 2]], reference: &[[f32; 2]]) -> Vec<[f32; 2]> {
    let gain = 10f64.powf((loudness_lufs(reference) - loudness_lufs(output)) / 20.0) as f32;
    output.iter().map(|[l, r]| [l * gain, r * gain]).collect()
}

fn mono(output: &[[f32; 2]]) -> Vec<f32> {
    output.iter().map(|[l, r]| 0.5 * (l + r)).collect()
}

// ---------------------------------------------------------------- views

#[derive(Clone)]
pub(crate) struct View {
    pub(crate) data: Arc<Vec<f32>>,
    meta: Option<ModelMetadata>,
    align: Option<AlignmentEstimate>,
}

/// Where one capture's output lands while recording: its samples and the
/// capture's level data and alignment.
#[derive(Default)]
pub(crate) struct Tap {
    data: Mutex<Vec<f32>>,
    info: Mutex<(Option<ModelMetadata>, Option<AlignmentEstimate>)>,
}

/// Runs a capture and records its raw output (materializes the view).
struct Recorder {
    inner: OversampledNam,
    tap: Arc<Tap>,
}
impl MonoProcessor for Recorder {
    fn dry_wet_alignment(&self) -> Option<AlignmentEstimate> {
        self.inner.alignment()
    }
    fn model_metadata(&self) -> Option<ModelMetadata> {
        Some(self.inner.metadata())
    }
    fn process(&mut self, samples: &mut [f32]) {
        self.inner.process_realtime(samples);
        self.tap
            .data
            .lock()
            .expect("view log")
            .extend_from_slice(samples);
    }
}

/// Stands in for a capture by replaying its stored output.
struct Replay {
    view: View,
    position: usize,
}
impl MonoProcessor for Replay {
    fn dry_wet_alignment(&self) -> Option<AlignmentEstimate> {
        self.view.align
    }
    fn model_metadata(&self) -> Option<ModelMetadata> {
        self.view.meta
    }
    fn process(&mut self, samples: &mut [f32]) {
        let end = (self.position + samples.len()).min(self.view.data.len());
        let available = end - self.position;
        samples[..available].copy_from_slice(&self.view.data[self.position..end]);
        samples[available..].fill(0.0);
        self.position = end;
    }
}

/// What plays one NAM node of the rig.
pub(crate) enum Capture {
    /// The capture itself.
    Run,
    /// The capture, recording its output.
    Record(Arc<Tap>),
    /// A stored output, with no model loaded.
    Replay(View),
}

impl Capture {
    pub(crate) fn replay(view: &View) -> Self {
        Self::Replay(view.clone())
    }

    /// The node's model: `load` loads the capture, if this stage needs it.
    fn model(&self, load: NamLoader<'_>) -> Result<NamModel, String> {
        match self {
            Self::Run => load().map(NamModel::Loaded),
            Self::Record(tap) => {
                let inner = load()?;
                *tap.info.lock().expect("view info") = (Some(inner.metadata()), inner.alignment());
                Ok(NamModel::Custom(CustomNam {
                    metadata: inner.metadata(),
                    processor: Box::new(Recorder {
                        inner,
                        tap: Arc::clone(tap),
                    }),
                }))
            }
            Self::Replay(view) => Ok(NamModel::Custom(CustomNam {
                metadata: view.meta.ok_or("the stored view has no capture data")?,
                processor: Box::new(Replay {
                    view: view.clone(),
                    position: 0,
                }),
            })),
        }
    }
}

/// Renders `input` through the rig in `state`, with the given pedal and amp
/// captures. It plays the pedalboard's graph, as live audio does, at the
/// offline render quality (capture size, oversampling, IR length).
pub(crate) fn render(
    state: &EngineState,
    pedal: Capture,
    amp: Capture,
    input: &[f32],
) -> Result<Vec<[f32; 2]>, String> {
    let mut chain = rig_with(state, pedal, amp)?;
    let mut samples = input.to_vec();
    let mut output = vec![[0.0f32; 2]; samples.len()];
    for (block, out) in samples.chunks_mut(BLOCK).zip(output.chunks_mut(BLOCK)) {
        chain.process_stereo(block, out);
    }
    Ok(output)
}

/// `pedalboard::rig` for Tone Lab: the same graph and rig-level stages, with
/// each NAM node's model chosen by `pedal` and `amp`.
fn rig_with(
    state: &EngineState,
    pedal: Capture,
    amp: Capture,
) -> Result<impl MonoProcessor, String> {
    let controls = rig::RigControls::from_state_at_rate(state, RATE);
    let document = pedalboard::document(&pedalboard::render_state(state), RATE);
    let mut hook = |id: u32, load: NamLoader<'_>| match id {
        id if id == pedalboard::Stage::Drive as u32 => pedal.model(load),
        id if id == pedalboard::Stage::Amp as u32 => amp.model(load),
        _ => load().map(NamModel::Loaded),
    };
    let graph = document.prepare_with_models(
        Path::new(pedalboard::ASSET_ROOT),
        &controls.effects,
        &mut hook,
    )?;
    Ok(rig::finish(
        pedalboard::GraphProcessor::new(graph).with_squelch(Arc::clone(&controls.effects), RATE),
        controls.effects,
        controls.calibration,
        controls.bypass,
        RATE,
        Arc::new(RealtimeTelemetry::default()),
    ))
}

/// Stored outputs of both captures for one capture input.
#[derive(Clone)]
pub(crate) struct Views {
    pub(crate) pedal: View,
    pub(crate) amp: View,
}

/// Full render of `input` through `state` that also records both captures'
/// outputs (materializes the views).
pub(crate) fn record(state: &EngineState, input: &[f32]) -> Result<(Views, Vec<[f32; 2]>), String> {
    record_after(state, None, input)
}

/// [`record`], with the pedal capture replayed from `pedal` (its stored
/// output for this same input) instead of run, if given; the returned
/// pedal view is then `pedal` itself.
pub(crate) fn record_after(
    state: &EngineState,
    pedal: Option<&View>,
    input: &[f32],
) -> Result<(Views, Vec<[f32; 2]>), String> {
    if let Some(view) = pedal {
        let amp = Arc::new(Tap::default());
        let output = render(
            state,
            Capture::replay(view),
            Capture::Record(Arc::clone(&amp)),
            input,
        )?;
        let (meta, align) = *amp.info.lock().expect("view info");
        let amp = View {
            data: Arc::new(std::mem::take(&mut *amp.data.lock().expect("view log"))),
            meta,
            align,
        };
        return Ok((
            Views {
                pedal: view.clone(),
                amp,
            },
            output,
        ));
    }
    let (pedal, amp) = (Arc::new(Tap::default()), Arc::new(Tap::default()));
    let output = render(
        state,
        Capture::Record(Arc::clone(&pedal)),
        Capture::Record(Arc::clone(&amp)),
        input,
    )?;
    // A stage with no capture in the rig never ran: an empty view.
    let take = |tap: Arc<Tap>| {
        let (meta, align) = *tap.info.lock().expect("view info");
        View {
            data: Arc::new(std::mem::take(&mut *tap.data.lock().expect("view log"))),
            meta,
            align,
        }
    };
    Ok((
        Views {
            pedal: take(pedal),
            amp: take(amp),
        },
        output,
    ))
}

/// Renders `state` with both captures replayed from `views`.
pub(crate) fn replay_with(
    state: &EngineState,
    views: &Views,
    input: &[f32],
) -> Result<Vec<[f32; 2]>, String> {
    render(
        state,
        Capture::replay(&views.pedal),
        Capture::replay(&views.amp),
        input,
    )
}

/// Everything the captures' inputs depend on: `state` minus the settings
/// after the amp. Two states with the same key share capture outputs.
fn amp_input_key(state: &EngineState) -> String {
    let mut value = serde_json::to_value(state).unwrap_or_default();
    if let Some(object) = value.as_object_mut() {
        for key in AFTER_AMP {
            object.remove(*key);
        }
    }
    value.to_string()
}

/// Runs `job(0..count)` on all cores, results in order.
fn parallel<T: Send>(count: usize, job: impl Fn(usize) -> T + Sync) -> Vec<T> {
    let threads = std::thread::available_parallelism()
        .map_or(4, |n| n.get())
        .max(1);
    let next = std::sync::atomic::AtomicUsize::new(0);
    let results: Mutex<Vec<Option<T>>> = Mutex::new((0..count).map(|_| None).collect());
    std::thread::scope(|scope| {
        for _ in 0..threads.min(count) {
            scope.spawn(|| {
                loop {
                    let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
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

/// Start of the loudest `seconds`-long stretch (by RMS, half-second steps).
pub fn loudest_window(input: &[f32], seconds: f32) -> usize {
    let length = (seconds * RATE as f32) as usize;
    if input.len() <= length {
        return 0;
    }
    let hop = RATE as usize / 2;
    let energy: Vec<f64> = input
        .chunks(hop)
        .map(|c| c.iter().map(|s| f64::from(*s).powi(2)).sum())
        .collect();
    let per = length / hop;
    (0..=energy.len().saturating_sub(per))
        .filter(|i| (i + per) * hop <= input.len())
        .max_by(|a, b| {
            let sa: f64 = energy[*a..a + per].iter().sum();
            let sb: f64 = energy[*b..b + per].iter().sum();
            sa.total_cmp(&sb)
        })
        .unwrap_or(0)
        * hop
}

// ---------------------------------------------------------------- session

/// One what-if result.
#[derive(Clone, Debug, Serialize)]
pub struct Evaluation {
    pub plan: Plan,
    pub attributes: Attributes,
    pub milliseconds: f64,
    #[serde(skip)]
    pub output: Vec<[f32; 2]>,
}

/// One part of the rig and how much it adds to each attribute (its Shapley
/// value; brightness in Hz).
#[derive(Clone, Debug, Serialize)]
pub struct Contribution {
    pub part: String,
    pub change: Attributes,
}

#[derive(Clone, Debug, Serialize)]
pub struct Explanation {
    pub contributions: Vec<Contribution>,
    /// The tone with every listed part switched off.
    pub all_off: Attributes,
    pub current: Attributes,
    /// Exact Shapley values (all 2^n combinations) or a permutation estimate.
    pub exact: bool,
    pub what_ifs: usize,
    pub milliseconds: f64,
}

/// One candidate tone from a shape search.
#[derive(Clone, Debug, Serialize)]
pub struct Candidate {
    /// Short name of the approach, e.g. "Amp EQ" or "TIGHT + tone stack".
    pub label: String,
    /// Each change, readable ("MID +0.7 → −2.3 dB").
    pub steps: Vec<String>,
    /// Setting name → new value, ready to send as controls.
    pub changes: Map<String, Value>,
    pub plan: Plan,
    /// Exact, from a render.
    pub attributes: Attributes,
    /// For each goal, how much of the requested change was reached (1 = all
    /// of it; negative = the wrong way).
    pub progress: Vec<f32>,
    pub score: f32,
    /// "best match", "fewest changes".
    pub tags: Vec<&'static str>,
}

#[derive(Clone, Debug, Serialize)]
pub struct Shaped {
    pub goals: Vec<Goal>,
    pub candidates: Vec<Candidate>,
    /// Settings estimated from spectra, and rendered exactly.
    pub estimated: usize,
    pub rendered: usize,
    pub milliseconds: f64,
}

#[derive(Clone, Debug, Serialize)]
pub struct CabResult {
    pub name: String,
    pub path: String,
    pub current: bool,
    pub attributes: Attributes,
}

pub struct ToneLab {
    base: EngineState,
    input: Vec<f32>,
    pub start_seconds: f32,
    views: Views,
    base_output: Vec<[f32; 2]>,
    base_power: Vec<f64>,
    pub base_attributes: Attributes,
    pub base_milliseconds: f64,
}

impl ToneLab {
    /// Renders the loudest `WINDOW_SECONDS` of `take` through `state` once,
    /// recording both captures' outputs as views.
    pub fn open(state: &EngineState, take: &[f32]) -> Result<Self, String> {
        let start = loudest_window(take, WINDOW_SECONDS);
        let length = ((WINDOW_SECONDS * RATE as f32) as usize).min(take.len() - start);
        if length < RATE as usize {
            return Err("the take needs at least one second of playing".into());
        }
        let input = take[start..start + length].to_vec();
        let rms =
            (input.iter().map(|x| f64::from(*x).powi(2)).sum::<f64>() / input.len() as f64).sqrt();
        if rms < SILENCE_RMS {
            return Err(
                "no playing found in that take: is the guitar plugged in and turned up?".into(),
            );
        }
        let clock = Instant::now();
        let (views, base_output) = record(state, &input)?;
        let base_milliseconds = clock.elapsed().as_secs_f64() * 1e3;
        let base_power = power_spectrum(&mono(&base_output));
        Ok(Self {
            base: state.clone(),
            start_seconds: start as f32 / RATE as f32,
            views,
            base_attributes: attributes(&base_power),
            base_power,
            base_output,
            input,
            base_milliseconds,
        })
    }

    pub fn base(&self) -> &EngineState {
        &self.base
    }

    pub fn base_output(&self) -> &[[f32; 2]] {
        &self.base_output
    }

    pub fn seconds(&self) -> f32 {
        self.input.len() as f32 / RATE as f32
    }

    /// Answers a what-if with the cheapest plan that is still exact.
    pub fn evaluate(&self, next: &EngineState) -> Result<Evaluation, String> {
        let plan = plan_for(&self.base, next);
        self.evaluate_with(next, plan)
    }

    /// Answers a what-if with a given plan (tests use `Full` as the reference).
    pub fn evaluate_with(&self, next: &EngineState, plan: Plan) -> Result<Evaluation, String> {
        let clock = Instant::now();
        let output = match plan {
            Plan::AmpView => replay_with(next, &self.views, &self.input)?,
            Plan::PedalView => render(
                next,
                Capture::replay(&self.views.pedal),
                Capture::Run,
                &self.input,
            )?,
            Plan::Full => render(next, Capture::Run, Capture::Run, &self.input)?,
        };
        let milliseconds = clock.elapsed().as_secs_f64() * 1e3;
        Ok(Evaluation {
            plan,
            attributes: attributes(&power_spectrum(&mono(&output))),
            milliseconds,
            output,
        })
    }

    /// Attributes of many what-ifs, evaluated in parallel (outputs dropped).
    ///
    /// Multi-query optimization: what-ifs that differ only in settings after
    /// the amp share one pair of capture outputs. Each group's outputs are
    /// recorded once (one full render) and every member replays them, so a
    /// batch costs one capture render per distinct capture input instead of
    /// one per what-if. Results are bit-identical to evaluating one by one.
    pub fn evaluate_many(&self, states: &[EngineState]) -> Vec<Result<(Plan, Attributes), String>> {
        self.evaluate_many_power(states)
            .into_iter()
            .map(|r| r.map(|(plan, power)| (plan, attributes(&power))))
            .collect()
    }

    /// [`Self::evaluate_many`], returning each output's power spectrum.
    fn evaluate_many_power(&self, states: &[EngineState]) -> Vec<Result<(Plan, Vec<f64>), String>> {
        let base_key = amp_input_key(&self.base);
        let keys: Vec<String> = states.iter().map(amp_input_key).collect();
        let size = |key: &String| keys.iter().filter(|k| *k == key).count();
        // Phase 1: groups of two or more (other than the base group) record
        // their capture outputs once; the recording render is also the answer
        // for the first member. A group of one just uses its cheapest plan.
        let mut leaders: Vec<usize> = Vec::new();
        for (i, key) in keys.iter().enumerate() {
            if *key != base_key && size(key) > 1 && !leaders.iter().any(|&l| keys[l] == *key) {
                leaders.push(i);
            }
        }
        let recorded = parallel(leaders.len(), |g| record(&states[leaders[g]], &self.input));
        let mut shared: std::collections::HashMap<&String, Result<Views, String>> =
            std::collections::HashMap::new();
        let mut answered: std::collections::HashMap<usize, Result<(Plan, Vec<f64>), String>> =
            std::collections::HashMap::new();
        shared.insert(&base_key, Ok(self.views.clone()));
        for (&leader, result) in leaders.iter().zip(recorded) {
            match result {
                Ok((views, output)) => {
                    answered.insert(
                        leader,
                        Ok((
                            plan_for(&self.base, &states[leader]),
                            power_spectrum(&mono(&output)),
                        )),
                    );
                    shared.insert(&keys[leader], Ok(views));
                }
                Err(error) => {
                    shared.insert(&keys[leader], Err(error));
                }
            }
        }
        // Phase 2: everyone else replays their group's outputs, or (alone in
        // their group) takes the cheapest single plan.
        let mut results = parallel(states.len(), |i| {
            if answered.contains_key(&i) {
                return None;
            }
            Some(match shared.get(&keys[i]) {
                Some(views) => views.as_ref().map_err(Clone::clone).and_then(|views| {
                    let output = replay_with(&states[i], views, &self.input)?;
                    Ok((
                        plan_for(&self.base, &states[i]),
                        power_spectrum(&mono(&output)),
                    ))
                }),
                None => self
                    .evaluate(&states[i])
                    .map(|e| (e.plan, power_spectrum(&mono(&e.output)))),
            })
        });
        for (i, answer) in answered {
            results[i] = Some(answer);
        }
        results
            .into_iter()
            .map(|r| r.expect("every what-if answered"))
            .collect()
    }

    /// Instant estimate for a tone-stack change: the stored output spectrum
    /// times the change in the tone stack's response. Exact for the linear
    /// part of the rig; DE-MUD, DEHISS and the gate after it react to the
    /// signal, which makes this an estimate.
    pub fn estimate_tone_stack(&self, gains: [f32; 3]) -> Attributes {
        let base_gains = [
            self.base.amp_bass_db,
            self.base.amp_mid_db,
            self.base.amp_treble_db,
        ];
        let rate = f64::from(RATE);
        let power: Vec<f64> = self
            .base_power
            .iter()
            .enumerate()
            .map(|(k, p)| {
                let f = bin_hz(k).max(1.0);
                p * crate::tone_eq::magnitude_squared(gains, f, rate)
                    / crate::tone_eq::magnitude_squared(base_gains, f, rate)
            })
            .collect();
        attributes(&power)
    }

    /// Parts of the rig that are switched on and can be switched off.
    fn parts(&self) -> Vec<(String, Map<String, Value>)> {
        let b = &self.base;
        let mut parts = Vec::new();
        let mut off = |label: String, key: &str, value: Value| {
            let mut m = Map::new();
            m.insert(key.into(), value);
            parts.push((label, m));
        };
        if b.pre_model.is_some() && !b.pre_bypassed {
            off("Pedal capture".into(), "pre_bypassed", Value::Bool(true));
        }
        if b.compressor_enabled {
            off(
                "Compressor".into(),
                "compressor_enabled",
                Value::Bool(false),
            );
        }
        if b.amp_tight_hz > 0.0 {
            off(
                format!("TIGHT {:.0} Hz", b.amp_tight_hz),
                "amp_tight_hz",
                Value::from(0.0),
            );
        }
        if b.demud_enabled {
            off(
                format!("DE-MUD at {:.0} Hz", b.demud_frequency_hz),
                "demud_enabled",
                Value::Bool(false),
            );
        }
        if b.dehiss_enabled {
            off("DEHISS".into(), "dehiss_enabled", Value::Bool(false));
        }
        if b.cabinet_enabled && b.cabinet_low_cut_hz > 0.0 {
            off(
                format!("Cab low cut {:.0} Hz", b.cabinet_low_cut_hz),
                "cabinet_low_cut_hz",
                Value::from(0.0),
            );
        }
        if b.cabinet_enabled && b.cabinet_high_cut_hz > 0.0 {
            off(
                format!("Cab high cut {:.0} Hz", b.cabinet_high_cut_hz),
                "cabinet_high_cut_hz",
                Value::from(0.0),
            );
        }
        if b.eq_enabled {
            off("EQ pedal".into(), "eq_enabled", Value::Bool(false));
        }
        if b.reverb_enabled {
            off("Reverb".into(), "reverb_enabled", Value::Bool(false));
        }
        parts
    }

    /// Shapley attribution of each attribute to the parts that are on.
    pub fn explain(&self) -> Result<Explanation, String> {
        let clock = Instant::now();
        let parts = self.parts();
        let n = parts.len();
        if n == 0 {
            return Ok(Explanation {
                contributions: vec![],
                all_off: self.base_attributes,
                current: self.base_attributes,
                exact: true,
                what_ifs: 0,
                milliseconds: 0.0,
            });
        }
        // A coalition (bit set) = the parts left on. Value = its attributes.
        let state_for = |mask: usize| -> Result<EngineState, String> {
            let mut changes = Map::new();
            for (i, (_, off)) in parts.iter().enumerate() {
                if mask & (1 << i) == 0 {
                    changes.extend(off.clone());
                }
            }
            apply(&self.base, &changes)
        };
        let exact = n <= EXACT_PARTS;
        let masks: Vec<usize> = if exact {
            (0..1usize << n).collect()
        } else {
            let mut set = std::collections::BTreeSet::new();
            for order in permutations(n, 24) {
                let mut mask = 0;
                set.insert(mask);
                for i in order {
                    mask |= 1 << i;
                    set.insert(mask);
                }
            }
            set.into_iter().collect()
        };
        let states = masks
            .iter()
            .map(|m| state_for(*m))
            .collect::<Result<Vec<_>, _>>()?;
        let full = (1usize << n) - 1;
        let mut value = std::collections::HashMap::new();
        for (mask, result) in masks.iter().zip(self.evaluate_many(&states)) {
            let attributes = if *mask == full {
                self.base_attributes
            } else {
                result?.1
            };
            value.insert(*mask, attributes);
        }
        let get = |m: usize| value[&m];
        let mut totals = vec![[0.0f64; 7]; n];
        if exact {
            let factorial = |k: usize| (1..=k).map(|v| v as f64).product::<f64>();
            for (i, total) in totals.iter_mut().enumerate() {
                for mask in 0..(1usize << n) {
                    if mask & (1 << i) != 0 {
                        continue;
                    }
                    let k = mask.count_ones() as usize;
                    let w = factorial(k) * factorial(n - k - 1) / factorial(n);
                    add(total, w, get(mask | (1 << i)), get(mask));
                }
            }
        } else {
            let orders = permutations(n, 24);
            for order in &orders {
                let mut mask = 0;
                for &i in order {
                    let before = get(mask);
                    mask |= 1 << i;
                    add(&mut totals[i], 1.0 / orders.len() as f64, get(mask), before);
                }
            }
        }
        Ok(Explanation {
            contributions: parts
                .iter()
                .zip(totals)
                .map(|((label, _), total)| Contribution {
                    part: label.clone(),
                    change: Attributes::from_array(total),
                })
                .collect(),
            all_off: get(0),
            current: self.base_attributes,
            exact,
            what_ifs: masks.len(),
            milliseconds: clock.elapsed().as_secs_f64() * 1e3,
        })
    }

    /// Score of a tone `after` for `goals`, and each goal's progress (1 = the
    /// full requested change). Goals count up to the requested amount (a mild
    /// penalty past 1.5x); going the wrong way counts 1.5x against. Every
    /// attribute not asked about costs a little once it moves more than one
    /// noticeable step, so candidates do not trade one problem for another.
    fn score(
        &self,
        goals: &[Goal],
        strength: Strength,
        after: &Attributes,
        effort: f32,
    ) -> (f32, Vec<f32>) {
        let before = &self.base_attributes;
        let target = strength.steps();
        let mut total = 0.0;
        let mut progress = Vec::with_capacity(goals.len());
        for goal in goals {
            let p =
                f32::from(goal.direction.signum()) * goal.attribute.steps(before, after) / target;
            progress.push(p);
            total += if p < 0.0 {
                1.5 * p
            } else if p <= 1.5 {
                p.min(1.0)
            } else {
                1.0 - 0.3 * (p - 1.5)
            };
        }
        for attribute in Attribute::ALL {
            if goals.iter().any(|g| g.attribute == attribute) {
                continue;
            }
            let moved = attribute.steps(before, after);
            let excess = (moved.abs() - 1.0).max(0.0);
            // Moving the way the goals imply (thicker usually means darker)
            // is part of the request, so up to twice the requested amount it
            // costs much less. Nobody asks for more mud by implication.
            let implied = !(attribute == Attribute::Mud && moved > 0.0)
                && goals.iter().any(|g| {
                    let sign = g.attribute.implies(attribute) * f32::from(g.direction.signum());
                    sign != 0.0 && sign * moved > 0.0
                });
            total -= if implied {
                let allowed = (2.0 * target - 1.0).max(0.0);
                SIDE_EFFECT / 3.0 * excess.min(allowed) + SIDE_EFFECT * (excess - allowed).max(0.0)
            } else {
                SIDE_EFFECT * excess
            };
        }
        (total - effort, progress)
    }

    /// The linear controls the search turns on estimated spectra: the tone
    /// stack, and the amp EQ when it sits after the amp capture.
    fn knobs(&self) -> Vec<Knob> {
        let b = &self.base;
        let bins = self.base_power.len();
        let rate = f64::from(RATE);
        let frequency = |k: usize| bin_hz(k).max(1.0);
        let mut knobs = Vec::new();
        let gains = [b.amp_bass_db, b.amp_mid_db, b.amp_treble_db];
        let before: Vec<f64> = (0..bins)
            .map(|k| crate::tone_eq::magnitude_squared(gains, frequency(k), rate))
            .collect();
        for (i, (label, key)) in [
            ("BASS", "amp_bass_db"),
            ("MID", "amp_mid_db"),
            ("TREBLE", "amp_treble_db"),
        ]
        .into_iter()
        .enumerate()
        {
            let steps = KNOB_STEPS
                .iter()
                .map(|d| gains[i] + d)
                .filter(|v| (-12.0..=12.0).contains(v))
                .map(|v| {
                    let mut g = gains;
                    g[i] = v;
                    let ratio = (0..bins)
                        .map(|k| {
                            crate::tone_eq::magnitude_squared(g, frequency(k), rate) / before[k]
                        })
                        .collect();
                    (v, ratio)
                })
                .collect();
            knobs.push(Knob {
                label: label.into(),
                key: key.into(),
                current: gains[i],
                steps,
                family: "tone stack",
            });
        }
        // A disabled amp EQ with saved boosts would change more than one band
        // when switched on, so it is only offered when that is harmless.
        let eq = b.amp_eq;
        let flat = eq.bands.iter().all(|band| band.gain_db == 0.0);
        if !eq.pre && (eq.enabled || flat) {
            let mut on = eq;
            on.enabled = true;
            let before: Vec<f64> = (0..bins)
                .map(|k| crate::nam_eq::magnitude_squared(&on, frequency(k), RATE))
                .collect();
            for (i, band) in eq.bands.iter().enumerate() {
                if band.cut {
                    continue;
                }
                let steps = KNOB_STEPS
                    .iter()
                    .map(|d| band.gain_db + d)
                    .filter(|v| (-15.0..=15.0).contains(v))
                    .map(|v| {
                        let mut next = on;
                        next.bands[i].gain_db = v;
                        let ratio = (0..bins)
                            .map(|k| {
                                crate::nam_eq::magnitude_squared(&next, frequency(k), RATE)
                                    / before[k]
                            })
                            .collect();
                        (v, ratio)
                    })
                    .collect();
                knobs.push(Knob {
                    label: format!("Amp EQ {}", hz_or_off(band.freq_hz)),
                    key: format!("amp_eq_band_{i}_gain_db"),
                    current: band.gain_db,
                    steps,
                    family: "amp EQ",
                });
            }
        }
        knobs
    }

    /// Discrete starting points for the search, rendered exactly: the rig as
    /// it is, plus the non-linear or non-EQ changes relevant to the goals.
    fn bases(&self, goals: &[Goal]) -> Vec<Base> {
        let b = &self.base;
        let wants =
            |attributes: &[Attribute]| goals.iter().any(|g| attributes.contains(&g.attribute));
        let mut out = vec![Base {
            steps: vec![],
            changes: Map::new(),
            family: None,
            cost: 0.0,
        }];
        let mut push =
            |step: String, changes: Map<String, Value>, family: &'static str, cost: f32| {
                out.push(Base {
                    steps: vec![step],
                    changes,
                    family: Some(family),
                    cost,
                })
            };
        let one = |key: &str, value: Value| {
            let mut m = Map::new();
            m.insert(key.into(), value);
            m
        };
        use Attribute::*;
        if wants(&[Boom, Body, Mud]) {
            for hz in [0.0f32, 100.0, 150.0, 200.0, 250.0] {
                if (hz - b.amp_tight_hz).abs() > 5.0 {
                    push(
                        format!(
                            "TIGHT {} \u{2192} {}",
                            hz_or_off(b.amp_tight_hz),
                            hz_or_off(hz)
                        ),
                        one("amp_tight_hz", Value::from(hz)),
                        "TIGHT",
                        0.15,
                    );
                }
            }
        }
        let cab = b.cabinet_enabled && b.cabinet_ir.is_some();
        if cab && wants(&[Boom, Body]) {
            for hz in [0.0f32, 70.0, 100.0, 130.0] {
                if (hz - b.cabinet_low_cut_hz).abs() > 5.0 {
                    push(
                        format!(
                            "Cab low cut {} \u{2192} {}",
                            hz_or_off(b.cabinet_low_cut_hz),
                            hz_or_off(hz)
                        ),
                        one("cabinet_low_cut_hz", Value::from(hz)),
                        "cab cut",
                        0.15,
                    );
                }
            }
        }
        if cab && wants(&[Fizz, Bite, Brightness]) {
            for hz in [0.0f32, 5_000.0, 6_500.0, 8_000.0] {
                if (hz - b.cabinet_high_cut_hz).abs() > 50.0 {
                    push(
                        format!(
                            "Cab high cut {} \u{2192} {}",
                            hz_or_off(b.cabinet_high_cut_hz),
                            hz_or_off(hz)
                        ),
                        one("cabinet_high_cut_hz", Value::from(hz)),
                        "cab cut",
                        0.15,
                    );
                }
            }
        }
        if wants(&[Mud, Body, Boom]) {
            if b.demud_enabled {
                push(
                    format!("DE-MUD at {:.0} Hz off", b.demud_frequency_hz),
                    one("demud_enabled", Value::Bool(false)),
                    "DE-MUD",
                    0.15,
                );
            }
            for hz in [250.0f32, 320.0] {
                if !b.demud_enabled
                    || (hz - b.demud_frequency_hz).abs() > 5.0
                    || b.demud_threshold_db < -8.0
                {
                    let mut m = one("demud_enabled", Value::Bool(true));
                    m.insert("demud_visible".into(), Value::Bool(true));
                    m.insert("demud_frequency_hz".into(), Value::from(hz));
                    m.insert(
                        "demud_threshold_db".into(),
                        Value::from(crate::demud::DEFAULT_THRESHOLD_DB),
                    );
                    let step = if b.demud_enabled {
                        format!(
                            "DE-MUD {:.0} \u{2192} {hz:.0} Hz, threshold {:.0} dB",
                            b.demud_frequency_hz,
                            crate::demud::DEFAULT_THRESHOLD_DB
                        )
                    } else {
                        format!("Add DE-MUD at {hz:.0} Hz")
                    };
                    push(step, m, "DE-MUD", 0.15);
                }
            }
        }
        if cab {
            for (name, path) in cab_folder(b) {
                if Some(path.as_str()) != b.cabinet_ir.as_deref() {
                    push(
                        format!("Cab preset \u{201c}{name}\u{201d}"),
                        one("cabinet_ir", Value::from(path)),
                        "cab preset",
                        0.35,
                    );
                }
            }
        }
        out
    }

    /// Beam search over the linear controls on top of one base spectrum. The
    /// spectrum after a control change is the stored one times the change in
    /// that control's response, so thousands of settings cost milliseconds.
    fn search_controls(
        &self,
        knobs: &[Knob],
        power: &[f64],
        cost: f32,
        goals: &[Goal],
        strength: Strength,
    ) -> (Vec<(Moves, f32)>, usize) {
        struct Node {
            moves: Vec<(usize, usize)>,
            power: Vec<f64>,
            score: f32,
        }
        let effort = |moves: &[(usize, usize)]| {
            cost + moves
                .iter()
                .map(|&(k, s)| {
                    PER_CONTROL + PER_DB * (knobs[k].steps[s].0 - knobs[k].current).abs()
                })
                .sum::<f32>()
        };
        let root_score = self
            .score(goals, strength, &attributes(power), effort(&[]))
            .0;
        let mut pool = vec![(vec![], root_score)];
        let mut beam = vec![Node {
            moves: vec![],
            power: power.to_vec(),
            score: root_score,
        }];
        let mut estimated = 1;
        for _ in 0..MAX_CONTROLS {
            let mut children: Vec<Node> = Vec::new();
            for node in &beam {
                for (k, knob) in knobs.iter().enumerate() {
                    if node.moves.iter().any(|(m, _)| *m == k) {
                        continue;
                    }
                    for (s, (_, ratio)) in knob.steps.iter().enumerate() {
                        let mut moves = node.moves.clone();
                        moves.push((k, s));
                        moves.sort_unstable();
                        if children.iter().any(|c| c.moves == moves) {
                            continue;
                        }
                        let power: Vec<f64> =
                            node.power.iter().zip(ratio).map(|(p, r)| p * r).collect();
                        let score = self
                            .score(goals, strength, &attributes(&power), effort(&moves))
                            .0;
                        estimated += 1;
                        children.push(Node {
                            moves,
                            power,
                            score,
                        });
                    }
                }
            }
            children.sort_by(|a, b| b.score.total_cmp(&a.score));
            children.truncate(BEAM);
            pool.extend(children.iter().map(|c| (c.moves.clone(), c.score)));
            beam = children;
        }
        (pool, estimated)
    }

    /// Searches for settings that move every goal the way asked, and returns
    /// up to five different candidate tones, each rendered exactly.
    pub fn shape(&self, goals: &[Goal], strength: Strength) -> Result<Shaped, String> {
        let clock = Instant::now();
        if goals.is_empty() {
            return Err("choose at least one thing to change".into());
        }
        if goals.iter().any(|g| g.direction == 0) {
            return Err("each goal needs a direction: more or less".into());
        }
        // Stage 1: render the discrete starting points exactly.
        let bases = self.bases(goals);
        let states = bases[1..]
            .iter()
            .map(|b| apply(&self.base, &b.changes))
            .collect::<Result<Vec<_>, _>>()?;
        let mut powers = vec![self.base_power.clone()];
        for result in self.evaluate_many_power(&states) {
            powers.push(result?.1);
        }
        // Stage 2: search the linear controls on top of each, on estimates.
        let knobs = self.knobs();
        let searched = parallel(bases.len(), |i| {
            self.search_controls(&knobs, &powers[i], bases[i].cost, goals, strength)
        });
        let mut estimated = 0;
        let mut pool: Vec<(usize, Moves, f32)> = Vec::new();
        for (i, (found, count)) in searched.into_iter().enumerate() {
            estimated += count;
            pool.extend(found.into_iter().map(|(moves, score)| (i, moves, score)));
        }
        pool.sort_by(|a, b| b.2.total_cmp(&a.2));
        // Stage 3: render the most promising exactly, keeping each base's best
        // so that different approaches get a fair look.
        let mut chosen: Vec<&(usize, Moves, f32)> = Vec::new();
        for (i, _) in bases.iter().enumerate() {
            if let Some(best) = pool.iter().find(|c| c.0 == i) {
                chosen.push(best);
            }
        }
        chosen.sort_by(|a, b| b.2.total_cmp(&a.2));
        chosen.truncate(VERIFY / 2);
        for c in &pool {
            if chosen.len() >= VERIFY {
                break;
            }
            if !chosen.iter().any(|x| x.0 == c.0 && x.1 == c.1) {
                chosen.push(c);
            }
        }
        let mut drafts = Vec::new();
        for (base, moves, _) in &chosen {
            let base = &bases[*base];
            let mut changes = base.changes.clone();
            let mut steps = base.steps.clone();
            let mut families: Vec<&'static str> = base.family.into_iter().collect();
            let mut effort = base.cost;
            for &(k, s) in moves {
                let knob = &knobs[k];
                let value = knob.steps[s].0;
                changes.insert(knob.key.clone(), Value::from(value));
                if knob.family == "amp EQ" && !self.base.amp_eq.enabled {
                    changes.insert("amp_eq_enabled".into(), Value::from(1.0));
                }
                steps.push(format!(
                    "{} {:+.1} \u{2192} {:+.1} dB",
                    knob.label, knob.current, value
                ));
                effort += PER_CONTROL + PER_DB * (value - knob.current).abs();
                if !families.contains(&knob.family) {
                    families.push(knob.family);
                }
            }
            if changes.is_empty() {
                continue;
            }
            let label = match base.family {
                Some("cab preset") => {
                    let mut parts = vec![base.steps[0].clone()];
                    parts.extend(families[1..].iter().map(|f| f.to_string()));
                    parts.join(" + ")
                }
                _ => families.join(" + "),
            };
            drafts.push((label, steps, changes, effort, families));
        }
        let states = drafts
            .iter()
            .map(|d| apply(&self.base, &d.2))
            .collect::<Result<Vec<_>, _>>()?;
        let rendered = states.len() + bases.len() - 1;
        let mut verified = Vec::new();
        for (draft, result) in drafts.into_iter().zip(self.evaluate_many(&states)) {
            let (plan, attributes) = result?;
            let (score, progress) = self.score(goals, strength, &attributes, draft.3);
            if score <= 0.0 || !progress.iter().any(|p| *p >= 0.3) {
                continue;
            }
            let mut signature = draft.4.clone();
            signature.sort_unstable();
            verified.push((
                signature,
                Candidate {
                    label: capitalise(&draft.0),
                    steps: draft.1,
                    changes: draft.2,
                    plan,
                    attributes,
                    progress,
                    score,
                    tags: vec![],
                },
            ));
        }
        verified.sort_by(|a, b| b.1.score.total_cmp(&a.1.score));
        // Different approaches first, then the next best of any kind.
        let mut picked: Vec<(Vec<&'static str>, Candidate)> = Vec::new();
        for (signature, candidate) in &verified {
            if picked.len() < RESULTS && !picked.iter().any(|(s, _)| s == signature) {
                picked.push((signature.clone(), candidate.clone()));
            }
        }
        for (signature, candidate) in &verified {
            if picked.len() < RESULTS && !picked.iter().any(|(_, c)| c.changes == candidate.changes)
            {
                picked.push((signature.clone(), candidate.clone()));
            }
        }
        let mut candidates: Vec<Candidate> = picked.into_iter().map(|(_, c)| c).collect();
        candidates.sort_by(|a, b| b.score.total_cmp(&a.score));
        if let Some(first) = candidates.first_mut() {
            first.tags.push("best match");
        }
        if let Some(fewest) = candidates
            .iter()
            .enumerate()
            .skip(1)
            .filter(|(_, c)| c.changes.len() < candidates[0].changes.len())
            .min_by_key(|(_, c)| c.changes.len())
            .map(|(i, _)| i)
        {
            candidates[fewest].tags.push("fewest changes");
        }
        Ok(Shaped {
            goals: goals.to_vec(),
            candidates,
            estimated,
            rendered,
            milliseconds: clock.elapsed().as_secs_f64() * 1e3,
        })
    }

    /// Every preset in the loaded cab folder, measured on this take.
    pub fn audition_cabs(&self) -> Result<Vec<CabResult>, String> {
        let folder = cab_folder(&self.base);
        let states = folder
            .iter()
            .map(|(_, path)| {
                let mut m = Map::new();
                m.insert("cabinet_ir".into(), Value::from(path.clone()));
                m.insert("cabinet_enabled".into(), Value::Bool(true));
                apply(&self.base, &m)
            })
            .collect::<Result<Vec<_>, _>>()?;
        folder
            .into_iter()
            .zip(self.evaluate_many(&states))
            .map(|((name, path), result)| {
                Ok(CabResult {
                    current: Some(path.as_str()) == self.base.cabinet_ir.as_deref(),
                    name,
                    path,
                    attributes: result?.1,
                })
            })
            .collect()
    }
}

/// One linear control the shape search can turn.
struct Knob {
    /// "MID", "Amp EQ 650 Hz".
    label: String,
    /// Flat setting name, as sent to the engine.
    key: String,
    current: f32,
    /// (new value, per-bin power ratio of the change) for each step tried.
    steps: Vec<(f32, Vec<f64>)>,
    family: &'static str,
}

/// A discrete starting point of the shape search.
struct Base {
    steps: Vec<String>,
    changes: Map<String, Value>,
    family: Option<&'static str>,
    cost: f32,
}

/// (control, step) pairs: one candidate's settings of the linear controls.
type Moves = Vec<(usize, usize)>;

/// Changes tried per control, in dB.
const KNOB_STEPS: [f32; 8] = [-6.0, -4.5, -3.0, -1.5, 1.5, 3.0, 4.5, 6.0];
/// Up to this many linear controls per candidate.
const MAX_CONTROLS: usize = 3;
/// Settings kept at each depth of the beam search.
const BEAM: usize = 6;
/// Candidates rendered exactly, and returned.
const VERIFY: usize = 16;
const RESULTS: usize = 5;
/// Score cost per noticeable step an unrequested attribute moves past the first.
const SIDE_EFFECT: f32 = 0.35;
/// Score cost of each control moved, and of each dB it moves: prefer simple,
/// small changes when they do as well.
const PER_CONTROL: f32 = 0.12;
const PER_DB: f32 = 0.03;

fn capitalise(text: &str) -> String {
    let mut chars = text.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().chain(chars).collect(),
        None => String::new(),
    }
}

fn hz_or_off(hz: f32) -> String {
    if hz <= 0.0 {
        "off".into()
    } else if hz >= 1_000.0 {
        format!("{:.1} kHz", hz / 1_000.0)
    } else {
        format!("{hz:.0} Hz")
    }
}

fn add(total: &mut [f64; 7], weight: f64, with: Attributes, without: Attributes) {
    for ((t, w), o) in total
        .iter_mut()
        .zip(with.to_array())
        .zip(without.to_array())
    {
        *t += weight * f64::from(w - o);
    }
}

/// `count` deterministic pseudo-random orderings of `0..n`.
fn permutations(n: usize, count: usize) -> Vec<Vec<usize>> {
    let mut seed: u64 = 0x9E37_79B9_7F4A_7C15;
    (0..count)
        .map(|_| {
            let mut order: Vec<usize> = (0..n).collect();
            for i in (1..n).rev() {
                seed ^= seed << 13;
                seed ^= seed >> 7;
                seed ^= seed << 17;
                order.swap(i, (seed % (i as u64 + 1)) as usize);
            }
            order
        })
        .collect()
}

/// (name, path) of each WAV in the loaded cab folder, in natural order.
fn cab_folder(state: &EngineState) -> Vec<(String, String)> {
    let Some(folder) = state.cabinet_folder.as_deref() else {
        return vec![];
    };
    let Ok(entries) = std::fs::read_dir(folder) else {
        return vec![];
    };
    let mut files: Vec<(String, String)> = entries
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("wav")))
        .filter_map(|p| {
            Some((
                p.file_stem()?.to_string_lossy().into_owned(),
                p.to_string_lossy().into_owned(),
            ))
        })
        .collect();
    files.sort_by(|a, b| natural(&a.0, &b.0));
    files
}

fn natural(a: &str, b: &str) -> std::cmp::Ordering {
    let key = |s: &str| {
        let mut parts = Vec::new();
        let mut digits = String::new();
        for c in s.chars() {
            if c.is_ascii_digit() {
                digits.push(c);
            } else {
                if !digits.is_empty() {
                    parts.push((1, format!("{:0>20}", std::mem::take(&mut digits))));
                }
                parts.push((0, c.to_ascii_lowercase().to_string()));
            }
        }
        if !digits.is_empty() {
            parts.push((1, format!("{digits:0>20}")));
        }
        parts
    };
    key(a).cmp(&key(b))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::TAU;

    fn tone(freqs: &[(f32, f32)], seconds: f32) -> Vec<f32> {
        (0..(seconds * RATE as f32) as usize)
            .map(|i| {
                freqs
                    .iter()
                    .map(|(f, a)| a * (TAU * f * i as f32 / RATE as f32).sin())
                    .sum()
            })
            .collect()
    }

    #[test]
    fn attributes_respond_to_their_own_bands() {
        let clean = attributes(&power_spectrum(&tone(
            &[(120.0, 0.3), (1_000.0, 0.3), (3_000.0, 0.1)],
            1.0,
        )));
        let muddy = attributes(&power_spectrum(&tone(
            &[(120.0, 0.3), (300.0, 0.3), (1_000.0, 0.3), (3_000.0, 0.1)],
            1.0,
        )));
        let fizzy = attributes(&power_spectrum(&tone(
            &[(120.0, 0.3), (1_000.0, 0.3), (3_000.0, 0.1), (7_000.0, 0.1)],
            1.0,
        )));
        assert!(muddy.mud_db > clean.mud_db + 3.0);
        assert!(
            (fizzy.mud_db - clean.mud_db).abs() < 0.01,
            "fizz must not move mud"
        );
        assert!(fizzy.fizz_db > clean.fizz_db + 10.0);
        assert!(fizzy.brightness_hz > clean.brightness_hz);
    }

    #[test]
    fn each_attribute_follows_its_own_band() {
        // A spread of partials, then one region boosted at a time.
        let base: Vec<(f32, f32)> = [
            60.0, 110.0, 300.0, 420.0, 900.0, 1_300.0, 2_600.0, 3_800.0, 6_500.0, 8_500.0,
        ]
        .iter()
        .map(|f| (*f, 0.05))
        .collect();
        let measure = |boost: &[f32]| {
            let partials: Vec<(f32, f32)> = base
                .iter()
                .map(|(f, a)| (*f, if boost.contains(f) { a * 2.0 } else { *a }))
                .collect();
            attributes(&power_spectrum(&tone(&partials, 1.0)))
        };
        let plain = measure(&[]);
        for (boost, attribute) in [
            (&[60.0, 110.0][..], Attribute::Boom),
            (&[110.0, 300.0, 420.0][..], Attribute::Body),
            (&[300.0, 420.0][..], Attribute::Mud),
            (&[900.0, 1_300.0][..], Attribute::Honk),
            (&[2_600.0, 3_800.0][..], Attribute::Bite),
            (&[6_500.0, 8_500.0][..], Attribute::Fizz),
        ] {
            let after = measure(boost);
            let own = attribute.steps(&plain, &after);
            assert!(own > 1.5, "{attribute:?} moved only {own}");
        }
        assert!(Attribute::Brightness.steps(&plain, &measure(&[6_500.0, 8_500.0])) > 1.0);
        // Level alone changes nothing.
        let louder: Vec<(f32, f32)> = base.iter().map(|(f, a)| (*f, a * 3.0)).collect();
        let louder = attributes(&power_spectrum(&tone(&louder, 1.0)));
        for attribute in Attribute::ALL {
            assert!(
                attribute.steps(&plain, &louder).abs() < 0.01,
                "{attribute:?}"
            );
        }
    }

    #[test]
    fn amp_eq_after_the_amp_reuses_both_views_exactly() {
        let take = tone(&[(82.0, 0.3), (247.0, 0.2), (1_200.0, 0.05)], 2.0);
        let base = rig_without_captures();
        let lab = ToneLab::open(&base, &take).unwrap();
        let mut changes = Map::new();
        changes.insert("amp_eq_band_2_gain_db".into(), Value::from(-4.5));
        changes.insert("amp_eq_band_4_gain_db".into(), Value::from(3.0));
        let next = apply(&base, &changes).unwrap();
        assert_eq!(next.amp_eq.bands[2].gain_db, -4.5);
        assert_eq!(plan_for(&base, &next), Plan::AmpView);
        let view = lab.evaluate(&next).unwrap();
        let full = lab.evaluate_with(&next, Plan::Full).unwrap();
        assert_eq!(view.output, full.output);
        let mut pre = base.clone();
        pre.amp_eq.pre = true;
        let mut pre_next = pre.clone();
        pre_next.amp_eq.bands[2].gain_db = -4.5;
        assert_eq!(plan_for(&pre, &pre_next), Plan::PedalView);
        assert!(
            apply(&base, &{
                let mut m = Map::new();
                m.insert("amp_eq_band_9_gain_db".into(), Value::from(1.0));
                m
            })
            .is_err()
        );
    }

    #[test]
    fn shape_moves_several_goals_at_once_and_says_how_far() {
        let take = tone(
            &[
                (82.0, 0.25),
                (165.0, 0.2),
                (330.0, 0.2),
                (700.0, 0.08),
                (1_400.0, 0.06),
                (3_000.0, 0.04),
                (7_000.0, 0.01),
            ],
            3.0,
        );
        let base = EngineState {
            demud_enabled: false,
            gate_enabled: false,
            reverb_enabled: false,
            ..rig_without_captures()
        };
        let lab = ToneLab::open(&base, &take).unwrap();
        let goals = [
            Goal {
                attribute: Attribute::Mud,
                direction: -1,
            },
            Goal {
                attribute: Attribute::Brightness,
                direction: 1,
            },
        ];
        let shaped = lab.shape(&goals, Strength::Subtle).unwrap();
        assert!(!shaped.candidates.is_empty());
        assert!(shaped.estimated > 100, "{}", shaped.estimated);
        let best = &shaped.candidates[0];
        assert_eq!(best.tags.first(), Some(&"best match"));
        assert!(best.progress.iter().all(|p| *p > 0.5), "{best:?}");
        // The reported tone is the exact render of the reported changes.
        let exact = lab.evaluate(&apply(&base, &best.changes).unwrap()).unwrap();
        assert_eq!(exact.attributes, best.attributes);
        // Candidates are different settings, best first.
        for (i, a) in shaped.candidates.iter().enumerate() {
            for b in &shaped.candidates[i + 1..] {
                assert_ne!(a.changes, b.changes);
                assert!(a.score >= b.score);
            }
        }
        assert!(lab.shape(&[], Strength::Subtle).is_err());
    }

    #[test]
    fn dependency_analysis_picks_the_latest_valid_view() {
        let base = EngineState::default();
        let mut next = base.clone();
        assert_eq!(plan_for(&base, &next), Plan::AmpView);
        next.amp_treble_db = 3.0;
        next.cabinet_high_cut_hz = 8_000.0;
        assert_eq!(plan_for(&base, &next), Plan::AmpView);
        next.amp_tight_hz = 140.0;
        assert_eq!(plan_for(&base, &next), Plan::PedalView);
        next.pedal_drive_db = 6.0;
        assert_eq!(plan_for(&base, &next), Plan::Full);
        let mut compressor = base.clone();
        compressor.compressor_ratio = 4.0;
        assert_eq!(
            plan_for(&base, &compressor),
            Plan::Full,
            "the compressor feeds the captures"
        );
    }

    #[test]
    fn every_listed_setting_is_a_real_setting() {
        let value = serde_json::to_value(EngineState::default()).unwrap();
        for key in AFTER_AMP.iter().chain(BETWEEN) {
            assert!(
                value.get(key).is_some(),
                "{key} is not an EngineState field"
            );
        }
    }

    /// A tiny linear NAM capture standing in for the amp: the graph has no
    /// amp stage (so no tone stack) without one.
    fn linear_amp() -> String {
        static PATH: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        PATH.get_or_init(|| {
            let path =
                std::env::temp_dir().join(format!("aero-tone-lab-{}.nam", std::process::id()));
            std::fs::write(
                &path,
                r#"{"version":"0.5.0","architecture":"Linear","sample_rate":48000,
                    "metadata":{"loudness":-12.0},
                    "config":{"receptive_field":3,"bias":false},"weights":[0.6,-0.2,0.1]}"#,
            )
            .unwrap();
            path.to_string_lossy().into_owned()
        })
        .clone()
    }

    fn rig_without_captures() -> EngineState {
        EngineState {
            pre_model: None,
            model: Some(linear_amp()),
            cabinet_ir: None,
            reverb_enabled: true,
            demud_enabled: true,
            gate_enabled: true,
            ..EngineState::default()
        }
    }

    fn db_vs_signal(a: &[[f32; 2]], b: &[[f32; 2]]) -> f64 {
        let skip = RATE as usize / 2;
        let (mut err, mut sig) = (0.0f64, 0.0f64);
        for (x, y) in a[skip..].iter().zip(&b[skip..]) {
            for c in 0..2 {
                err += f64::from(x[c] - y[c]).powi(2);
                sig += f64::from(y[c]).powi(2);
            }
        }
        10.0 * (err.max(1e-30) / sig).log10()
    }

    fn impulse_response() -> String {
        static PATH: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        PATH.get_or_init(|| {
            let path =
                std::env::temp_dir().join(format!("aero-tone-lab-{}.wav", std::process::id()));
            let spec = hound::WavSpec {
                channels: 1,
                sample_rate: RATE,
                bits_per_sample: 32,
                sample_format: hound::SampleFormat::Float,
            };
            let mut w = hound::WavWriter::create(&path, spec).unwrap();
            for i in 0..2400 {
                let t = i as f32 / RATE as f32;
                w.write_sample((-t * 900.0).exp() * (std::f32::consts::TAU * 2_000.0 * t).cos())
                    .unwrap();
            }
            w.finalize().unwrap();
            path.to_string_lossy().into_owned()
        })
        .clone()
    }

    /// The classic chain (`rig::build`) as Tone Lab rendered before it played
    /// the graph.
    fn classic(state: &EngineState, input: &[f32]) -> Vec<[f32; 2]> {
        let load = |path: &Option<String>, alignment: bool| -> Box<dyn MonoProcessor + Send> {
            let Some(path) = path else {
                return Box::new(crate::dsp::AmpProcessor::Clean);
            };
            Box::new(
                crate::quality::load_nam(
                    path,
                    f64::from(RATE),
                    128,
                    crate::quality::render_nam_size(state),
                    alignment,
                    crate::quality::render_nam_oversampling(state),
                )
                .unwrap(),
            )
        };
        let profile = if state.render_quality_profile == 3 {
            state.quality_profile
        } else {
            state.render_quality_profile
        };
        let cabinet = state.cabinet_ir.as_deref().map(|p| {
            crate::cabinet::CabinetImpulse::load_with_duration(
                Path::new(p),
                RATE,
                crate::quality::ir_seconds(profile),
            )
            .unwrap()
        });
        let mut chain = rig::build(
            load(&state.pre_model, true),
            load(&state.model, false),
            cabinet,
            rig::RigControls::from_state_at_rate(state, RATE),
            RATE,
            BLOCK,
            Arc::new(RealtimeTelemetry::default()),
        );
        let mut samples = input.to_vec();
        let mut output = vec![[0.0f32; 2]; samples.len()];
        for (block, out) in samples.chunks_mut(BLOCK).zip(output.chunks_mut(BLOCK)) {
            chain.process_stereo(block, out);
        }
        output
    }

    fn graph_state() -> EngineState {
        EngineState {
            pre_model: Some(linear_amp()),
            model: Some(linear_amp()),
            cabinet_ir: Some(impulse_response()),
            cabinet_enabled: true,
            cabinet_gain_db: -2.0,
            cabinet_low_cut_hz: 90.0,
            cabinet_high_cut_hz: 6_000.0,
            squelch_enabled: false,
            pedal_drive_db: 6.0,
            pedal_mix: 0.7,
            amp_bass_db: 3.0,
            amp_mid_db: -4.0,
            amp_treble_db: 2.0,
            amp_volume_db: -3.0,
            amp_tight_hz: 120.0,
            amp_normalize_enabled: true,
            pedal_normalize_enabled: true,
            ..EngineState::default()
        }
    }

    #[test]
    fn graph_render_matches_the_classic_chain() {
        let take = tone(&[(82.0, 0.2), (300.0, 0.2), (2_000.0, 0.05)], 2.0);
        for (name, state) in [
            ("pedal + amp + cab", graph_state()),
            // Pedal controls do nothing without a pedal in the graph (the
            // classic chain still applied them to a clean pass-through), so
            // they are neutral here.
            (
                "amp + cab",
                EngineState {
                    pre_model: None,
                    pedal_drive_db: 0.0,
                    pedal_level_db: 0.0,
                    pedal_mix: 1.0,
                    ..graph_state()
                },
            ),
        ] {
            let graph = render(&state, Capture::Run, Capture::Run, &take).unwrap();
            let db = db_vs_signal(&graph, &classic(&state, &take));
            eprintln!("graph vs classic ({name}): {db:.1} dB");
            assert!(db < -120.0, "{name}: {db} dB");
        }
    }

    #[test]
    fn replayed_views_match_the_real_captures_through_the_graph() {
        let take = tone(&[(82.0, 0.2), (300.0, 0.2), (2_000.0, 0.05)], 2.0);
        let state = graph_state();
        let real = render(&state, Capture::Run, Capture::Run, &take).unwrap();
        let (views, recorded) = record(&state, &take).unwrap();
        assert_eq!(recorded, real, "recording changes the output");
        assert_eq!(views.pedal.data.len(), take.len());
        let replayed = replay_with(&state, &views, &take).unwrap();
        assert_eq!(replayed, real);
        // The replay loads no model: with captures that cannot be loaded the
        // real render fails, and the replay still gives the same audio.
        let broken =
            std::env::temp_dir().join(format!("aero-tone-lab-{}.broken", std::process::id()));
        std::fs::write(&broken, "not a capture").unwrap();
        let broken = broken.to_string_lossy().into_owned();
        let unloadable = EngineState {
            pre_model: Some(broken.clone()),
            model: Some(broken),
            ..state
        };
        assert!(render(&unloadable, Capture::Run, Capture::Run, &take).is_err());
        let db = db_vs_signal(&replay_with(&unloadable, &views, &take).unwrap(), &real);
        eprintln!("replay without loading models vs real: {db:.1} dB");
        assert!(db < -120.0);
    }

    #[test]
    fn view_plans_match_a_full_render_bit_for_bit() {
        let take = tone(&[(82.0, 0.3), (247.0, 0.2), (1_200.0, 0.05)], 2.0);
        let base = rig_without_captures();
        let lab = ToneLab::open(&base, &take).unwrap();
        let mut next = base.clone();
        next.amp_bass_db = 4.0;
        next.amp_treble_db = -3.0;
        next.demud_frequency_hz = 250.0;
        next.amp_tight_hz = 150.0;
        next.reverb_mix = 0.4;
        let view = lab.evaluate(&next).unwrap();
        assert_eq!(view.plan, Plan::PedalView);
        let full = lab.evaluate_with(&next, Plan::Full).unwrap();
        assert_eq!(view.output, full.output);
    }

    #[test]
    fn tone_stack_estimate_matches_the_render_without_reactive_effects() {
        let take = tone(
            &[(82.0, 0.2), (300.0, 0.2), (2_000.0, 0.05), (6_000.0, 0.02)],
            3.0,
        );
        let base = EngineState {
            demud_enabled: false,
            gate_enabled: false,
            reverb_enabled: false,
            ..rig_without_captures()
        };
        let lab = ToneLab::open(&base, &take).unwrap();
        let gains = [3.0, -4.0, 5.0];
        let estimate = lab.estimate_tone_stack(gains);
        let next = EngineState {
            amp_bass_db: 3.0,
            amp_mid_db: -4.0,
            amp_treble_db: 5.0,
            ..base
        };
        let exact = lab.evaluate(&next).unwrap().attributes;
        assert!(
            (estimate.mud_db - exact.mud_db).abs() < 0.05,
            "{estimate:?} vs {exact:?}"
        );
        assert!(
            (estimate.fizz_db - exact.fizz_db).abs() < 0.05,
            "{estimate:?} vs {exact:?}"
        );
    }

    #[test]
    fn shapley_contributions_add_up_to_the_total_change() {
        let take = tone(&[(82.0, 0.3), (300.0, 0.3), (2_000.0, 0.05)], 2.0);
        let base = EngineState {
            amp_tight_hz: 160.0,
            ..rig_without_captures()
        };
        let lab = ToneLab::open(&base, &take).unwrap();
        let e = lab.explain().unwrap();
        assert!(e.exact);
        let sum: f32 = e.contributions.iter().map(|c| c.change.mud_db).sum();
        assert!(
            (sum - (e.current.mud_db - e.all_off.mud_db)).abs() < 1e-3,
            "efficiency axiom"
        );
    }

    #[test]
    fn batched_what_ifs_share_views_and_match_one_by_one() {
        let take = tone(&[(82.0, 0.3), (300.0, 0.3), (2_000.0, 0.05)], 2.0);
        let base = EngineState {
            compressor_enabled: true,
            amp_tight_hz: 150.0,
            ..rig_without_captures()
        };
        let lab = ToneLab::open(&base, &take).unwrap();
        let states: Vec<EngineState> = vec![
            EngineState {
                amp_treble_db: 4.0,
                ..base.clone()
            },
            EngineState {
                compressor_enabled: false,
                ..base.clone()
            },
            EngineState {
                compressor_enabled: false,
                demud_enabled: false,
                ..base.clone()
            },
            EngineState {
                compressor_enabled: false,
                amp_bass_db: -3.0,
                ..base.clone()
            },
            EngineState {
                amp_tight_hz: 0.0,
                reverb_mix: 0.1,
                ..base.clone()
            },
        ];
        let batch = lab.evaluate_many(&states);
        for (state, result) in states.iter().zip(batch) {
            let one = lab.evaluate(state).unwrap();
            assert_eq!(result.unwrap(), (one.plan, one.attributes));
        }
    }

    #[test]
    fn loudness_matching_equalises_level_not_tone() {
        let a: Vec<[f32; 2]> = tone(&[(1_000.0, 0.5)], 2.0)
            .iter()
            .map(|x| [*x, *x])
            .collect();
        let quiet: Vec<[f32; 2]> = a.iter().map(|[l, r]| [l * 0.25, r * 0.25]).collect();
        let louder = loudness_lufs(&a) - loudness_lufs(&quiet);
        assert!((louder - 12.04).abs() < 0.05, "{louder}");
        let matched = match_loudness(&quiet, &a);
        assert!((loudness_lufs(&matched) - loudness_lufs(&a)).abs() < 0.01);
        // A 0 dBFS 1 kHz sine in both channels reads 0 LUFS (BS.1770).
        let full: Vec<[f32; 2]> = (0..96_000)
            .map(|i| (2.0 * std::f32::consts::PI * 1_000.0 * i as f32 / 48_000.0).sin())
            .map(|x| [x, x])
            .collect();
        assert!(loudness_lufs(&full).abs() < 0.3, "{}", loudness_lufs(&full));
    }

    #[test]
    fn a_silent_take_is_refused() {
        let hum = tone(&[(60.0, 0.0002)], 3.0);
        let error = ToneLab::open(&rig_without_captures(), &hum).err().unwrap();
        assert!(error.contains("no playing"), "{error}");
    }

    #[test]
    fn loudest_window_finds_the_playing() {
        let mut take = vec![0.0; RATE as usize * 20];
        for s in &mut take[RATE as usize * 9..RATE as usize * 15] {
            *s = 0.5;
        }
        let start = loudest_window(&take, 4.0) as f32 / RATE as f32;
        assert!((9.0..=11.0).contains(&start), "{start}");
    }
}
