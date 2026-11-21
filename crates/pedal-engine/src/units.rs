//! One implementation per effect, shared by the pedalboard chain and Patch Lab.
//!
//! Each unit owns one channel of an effect: its DSP state, its parameter
//! ranges, and how a live change is applied. The pedalboard (`effects.rs`)
//! runs a unit per channel with settings copied from its atomics every block;
//! Patch Lab (`StereoUnits`) runs two and changes them through `set`. A fix
//! or a new parameter in a unit therefore reaches both.
//!
//! Rules for units: no allocation, locking or I/O in `process`/`set`/`reset`;
//! `set` validates (Patch Lab documents are rejected when out of range) and
//! never clears DSP history; `configure` clamps (the pedalboard's controls
//! are already range-checked, this only guards the audio thread).
use crate::node_rig::StereoNode;
use std::f32::consts::{FRAC_PI_2, TAU};

/// One channel of an effect.
pub trait Unit: Send {
    /// Processes one channel's samples in place.
    fn process(&mut self, samples: &mut [f32]);
    /// A live parameter change by name; false when unknown or out of range.
    fn set(&mut self, parameter: &str, value: f32) -> bool;
    /// Clears DSP history (silence, phases back to their start).
    fn reset(&mut self);
    /// Switches the effect on or off the way the pedalboard does. Returns
    /// false when off simply means "skip processing" (the default).
    fn set_enabled(&mut self, _on: bool) -> bool {
        false
    }
    /// What this unit reports to the pedalboard's meters (GR for a
    /// compressor), if anything.
    fn meter_value(&self) -> f32 {
        0.0
    }
}

/// Where a node reports a meter reading (the engine's meters for the
/// pedalboard's graph; nowhere for a Patch Lab draft).
pub type MeterSink = Box<dyn Fn(f32) + Send>;

fn in_range(value: f32, range: std::ops::RangeInclusive<f32>) -> bool {
    value.is_finite() && range.contains(&value)
}

/// Linear-interpolated read `delay` samples behind `write` in a ring.
/// Increasing fractional delay moves toward the OLDER sample, including at
/// ring wrap and whole-sample boundaries.
pub fn delayed_sample(buffer: &[f32], write: usize, delay: f32) -> f32 {
    let whole = delay as usize;
    let read = (write + buffer.len() - whole % buffer.len()) % buffer.len();
    let older = (read + buffer.len() - 1) % buffer.len();
    buffer[read] + (buffer[older] - buffer[read]) * delay.fract()
}

/// Starting LFO phase per channel: the right channel runs a quarter cycle
/// ahead for a wide stereo image.
fn start_phase(channel: usize) -> f32 {
    if channel == 1 { FRAC_PI_2 } else { 0.0 }
}

// ---------------------------------------------------------------- modulation

/// Shared shape of chorus and flanger: a modulated short delay.
struct Sweep {
    buffer: Vec<f32>,
    write: usize,
    phase: f32,
    channel: usize,
    sample_rate: f32,
    /// Base and swept delay, in seconds.
    base: f32,
    span: f32,
}

impl Sweep {
    fn new(rate: u32, channel: usize, buffer_seconds: f32, base: f32, span: f32) -> Self {
        let sample_rate = rate as f32;
        Self {
            buffer: vec![0.0; (sample_rate * buffer_seconds) as usize],
            write: 0,
            phase: start_phase(channel),
            channel,
            sample_rate,
            base,
            span,
        }
    }

    fn process(&mut self, samples: &mut [f32], rate_hz: f32, depth: f32, feedback: f32, mix: f32) {
        let base_delay = self.sample_rate * self.base;
        let depth_samples = self.sample_rate * self.span * depth;
        for sample in samples {
            let delay = base_delay + depth_samples * (self.phase.sin() + 1.0) * 0.5;
            let delayed = delayed_sample(&self.buffer, self.write, delay);
            self.buffer[self.write] = *sample + delayed * feedback;
            self.write = (self.write + 1) % self.buffer.len();
            self.phase = (self.phase + TAU * rate_hz / self.sample_rate) % TAU;
            *sample = *sample * (1.0 - mix) + delayed * mix;
        }
    }

