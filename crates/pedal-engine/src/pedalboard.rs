//! The pedalboard as a Patch Lab document.
//!
//! `document` turns the pedalboard's state into a straight chain in the
//! same order as the classic chain (`effects.rs`, `rig.rs`), built from the
//! same shared units, so playing it sounds like the pedalboard. A pedal is
//! in the graph when it's on the board or switched on (the classic chain
//! plays an enabled pedal either way). Rig-level
//! stages (squelch, looper, rig level, master bypass, safety limiter) wrap
//! the graph from outside, exactly as they wrap the classic chain.
use crate::{
    EngineState,
    node_document::{GraphCalibration, NativeProcessor, RigDocument},
    node_rig::{Graph, Node, Processor},
    node_runtime::MonoSource,
    units::{AmpControls, DriveControls},
};
use std::collections::BTreeMap;

/// Compiled documents use absolute asset paths, relative to this root.
pub const ASSET_ROOT: &str = "/";

pub const INPUT: u32 = 1;
pub const OUTPUT: u32 = 2;
/// Calibration's gain into the first capture, and the drive-to-amp hand-off.
pub const INPUT_GAIN: u32 = 3;
pub const HANDOFF_GAIN: u32 = 4;

/// Node ids are stable per stage, so a document diff is per pedal.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Stage {
    Compressor = 10,
    Octaver = 11,
    Drive = 20,
    Amp = 21,
    Cabinet = 22,
    Demud = 30,
    Dehiss = 31,
    Gate = 32,
    Harmony = 33,
    Eq = 40,
    Chorus = 41,
    Flanger = 42,
    Tremolo = 43,
    Delay = 44,
    Reverb = 45,
}

/// An asset path as a compiled document stores it: resolved (so `..` or
/// a symlink in the folder you picked works), relative to `ASSET_ROOT`.
fn asset(path: &str) -> String {
    let resolved = std::fs::canonicalize(path)
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_else(|_| path.to_owned());
    resolved.trim_start_matches('/').to_owned()
}

fn clamp(value: f32, (low, high): (f32, f32)) -> f32 {
    if value.is_finite() {
        value.clamp(low, high)
    } else {
        low
    }
}

#[derive(Default)]
struct Builder {
    chain: Vec<(u32, Processor, Option<u32>)>,
    processors: BTreeMap<u32, NativeProcessor>,
}

impl Builder {
    fn add(&mut self, id: u32, processor: NativeProcessor, key: Option<u32>) {
        self.processors.insert(id, processor);
        self.chain.push((id, Processor::External, key));
    }
    fn gain(&mut self, id: u32) {
        self.chain.push((id, Processor::Gain { db: 0.0 }, None));
    }
}

