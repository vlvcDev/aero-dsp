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
}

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
    /// Low, mid, high in dB; off is all zero.
    pub gains: [f32; 3],
}

impl Eq {
    pub const GAIN_DB: std::ops::RangeInclusive<f32> = -12.0..=12.0;

    /// Starts flat and glides to `gains`, as every later change does.
    pub fn new(rate: u32, _channel: usize, gains: [f32; 3]) -> Self {
        Self {
            eq: crate::tone_eq::ToneEq::new(rate, [0.0; 3]),
            sample_rate: rate,
            gains,
        }
    }

    pub fn valid(gains: [f32; 3]) -> bool {
        gains.iter().all(|g| in_range(*g, Self::GAIN_DB))
    }
}

impl Unit for Eq {
    fn process(&mut self, samples: &mut [f32]) {
        self.eq.set_gains(self.gains);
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

// ------------------------------------------------------------ Patch Lab glue

/// A unit per channel as a Patch Lab node.
pub struct StereoUnits<U: Unit> {
    channels: [U; 2],
}

impl<U: Unit> StereoUnits<U> {
    /// `make(channel)` builds the unit for channel 0 (left) and 1 (right).
    pub fn new(mut make: impl FnMut(usize) -> U) -> Self {
        Self {
            channels: [make(0), make(1)],
        }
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
        // Both channels share their settings; validated once.
        let applied = self.channels[0].set(parameter, value);
        if applied {
            self.channels[1].set(parameter, value);
        }
        applied
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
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
    }
}

/// A stereo gate: one detector on the mid signal, the same gain on both
/// channels, so the image doesn't wander as it opens and closes.
pub struct StereoGate {
    gate: Gate,
}

impl StereoGate {
    pub fn new(rate: u32, settings: GateSettings) -> Self {
        Self {
            gate: Gate::new(rate, 0, settings),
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
        self.gate.configure(0);
    }
    fn set_parameter(&mut self, parameter: &str, value: f32) -> bool {
        let applied = self.gate.set(parameter, value);
        if applied {
            self.gate.configure(0);
        }
        applied
    }
    fn process_block(&mut self, frames: &mut [[f32; 2]]) {
        for frame in frames {
            *frame = self.tick(*frame);
        }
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
