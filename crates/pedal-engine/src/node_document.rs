//! Offline-only saved rig preparation. No file access belongs in processing.
use crate::{
    audio_file::AudioFile,
    node_rig::{Frame, Graph, PreparedGraph, Processor, StereoNode},
    node_runtime::MonoSource,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    path::{Component, Path},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RigDocument {
    pub version: u32,
    pub sample_rate: u32,
    pub graph: Graph,
    /// Entries only for External nodes. Paths are relative to the document.
    #[serde(deserialize_with = "deserialize_processors")]
    pub processors: BTreeMap<u32, NativeProcessor>,
    /// Input calibration for a drive -> amp NAM chain, as the pedalboard
    /// does it. Its settings are live.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub calibration: Option<GraphCalibration>,
}

/// Calibration names two graph gain nodes it drives (the gain into the
/// first capture, and the drive-to-amp hand-off) and the NAM nodes whose
/// level data it uses. The gains come from `calibration_gains`, the same
/// function the pedalboard's chain uses, once the captures are loaded.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct GraphCalibration {
    /// Calibration on with a reference level set.
    pub enabled: bool,
    pub reference_dbu: f32,
    pub trim_db: f32,
    pub input_gain: u32,
    pub handoff_gain: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drive: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub amp: Option<u32>,
}

/// A NAM node's capture data and level-matching switches, kept so
/// calibration can be recomputed live.
#[derive(Clone)]
pub(crate) struct NamInfo {
    metadata: nam_bridge::ModelMetadata,
    switch: Option<Arc<crate::calibration::CalibrationParameters>>,
}

/// Prepared calibration: the gain nodes' live handles and the NAM data.
#[derive(Clone)]
pub(crate) struct CalibrationBinding {
    input: crate::node_rig::GainControl,
    handoff: crate::node_rig::GainControl,
    drive: Option<(u32, NamInfo)>,
    amp: Option<(u32, NamInfo)>,
}

impl CalibrationBinding {
    /// Sets the gains for `document`'s calibration and its drive/amp
    /// switches and mix (call after any change to them).
    pub(crate) fn apply(&self, document: &RigDocument) -> Result<(), String> {
        let Some(c) = &document.calibration else {
            return Ok(());
        };
        let playing = |id: u32| document.processors.get(&id).is_some_and(|p| p.enabled());
        let drive = self.drive.as_ref().filter(|(id, _)| playing(*id));
        let amp = self.amp.as_ref().filter(|(id, _)| playing(*id));
        let mix = drive
            .and_then(|(id, _)| match document.processors.get(id) {
                Some(NativeProcessor::Nam { drive: Some(d), .. }) => Some(d.mix),
                _ => None,
            })
            .unwrap_or(1.0);
        let g = crate::calibration::calibration_gains(
            c.enabled,
            c.reference_dbu,
            c.trim_db,
            mix,
            drive.map(|(_, n)| n.metadata),
            amp.map(|(_, n)| n.metadata),
        );
        self.input.set_db(g.input_db.clamp(-24.0, 24.0))?;
        self.handoff.set_db(g.between_db.clamp(-24.0, 24.0))?;
        if let Some((
            _,
            NamInfo {
                switch: Some(s), ..
            },
        )) = &self.drive
        {
            s.suppress_pedal_normalize(g.suppress_pedal_normalize);
        }
        Ok(())
    }
}