/// The pedalboard's state as a graph document at `rate`.
pub fn document(state: &EngineState, rate: u32) -> RigDocument {
    let mut b = Builder::default();

    // Before the amp.
    if state.compressor_visible || state.compressor_enabled {
        b.add(
            Stage::Compressor as u32,
            NativeProcessor::Compressor {
                threshold_db: clamp(state.compressor_threshold_db, (-48.0, 0.0)),
                ratio: clamp(state.compressor_ratio, (1.0, 20.0)),
                attack_ms: clamp(state.compressor_attack_ms, (0.5, 50.0)),
                release_ms: clamp(state.compressor_release_ms, (30.0, 500.0)),
                level_db: clamp(state.compressor_level_db, (-12.0, 24.0)),
                mix: clamp(state.compressor_mix, (0.0, 1.0)),
                auto_makeup: state.compressor_auto_makeup,
                enabled: state.compressor_enabled,
            },
            None,
        );
    }
    if state.octaver_visible || state.octaver_enabled {
        b.add(
            Stage::Octaver as u32,
            NativeProcessor::Octaver {
                clean_mode: state.octaver_clean,
                mix: clamp(state.octaver_mix, (0.0, 1.0)),
                enabled: state.octaver_enabled,
            },
            None,
        );
    }

    // The NAM rig: calibration gain, drive, hand-off gain, amp, cab.
    b.gain(INPUT_GAIN);
    let lite = state.nam_quality == 0;
    let oversampling = state.nam_oversampling.max(1);
    let drive = state.pre_model.as_ref().map(|path| {
        b.add(
            Stage::Drive as u32,
            NativeProcessor::Nam {
                path: asset(path),
                input: MonoSource::Left,
                oversampling,
                amp: None,
                drive: Some(DriveControls {
                    drive_db: clamp(state.pedal_drive_db, (-24.0, 24.0)),
                    mix: clamp(state.pedal_mix, (0.0, 1.0)),
                    level_db: clamp(state.pedal_level_db, (-24.0, 24.0)),
                    align: state.pedal_align_enabled,
                }),
                eq: Some(state.pedal_eq),
                normalize: state.pedal_normalize_enabled,
                lite,
                enabled: !state.pre_bypassed,
            },
            None,
        );
        Stage::Drive as u32
    });
    b.gain(HANDOFF_GAIN);
    let amp = state.model.as_ref().map(|path| {
        b.add(
            Stage::Amp as u32,
            NativeProcessor::Nam {
                path: asset(path),
                input: MonoSource::Left,
                oversampling,
                amp: Some(AmpControls {
                    bass_db: clamp(state.amp_bass_db, (-12.0, 12.0)),
                    mid_db: clamp(state.amp_mid_db, (-12.0, 12.0)),
                    treble_db: clamp(state.amp_treble_db, (-12.0, 12.0)),
                    volume_db: clamp(state.amp_volume_db, (-24.0, 24.0)),
                    tight_hz: if state.amp_tight_hz > 0.0 {
                        clamp(state.amp_tight_hz, (20.0, 300.0))
                    } else {
                        0.0
                    },
                }),
                drive: None,
                eq: Some(state.amp_eq),
                normalize: state.amp_normalize_enabled,
                lite,
                enabled: !state.amp_bypassed,
            },
            None,
        );
        Stage::Amp as u32
    });
    if let Some(path) = &state.cabinet_ir {
        let cut = |hz: f32, range: (f32, f32)| {
            if hz > 0.0 { clamp(hz, range) } else { 0.0 }
        };
        b.add(
            Stage::Cabinet as u32,
            NativeProcessor::Cabinet {
                path: asset(path),
                duration_seconds: crate::quality::ir_seconds(state.quality_profile),
                gain_db: clamp(state.cabinet_gain_db, (-24.0, 12.0)),
                low_cut_hz: cut(state.cabinet_low_cut_hz, (20.0, 500.0)),
                high_cut_hz: cut(state.cabinet_high_cut_hz, (1_000.0, 20_000.0)),
                enabled: state.cabinet_enabled,
            },
            None,
        );
    }

    // After the amp. Gate and harmony follow the clean guitar.
    if state.demud_visible || state.demud_enabled {
        b.add(
            Stage::Demud as u32,
            NativeProcessor::Demud {
                threshold_db: clamp(state.demud_threshold_db, crate::demud::THRESHOLD_RANGE_DB),
                frequency_hz: clamp(state.demud_frequency_hz, crate::demud::FREQUENCY_RANGE_HZ),
                range_db: clamp(state.demud_range_db, crate::demud::RANGE_RANGE_DB),
                enabled: state.demud_enabled,
            },
            None,
        );
    }
    if state.dehiss_visible || state.dehiss_enabled {
        b.add(
            Stage::Dehiss as u32,
            NativeProcessor::Dehiss {
                threshold_db: clamp(state.dehiss_threshold_db, crate::dehiss::THRESHOLD_RANGE_DB),
                frequency_hz: clamp(state.dehiss_frequency_hz, crate::dehiss::FREQUENCY_RANGE_HZ),
                range_db: clamp(state.dehiss_range_db, crate::dehiss::RANGE_RANGE_DB),
                enabled: state.dehiss_enabled,
            },
            None,
        );
    }
    if state.gate_visible || state.gate_enabled {
        // The clean octaver's voice lags; the gate holds for it.
        let extra_hold_frames =
            if (state.octaver_visible || state.octaver_enabled) && state.octaver_clean {
                crate::octaver::clean_latency_frames(rate) as u32
            } else {
                0
            };
        b.add(
            Stage::Gate as u32,
            NativeProcessor::Gate {
                threshold_db: clamp(state.gate_threshold_db, (-120.0, -10.0)),
                hysteresis_db: clamp(state.gate_hysteresis_db, (0.0, 30.0)),
                hold_ms: clamp(state.gate_hold_ms, (0.0, 500.0)),
                release_ms: clamp(state.gate_release_ms, (5.0, 1_000.0)),
                range_db: clamp(state.gate_range_db, (0.0, 90.0)),
                extra_hold_frames,
                enabled: state.gate_enabled,
            },
            Some(INPUT),
        );
    }
    if state.harmonizer_visible || state.harmonizer_enabled {
        b.add(
            Stage::Harmony as u32,
            NativeProcessor::Harmony {
                key: clamp(state.harmonizer_key, (0.0, 11.0)).round() as i32,
                scale: clamp(state.harmonizer_scale, (0.0, 5.0)).round() as i32,
                steps: clamp(state.harmonizer_interval, (-7.0, 7.0)).round() as i32,
                mix: clamp(state.harmonizer_mix, (0.0, 1.0)),
                enabled: state.harmonizer_enabled,
            },
            Some(INPUT),
        );
    }
    if state.eq_visible || state.eq_enabled {
        b.add(
            Stage::Eq as u32,
            NativeProcessor::Eq {
                low_db: clamp(state.eq_low_db, (-12.0, 12.0)),
                mid_db: clamp(state.eq_mid_db, (-12.0, 12.0)),
                high_db: clamp(state.eq_high_db, (-12.0, 12.0)),
                enabled: state.eq_enabled,
            },
            None,
        );
    }
    if state.chorus_visible || state.chorus_enabled {
        b.add(
            Stage::Chorus as u32,
            NativeProcessor::Chorus {
                rate_hz: clamp(state.chorus_rate_hz, (0.05, 8.0)),
                depth: clamp(state.chorus_depth, (0.0, 1.0)),
                mix: clamp(state.chorus_mix, (0.0, 1.0)),
                enabled: state.chorus_enabled,
            },
            None,
        );
    }
    if state.flanger_visible || state.flanger_enabled {
        b.add(
            Stage::Flanger as u32,
            NativeProcessor::Flanger {
                rate_hz: clamp(state.flanger_rate_hz, (0.05, 5.0)),
                depth: clamp(state.flanger_depth, (0.0, 1.0)),
                feedback: clamp(state.flanger_feedback, (-0.85, 0.85)),
                mix: clamp(state.flanger_mix, (0.0, 1.0)),
                enabled: state.flanger_enabled,
            },
            None,
        );
    }
    if state.tremolo_visible || state.tremolo_enabled {
        b.add(
            Stage::Tremolo as u32,
            NativeProcessor::Tremolo {
                rate_hz: clamp(state.tremolo_rate_hz, (0.1, 18.0)),
                depth: clamp(state.tremolo_depth, (0.0, 1.0)),
                enabled: state.tremolo_enabled,
            },
            None,
        );
    }
    if state.delay_visible || state.delay_enabled {
        b.add(
            Stage::Delay as u32,
            NativeProcessor::Echo {
                time_ms: clamp(state.delay_time_ms, (20.0, 1_800.0)),
                feedback: clamp(state.delay_feedback, (0.0, 0.92)),
                mix: clamp(state.delay_mix, (0.0, 1.0)),
                duck: clamp(state.delay_duck, (0.0, 1.0)),
                enabled: state.delay_enabled,
            },
            None,
        );
    }
    if state.reverb_visible || state.reverb_enabled {
        b.add(
            Stage::Reverb as u32,
            NativeProcessor::Reverb {
                decay_seconds: clamp(state.reverb_decay_seconds, (0.3, 12.0)),
                mix: clamp(state.reverb_mix, (0.0, 1.0)),
                duck: clamp(state.reverb_duck, (0.0, 1.0)),
                enabled: state.reverb_enabled,
            },
            None,
        );
    }

    // A straight chain: each stage takes the one before.
    let mut nodes = vec![Node {
        id: INPUT,
        inputs: vec![],
        key: None,
        processor: Processor::Input,
    }];
    let mut previous = INPUT;
    for (id, processor, key) in b.chain {
        nodes.push(Node {
            id,
            inputs: vec![previous],
            key,
            processor,
        });
        previous = id;
    }
    nodes.push(Node {
        id: OUTPUT,
        inputs: vec![previous],
        key: None,
        processor: Processor::Output,
    });
    RigDocument {
        version: 1,
        sample_rate: rate,
        graph: Graph { version: 1, nodes },
        processors: b.processors,
        calibration: Some(GraphCalibration {
            enabled: state.calibration_enabled && state.input_reference_set,
            reference_dbu: state.input_reference_dbu,
            trim_db: state.input_trim_db,
            input_gain: INPUT_GAIN,
            handoff_gain: HANDOFF_GAIN,
            drive,
            amp,
        }),
    }
}