    fn reset(&mut self) {
        self.buffer.fill(0.0);
        self.write = 0;
        self.phase = start_phase(self.channel);
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ChorusSettings {
    pub rate_hz: f32,
    pub depth: f32,
    pub mix: f32,
}

pub struct Chorus {
    sweep: Sweep,
    pub settings: ChorusSettings,
}

impl Chorus {
    pub const RATE_HZ: std::ops::RangeInclusive<f32> = 0.05..=8.0;

    pub fn new(rate: u32, channel: usize, settings: ChorusSettings) -> Self {
        Self {
            sweep: Sweep::new(rate, channel, 0.04, 0.014, 0.009),
            settings,
        }
    }

    pub fn valid(s: ChorusSettings) -> bool {
        in_range(s.rate_hz, Self::RATE_HZ)
            && in_range(s.depth, 0.0..=1.0)
            && in_range(s.mix, 0.0..=1.0)
    }

    /// Pedalboard: take its current controls, clamped.
    pub fn configure(&mut self, s: ChorusSettings) {
        self.settings = ChorusSettings {
            rate_hz: s.rate_hz.clamp(0.05, 8.0),
            depth: s.depth.clamp(0.0, 1.0),
            mix: s.mix.clamp(0.0, 1.0),
        };
    }
}

impl Unit for Chorus {
    fn process(&mut self, samples: &mut [f32]) {
        let s = self.settings;
        self.sweep.process(samples, s.rate_hz, s.depth, 0.0, s.mix);
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        match parameter {
            "rate_hz" if in_range(value, Self::RATE_HZ) => self.settings.rate_hz = value,
            "depth" if in_range(value, 0.0..=1.0) => self.settings.depth = value,
            "mix" if in_range(value, 0.0..=1.0) => self.settings.mix = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.sweep.reset();
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FlangerSettings {
    pub rate_hz: f32,
    pub depth: f32,
    pub feedback: f32,
    pub mix: f32,
}

/// A short modulated delay with feedback for the classic comb-filter sweep.
pub struct Flanger {
    sweep: Sweep,
    pub settings: FlangerSettings,
}

impl Flanger {
    pub const RATE_HZ: std::ops::RangeInclusive<f32> = 0.05..=5.0;
    pub const FEEDBACK: std::ops::RangeInclusive<f32> = -0.85..=0.85;

    pub fn new(rate: u32, channel: usize, settings: FlangerSettings) -> Self {
        Self {
            sweep: Sweep::new(rate, channel, 0.012, 0.0015, 0.0045),
            settings,
        }
    }

    pub fn valid(s: FlangerSettings) -> bool {
        in_range(s.rate_hz, Self::RATE_HZ)
            && in_range(s.depth, 0.0..=1.0)
            && in_range(s.feedback, Self::FEEDBACK)
            && in_range(s.mix, 0.0..=1.0)
    }

    pub fn configure(&mut self, s: FlangerSettings) {
        self.settings = FlangerSettings {
            rate_hz: s.rate_hz.clamp(0.05, 5.0),
            depth: s.depth.clamp(0.0, 1.0),
            feedback: s.feedback.clamp(-0.85, 0.85),
            mix: s.mix.clamp(0.0, 1.0),
        };
    }
}

impl Unit for Flanger {
    fn process(&mut self, samples: &mut [f32]) {
        let s = self.settings;
        self.sweep
            .process(samples, s.rate_hz, s.depth, s.feedback, s.mix);
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        match parameter {
            "rate_hz" if in_range(value, Self::RATE_HZ) => self.settings.rate_hz = value,
            "depth" if in_range(value, 0.0..=1.0) => self.settings.depth = value,
            "feedback" if in_range(value, Self::FEEDBACK) => self.settings.feedback = value,
            "mix" if in_range(value, 0.0..=1.0) => self.settings.mix = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.sweep.reset();
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TremoloSettings {
    pub rate_hz: f32,
    pub depth: f32,
}

pub struct Tremolo {
    phase: f32,
    sample_rate: f32,
    pub settings: TremoloSettings,
}

impl Tremolo {
    pub const RATE_HZ: std::ops::RangeInclusive<f32> = 0.1..=18.0;

    /// Both channels pulse together: a tremolo, not an auto-pan.
    pub fn new(rate: u32, _channel: usize, settings: TremoloSettings) -> Self {
        Self {
            phase: 0.0,
            sample_rate: rate as f32,
            settings,
        }
    }

    pub fn valid(s: TremoloSettings) -> bool {
        in_range(s.rate_hz, Self::RATE_HZ) && in_range(s.depth, 0.0..=1.0)
    }

    pub fn configure(&mut self, s: TremoloSettings) {
        self.settings = TremoloSettings {
            rate_hz: s.rate_hz.clamp(0.1, 18.0),
            depth: s.depth.clamp(0.0, 1.0),
        };
    }
}

impl Unit for Tremolo {
    fn process(&mut self, samples: &mut [f32]) {
        let TremoloSettings { rate_hz, depth } = self.settings;
        for sample in samples {
            let lfo = (self.phase.sin() + 1.0) * 0.5;
            let gain = 1.0 - depth + depth * lfo;
            *sample *= gain;
            self.phase = (self.phase + TAU * rate_hz / self.sample_rate) % TAU;
        }
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        match parameter {
            "rate_hz" if in_range(value, Self::RATE_HZ) => self.settings.rate_hz = value,
            "depth" if in_range(value, 0.0..=1.0) => self.settings.depth = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.phase = 0.0;
    }
}

// --------------------------------------------------------------------- space

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DelaySettings {
    pub time_ms: f32,
    pub feedback: f32,
    pub mix: f32,
    /// How much the repeats duck under your playing (0 = off).
    pub duck: f32,
}

/// The pedal delay: repeats with feedback, mixed, ducking under playing.
pub struct Delay {
    buffer: Vec<f32>,
    write: usize,
    ducker: crate::duck::Ducker,
    sample_rate: f32,
    pub settings: DelaySettings,
}

impl Delay {
    pub const TIME_MS: std::ops::RangeInclusive<f32> = 20.0..=1_800.0;
    pub const FEEDBACK: std::ops::RangeInclusive<f32> = 0.0..=0.92;

    pub fn new(rate: u32, _channel: usize, settings: DelaySettings) -> Self {
        let sample_rate = rate as f32;
        Self {
            buffer: vec![0.0; (sample_rate * 2.0) as usize],
            write: 0,
            ducker: crate::duck::Ducker::new(rate),
            sample_rate,
            settings,
        }
    }

    pub fn valid(s: DelaySettings) -> bool {
        in_range(s.time_ms, Self::TIME_MS)
            && in_range(s.feedback, Self::FEEDBACK)
            && in_range(s.mix, 0.0..=1.0)
            && in_range(s.duck, 0.0..=1.0)
    }

    pub fn configure(&mut self, s: DelaySettings) {
        self.settings = DelaySettings {
            time_ms: s.time_ms.clamp(20.0, 1_800.0),
            feedback: s.feedback.clamp(0.0, 0.92),
            mix: s.mix.clamp(0.0, 1.0),
            duck: s.duck.clamp(0.0, 1.0),
        };
    }
}

impl Unit for Delay {
    fn process(&mut self, samples: &mut [f32]) {
        let DelaySettings {
            time_ms,
            feedback,
            mix,
            duck,
        } = self.settings;
        let delay_samples = (time_ms * self.sample_rate / 1_000.0) as usize;
        for sample in samples {
            let read = (self.write + self.buffer.len() - delay_samples) % self.buffer.len();
            let delayed = self.buffer[read];
            self.buffer[self.write] = *sample + delayed * feedback;
            self.write = (self.write + 1) % self.buffer.len();
            // Only the output ducks; repeats keep building in the buffer and
            // bloom once you stop.
            let wet = delayed * mix * self.ducker.tick(*sample, duck);
            *sample = *sample * (1.0 - mix) + wet;
        }
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        match parameter {
            "time_ms" if in_range(value, Self::TIME_MS) => self.settings.time_ms = value,
            "feedback" if in_range(value, Self::FEEDBACK) => self.settings.feedback = value,
            "mix" if in_range(value, 0.0..=1.0) => self.settings.mix = value,
            "duck" if in_range(value, 0.0..=1.0) => self.settings.duck = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.buffer.fill(0.0);
        self.write = 0;
        self.ducker = crate::duck::Ducker::new(self.sample_rate as u32);
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ReverbSettings {
    /// Off lets the tail ring out, then the unit goes quiet and idle.
    pub enabled: bool,
    pub decay_seconds: f32,
    pub mix: f32,
    pub duck: f32,
}

/// The FDN reverb with a smoothed mix, ducking, and a tail that rings out
/// after it's switched off.
pub struct Reverb {
    reverb: crate::reverb::Reverb,
    ducker: crate::duck::Ducker,
    /// The mix actually applied, smoothed toward the setting.
    mix: f32,
    remaining: usize,
    sample_rate: f32,
    pub settings: ReverbSettings,
}

impl Reverb {
    pub const DECAY_SECONDS: std::ops::RangeInclusive<f32> = 0.3..=12.0;

    pub fn new(rate: u32, channel: usize, settings: ReverbSettings) -> Self {
        Self {
            reverb: if channel == 1 {
                // Slightly different delay lengths decorrelate the channels.
                crate::reverb::Reverb::with_spread(rate, 1.071)
            } else {
                crate::reverb::Reverb::new(rate)
            },
            ducker: crate::duck::Ducker::new(rate),
            mix: 0.0,
            remaining: 0,
            sample_rate: rate as f32,
            settings,
        }
    }

    pub fn valid(s: ReverbSettings) -> bool {
        in_range(s.decay_seconds, Self::DECAY_SECONDS)
            && in_range(s.mix, 0.0..=1.0)
            && in_range(s.duck, 0.0..=1.0)
    }

    pub fn configure(&mut self, s: ReverbSettings) {
        self.settings = ReverbSettings {
            enabled: s.enabled,
            decay_seconds: s.decay_seconds,
            mix: s.mix,
            duck: s.duck,
        };
    }
}

impl Unit for Reverb {
    fn process(&mut self, samples: &mut [f32]) {
        let ReverbSettings {
            enabled,
            decay_seconds,
            mix,
            duck,
        } = self.settings;
        if enabled {
            self.remaining =
                (self.sample_rate * (decay_seconds.clamp(0.3, 12.0) * 2.0 + 0.2)) as usize;
        } else if self.remaining == 0 {
            return;
        }
        self.reverb.set_decay(decay_seconds);
        let target = if enabled { mix.clamp(0.0, 1.0) } else { 0.0 };
        let smoothing = 1.0 - (-1.0 / (0.010 * self.sample_rate)).exp();
        let duck = duck.clamp(0.0, 1.0);
        for sample in samples.iter_mut() {
            let dry = *sample;
            let wet =
                self.reverb.tick(if enabled { dry } else { 0.0 }) * self.ducker.tick(dry, duck);
            self.mix += (target - self.mix) * smoothing;
            *sample = dry * (1.0 - self.mix) + wet * self.mix;
        }
        if !enabled {
            self.remaining = self.remaining.saturating_sub(samples.len());
            if self.remaining == 0 {
                self.reverb.clear();
                self.mix = 0.0;
            }
        }
    }
    fn set_enabled(&mut self, on: bool) -> bool {
        // Off lets the tail ring out, as on the pedalboard.
        self.settings.enabled = on;
        true
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        match parameter {
            "decay_seconds" if in_range(value, Self::DECAY_SECONDS) => {
                self.settings.decay_seconds = value
            }
            "mix" if in_range(value, 0.0..=1.0) => self.settings.mix = value,
            "duck" if in_range(value, 0.0..=1.0) => self.settings.duck = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.reverb.clear();
        self.ducker = crate::duck::Ducker::new(self.sample_rate as u32);
        self.mix = if self.settings.enabled {
            self.settings.mix
        } else {
            0.0
        };
        self.remaining = 0;
    }
}

// ------------------------------------------------------------ dynamics & EQ

/// The pedal compressor (`compressor.rs`) with its settings.
pub struct Compressor {
    compressor: crate::compressor::Compressor,
    sample_rate: u32,
    pub settings: crate::compressor::CompressorSettings,
    /// Most gain reduction (dB) in the last `process` call, for meters.
    pub last_reduction_db: f32,
}

impl Compressor {
    pub fn new(
        rate: u32,
        _channel: usize,
        settings: crate::compressor::CompressorSettings,
    ) -> Self {
        Self {
            compressor: crate::compressor::Compressor::new(rate),
            sample_rate: rate,
            settings,
            last_reduction_db: 0.0,
        }
    }

    pub fn valid(s: &crate::compressor::CompressorSettings) -> bool {
        in_range(s.threshold_db, -48.0..=0.0)
            && in_range(s.ratio, 1.0..=20.0)
            && in_range(s.attack_ms, 0.5..=50.0)
            && in_range(s.release_ms, 30.0..=500.0)
            && in_range(s.level_db, -12.0..=24.0)
            && in_range(s.mix, 0.0..=1.0)
    }
}

impl Unit for Compressor {
    fn process(&mut self, samples: &mut [f32]) {
        self.last_reduction_db = self.compressor.process(self.settings, samples);
    }
    fn set_enabled(&mut self, on: bool) -> bool {
        self.settings.enabled = on;
        true
    }
    fn meter_value(&self) -> f32 {
        self.last_reduction_db
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        let s = &mut self.settings;
        match parameter {
            "threshold_db" if in_range(value, -48.0..=0.0) => s.threshold_db = value,
            "ratio" if in_range(value, 1.0..=20.0) => s.ratio = value,
            "attack_ms" if in_range(value, 0.5..=50.0) => s.attack_ms = value,
            "release_ms" if in_range(value, 30.0..=500.0) => s.release_ms = value,
            "level_db" if in_range(value, -12.0..=24.0) => s.level_db = value,
            "mix" if in_range(value, 0.0..=1.0) => s.mix = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.compressor = crate::compressor::Compressor::new(self.sample_rate);
    }
}

/// The pedal 3-band EQ (`tone_eq.rs`).
pub struct Eq {
    eq: crate::tone_eq::ToneEq,
    sample_rate: u32,
    /// Low, mid, high in dB.
    pub gains: [f32; 3],
    /// Off glides flat, as on the pedalboard.
    pub enabled: bool,
}

impl Eq {
    pub const GAIN_DB: std::ops::RangeInclusive<f32> = -12.0..=12.0;

    /// Starts flat and glides to `gains`, as every later change does.
    pub fn new(rate: u32, _channel: usize, gains: [f32; 3]) -> Self {
        Self {
            eq: crate::tone_eq::ToneEq::new(rate, [0.0; 3]),
            sample_rate: rate,
            gains,
            enabled: true,
        }
    }

    pub fn valid(gains: [f32; 3]) -> bool {
        gains.iter().all(|g| in_range(*g, Self::GAIN_DB))
    }
}

impl Unit for Eq {
    fn set_enabled(&mut self, on: bool) -> bool {
        self.enabled = on;
        true
    }
    fn process(&mut self, samples: &mut [f32]) {
        self.eq
            .set_gains(if self.enabled { self.gains } else { [0.0; 3] });
        for sample in samples {
            *sample = self.eq.tick(*sample);
        }
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        let band = match parameter {
            "low_db" => 0,
            "mid_db" => 1,
            "high_db" => 2,
            _ => return false,
        };
        if !in_range(value, Self::GAIN_DB) {
            return false;
        }
        self.gains[band] = value;
        true
    }
    fn reset(&mut self) {
        self.eq = crate::tone_eq::ToneEq::new(self.sample_rate, [0.0; 3]);
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GateSettings {
    pub enabled: bool,
    pub threshold_db: f32,
    pub hysteresis_db: f32,
    pub hold_ms: f32,
    pub release_ms: f32,
    pub range_db: f32,
}

/// The pedal noise gate (`gate.rs`). The pedalboard detects on the clean
/// input and applies the gain after the amp (`gain`); Patch Lab gates the
/// signal it is given (`process`).
pub struct Gate {
    gate: crate::gate::Gate,
    sample_rate: u32,
    pub settings: GateSettings,
}

impl Gate {
    pub const THRESHOLD_DB: std::ops::RangeInclusive<f32> = -120.0..=-10.0;

    pub fn new(rate: u32, _channel: usize, settings: GateSettings) -> Self {
        Self {
            gate: crate::gate::Gate::new(rate, settings.enabled),
            sample_rate: rate,
            settings,
        }
    }

    pub fn valid(s: GateSettings) -> bool {
        in_range(s.threshold_db, Self::THRESHOLD_DB)
            && in_range(s.hysteresis_db, 0.0..=30.0)
            && in_range(s.hold_ms, 0.0..=500.0)
            && in_range(s.release_ms, 5.0..=1_000.0)
            && in_range(s.range_db, 0.0..=90.0)
    }

    /// Applies the settings; `extra_hold` frames cover latency of what the
    /// gain is applied after (the pedalboard's clean octaver).
    pub fn configure(&mut self, extra_hold: usize) {
        let s = self.settings;
        self.gate.configure(
            s.enabled,
            s.threshold_db,
            s.hysteresis_db,
            s.hold_ms,
            s.release_ms,
            s.range_db,
            extra_hold,
        );
    }

    /// The gate's gain for one detection sample.
    pub fn gain(&mut self, sample: f32) -> f32 {
        self.gate.tick(sample)
    }

    pub fn envelope(&self) -> f32 {
        self.gate.envelope()
    }
}

impl Unit for Gate {
    fn set_enabled(&mut self, on: bool) -> bool {
        self.settings.enabled = on;
        true
    }
    fn process(&mut self, samples: &mut [f32]) {
        self.configure(0);
        for sample in samples {
            *sample *= self.gate.tick(*sample);
        }
    }
    fn set(&mut self, parameter: &str, value: f32) -> bool {
        let s = &mut self.settings;
        match parameter {
            "threshold_db" if in_range(value, Self::THRESHOLD_DB) => s.threshold_db = value,
            "hysteresis_db" if in_range(value, 0.0..=30.0) => s.hysteresis_db = value,
            "hold_ms" if in_range(value, 0.0..=500.0) => s.hold_ms = value,
            "release_ms" if in_range(value, 5.0..=1_000.0) => s.release_ms = value,
            "range_db" if in_range(value, 0.0..=90.0) => s.range_db = value,
            _ => return false,
        }
        true
    }
    fn reset(&mut self) {
        self.gate = crate::gate::Gate::new(self.sample_rate, self.settings.enabled);
    }
}

// -------------------------------------------------- stereo-linked effects
//
// DEHISS, DE-MUD and HARMONY treat left and right together (one detector or
// one pitch for both), so their shared struct is the whole effect: the
// pedalboard calls it directly, and these nodes wrap the same struct.

fn deinterleave(frames: &[[f32; 2]], left: &mut [f32], right: &mut [f32]) {
    for (i, frame) in frames.iter().enumerate() {
        left[i] = frame[0];
        right[i] = frame[1];
    }
}

fn interleave(frames: &mut [[f32; 2]], left: &[f32], right: &[f32]) {
    for (i, frame) in frames.iter_mut().enumerate() {
        *frame = [left[i], right[i]];
    }
}

/// Patch Lab DEHISS: `dehiss::Dehiss`, as on the pedalboard.
pub struct DehissNode {
    dehiss: crate::dehiss::Dehiss,
    meter: crate::dehiss::HissMeter,
    /// The pedalboard's learn flag and hiss meter, when this is its dehiss.
    pub telemetry: Option<std::sync::Arc<crate::effects::EffectsParameters>>,
    sample_rate: u32,
    pub settings: crate::dehiss::DehissSettings,
}

impl DehissNode {
    pub fn new(
        rate: u32,
        threshold_db: f32,
        frequency_hz: f32,
        range_db: f32,
    ) -> Result<Self, &'static str> {
        use crate::dehiss::{
            FREQUENCY_RANGE_HZ as F, RANGE_RANGE_DB as R, THRESHOLD_RANGE_DB as T,
        };
        if !in_range(threshold_db, T.0..=T.1)
            || !in_range(frequency_hz, F.0..=F.1)
            || !in_range(range_db, R.0..=R.1)
        {
            return Err("Invalid dehiss configuration");
        }
        Ok(Self {
            dehiss: crate::dehiss::Dehiss::new(rate),
            meter: crate::dehiss::HissMeter::default(),
            telemetry: None,
            sample_rate: rate,
            settings: crate::dehiss::DehissSettings {
                enabled: true,
                threshold_db,
                frequency_hz,
                range_db,
                measure: false,
            },
        })
    }
}

impl StereoNode for DehissNode {
    fn latency_samples(&self) -> usize {
        0
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    fn reset(&mut self) {
        self.dehiss = crate::dehiss::Dehiss::new(self.sample_rate);
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        use crate::dehiss::{
            FREQUENCY_RANGE_HZ as F, RANGE_RANGE_DB as R, THRESHOLD_RANGE_DB as T,
        };
        let s = &mut self.settings;
        match parameter {
            "enabled" if in_range(value, 0.0..=1.0) => s.enabled = value >= 0.5,
            "threshold_db" if in_range(value, T.0..=T.1) => s.threshold_db = value,
            "frequency_hz" if in_range(value, F.0..=F.1) => s.frequency_hz = value,
            "range_db" if in_range(value, R.0..=R.1) => s.range_db = value,
            _ => return false,
        }
        true
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        for chunk in frames.chunks_mut(128) {
            let (mut l, mut r) = ([0.0; 128], [0.0; 128]);
            let n = chunk.len();
            deinterleave(chunk, &mut l, &mut r);
            match &self.telemetry {
                Some(params) => {
                    // LEARN measures through the pedalboard's meter.
                    let settings = crate::dehiss::DehissSettings {
                        measure: params.dehiss_settings().measure,
                        ..self.settings
                    };
                    self.dehiss.process(
                        settings,
                        &params.dehiss_meter,
                        &mut l[..n],
                        Some(&mut r[..n]),
                    );
                }
                None => {
                    self.dehiss
                        .process(self.settings, &self.meter, &mut l[..n], Some(&mut r[..n]))
                }
            }
            interleave(chunk, &l, &r);
        }
    }
}

/// Patch Lab DE-MUD: `demud::Demud`, as on the pedalboard.
pub struct DemudNode {
    demud: crate::demud::Demud,
    /// The cut in dB per block (the pedalboard's DE-MUD readout).
    pub meter: Option<MeterSink>,
    sample_rate: u32,
    pub settings: crate::demud::DemudSettings,
}

impl DemudNode {
    pub fn new(
        rate: u32,
        threshold_db: f32,
        frequency_hz: f32,
        range_db: f32,
    ) -> Result<Self, &'static str> {
        use crate::demud::{FREQUENCY_RANGE_HZ as F, RANGE_RANGE_DB as R, THRESHOLD_RANGE_DB as T};
        if !in_range(threshold_db, T.0..=T.1)
            || !in_range(frequency_hz, F.0..=F.1)
            || !in_range(range_db, R.0..=R.1)
        {
            return Err("Invalid de-mud configuration");
        }
        Ok(Self {
            demud: crate::demud::Demud::new(rate),
            meter: None,
            sample_rate: rate,
            settings: crate::demud::DemudSettings {
                enabled: true,
                threshold_db,
                frequency_hz,
                range_db,
            },
        })
    }
}

impl StereoNode for DemudNode {
    fn latency_samples(&self) -> usize {
        0
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    fn reset(&mut self) {
        self.demud = crate::demud::Demud::new(self.sample_rate);
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        use crate::demud::{FREQUENCY_RANGE_HZ as F, RANGE_RANGE_DB as R, THRESHOLD_RANGE_DB as T};
        let s = &mut self.settings;
        match parameter {
            "enabled" if in_range(value, 0.0..=1.0) => s.enabled = value >= 0.5,
            "threshold_db" if in_range(value, T.0..=T.1) => s.threshold_db = value,
            "frequency_hz" if in_range(value, F.0..=F.1) => s.frequency_hz = value,
            "range_db" if in_range(value, R.0..=R.1) => s.range_db = value,
            _ => return false,
        }
        true
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        for chunk in frames.chunks_mut(128) {
            let (mut l, mut r) = ([0.0; 128], [0.0; 128]);
            let n = chunk.len();
            deinterleave(chunk, &mut l, &mut r);
            let cut = self
                .demud
                .process(self.settings, &mut l[..n], Some(&mut r[..n]));
            if let Some(sink) = &self.meter {
                sink(cut);
            }
            interleave(chunk, &l, &r);
        }
    }
}

/// Patch Lab HARMONY: `harmonizer::Harmonizer`, as on the pedalboard. It
/// follows the pitch of its key input when it has one (the clean guitar, as
/// the pedalboard does), otherwise of the signal it processes.
pub struct HarmonyNode {
    harmonizer: Box<crate::harmonizer::Harmonizer>,
    sample_rate: u32,
    pub settings: crate::harmonizer::HarmonizerSettings,
}

impl HarmonyNode {
    pub const KEY: std::ops::RangeInclusive<f32> = 0.0..=11.0;
    pub const SCALE: std::ops::RangeInclusive<f32> = 0.0..=5.0;
    pub const STEPS: std::ops::RangeInclusive<f32> = -7.0..=7.0;

    pub fn new(
        rate: u32,
        key: i32,
        scale: i32,
        steps: i32,
        mix: f32,
    ) -> Result<Self, &'static str> {
        if !Self::KEY.contains(&(key as f32))
            || !Self::SCALE.contains(&(scale as f32))
            || !Self::STEPS.contains(&(steps as f32))
            || !in_range(mix, 0.0..=1.0)
        {
            return Err("Invalid harmony configuration");
        }
        Ok(Self {
            harmonizer: Box::new(crate::harmonizer::Harmonizer::new(rate)),
            sample_rate: rate,
            settings: crate::harmonizer::HarmonizerSettings {
                enabled: true,
                key,
                scale: scale as usize,
                steps,
                mix,
            },
        })
    }

    fn run(&mut self, frames: &mut [[f32; 2]], key: Option<&[[f32; 2]]>) {
        for (index, chunk) in frames.chunks_mut(128).enumerate() {
            let (mut l, mut r) = ([0.0; 128], [0.0; 128]);
            let n = chunk.len();
            deinterleave(chunk, &mut l, &mut r);
            let mut clean = [0.0; 128];
            let source = key.map_or(&*chunk, |k| &k[index * 128..index * 128 + n]);
            for (c, f) in clean.iter_mut().zip(source) {
                *c = (f[0] + f[1]) * 0.5;
            }
            self.harmonizer.track(&clean[..n]);
            self.harmonizer
                .process(&mut l[..n], Some(&mut r[..n]), self.settings);
            interleave(chunk, &l, &r);
        }
    }
}

impl StereoNode for HarmonyNode {
    fn latency_samples(&self) -> usize {
        0 // The harmony voice lags by design; the dry signal doesn't.
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    fn reset(&mut self) {
        self.harmonizer = Box::new(crate::harmonizer::Harmonizer::new(self.sample_rate));
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        let s = &mut self.settings;
        match parameter {
            "enabled" if in_range(value, 0.0..=1.0) => s.enabled = value >= 0.5,
            "key" if in_range(value, Self::KEY) => s.key = value.round() as i32,
            "scale" if in_range(value, Self::SCALE) => s.scale = value.round() as usize,
            "steps" if in_range(value, Self::STEPS) => s.steps = value.round() as i32,
            "mix" if in_range(value, 0.0..=1.0) => s.mix = value,
            _ => return false,
        }
        true
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        self.run(frames, None);
    }
    fn process_block_keyed(&mut self, frames: &mut [[f32; 2]], key: &[[f32; 2]]) {
        self.run(frames, Some(key));
    }
}

// ------------------------------------------------------------ Patch Lab glue

/// A unit per channel as a Patch Lab node.
pub struct StereoUnits<U: Unit> {
    channels: [U; 2],
    /// Off and the unit doesn't handle it: skipped, as on the pedalboard.
    skipped: bool,
    meter: Option<MeterSink>,
}

impl<U: Unit> StereoUnits<U> {
    /// `make(channel)` builds the unit for channel 0 (left) and 1 (right).
    pub fn new(mut make: impl FnMut(usize) -> U) -> Self {
        Self {
            channels: [make(0), make(1)],
            skipped: false,
            meter: None,
        }
    }

    /// Reports the louder channel's meter reading after every block.
    pub fn with_meter(mut self, sink: MeterSink) -> Self {
        self.meter = Some(sink);
        self
    }
}

impl<U: Unit> StereoNode for StereoUnits<U> {
    fn latency_samples(&self) -> usize {
        0 // Effect delays are musical, not compensation latency.
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    fn reset(&mut self) {
        for channel in &mut self.channels {
            channel.reset();
        }
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        if parameter == "enabled" {
            if !in_range(value, 0.0..=1.0) {
                return false;
            }
            let on = value >= 0.5;
            let handled = self.channels[0].set_enabled(on);
            self.channels[1].set_enabled(on);
            self.skipped = !on && !handled;
            return true;
        }
        // Both channels share their settings; validated once.
        let applied = self.channels[0].set(parameter, value);
        if applied {
            self.channels[1].set(parameter, value);
        }
        applied
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        if self.skipped {
            return;
        }
        for chunk in frames.chunks_mut(128) {
            let mut left = [0.0; 128];
            let mut right = [0.0; 128];
            for (i, frame) in chunk.iter().enumerate() {
                left[i] = frame[0];
                right[i] = frame[1];
            }
            let n = chunk.len();
            self.channels[0].process(&mut left[..n]);
            self.channels[1].process(&mut right[..n]);
            for (i, frame) in chunk.iter_mut().enumerate() {
                *frame = [left[i], right[i]];
            }
        }
        if let Some(sink) = &self.meter {
            sink(
                self.channels[0]
                    .meter_value()
                    .max(self.channels[1].meter_value()),
            );
        }
    }
}

/// A stereo gate: one detector on the mid signal, the same gain on both
/// channels, so the image doesn't wander as it opens and closes.
pub struct StereoGate {
    gate: Gate,
    /// Extra hold for a voice that lags the key (the clean octaver's).
    extra_hold: usize,
    /// The detector's loudest envelope per block (the pedalboard's gate
    /// floor meter).
    meter: Option<MeterSink>,
}

impl StereoGate {
    pub fn new(rate: u32, settings: GateSettings) -> Self {
        Self {
            gate: Gate::new(rate, 0, settings),
            extra_hold: 0,
            meter: None,
        }
    }

    pub fn with_extra_hold(mut self, frames: usize) -> Self {
        self.extra_hold = frames;
        self.gate.configure(frames);
        self
    }

    pub fn with_meter(mut self, sink: MeterSink) -> Self {
        self.meter = Some(sink);
        self
    }

    fn report(&self, loudest: f32) {
        if let Some(sink) = &self.meter {
            sink(loudest);
        }
    }
}

impl StereoNode for StereoGate {
    fn latency_samples(&self) -> usize {
        0
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let gain = self.gate.gain((input[0] + input[1]) * 0.5);
        [input[0] * gain, input[1] * gain]
    }
    fn reset(&mut self) {
        self.gate.reset();
        self.gate.configure(self.extra_hold);
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        if parameter == "enabled" && in_range(value, 0.0..=1.0) {
            self.gate.set_enabled(value >= 0.5);
            self.gate.configure(self.extra_hold);
            return true;
        }
        let applied = self.gate.set(parameter, value);
        if applied {
            self.gate.configure(self.extra_hold);
        }
        applied
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        let mut loudest = 0.0_f32;
        for frame in frames {
            let gain = self.gate.gain((frame[0] + frame[1]) * 0.5);
            loudest = loudest.max(self.gate.envelope());
            *frame = [frame[0] * gain, frame[1] * gain];
        }
        self.report(loudest);
    }
    /// Listens to the key (the clean guitar, on the pedalboard) and gates
    /// the signal it is given, e.g. an amp's idle hiss.
    fn process_block_keyed(&mut self, frames: &mut [[f32; 2]], key: &[[f32; 2]]) {
        let mut loudest = 0.0_f32;
        for (frame, key) in frames.iter_mut().zip(key) {
            let gain = self.gate.gain((key[0] + key[1]) * 0.5);
            loudest = loudest.max(self.gate.envelope());
            *frame = [frame[0] * gain, frame[1] * gain];
        }
        self.report(loudest);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn set_validates_and_keeps_history() {
        let mut chorus = Chorus::new(
            48_000,
            0,
            ChorusSettings {
                rate_hz: 1.0,
                depth: 0.5,
                mix: 0.5,
            },
        );
        let mut s = [1.0, 0.0, 0.0, 0.0];
        chorus.process(&mut s);
        assert!(chorus.set("rate_hz", 2.0));
        assert!(!chorus.set("rate_hz", 9.0), "out of range");
        assert!(!chorus.set("feedback", 0.1), "chorus has no feedback");
        assert_eq!(chorus.settings.rate_hz, 2.0);
    }

    #[test]
    fn stereo_units_match_two_mono_units() {
        let settings = FlangerSettings {
            rate_hz: 0.7,
            depth: 0.6,
            feedback: 0.4,
            mix: 0.5,
        };
        let mut node = StereoUnits::new(|ch| Flanger::new(48_000, ch, settings));
        let mut left = Flanger::new(48_000, 0, settings);
        let mut right = Flanger::new(48_000, 1, settings);
        let source: Vec<f32> = (0..1000).map(|i| (i as f32 * 0.05).sin()).collect();
        let mut frames: Vec<[f32; 2]> = source.iter().map(|s| [*s, -*s]).collect();
        node.process_block(&mut frames);
        let mut l = source.clone();
        let mut r: Vec<f32> = source.iter().map(|s| -*s).collect();
        left.process(&mut l);
        right.process(&mut r);
        for i in 0..source.len() {
            assert_eq!(frames[i], [l[i], r[i]]);
        }
    }

    #[test]
    fn reverb_at_full_mix_settles_to_wet_only_like_the_old_node() {
        let settings = ReverbSettings {
            enabled: true,
            decay_seconds: 2.0,
            mix: 1.0,
            duck: 0.0,
        };
        let mut unit = Reverb::new(48_000, 0, settings);
        let mut raw = crate::reverb::Reverb::new(48_000);
        raw.set_decay(2.0);
        let mut s: Vec<f32> = (0..48_000).map(|i| (i as f32 * 0.01).sin()).collect();
        let expected: Vec<f32> = s.iter().map(|x| raw.tick(*x)).collect();
        unit.process(&mut s);
        // After the 10 ms fade-in it is the wet return, within float
        // smoothing (the mix settles a hair under 1, as on the pedalboard).
        for (out, wet) in s[24_000..].iter().zip(&expected[24_000..]) {
            // The input is a full-scale sine; 1.5e-5 of it leaks through.
            assert!(
                (out - wet).abs() <= 1e-4 * wet.abs() + 2e-5,
                "{out} vs {wet}"
            );
        }
    }

    #[test]
    fn stereo_gate_closes_on_quiet_and_opens_on_loud() {
        let mut gate = StereoGate::new(
            48_000,
            GateSettings {
                enabled: true,
                threshold_db: -40.0,
                hysteresis_db: 6.0,
                hold_ms: 10.0,
                release_ms: 50.0,
                range_db: 60.0,
            },
        );
        gate.reset();
        let mut quiet = vec![[0.001, 0.001]; 48_000];
        gate.process_block(&mut quiet);
        assert!(quiet.last().unwrap()[0].abs() < 0.0001);
        let mut loud: Vec<[f32; 2]> = (0..4800)
            .map(|i| [0.5 * (i as f32 * 0.05).sin(); 2])
            .collect();
        gate.process_block(&mut loud);
        assert!(loud[2000..].iter().any(|f| f[0].abs() > 0.3));
    }
}

// ---------------------------------------------------------- NAM and cab IR
//
// The pedalboard's drive and amp are a NAM model inside `NamEqProcessor`
// (6-band EQ, level matching) inside `PedalControlProcessor` (drive, mix,
// level, dry/wet alignment) or `AmpControlProcessor` (bass/mid/treble,
// volume, TIGHT). These nodes build exactly that stack around their model,
// and the cab node runs the pedalboard's `CabinetProcessor`.

/// The pedalboard's amp controls, for a NAM node used as an amp.
#[derive(Clone, Copy, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AmpControls {
    pub bass_db: f32,
    pub mid_db: f32,
    pub treble_db: f32,
    pub volume_db: f32,
    /// 0 is off.
    #[serde(default)]
    pub tight_hz: f32,
}

impl AmpControls {
    pub fn valid(&self) -> bool {
        [self.bass_db, self.mid_db, self.treble_db]
            .iter()
            .all(|v| in_range(*v, -12.0..=12.0))
            && in_range(self.volume_db, -24.0..=24.0)
            && (self.tight_hz == 0.0 || in_range(self.tight_hz, 20.0..=300.0))
    }
}

/// The pedalboard's drive controls, for a NAM node used as a drive pedal.
#[derive(Clone, Copy, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DriveControls {
    pub drive_db: f32,
    pub mix: f32,
    pub level_db: f32,
    /// Line the dry signal up with the capture's latency when mixing.
    #[serde(default = "yes")]
    pub align: bool,
}

fn yes() -> bool {
    true
}

impl DriveControls {
    pub fn valid(&self) -> bool {
        in_range(self.drive_db, -24.0..=24.0)
            && in_range(self.mix, 0.0..=1.0)
            && in_range(self.level_db, -24.0..=24.0)
    }
}

/// What plays a NAM node's capture: the loaded model, or a stand-in the
/// caller supplies (a recorder around the model, a replay of stored output).
pub enum NamModel {
    Loaded(crate::nam_oversampling::OversampledNam),
    Custom(CustomNam),
}

/// A caller's stand-in for a capture. Its alignment comes from the
/// processor; `metadata` is the capture's level data (calibration).
pub struct CustomNam {
    pub processor: Box<dyn crate::dsp::MonoProcessor + Send>,
    pub metadata: nam_bridge::ModelMetadata,
}

/// Loads a NAM node's model on demand (only the hook decides if it is needed).
pub type NamLoader<'a> =
    &'a mut dyn FnMut() -> Result<crate::nam_oversampling::OversampledNam, String>;

/// Chooses the model of the NAM node with the given id when a document is
/// prepared (see `RigDocument::prepare_with_models`).
pub type NamHook<'a> = &'a mut dyn FnMut(u32, NamLoader<'_>) -> Result<NamModel, String>;

/// Reports a NAM fault to the graph and fails closed (silence).
struct FaultWatch {
    model: NamModel,
    failed: std::sync::Arc<std::sync::atomic::AtomicBool>,
}

impl crate::dsp::MonoProcessor for FaultWatch {
    fn dry_wet_alignment(&self) -> Option<nam_bridge::alignment::AlignmentEstimate> {
        match &self.model {
            NamModel::Loaded(m) => m.alignment(),
            NamModel::Custom(c) => c.processor.dry_wet_alignment(),
        }
    }
    fn model_metadata(&self) -> Option<nam_bridge::ModelMetadata> {
        match &self.model {
            NamModel::Loaded(m) => Some(m.metadata()),
            NamModel::Custom(c) => Some(c.metadata),
        }
    }
    fn process(&mut self, samples: &mut [f32]) {
        use std::sync::atomic::Ordering;
        let ok = !self.failed.load(Ordering::Relaxed)
            && match &mut self.model {
                NamModel::Loaded(m) => m.process_realtime(samples),
                NamModel::Custom(c) => {
                    c.processor.process(samples);
                    true
                }
            };
        if !ok {
            self.failed.store(true, Ordering::Relaxed);
            samples.fill(0.0);
        }
    }
}

/// What a NAM node's controls drive (kept so live changes can update them).
enum NamRole {
    Raw,
    Amp(std::sync::Arc<crate::dsp::AmpParameters>, AmpControls),
    Drive(std::sync::Arc<crate::dsp::PedalParameters>, DriveControls),
}

/// A NAM capture as the pedalboard runs it: raw, or as a drive or an amp
/// with the pedalboard's controls, EQ and level matching.
pub struct NamRigNode {
    chain: crate::dsp::BypassProcessor<Box<dyn crate::dsp::MonoProcessor + Send>>,
    /// The pedalboard's slot bypass (crossfaded), set by `enabled`.
    bypassed: std::sync::Arc<std::sync::atomic::AtomicBool>,
    /// The capture's level data, for calibration (see `calibration`).
    metadata: nam_bridge::ModelMetadata,
    /// Level matching's switches; calibration can suppress a drive's.
    calibration: Option<std::sync::Arc<crate::calibration::CalibrationParameters>>,
    role: NamRole,
    source: crate::node_runtime::MonoSource,
    failed: std::sync::Arc<std::sync::atomic::AtomicBool>,
}

impl NamRigNode {
    #[allow(clippy::too_many_arguments)]
    pub fn load(
        path: &std::path::Path,
        rate: u32,
        source: crate::node_runtime::MonoSource,
        oversampling: u8,
        amp: Option<AmpControls>,
        drive: Option<DriveControls>,
        eq: Option<crate::nam_eq::NamEqSettings>,
        normalize: bool,
        lite: bool,
        enabled: bool,
    ) -> Result<Self, String> {
        let model = Self::open(path, rate, oversampling, drive.is_some(), lite)?;
        Self::assemble(
            NamModel::Loaded(model),
            rate,
            source,
            amp,
            drive,
            eq,
            normalize,
            enabled,
        )
    }

    /// Loads a capture as the pedalboard does: lite or full size, and a
    /// drive estimates its dry/wet alignment.
    pub fn open(
        path: &std::path::Path,
        rate: u32,
        oversampling: u8,
        alignment: bool,
        lite: bool,
    ) -> Result<crate::nam_oversampling::OversampledNam, String> {
        let model = crate::nam_oversampling::OversampledNam::load(
            path,
            rate as f64,
            128,
            if lite {
                nam_bridge::NamQuality::Lite
            } else {
                nam_bridge::NamQuality::Full
            },
            alignment,
            oversampling,
        )
        .map_err(|e| e.to_string())?;
        if model.expected_sample_rate() != rate as f64 {
            return Err("Node NAM requires its declared native sample rate".into());
        }
        Ok(model)
    }

    /// The node around an already chosen `model`.
    #[allow(clippy::too_many_arguments)]
    pub fn assemble(
        model: NamModel,
        rate: u32,
        source: crate::node_runtime::MonoSource,
        amp: Option<AmpControls>,
        drive: Option<DriveControls>,
        eq: Option<crate::nam_eq::NamEqSettings>,
        normalize: bool,
        enabled: bool,
    ) -> Result<Self, String> {
        use std::sync::{Arc, atomic::AtomicBool};
        if amp.is_some() && drive.is_some() {
            return Err("A NAM node is an amp or a drive, not both".into());
        }
        if amp.is_some_and(|a| !a.valid()) || drive.is_some_and(|d| !d.valid()) {
            return Err("Invalid NAM controls".into());
        }
        let metadata = match &model {
            NamModel::Loaded(m) => m.metadata(),
            NamModel::Custom(c) => c.metadata,
        };
        let failed = Arc::new(AtomicBool::new(false));
        // Built in its real state, so a bypassed slot doesn't fade out.
        let bypassed = Arc::new(AtomicBool::new(!enabled));
        let bypass = |chain: Box<dyn crate::dsp::MonoProcessor + Send>| {
            crate::dsp::BypassProcessor::new(chain, Arc::clone(&bypassed), rate)
        };
        let model = FaultWatch {
            model,
            failed: Arc::clone(&failed),
        };
        if amp.is_none() && drive.is_none() && eq.is_none() && !normalize {
            return Ok(Self {
                chain: bypass(Box::new(model)),
                bypassed: Arc::clone(&bypassed),
                metadata,
                calibration: None,
                role: NamRole::Raw,
                source,
                failed,
            });
        }
        // Level matching reads its switch from calibration parameters.
        let calibration = Arc::new(crate::calibration::CalibrationParameters::new(
            &crate::EngineState {
                pedal_normalize_enabled: normalize,
                amp_normalize_enabled: normalize,
                ..crate::EngineState::default()
            },
        ));
        let eq = Arc::new(crate::nam_eq::NamEqParameters::new(
            &eq.unwrap_or(crate::nam_eq::NamEqSettings {
                enabled: false,
                ..Default::default()
            }),
            rate,
        ));
        let pedal = drive.is_some();
        let shaped = crate::nam_eq::NamEqProcessor::new(model, eq, rate)
            .with_normalization(Arc::clone(&calibration), pedal);
        let (chain, role): (Box<dyn crate::dsp::MonoProcessor + Send>, _) = match (amp, drive) {
            (Some(a), _) => {
                let p = Arc::new(
                    crate::dsp::AmpParameters::new(a.bass_db, a.mid_db, a.treble_db, a.volume_db)
                        .with_tight(a.tight_hz),
                );
                (
                    Box::new(crate::dsp::AmpControlProcessor::new(
                        shaped,
                        Arc::clone(&p),
                        rate,
                    )),
                    NamRole::Amp(p, a),
                )
            }
            (_, Some(d)) => {
                let p = Arc::new(
                    crate::dsp::PedalParameters::new(d.drive_db, d.mix, d.level_db)
                        .with_alignment(d.align),
                );
                (
                    Box::new(crate::dsp::PedalControlProcessor::new(
                        shaped,
                        Arc::clone(&p),
                        128,
                        rate,
                    )),
                    NamRole::Drive(p, d),
                )
            }
            _ => (Box::new(shaped), NamRole::Raw),
        };
        Ok(Self {
            chain: bypass(chain),
            bypassed,
            metadata,
            calibration: Some(calibration),
            role,
            source,
            failed,
        })
    }

    /// The capture's level data (input/output level, loudness).
    pub fn metadata(&self) -> nam_bridge::ModelMetadata {
        self.metadata
    }

    /// Level matching's switches (to suppress a drive's during a hand-off).
    pub fn normalization_switch(
        &self,
    ) -> Option<std::sync::Arc<crate::calibration::CalibrationParameters>> {
        self.calibration.clone()
    }

    /// A drive handing off at its true level to an amp must not also level
    /// match (see `calibration`).
    pub fn suppress_normalization(&self, suppress: bool) {
        if let Some(c) = &self.calibration {
            c.suppress_pedal_normalize(suppress);
        }
    }

    pub fn fault_flag(&self) -> std::sync::Arc<std::sync::atomic::AtomicBool> {
        std::sync::Arc::clone(&self.failed)
    }
}

impl StereoNode for NamRigNode {
    fn latency_samples(&self) -> usize {
        0
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    // NAM Core reset/prewarm is not callback safe. Fail closed until re-prepared.
    fn reset(&mut self) {
        self.failed
            .store(true, std::sync::atomic::Ordering::Relaxed);
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        if parameter == "enabled" && in_range(value, 0.0..=1.0) {
            self.bypassed
                .store(value < 0.5, std::sync::atomic::Ordering::Relaxed);
            return true;
        }
        match &mut self.role {
            NamRole::Amp(p, a) => {
                let mut next = *a;
                match parameter {
                    "bass_db" => next.bass_db = value,
                    "mid_db" => next.mid_db = value,
                    "treble_db" => next.treble_db = value,
                    "volume_db" => next.volume_db = value,
                    "tight_hz" => next.tight_hz = value,
                    _ => return false,
                }
                if !next.valid() {
                    return false;
                }
                *a = next;
                p.update(a.bass_db, a.mid_db, a.treble_db, a.volume_db);
                p.set_tight(a.tight_hz);
                true
            }
            NamRole::Drive(p, d) => {
                let mut next = *d;
                match parameter {
                    "drive_db" => next.drive_db = value,
                    "mix" => next.mix = value,
                    "level_db" => next.level_db = value,
                    _ => return false,
                }
                if !next.valid() {
                    return false;
                }
                *d = next;
                p.update(d.drive_db, d.mix, d.level_db);
                true
            }
            NamRole::Raw => false,
        }
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        use crate::dsp::MonoProcessor;
        use crate::node_runtime::MonoSource;
        for chunk in frames.chunks_mut(128) {
            let mut mono = [0.0; 128];
            for (sample, frame) in mono.iter_mut().zip(chunk.iter()) {
                *sample = match self.source {
                    MonoSource::Left => frame[0],
                    MonoSource::Right => frame[1],
                    MonoSource::Average => frame[0] * 0.5 + frame[1] * 0.5,
                };
            }
            let n = chunk.len();
            self.chain.process(&mut mono[..n]);
            for (frame, sample) in chunk.iter_mut().zip(mono) {
                *frame = [sample; 2];
            }
        }
    }
}

/// The pedalboard's cab IR stage (`CabinetProcessor`): mono in (the mid of
/// its input, as a speaker takes an amp's mono output), stereo IR out, with
/// level and low/high cuts.
pub struct CabNode {
    cab: crate::cabinet::CabinetProcessor<crate::dsp::Passthrough>,
    parameters: std::sync::Arc<crate::cabinet::CabinetParameters>,
    enabled: bool,
    gain_db: f32,
    low_cut_hz: f32,
    high_cut_hz: f32,
}

impl CabNode {
    pub fn load(
        path: &std::path::Path,
        rate: u32,
        seconds: f32,
        gain_db: f32,
        low_cut_hz: f32,
        high_cut_hz: f32,
        enabled: bool,
    ) -> Result<Self, String> {
        use std::sync::Arc;
        if !(8_000..=192_000).contains(&rate) || !in_range(seconds, 0.02..=1.0) {
            return Err("Invalid cabinet rate or duration".into());
        }
        if !Self::valid(gain_db, low_cut_hz, high_cut_hz) {
            return Err("Invalid cabinet controls".into());
        }
        if std::fs::metadata(path).map_err(|e| e.to_string())?.len() > 64 * 1024 * 1024 {
            return Err("Cabinet IR exceeds 64 MiB".into());
        }
        let impulse = crate::cabinet::CabinetImpulse::load_with_duration(path, rate, seconds)?;
        let parameters = Arc::new(crate::cabinet::CabinetParameters::new(
            enabled,
            gain_db,
            low_cut_hz,
            high_cut_hz,
        ));
        Ok(Self {
            cab: crate::cabinet::CabinetProcessor::new(
                crate::dsp::Passthrough,
                Some(impulse),
                Arc::clone(&parameters),
                Arc::new(crate::dsp::SwapMailbox::default()),
                rate,
            ),
            parameters,
            enabled,
            gain_db,
            low_cut_hz,
            high_cut_hz,
        })
    }

    fn valid(gain_db: f32, low: f32, high: f32) -> bool {
        in_range(gain_db, -24.0..=12.0)
            && (low == 0.0 || in_range(low, 20.0..=500.0))
            && (high == 0.0 || in_range(high, 1_000.0..=20_000.0))
    }
}

impl StereoNode for CabNode {
    fn latency_samples(&self) -> usize {
        0
    }
    fn tick(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mut frame = [input];
        self.process_block(&mut frame);
        frame[0]
    }
    fn reset(&mut self) {
        self.cab.clear();
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        let (mut gain, mut low, mut high) = (self.gain_db, self.low_cut_hz, self.high_cut_hz);
        if parameter == "enabled" && in_range(value, 0.0..=1.0) {
            // Off fades to dry, as the pedalboard's cab switch does.
            self.enabled = value >= 0.5;
            self.parameters.update(self.enabled, gain, low, high);
            return true;
        }
        match parameter {
            "gain_db" => gain = value,
            "low_cut_hz" => low = value,
            "high_cut_hz" => high = value,
            _ => return false,
        }
        if !Self::valid(gain, low, high) {
            return false;
        }
        (self.gain_db, self.low_cut_hz, self.high_cut_hz) = (gain, low, high);
        self.parameters.update(self.enabled, gain, low, high);
        true
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        use crate::dsp::MonoProcessor;
        for chunk in frames.chunks_mut(128) {
            let mut mono = [0.0; 128];
            for (sample, frame) in mono.iter_mut().zip(chunk.iter()) {
                *sample = (frame[0] + frame[1]) * 0.5;
            }
            let n = chunk.len();
            self.cab.process_stereo(&mut mono[..n], chunk);
        }
    }
}
