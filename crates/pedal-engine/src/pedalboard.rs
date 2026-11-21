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

/// A capture or IR whose file is there; a missing one is left out (the
/// guitar goes past it), as the classic chain did.
fn present(path: &Option<String>) -> Option<&String> {
    path.as_ref().filter(|p| std::path::Path::new(p).is_file())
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
    let drive = present(&state.pre_model).map(|path| {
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
    let amp = present(&state.model).map(|path| {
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
    if let Some(path) = present(&state.cabinet_ir) {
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

/// The input node, then each stage in signal order, if the graph is one
/// straight chain from Input to Output (every node one input, one
/// consumer, nothing beside it).
fn straight_chain(document: &RigDocument) -> Option<(u32, Vec<&Node>)> {
    let nodes = &document.graph.nodes;
    let input = nodes
        .iter()
        .find(|n| matches!(n.processor, Processor::Input))?
        .id;
    let mut chain = Vec::new();
    let mut current = input;
    loop {
        let mut consumers = nodes.iter().filter(|n| n.inputs.contains(&current));
        let next = consumers.next()?;
        if consumers.next().is_some() || next.inputs.len() != 1 {
            return None;
        }
        if matches!(next.processor, Processor::Output) {
            break;
        }
        chain.push(next);
        current = next.id;
    }
    (chain.len() + 2 == nodes.len()).then_some((input, chain))
}

/// A document's chain in a form that ignores node ids: each stage's
/// processor (asset paths resolved as the compiler writes them) and which
/// earlier stage its key listens to.
fn canonical(
    document: &RigDocument,
    directory: &std::path::Path,
) -> Option<Vec<serde_json::Value>> {
    let (input, chain) = straight_chain(document)?;
    let mut position = std::collections::HashMap::from([(input, 0)]);
    for (i, node) in chain.iter().enumerate() {
        position.insert(node.id, i + 1);
    }
    chain
        .iter()
        .map(|node| {
            let mut p = match node.processor {
                Processor::External => serde_json::to_value(document.processors.get(&node.id)?),
                ref other => serde_json::to_value(other),
            }
            .ok()?;
            if let Some(fields) = p.as_object_mut() {
                // Derived from the octaver's mode, not a setting.
                fields.remove("extra_hold_frames");
                if let Some(path) = fields.get("path").and_then(|v| v.as_str()) {
                    let full = directory.join(path);
                    fields.insert("path".into(), asset(&full.to_string_lossy()).into());
                }
            }
            let key = match node.key {
                Some(k) => Some(*position.get(&k)?),
                None => None,
            };
            Some(serde_json::json!({ "p": p, "key": key }))
        })
        .collect()
}

/// The pedalboard state a document stands for, when it is one the board
/// can express (the stages in the board's order, at most one of each,
/// with the board's ranges and keys); `None` makes it a custom patch.
///
/// Board settings come from the document; everything else (calibration,
/// rig level, quality, the looper) stays as in `state`. It is checked by
/// compiling the result again, so a setting not mapped here can only make
/// a document custom, never change what plays.
pub fn decompile(
    patch: &RigDocument,
    directory: &std::path::Path,
    state: &EngineState,
) -> Option<EngineState> {
    let (_, chain) = straight_chain(patch)?;
    let resolve = |path: &str| {
        let full = directory.join(path);
        std::fs::canonicalize(&full)
            .unwrap_or(full)
            .to_string_lossy()
            .into_owned()
    };
    let mut s = state.clone();
    for (visible, enabled) in [
        (&mut s.compressor_visible, &mut s.compressor_enabled),
        (&mut s.octaver_visible, &mut s.octaver_enabled),
        (&mut s.demud_visible, &mut s.demud_enabled),
        (&mut s.dehiss_visible, &mut s.dehiss_enabled),
        (&mut s.gate_visible, &mut s.gate_enabled),
        (&mut s.harmonizer_visible, &mut s.harmonizer_enabled),
        (&mut s.eq_visible, &mut s.eq_enabled),
        (&mut s.chorus_visible, &mut s.chorus_enabled),
        (&mut s.flanger_visible, &mut s.flanger_enabled),
        (&mut s.tremolo_visible, &mut s.tremolo_enabled),
        (&mut s.delay_visible, &mut s.delay_enabled),
        (&mut s.reverb_visible, &mut s.reverb_enabled),
    ] {
        (*visible, *enabled) = (false, false);
    }
    s.pre_model = None;
    s.model = None;
    s.cabinet_ir = None;
    for node in &chain {
        match node.processor {
            Processor::Gain { .. } => continue, // the calibration stages
            Processor::External => {}
            _ => return None,
        }
        match patch.processors.get(&node.id)? {
            NativeProcessor::Compressor {
                threshold_db,
                ratio,
                attack_ms,
                release_ms,
                level_db,
                mix,
                auto_makeup,
                enabled,
            } => {
                s.compressor_visible = true;
                s.compressor_enabled = *enabled;
                s.compressor_threshold_db = *threshold_db;
                s.compressor_ratio = *ratio;
                s.compressor_attack_ms = *attack_ms;
                s.compressor_release_ms = *release_ms;
                s.compressor_level_db = *level_db;
                s.compressor_mix = *mix;
                s.compressor_auto_makeup = *auto_makeup;
            }
            NativeProcessor::Octaver {
                clean_mode,
                mix,
                enabled,
            } => {
                s.octaver_visible = true;
                s.octaver_enabled = *enabled;
                s.octaver_clean = *clean_mode;
                s.octaver_mix = *mix;
            }
            NativeProcessor::Nam {
                path,
                amp,
                drive,
                eq,
                normalize,
                enabled,
                ..
            } => match (amp, drive) {
                (Some(a), None) => {
                    s.model = Some(resolve(path));
                    s.amp_bass_db = a.bass_db;
                    s.amp_mid_db = a.mid_db;
                    s.amp_treble_db = a.treble_db;
                    s.amp_volume_db = a.volume_db;
                    s.amp_tight_hz = a.tight_hz;
                    s.amp_eq = (*eq)?;
                    s.amp_normalize_enabled = *normalize;
                    s.amp_bypassed = !*enabled;
                }
                (None, Some(d)) => {
                    s.pre_model = Some(resolve(path));
                    s.pedal_drive_db = d.drive_db;
                    s.pedal_mix = d.mix;
                    s.pedal_level_db = d.level_db;
                    s.pedal_align_enabled = d.align;
                    s.pedal_eq = (*eq)?;
                    s.pedal_normalize_enabled = *normalize;
                    s.pre_bypassed = !*enabled;
                }
                _ => return None, // a raw capture: Patch Lab only
            },
            NativeProcessor::Cabinet {
                path,
                gain_db,
                low_cut_hz,
                high_cut_hz,
                enabled,
                ..
            } => {
                s.cabinet_ir = Some(resolve(path));
                s.cabinet_gain_db = *gain_db;
                s.cabinet_low_cut_hz = *low_cut_hz;
                s.cabinet_high_cut_hz = *high_cut_hz;
                s.cabinet_enabled = *enabled;
            }
            NativeProcessor::Demud {
                threshold_db,
                frequency_hz,
                range_db,
                enabled,
            } => {
                s.demud_visible = true;
                s.demud_enabled = *enabled;
                s.demud_threshold_db = *threshold_db;
                s.demud_frequency_hz = *frequency_hz;
                s.demud_range_db = *range_db;
            }
            NativeProcessor::Dehiss {
                threshold_db,
                frequency_hz,
                range_db,
                enabled,
            } => {
                s.dehiss_visible = true;
                s.dehiss_enabled = *enabled;
                s.dehiss_threshold_db = *threshold_db;
                s.dehiss_frequency_hz = *frequency_hz;
                s.dehiss_range_db = *range_db;
            }
            NativeProcessor::Gate {
                threshold_db,
                hysteresis_db,
                hold_ms,
                release_ms,
                range_db,
                enabled,
                ..
            } => {
                s.gate_visible = true;
                s.gate_enabled = *enabled;
                s.gate_threshold_db = *threshold_db;
                s.gate_hysteresis_db = *hysteresis_db;
                s.gate_hold_ms = *hold_ms;
                s.gate_release_ms = *release_ms;
                s.gate_range_db = *range_db;
            }
            NativeProcessor::Harmony {
                key,
                scale,
                steps,
                mix,
                enabled,
            } => {
                s.harmonizer_visible = true;
                s.harmonizer_enabled = *enabled;
                s.harmonizer_key = *key as f32;
                s.harmonizer_scale = *scale as f32;
                s.harmonizer_interval = *steps as f32;
                s.harmonizer_mix = *mix;
            }
            NativeProcessor::Eq {
                low_db,
                mid_db,
                high_db,
                enabled,
            } => {
                s.eq_visible = true;
                s.eq_enabled = *enabled;
                s.eq_low_db = *low_db;
                s.eq_mid_db = *mid_db;
                s.eq_high_db = *high_db;
            }
            NativeProcessor::Chorus {
                rate_hz,
                depth,
                mix,
                enabled,
            } => {
                s.chorus_visible = true;
                s.chorus_enabled = *enabled;
                s.chorus_rate_hz = *rate_hz;
                s.chorus_depth = *depth;
                s.chorus_mix = *mix;
            }
            NativeProcessor::Flanger {
                rate_hz,
                depth,
                feedback,
                mix,
                enabled,
            } => {
                s.flanger_visible = true;
                s.flanger_enabled = *enabled;
                s.flanger_rate_hz = *rate_hz;
                s.flanger_depth = *depth;
                s.flanger_feedback = *feedback;
                s.flanger_mix = *mix;
            }
            NativeProcessor::Tremolo {
                rate_hz,
                depth,
                enabled,
            } => {
                s.tremolo_visible = true;
                s.tremolo_enabled = *enabled;
                s.tremolo_rate_hz = *rate_hz;
                s.tremolo_depth = *depth;
            }
            NativeProcessor::Echo {
                time_ms,
                feedback,
                mix,
                duck,
                enabled,
            } => {
                s.delay_visible = true;
                s.delay_enabled = *enabled;
                s.delay_time_ms = *time_ms;
                s.delay_feedback = *feedback;
                s.delay_mix = *mix;
                s.delay_duck = *duck;
            }
            NativeProcessor::Reverb {
                decay_seconds,
                mix,
                duck,
                enabled,
            } => {
                s.reverb_visible = true;
                s.reverb_enabled = *enabled;
                s.reverb_decay_seconds = *decay_seconds;
                s.reverb_mix = *mix;
                s.reverb_duck = *duck;
            }
            _ => return None, // creative effects: Patch Lab only
        }
    }
    let rebuilt = document(&s, patch.sample_rate);
    (canonical(&rebuilt, std::path::Path::new(ASSET_ROOT))? == canonical(patch, directory)?)
        .then_some(s)
}

#[cfg(test)]
mod decompile_tests {
    use super::*;
    use std::path::Path;

    fn json(document: &RigDocument) -> serde_json::Value {
        serde_json::to_value(document).unwrap()
    }
    fn parse(value: serde_json::Value) -> RigDocument {
        serde_json::from_value(value).unwrap()
    }
    fn board() -> EngineState {
        EngineState {
            compressor_visible: true,
            compressor_enabled: true,
            gate_visible: true,
            gate_enabled: true,
            octaver_visible: true,
            octaver_clean: true,
            harmonizer_visible: true,
            harmonizer_enabled: true,
            chorus_visible: true,
            reverb_visible: true,
            reverb_enabled: true,
            reverb_mix: 0.3,
            ..EngineState::default()
        }
    }

    #[test]
    fn the_compiled_board_decompiles_to_itself() {
        let state = board();
        let doc = document(&state, 48_000);
        let back = decompile(&doc, Path::new(ASSET_ROOT), &state).expect("board");
        assert_eq!(json(&document(&back, 48_000)), json(&doc));
        assert!(back.chorus_visible && !back.chorus_enabled);
        assert!(!back.flanger_visible);
    }

    #[test]
    fn a_patch_lab_knob_edit_is_a_board_edit() {
        let state = board();
        let mut value = json(&document(&state, 48_000));
        value["processors"]["45"]["mix"] = 0.55.into();
        value["processors"]["10"]["enabled"] = false.into();
        let back = decompile(&parse(value), Path::new(ASSET_ROOT), &state).expect("board");
        assert!((back.reverb_mix - 0.55).abs() < 1e-6);
        assert!(back.compressor_visible && !back.compressor_enabled);
        // Not a board setting: kept.
        assert_eq!(back.input_trim_db, state.input_trim_db);
    }

    #[test]
    fn removing_a_pedal_in_patch_lab_takes_it_off_the_board() {
        let state = board();
        let mut value = json(&document(&state, 48_000));
        let nodes = value["graph"]["nodes"].as_array_mut().unwrap();
        let at = nodes.iter().position(|n| n["id"] == 41).unwrap();
        let input = nodes[at]["inputs"].clone();
        nodes.remove(at);
        for n in nodes.iter_mut() {
            if n["inputs"] == serde_json::json!([41]) {
                n["inputs"] = input.clone();
            }
        }
        value["processors"].as_object_mut().unwrap().remove("41");
        let back = decompile(&parse(value), Path::new(ASSET_ROOT), &state).expect("board");
        assert!(!back.chorus_visible);
    }

    #[test]
    fn what_the_board_cannot_express_stays_custom() {
        let state = board();
        let base = json(&document(&state, 48_000));
        let swap = |value: &mut serde_json::Value, a: u32, b: u32| {
            // Swap two stages' processors: the order changes.
            let p = value["processors"].as_object_mut().unwrap();
            let (pa, pb) = (p[&a.to_string()].clone(), p[&b.to_string()].clone());
            p.insert(a.to_string(), pb);
            p.insert(b.to_string(), pa);
        };
        let mut reordered = base.clone();
        swap(&mut reordered, 41, 45);
        let mut out_of_range = base.clone();
        out_of_range["processors"]["45"]["decay_seconds"] = 30.0.into();
        let mut unkeyed_gate = base.clone();
        for n in unkeyed_gate["graph"]["nodes"].as_array_mut().unwrap() {
            if n["id"] == 32 {
                n.as_object_mut().unwrap().remove("key");
            }
        }
        let mut fuzz = base.clone();
        fuzz["processors"]["41"] = serde_json::json!({"type":"fuzz","drive_db":12.0,"bias":0.0,"tone":0.5,"mix":1.0,"output_db":0.0});
        let mut split = base.clone();
        split["graph"]["nodes"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::json!(
            {"id": 99, "inputs": [1], "processor": {"type": "gain", "db": 0.0}}));
        for (name, value) in [
            ("reordered", reordered),
            ("out of range", out_of_range),
            ("unkeyed gate", unkeyed_gate),
            ("fuzz", fuzz),
            ("split", split),
        ] {
            assert!(
                decompile(&parse(value), Path::new(ASSET_ROOT), &state).is_none(),
                "{name} should stay custom"
            );
        }
    }
}