// Internally tagged Custom descriptors deserialize their embedded document via
// Serde's buffered content. That path doesn't apply JSON's numeric map-key
// coercion, so explicitly decode keys instead of failing on nested processors.
fn deserialize_processors<'de, D>(
    deserializer: D,
) -> Result<BTreeMap<u32, NativeProcessor>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let entries = BTreeMap::<String, NativeProcessor>::deserialize(deserializer)?;
    let mut processors = BTreeMap::new();
    for (key, value) in entries {
        let id = key.parse::<u32>().map_err(serde::de::Error::custom)?;
        if processors.insert(id, value).is_some() {
            return Err(serde::de::Error::custom("Duplicate processor node ID"));
        }
    }
    Ok(processors)
}
#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum NativeProcessor {
    Cabinet {
        path: String,
        duration_seconds: f32,
        /// The pedalboard's cab controls; 0 cut is off.
        #[serde(default, skip_serializing_if = "is_zero")]
        gain_db: f32,
        #[serde(default, skip_serializing_if = "is_zero")]
        low_cut_hz: f32,
        #[serde(default, skip_serializing_if = "is_zero")]
        high_cut_hz: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Nam {
        path: String,
        input: MonoSource,
        /// 1 (off), 2, 4 or 8; see `nam_oversampling`. Omitted means 1.
        #[serde(
            default = "unity_oversampling",
            skip_serializing_if = "is_unity_oversampling"
        )]
        oversampling: u8,
        /// As the pedalboard's amp (tone stack, volume, TIGHT)...
        #[serde(default, skip_serializing_if = "Option::is_none")]
        amp: Option<crate::units::AmpControls>,
        /// ...or its drive pedal (drive, mix, level). Neither is a raw capture.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        drive: Option<crate::units::DriveControls>,
        /// The pedalboard's 6-band capture EQ.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        eq: Option<crate::nam_eq::NamEqSettings>,
        /// Level matching from the capture's loudness data.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        normalize: bool,
        /// The smaller, cheaper NAM size (the pedalboard's quality setting).
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        lite: bool,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Reverb {
        decay_seconds: f32,
        /// Omitted means 1: a wet return, as before mix existed.
        #[serde(default = "full_mix", skip_serializing_if = "is_full_mix")]
        mix: f32,
        #[serde(default, skip_serializing_if = "is_zero")]
        duck: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    // The pedalboard's units (see `units`): identical DSP in both places.
    Compressor {
        threshold_db: f32,
        ratio: f32,
        attack_ms: f32,
        release_ms: f32,
        level_db: f32,
        mix: f32,
        #[serde(default)]
        auto_makeup: bool,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Eq {
        low_db: f32,
        mid_db: f32,
        high_db: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Gate {
        threshold_db: f32,
        hysteresis_db: f32,
        hold_ms: f32,
        release_ms: f32,
        range_db: f32,
        /// Extra hold in frames for a voice that lags the key (the
        /// pedalboard's clean octaver); 0 for none.
        #[serde(default, skip_serializing_if = "is_zero_frames")]
        extra_hold_frames: u32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Dehiss {
        threshold_db: f32,
        frequency_hz: f32,
        range_db: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Demud {
        threshold_db: f32,
        frequency_hz: f32,
        range_db: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    /// HARMONY: a voice in key, `steps` scale degrees away. Give the node a
    /// `key` input (the clean guitar) when it sits after an amp.
    Harmony {
        key: i32,
        scale: i32,
        steps: i32,
        mix: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    /// The pedal DELAY (repeats, feedback, mix, duck). `delay` in a graph is
    /// a plain delay line.
    Echo {
        time_ms: f32,
        feedback: f32,
        mix: f32,
        #[serde(default)]
        duck: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Fuzz {
        drive_db: f32,
        bias: f32,
        tone: f32,
        mix: f32,
        output_db: f32,
    },
    Chorus {
        rate_hz: f32,
        depth: f32,
        mix: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Flanger {
        rate_hz: f32,
        depth: f32,
        feedback: f32,
        mix: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Tremolo {
        rate_hz: f32,
        depth: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    Transpose {
        semitones: i32,
        quality: String,
    },
    Octaver {
        clean_mode: bool,
        mix: f32,
        /// Off: bypassed the way the pedalboard bypasses it (live).
        #[serde(default = "on")]
        enabled: bool,
    },
    EnvelopeFilter {
        sensitivity: f32,
        base_hz: f32,
        resonance: f32,
        decay_ms: f32,
        mix: f32,
    },
    RingMod {
        frequency_hz: f32,
        mix: f32,
    },
    Slicer {
        bpm: f32,
        division: u32,
        pattern: String,
        depth: f32,
    },
    Bitcrusher {
        bits: u32,
        rate_hz: f32,
        mix: f32,
    },
    EdgeAmp {
        drive_db: f32,
        tone: f32,
        touch: f32,
        master_db: f32,
    },
    Overdrive {
        drive_db: f32,
        tone: f32,
        mix: f32,
        output_db: f32,
    },
    Custom {
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        macros: Vec<MacroMapping>,
        name: String,
        library_id: String,
        revision: u32,
        asset_directory: String,
        document: Box<RigDocument>,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MacroMapping {
    pub node_id: u32,
    pub parameter: String,
    pub label: String,
}

struct CustomNode(PreparedGraph);
impl StereoNode for CustomNode {
    fn latency_samples(&self) -> usize {
        self.0.latency_samples()
    }
    fn tick(&mut self, input: Frame) -> Frame {
        let mut block = [input];
        self.0.process(&mut block);
        block[0]
    }
    fn process_block(&mut self, frames: &mut [Frame]) {
        self.0.process(frames);
    }
    fn reset(&mut self) {
        self.0.reset();
    }
}

#[derive(Default)]
struct Budget {
    nodes: usize,
    delay: usize,
}
impl Budget {
    fn add_delay(&mut self, amount: usize) -> Result<(), String> {
        self.delay = self
            .delay
            .checked_add(amount)
            .ok_or("Delay budget overflow")?;
        if self.delay > 192_000 {
            return Err("Nested delay memory budget exceeded".into());
        }
        Ok(())
    }
}

fn on() -> bool {
    true
}

impl NativeProcessor {
    /// False when the document switches this node off.
    pub fn enabled(&self) -> bool {
        match self {
            Self::Cabinet { enabled, .. } => *enabled,
            Self::Nam { enabled, .. } => *enabled,
            Self::Reverb { enabled, .. } => *enabled,
            Self::Compressor { enabled, .. } => *enabled,
            Self::Eq { enabled, .. } => *enabled,
            Self::Gate { enabled, .. } => *enabled,
            Self::Dehiss { enabled, .. } => *enabled,
            Self::Demud { enabled, .. } => *enabled,
            Self::Harmony { enabled, .. } => *enabled,
            Self::Echo { enabled, .. } => *enabled,
            Self::Chorus { enabled, .. } => *enabled,
            Self::Flanger { enabled, .. } => *enabled,
            Self::Tremolo { enabled, .. } => *enabled,
            Self::Octaver { enabled, .. } => *enabled,
            _ => true,
        }
    }
}

fn is_zero_frames(value: &u32) -> bool {
    *value == 0
}

fn full_mix() -> f32 {
    1.0
}
fn is_full_mix(mix: &f32) -> bool {
    *mix == 1.0
}
fn is_zero(value: &f32) -> bool {
    *value == 0.0
}

fn unity_oversampling() -> u8 {
    1
}
fn is_unity_oversampling(factor: &u8) -> bool {
    *factor == 1
}

fn resolve_asset(directory: &Path, path: &str) -> Result<std::path::PathBuf, String> {
    let relative = Path::new(path);
    if relative.as_os_str().is_empty()
        || relative
            .components()
            .any(|c| !matches!(c, Component::Normal(_) | Component::CurDir))
    {
        return Err("Asset paths must stay relative to the rig directory".into());
    }
    let root = directory.canonicalize().map_err(|e| e.to_string())?;
    let asset = root
        .join(relative)
        .canonicalize()
        .map_err(|e| e.to_string())?;
    if !asset.starts_with(&root) {
        return Err("Asset symlink leaves rig directory".into());
    }
    Ok(asset)
}
pub struct PreparedRig {
    pub graph: PreparedGraph,
    pub(crate) calibration: Option<CalibrationBinding>,
    faults: Vec<Arc<AtomicBool>>,
    pub(crate) controls: crate::live_parameters::LiveControls,
    pub(crate) structure: serde_json::Value,
    pub(crate) directory: std::path::PathBuf,
    pub(crate) revision: u64,
}
impl PreparedRig {
    pub fn faulted(&self) -> bool {
        self.faults.iter().any(|f| f.load(Ordering::Relaxed))
    }
}
impl RigDocument {
    /// Compare a draft to its active graph without loading assets or rebuilding DSP.
    /// All supported live values are validated before any target is published.
    pub(crate) fn live_snapshot(
        &self,
        controls: &crate::live_parameters::LiveControls,
    ) -> Result<(serde_json::Value, Vec<f32>), String> {
        let mut structure = serde_json::to_value(self).map_err(|e| e.to_string())?;
        // Calibration's settings are live; the binding applies them.
        if let Some(c) = structure
            .get_mut("calibration")
            .and_then(|c| c.as_object_mut())
        {
            for key in ["enabled", "reference_dbu", "trim_db"] {
                c.insert(key.into(), serde_json::Value::Null);
            }
        }
        let mut values = Vec::with_capacity(controls.len());
        for (pointer, control) in controls {
            let field = structure
                .pointer_mut(pointer)
                .ok_or("Rig structure changed; use Apply to guitar")?;
            let value = crate::live_parameters::number(field)
                .ok_or("Live controls must be numbers or switches")?;
            control.validate(value)?;
            values.push(value);
            *field = serde_json::Value::Null;
        }
        Ok((structure, values))
    }
    pub fn prepare(&self, directory: &Path) -> Result<PreparedRig, String> {
        let mut budget = Budget::default();
        self.validate_nested(self.sample_rate, 0, &mut budget)?;
        self.prepare_nested(directory, &mut budget, None, None)
    }

    fn validate_nested(&self, rate: u32, depth: usize, budget: &mut Budget) -> Result<(), String> {
        if self.version != 1 || !(8_000..=192_000).contains(&self.sample_rate) {
            return Err("Unsupported rig version or rate".into());
        }
        if self.sample_rate != rate {
            return Err("Nested rig sample rate must match parent".into());
        }
        budget.nodes = budget
            .nodes
            .checked_add(self.graph.nodes.len())
            .ok_or("Node budget overflow")?;
        if budget.nodes > 64 {
            return Err("Nested node count exceeds budget".into());
        }
        for node in &self.graph.nodes {
            if let Processor::Delay { samples } = node.processor {
                budget.add_delay(samples)?;
            }
        }
        for processor in self.processors.values() {
            if let NativeProcessor::Custom {
                asset_directory,
                document,
                ..
            } = processor
            {
                if depth >= 4 {
                    return Err("Custom node nesting exceeds four levels".into());
                }
                if !Path::new(asset_directory).is_absolute() {
                    return Err("Custom asset directory must be absolute".into());
                }
                document.validate_nested(rate, depth + 1, budget)?;
            }
        }
        Ok(())
    }

    /// Like `prepare`, reporting the pedalboard's meters (comp GR, de-mud
    /// cut, gate floor, dehiss learn) to the engine's `telemetry`.
    pub fn prepare_with_telemetry(
        &self,
        directory: &Path,
        telemetry: &Arc<crate::effects::EffectsParameters>,
    ) -> Result<PreparedRig, String> {
        let mut budget = Budget::default();
        self.validate_nested(self.sample_rate, 0, &mut budget)?;
        self.prepare_nested(directory, &mut budget, Some(telemetry), None)
    }

    /// Like `prepare_with_telemetry`, but `models` chooses each NAM node's
    /// model by node id: it may load the model (calling the loader it is
    /// given), wrap it, or replace it without loading anything. Nested custom
    /// nodes load their own models as usual.
    pub fn prepare_with_models(
        &self,
        directory: &Path,
        telemetry: &Arc<crate::effects::EffectsParameters>,
        models: crate::units::NamHook<'_>,
    ) -> Result<PreparedRig, String> {
        let mut budget = Budget::default();
        self.validate_nested(self.sample_rate, 0, &mut budget)?;
        self.prepare_nested(directory, &mut budget, Some(telemetry), Some(models))
    }

    fn prepare_nested(
        &self,
        directory: &Path,
        budget: &mut Budget,
        telemetry: Option<&Arc<crate::effects::EffectsParameters>>,
        mut models: Option<crate::units::NamHook<'_>>,
    ) -> Result<PreparedRig, String> {
        let mut nam_info: BTreeMap<u32, NamInfo> = BTreeMap::new();
        // Validate structural graph before opening any assets, using latency-zero stubs.
        struct Stub;
        impl StereoNode for Stub {
            fn latency_samples(&self) -> usize {
                0
            }
            fn tick(&mut self, x: Frame) -> Frame {
                x
            }
            fn reset(&mut self) {}
        }
        let stubs = self
            .processors
            .keys()
            .map(|id| (*id, Box::new(Stub) as Box<dyn StereoNode>))
            .collect();
        self.graph.prepare_at_rate(stubs, self.sample_rate)?;
        let mut bindings: Vec<(u32, Box<dyn StereoNode>)> = Vec::new();
        let mut faults = Vec::new();
        let mut controls = crate::live_parameters::LiveControls::new();
        for (id, descriptor) in &self.processors {
            let node: Box<dyn StereoNode> = match descriptor {
                NativeProcessor::Cabinet {
                    path,
                    duration_seconds,
                    gain_db,
                    low_cut_hz,
                    high_cut_hz,
                    enabled,
                } => {
                    let asset = resolve_asset(directory, path)
                        .map_err(|e| format!("Cabinet node {id}: {e}"))?;
                    Box::new(crate::units::CabNode::load(
                        &asset,
                        self.sample_rate,
                        *duration_seconds,
                        *gain_db,
                        *low_cut_hz,
                        *high_cut_hz,
                        *enabled,
                    )?)
                }
                NativeProcessor::Nam {
                    path,
                    input,
                    oversampling,
                    amp,
                    drive,
                    eq,
                    normalize,
                    lite,
                    enabled,
                } => {
                    let mut load = || -> Result<crate::nam_oversampling::OversampledNam, String> {
                        let asset = resolve_asset(directory, path)?;
                        crate::units::NamRigNode::open(
                            &asset,
                            self.sample_rate,
                            *oversampling,
                            drive.is_some(),
                            *lite,
                        )
                    };
                    let chosen = match models.as_mut() {
                        Some(hook) => hook(*id, &mut load),
                        None => load().map(crate::units::NamModel::Loaded),
                    }
                    .map_err(|e| format!("NAM node {id}: {e}"))?;
                    let model = crate::units::NamRigNode::assemble(
                        chosen,
                        self.sample_rate,
                        *input,
                        *amp,
                        *drive,
                        *eq,
                        *normalize,
                        *enabled,
                    )
                    .map_err(|e| format!("NAM node {id}: {e}"))?;
                    faults.push(model.fault_flag());
                    nam_info.insert(
                        *id,
                        NamInfo {
                            metadata: model.metadata(),
                            switch: model.normalization_switch(),
                        },
                    );
                    Box::new(model)
                }
                NativeProcessor::Reverb {
                    decay_seconds,
                    mix,
                    duck,
                    ..
                } => Box::new(crate::node_rig::reverb_node(
                    self.sample_rate,
                    *decay_seconds,
                    *mix,
                    *duck,
                )?),
                NativeProcessor::Compressor {
                    threshold_db,
                    ratio,
                    attack_ms,
                    release_ms,
                    level_db,
                    mix,
                    auto_makeup,
                    ..
                } => {
                    let settings = crate::compressor::CompressorSettings {
                        enabled: true,
                        threshold_db: *threshold_db,
                        ratio: *ratio,
                        attack_ms: *attack_ms,
                        release_ms: *release_ms,
                        level_db: *level_db,
                        auto_makeup: *auto_makeup,
                        mix: *mix,
                    };
                    if !crate::units::Compressor::valid(&settings) {
                        return Err("Invalid compressor configuration".into());
                    }
                    let rate = self.sample_rate;
                    let node = crate::units::StereoUnits::new(|ch| {
                        crate::units::Compressor::new(rate, ch, settings)
                    });
                    match telemetry {
                        Some(p) => {
                            let p = Arc::clone(p);
                            Box::new(node.with_meter(Box::new(move |reduction: f32| {
                                p.compressor_reduction_db
                                    .fetch_max(reduction.max(0.0).to_bits(), Ordering::Relaxed);
                            })))
                        }
                        None => Box::new(node),
                    }
                }
                NativeProcessor::Eq {
                    low_db,
                    mid_db,
                    high_db,
                    ..
                } => {
                    let gains = [*low_db, *mid_db, *high_db];
                    if !crate::units::Eq::valid(gains) {
                        return Err("Invalid EQ configuration".into());
                    }
                    let rate = self.sample_rate;
                    Box::new(crate::units::StereoUnits::new(|ch| {
                        crate::units::Eq::new(rate, ch, gains)
                    }))
                }
                NativeProcessor::Gate {
                    threshold_db,
                    hysteresis_db,
                    hold_ms,
                    release_ms,
                    range_db,
                    extra_hold_frames,
                    enabled,
                } => {
                    // Built in its real state: a gate switched on later
                    // starts closed, one built off starts open.
                    let settings = crate::units::GateSettings {
                        enabled: *enabled,
                        threshold_db: *threshold_db,
                        hysteresis_db: *hysteresis_db,
                        hold_ms: *hold_ms,
                        release_ms: *release_ms,
                        range_db: *range_db,
                    };
                    if !crate::units::Gate::valid(settings) {
                        return Err("Invalid gate configuration".into());
                    }
                    let mut gate = crate::units::StereoGate::new(self.sample_rate, settings)
                        .with_extra_hold(*extra_hold_frames as usize);
                    gate.reset();
                    match telemetry {
                        Some(p) => {
                            let p = Arc::clone(p);
                            Box::new(gate.with_meter(Box::new(move |loudest: f32| {
                                p.gate_floor_meter.record(loudest)
                            })))
                        }
                        None => Box::new(gate),
                    }
                }
                NativeProcessor::Dehiss {
                    threshold_db,
                    frequency_hz,
                    range_db,
                    ..
                } => {
                    let mut node = crate::units::DehissNode::new(
                        self.sample_rate,
                        *threshold_db,
                        *frequency_hz,
                        *range_db,
                    )?;
                    node.telemetry = telemetry.cloned();
                    Box::new(node)
                }
                NativeProcessor::Demud {
                    threshold_db,
                    frequency_hz,
                    range_db,
                    ..
                } => {
                    let mut node = crate::units::DemudNode::new(
                        self.sample_rate,
                        *threshold_db,
                        *frequency_hz,
                        *range_db,
                    )?;
                    if let Some(p) = telemetry {
                        let p = Arc::clone(p);
                        node.meter = Some(Box::new(move |cut: f32| {
                            p.demud_reduction_db
                                .fetch_max(cut.to_bits(), Ordering::Relaxed);
                        }));
                    }
                    Box::new(node)
                }
                NativeProcessor::Harmony {
                    key,
                    scale,
                    steps,
                    mix,
                    ..
                } => Box::new(crate::units::HarmonyNode::new(
                    self.sample_rate,
                    *key,
                    *scale,
                    *steps,
                    *mix,
                )?),
                NativeProcessor::Echo {
                    time_ms,
                    feedback,
                    mix,
                    duck,
                    ..
                } => {
                    let settings = crate::units::DelaySettings {
                        time_ms: *time_ms,
                        feedback: *feedback,
                        mix: *mix,
                        duck: *duck,
                    };
                    if !crate::units::Delay::valid(settings) {
                        return Err("Invalid delay configuration".into());
                    }
                    let rate = self.sample_rate;
                    Box::new(crate::units::StereoUnits::new(|ch| {
                        crate::units::Delay::new(rate, ch, settings)
                    }))
                }
                NativeProcessor::Fuzz {
                    drive_db,
                    bias,
                    tone,
                    mix,
                    output_db,
                } => Box::new(
                    crate::fuzz::FuzzNode::new(
                        self.sample_rate,
                        *drive_db,
                        *bias,
                        *tone,
                        *mix,
                        *output_db,
                    )
                    .map_err(|e| format!("Fuzz node {id}: {e}"))?,
                ),
                NativeProcessor::Chorus {
                    rate_hz,
                    depth,
                    mix,
                    ..
                } => Box::new(crate::effects::ModulationNode::new(
                    self.sample_rate,
                    crate::effects::ModulationKind::Chorus,
                    *rate_hz,
                    *depth,
                    0.0,
                    *mix,
                )?),
                NativeProcessor::Flanger {
                    rate_hz,
                    depth,
                    feedback,
                    mix,
                    ..
                } => Box::new(crate::effects::ModulationNode::new(
                    self.sample_rate,
                    crate::effects::ModulationKind::Flanger,
                    *rate_hz,
                    *depth,
                    *feedback,
                    *mix,
                )?),
                NativeProcessor::Tremolo { rate_hz, depth, .. } => {
                    Box::new(crate::effects::ModulationNode::new(
                        self.sample_rate,
                        crate::effects::ModulationKind::Tremolo,
                        *rate_hz,
                        *depth,
                        0.0,
                        0.0,
                    )?)
                }
                NativeProcessor::Transpose { semitones, quality } => Box::new(
                    crate::transpose::TransposeNode::new(self.sample_rate, *semitones, quality)
                        .map_err(|e| format!("Transpose node {id}: {e}"))?,
                ),
                NativeProcessor::Octaver {
                    clean_mode, mix, ..
                } => Box::new(crate::effects::OctaverNode::new(
                    self.sample_rate,
                    *clean_mode,
                    *mix,
                )?),
                NativeProcessor::EnvelopeFilter {
                    sensitivity,
                    base_hz,
                    resonance,
                    decay_ms,
                    mix,
                } => Box::new(crate::creative_effects::EnvelopeFilterNode::new(
                    self.sample_rate,
                    *sensitivity,
                    *base_hz,
                    *resonance,
                    *decay_ms,
                    *mix,
                )?),
                NativeProcessor::RingMod { frequency_hz, mix } => {
                    Box::new(crate::creative_effects::RingModNode::new(
                        self.sample_rate,
                        *frequency_hz,
                        *mix,
                    )?)
                }
                NativeProcessor::Slicer {
                    bpm,
                    division,
                    pattern,
                    depth,
                } => Box::new(crate::creative_effects::SlicerNode::new(
                    self.sample_rate,
                    *bpm,
                    *division,
                    pattern,
                    *depth,
                )?),
                NativeProcessor::Bitcrusher { bits, rate_hz, mix } => {
                    Box::new(crate::creative_effects::BitcrusherNode::new(
                        self.sample_rate,
                        *bits,
                        *rate_hz,
                        *mix,
                    )?)
                }
                NativeProcessor::EdgeAmp {
                    drive_db,
                    tone,
                    touch,
                    master_db,
                } => Box::new(crate::edge_amp::EdgeAmp::new(
                    self.sample_rate,
                    *drive_db,
                    *tone,
                    *touch,
                    *master_db,
                )?),
                NativeProcessor::Overdrive {
                    drive_db,
                    tone,
                    mix,
                    output_db,
                } => Box::new(crate::overdrive::OverdriveNode::new(
                    self.sample_rate,
                    *drive_db,
                    *tone,
                    *mix,
                    *output_db,
                )?),
                NativeProcessor::Custom {
                    asset_directory,
                    document,
                    ..
                } => {
                    let nested = document
                        .prepare_nested(Path::new(asset_directory), budget, None, None)
                        .map_err(|e| format!("Custom node {id}: {e}"))?;
                    faults.extend(nested.faults);
                    for (path, control) in nested.controls {
                        controls.insert(format!("/processors/{id}/document{path}"), control);
                    }
                    Box::new(CustomNode(nested.graph))
                }
            };
            let mut node = node;
            if !descriptor.enabled() && !node.set_parameter("enabled", 0.0) {
                return Err(format!("Node {id} can't be switched off"));
            }
            let descriptor = serde_json::to_value(descriptor).map_err(|e| e.to_string())?;
            let (node, parameters) = crate::live_parameters::wrap(
                node,
                self.sample_rate,
                descriptor["type"].as_str().unwrap_or(""),
                &descriptor,
            )?;
            for (parameter, control) in parameters {
                controls.insert(format!("/processors/{id}/{parameter}"), control);
            }
            bindings.push((*id, node));
        }
        // The graph compiler also allocates merge compensation delays. Account for
        // those across all embedded graphs, using the actual prepared latencies.
        let mut arrivals = BTreeMap::new();
        while arrivals.len() < self.graph.nodes.len() {
            let node = self
                .graph
                .nodes
                .iter()
                .find(|n| {
                    !arrivals.contains_key(&n.id)
                        && n.inputs.iter().all(|id| arrivals.contains_key(id))
                })
                .ok_or("Graph contains a cycle")?;
            let arrival = node
                .inputs
                .iter()
                .map(|id| arrivals[id])
                .max()
                .unwrap_or(0usize);
            for id in &node.inputs {
                budget.add_delay(arrival - arrivals[id])?;
            }
            let own = bindings
                .iter()
                .find(|(id, _)| *id == node.id)
                .map(|(_, node)| node.latency_samples())
                .unwrap_or(0);
            arrivals.insert(node.id, arrival.checked_add(own).ok_or("Latency overflow")?);
        }
        let mut graph = self.graph.prepare_at_rate(bindings, self.sample_rate)?;
        // Calibration drives its two gain nodes; they aren't knobs.
        let calibrated = |id: u32| {
            self.calibration
                .as_ref()
                .is_some_and(|c| c.input_gain == id || c.handoff_gain == id)
        };
        let calibration = match &self.calibration {
            Some(c) => {
                let control = |id: u32| {
                    graph
                        .gain_control(id)
                        .ok_or_else(|| format!("Calibration gain {id} must be a gain node"))
                };
                let nam = |id: Option<u32>| -> Result<Option<(u32, NamInfo)>, String> {
                    id.map(|id| {
                        nam_info
                            .get(&id)
                            .cloned()
                            .map(|info| (id, info))
                            .ok_or_else(|| format!("Calibration NAM {id} must be a NAM node"))
                    })
                    .transpose()
                };
                let binding = CalibrationBinding {
                    input: control(c.input_gain)?,
                    handoff: control(c.handoff_gain)?,
                    drive: nam(c.drive)?,
                    amp: nam(c.amp)?,
                };
                binding.apply(self)?;
                graph.settle_gain(c.input_gain);
                graph.settle_gain(c.handoff_gain);
                Some(binding)
            }
            None => None,
        };
        for (index, node) in self.graph.nodes.iter().enumerate() {
            if calibrated(node.id) {
                continue;
            }
            if let Some(gain) = graph.gain_control(node.id) {
                controls.insert(
                    format!("/graph/nodes/{index}/processor/db"),
                    crate::live_parameters::ParameterControl::gain(gain),
                );
            }
        }
        let (structure, _) = self.live_snapshot(&controls)?;
        Ok(PreparedRig {
            graph,
            calibration,
            faults,
            controls,
            structure,
            directory: directory.to_path_buf(),
            revision: 0,
        })
    }

    /// Fresh processor state for every render; no unsafe NAM reset/reuse.
    /// Tail is explicit, bounded, and not an inferred decay guarantee.
    pub fn render(
        &self,
        directory: &Path,
        source: &AudioFile,
        tail_seconds: f32,
    ) -> Result<Vec<Frame>, String> {
        if source.sample_rate != self.sample_rate {
            return Err("Source and rig rates must match".into());
        }
        if !(1..=2).contains(&source.channels)
            || !source.samples.len().is_multiple_of(source.channels)
            || source.samples.iter().any(|x| !x.is_finite())
        {
            return Err("Expected finite mono/stereo audio".into());
        }
        if !tail_seconds.is_finite() || !(0.0..=30.0).contains(&tail_seconds) {
            return Err("Tail must be 0–30 seconds".into());
        }
        let frames = source.samples.len() / source.channels;
        if frames > self.sample_rate as usize * 180 {
            return Err("Prototype render limit is three minutes".into());
        }
        let mut rig = self.prepare(directory)?;
        let mut output: Vec<Frame> = source
            .samples
            .chunks_exact(source.channels)
            .map(|x| [x[0], x[source.channels - 1]])
            .collect();
        output.resize(
            frames + (tail_seconds * self.sample_rate as f32).round() as usize,
            [0.0; 2],
        );
        rig.graph.process(&mut output);
        if rig.faulted() {
            return Err("NAM processing failed; render was not exported".into());
        }
        Ok(output)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::node_rig::{Node, Processor};
    fn document() -> RigDocument {
        RigDocument {
            version: 1,
            sample_rate: 48_000,
            graph: crate::node_runtime::passthrough_graph(),
            processors: BTreeMap::new(),
            calibration: None,
        }
    }
    #[test]
    fn document_roundtrip_and_render_preserve_stereo_and_tail_length() {
        let d: RigDocument =
            serde_json::from_str(&serde_json::to_string(&document()).unwrap()).unwrap();
        let input = AudioFile {
            samples: vec![0.3, -0.2, 0.1, -0.4],
            channels: 2,
            sample_rate: 48_000,
        };
        let out = d.render(Path::new("."), &input, 0.01).unwrap();
        assert_eq!(out.len(), 482);
        assert_eq!(&out[..2], &[[0.3, -0.2], [0.1, -0.4]]);
        assert!(out[2..].iter().all(|f| *f == [0.0; 2]));
        assert!(d.render(Path::new("."), &input, f32::NAN).is_err());
    }
    #[test]
    fn validates_bindings_and_paths_before_loading() {
        let mut d = document();
        d.processors.insert(
            3,
            NativeProcessor::Nam {
                path: "../private.nam".into(),
                input: MonoSource::Left,
                oversampling: 1,
                amp: None,
                drive: None,
                eq: None,
                normalize: false,
                lite: false,
                enabled: true,
            },
        );
        assert!(d.prepare(Path::new(".")).is_err());
        d.graph.nodes[1].inputs = vec![3];
        d.graph.nodes.push(Node {
            id: 3,
            inputs: vec![1],
            key: None,
            processor: Processor::External,
        });
        assert!(
            d.prepare(Path::new("."))
                .err()
                .unwrap()
                .contains("relative")
        );
        d.processors.insert(
            3,
            NativeProcessor::Reverb {
                decay_seconds: 2.5,
                mix: 1.0,
                duck: 0.0,
                enabled: true,
            },
        );
        assert!(d.prepare(Path::new(".")).is_ok());
    }

    #[test]
    fn pedal_descriptors_roundtrip_prepare_and_reject_invalid_parameters() {
        for json in [
            r#"{"type":"chorus","rate_hz":0.8,"depth":0.5,"mix":0.35}"#,
            r#"{"type":"flanger","rate_hz":0.3,"depth":0.55,"feedback":0.25,"mix":0.4}"#,
            r#"{"type":"tremolo","rate_hz":4.0,"depth":0.55}"#,
            r#"{"type":"octaver","clean_mode":false,"mix":0.45}"#,
            r#"{"type":"compressor","threshold_db":-24.0,"ratio":4.0,"attack_ms":10.0,"release_ms":150.0,"level_db":0.0,"mix":1.0,"auto_makeup":true}"#,
            r#"{"type":"eq","low_db":3.0,"mid_db":-2.0,"high_db":1.5}"#,
            r#"{"type":"gate","threshold_db":-50.0,"hysteresis_db":6.0,"hold_ms":30.0,"release_ms":200.0,"range_db":25.0}"#,
            r#"{"type":"echo","time_ms":375.0,"feedback":0.4,"mix":0.3,"duck":0.5}"#,
            r#"{"type":"reverb","decay_seconds":2.5,"mix":0.4,"duck":0.3}"#,
        ] {
            let processor: NativeProcessor = serde_json::from_str(json).unwrap();
            let encoded = serde_json::to_string(&processor).unwrap();
            let mut d = document();
            d.graph.nodes[1].inputs = vec![3];
            d.graph.nodes.push(Node {
                id: 3,
                inputs: vec![1],
                key: None,
                processor: Processor::External,
            });
            d.processors
                .insert(3, serde_json::from_str(&encoded).unwrap());
            assert!(d.prepare(Path::new(".")).is_ok());
        }
        let bad: NativeProcessor =
            serde_json::from_str(r#"{"type":"chorus","rate_hz":9.0,"depth":0.5,"mix":0.35}"#)
                .unwrap();
        let mut d = document();
        d.graph.nodes[1].inputs = vec![3];
        d.graph.nodes.push(Node {
            id: 3,
            inputs: vec![1],
            key: None,
            processor: Processor::External,
        });
        d.processors.insert(3, bad);
        assert!(d.prepare(Path::new(".")).is_err());
    }

    fn wrapped(inner: RigDocument) -> RigDocument {
        let mut d = document();
        d.graph.nodes[1].inputs = vec![3];
        d.graph.nodes.push(Node {
            id: 3,
            inputs: vec![1],
            key: None,
            processor: Processor::External,
        });
        d.processors.insert(
            3,
            NativeProcessor::Custom {
                macros: vec![],
                name: "snapshot".into(),
                library_id: "id".into(),
                revision: 1,
                asset_directory: "/tmp".into(),
                document: Box::new(inner),
            },
        );
        d
    }

    #[test]
    fn custom_roundtrip_stereo_and_independent_state() {
        let mut inner = document();
        inner.graph.nodes[1].inputs = vec![3];
        inner.graph.nodes.push(Node {
            id: 3,
            inputs: vec![1],
            key: None,
            processor: Processor::Gain { db: -6.0206 },
        });
        let d = wrapped(inner);
        let d: RigDocument = serde_json::from_str(&serde_json::to_string(&d).unwrap()).unwrap();
        let mut a = d.prepare(Path::new(".")).unwrap();
        let mut b = d.prepare(Path::new(".")).unwrap();
        let mut x = [[1.0, -0.5]; 257];
        let mut y = x;
        a.graph.process(&mut x);
        for block in y.chunks_mut(13) {
            b.graph.process(block);
        }
        assert_eq!(x, y);
        assert!((x[0][0] - 0.5).abs() < 1e-6);
        assert!((x[0][1] + 0.25).abs() < 1e-6);
        a.graph.reset();
        let mut z = [[1.0, -0.5]];
        a.graph.process(&mut z);
        assert_eq!(z[0], x[0]);
    }

    #[test]
    fn nested_limits_are_enforced() {
        let mut inner = document();
        inner.sample_rate = 44_100;
        assert!(wrapped(inner).prepare(Path::new(".")).is_err());
        let mut d = document();
        for _ in 0..4 {
            d = wrapped(d);
        }
        assert!(d.prepare(Path::new(".")).is_ok());
        assert!(wrapped(d).prepare(Path::new(".")).is_err());
        let mut inner = document();
        inner.graph.nodes[1].inputs = vec![3];
        inner.graph.nodes.push(Node {
            id: 3,
            inputs: vec![1],
            key: None,
            processor: Processor::Delay { samples: 100_000 },
        });
        let mut outer = wrapped(inner);
        outer.graph.nodes[1].inputs = vec![4];
        outer.graph.nodes.push(Node {
            id: 4,
            inputs: vec![3],
            key: None,
            processor: Processor::Delay { samples: 100_000 },
        });
        assert!(
            outer
                .prepare(Path::new("."))
                .err()
                .unwrap()
                .contains("budget")
        );
    }
}