/// A prepared graph as a mono-in, stereo-out processor (the guitar into a
/// graph), for offline renders and the classic chain's outer stages.
pub struct GraphProcessor {
    rig: crate::node_document::PreparedRig,
    /// The pedalboard's input squelch, ahead of the graph (as live).
    squelch: Option<(
        crate::squelch::Squelch,
        std::sync::Arc<crate::effects::EffectsParameters>,
    )>,
}

impl GraphProcessor {
    pub fn new(rig: crate::node_document::PreparedRig) -> Self {
        Self { rig, squelch: None }
    }

    pub fn with_squelch(
        mut self,
        parameters: std::sync::Arc<crate::effects::EffectsParameters>,
        rate: u32,
    ) -> Self {
        self.squelch = Some((crate::squelch::Squelch::new(rate), parameters));
        self
    }

    fn squelch(&mut self, samples: &mut [f32]) {
        if let Some((squelch, parameters)) = &mut self.squelch {
            let (enabled, threshold) = parameters.squelch_settings();
            squelch.process(enabled, threshold, &parameters.input_floor_meter, samples);
        }
    }
}

impl crate::dsp::MonoProcessor for GraphProcessor {
    fn discontinuity(&mut self) {
        self.rig.graph.reset();
    }
    fn process(&mut self, samples: &mut [f32]) {
        self.squelch(samples);
        let mut frames = [[0.0; 2]; 128];
        for chunk in samples.chunks_mut(128) {
            let frames = &mut frames[..chunk.len()];
            for (frame, sample) in frames.iter_mut().zip(chunk.iter()) {
                *frame = [*sample; 2];
            }
            self.rig.graph.process(frames);
            for (sample, frame) in chunk.iter_mut().zip(frames.iter()) {
                *sample = (frame[0] + frame[1]) * 0.5;
            }
        }
    }
    fn process_stereo(&mut self, samples: &mut [f32], output: &mut [[f32; 2]]) {
        self.squelch(samples);
        for (frame, sample) in output.iter_mut().zip(samples.iter()) {
            *frame = [*sample; 2];
        }
        self.rig.graph.process(output);
    }
}

/// The pedalboard rig as it plays: the compiled graph (with the input
/// squelch) inside the rig-level stages. Loads captures: control/offline
/// threads only.
pub fn rig(
    state: &EngineState,
    rate: u32,
    telemetry: std::sync::Arc<crate::dsp::RealtimeTelemetry>,
) -> Result<impl crate::dsp::MonoProcessor + use<>, String> {
    let controls = crate::rig::RigControls::from_state_at_rate(state, rate);
    let graph = document(state, rate)
        .prepare_with_telemetry(std::path::Path::new(ASSET_ROOT), &controls.effects)?;
    Ok(crate::rig::finish(
        GraphProcessor::new(graph).with_squelch(std::sync::Arc::clone(&controls.effects), rate),
        controls.effects,
        controls.calibration,
        controls.bypass,
        rate,
        telemetry,
    ))
}

/// `state` with the offline render quality settings in place of the live
/// ones (captures' size and oversampling, IR length).
pub fn render_state(state: &EngineState) -> EngineState {
    EngineState {
        nam_quality: if state.render_nam_quality == 2 {
            state.nam_quality
        } else {
            state.render_nam_quality
        },
        nam_oversampling: crate::quality::render_nam_oversampling(state),
        quality_profile: if state.render_quality_profile == 3 {
            state.quality_profile
        } else {
            state.render_quality_profile
        },
        ..state.clone()
    }
}
