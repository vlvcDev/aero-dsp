//! Reference renders of every shared effect, as the pedalboard and Patch Lab
//! run them. Used to prove a refactor leaves the sound bit-for-bit unchanged:
//! `GOLDEN_OUT=file cargo test --release --test unit_golden -- --ignored`
//! writes the samples; compare two runs' files.
use pedal_engine::{
    EngineState,
    dsp::{MonoProcessor, Passthrough},
    effects::{
        EffectChainProcessor, EffectsParameters, ModulationKind, ModulationNode, OctaverNode,
    },
    node_rig::StereoNode,
};
use std::{f32::consts::TAU, io::Write, sync::Arc};

const RATE: u32 = 48_000;

fn input(len: usize) -> Vec<f32> {
    let mut noise = 1u32;
    (0..len)
        .map(|i| {
            let t = i as f32 / RATE as f32;
            // A plucked note every half second, quiet hiss in between.
            let since = t % 0.5;
            let note = 0.4 * (-6.0 * since).exp() * (TAU * 110.0 * t).sin()
                + 0.2 * (-9.0 * since).exp() * (TAU * 331.0 * t).sin();
            noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            note + ((noise >> 8) as f32 / (1u32 << 24) as f32 - 0.5) * 0.002
        })
        .collect()
}

fn everything_on() -> EngineState {
    EngineState {
        gate_enabled: true,
        gate_threshold_db: -50.0,
        compressor_enabled: true,
        eq_enabled: true,
        eq_low_db: 3.0,
        eq_mid_db: -4.0,
        eq_high_db: 2.0,
        chorus_enabled: true,
        flanger_enabled: true,
        tremolo_enabled: true,
        octaver_enabled: true,
        octaver_mix: 0.4,
        delay_enabled: true,
        delay_duck: 0.5,
        reverb_enabled: true,
        reverb_duck: 0.4,
        squelch_enabled: false,
        ..EngineState::default()
    }
}

fn pedalboard(stereo: bool) -> Vec<f32> {
    let mut state = everything_on();
    let parameters = Arc::new(EffectsParameters::from_state(&state));
    let mut chain = EffectChainProcessor::new(Passthrough, Arc::clone(&parameters), RATE, 1);
    let source = input(RATE as usize * 3);
    let mut out = Vec::new();
    for (index, block) in source.chunks(256).enumerate() {
        let at = index * 256;
        if at == RATE as usize {
            // Live changes mid-stream.
            state.chorus_rate_hz = 2.5;
            state.flanger_feedback = -0.4;
            state.delay_time_ms = 210.0;
            state.reverb_mix = 0.6;
            state.eq_low_db = -6.0;
            state.compressor_threshold_db = -30.0;
            parameters.update(&state);
        }
        if at == RATE as usize * 2 {
            // Switching off: the reverb and delay tails behave as they do.
            state.reverb_enabled = false;
            state.delay_enabled = false;
            state.chorus_enabled = false;
            parameters.update(&state);
        }
        let mut samples = block.to_vec();
        if stereo {
            let mut frames = vec![[0.0; 2]; samples.len()];
            chain.process_stereo(&mut samples, &mut frames);
            out.extend(frames.iter().flat_map(|f| *f));
        } else {
            chain.process(&mut samples);
            out.extend(samples);
        }
    }
    out
}

fn node(mut node: Box<dyn StereoNode>) -> Vec<f32> {
    let source = input(RATE as usize);
    let mut frames: Vec<[f32; 2]> = source.iter().map(|s| [*s, *s * 0.5]).collect();
    for (index, block) in frames.chunks_mut(100).enumerate() {
        if index == 240 {
            node.set_parameter("mix", 0.3);
            node.set_parameter("rate_hz", 3.0);
            node.set_parameter("decay_seconds", 4.0);
        }
        node.process_block(block);
    }
    frames.into_iter().flat_map(|f| f).collect()
}

#[test]
#[ignore = "writes a reference render; see the module docs"]
fn write_reference_render() {
    let renders: Vec<(&str, Vec<f32>)> = vec![
        ("pedalboard mono", pedalboard(false)),
        ("pedalboard stereo", pedalboard(true)),
        (
            "chorus node",
            node(Box::new(
                ModulationNode::new(RATE, ModulationKind::Chorus, 0.8, 0.6, 0.0, 0.5).unwrap(),
            )),
        ),
        (
            "flanger node",
            node(Box::new(
                ModulationNode::new(RATE, ModulationKind::Flanger, 0.4, 0.7, 0.5, 0.5).unwrap(),
            )),
        ),
        (
            "tremolo node",
            node(Box::new(
                ModulationNode::new(RATE, ModulationKind::Tremolo, 5.0, 0.6, 0.0, 0.0).unwrap(),
            )),
        ),
        (
            "reverb node",
            node(Box::new(
                pedal_engine::node_rig::reverb_node(RATE, 2.5, 1.0, 0.0).unwrap(),
            )),
        ),
        (
            "octaver node",
            node(Box::new(OctaverNode::new(RATE, false, 0.6).unwrap())),
        ),
    ];
    let path = std::env::var("GOLDEN_OUT").expect("GOLDEN_OUT");
    let mut file = std::fs::File::create(path).unwrap();
    for (name, samples) in renders {
        writeln!(file, "# {name} {}", samples.len()).unwrap();
        for s in samples {
            writeln!(file, "{}", s.to_bits()).unwrap();
        }
    }
}

/// The pedalboard and Patch Lab run the same units: one effect, same
/// settings, same input gives the same samples in both.
#[test]
fn pedalboard_and_patch_lab_produce_identical_audio() {
    fn pedal(state: EngineState, source: &[f32]) -> Vec<f32> {
        let parameters = Arc::new(EffectsParameters::from_state(&state));
        let mut chain = EffectChainProcessor::new(Passthrough, parameters, RATE, 1);
        let mut out = source.to_vec();
        for block in out.chunks_mut(128) {
            chain.process(block);
        }
        out
    }
    // Patch Lab: the same effect as one node between input and output,
    // rendered the way Patch Lab renders a document.
    fn patch(json: &str, source: &[f32]) -> Vec<f32> {
        let document: pedal_engine::node_document::RigDocument = serde_json::from_str(&format!(
            r#"{{"version":1,"sample_rate":{RATE},"graph":{{"version":1,"nodes":[
                {{"id":1,"inputs":[],"processor":{{"type":"input"}}}},
                {{"id":3,"inputs":[1],"processor":{{"type":"external"}}}},
                {{"id":2,"inputs":[3],"processor":{{"type":"output"}}}}]}},
                "processors":{{"3":{json}}}}}"#
        ))
        .unwrap();
        let audio = pedal_engine::audio_file::AudioFile {
            samples: source.to_vec(),
            channels: 1,
            sample_rate: RATE,
        };
        let frames = document
            .render(std::path::Path::new("."), &audio, 0.0)
            .unwrap();
        frames.iter().take(source.len()).map(|f| f[0]).collect()
    }
    let off = EngineState {
        squelch_enabled: false,
        ..EngineState::default()
    };
    let source = input(RATE as usize);
    let cases: Vec<(&str, EngineState, String)> = vec![
        (
            "chorus",
            EngineState { chorus_enabled: true, chorus_rate_hz: 0.9, chorus_depth: 0.6, chorus_mix: 0.4, ..off.clone() },
            r#"{"type":"chorus","rate_hz":0.9,"depth":0.6,"mix":0.4}"#.into(),
        ),
        (
            "flanger",
            EngineState { flanger_enabled: true, flanger_rate_hz: 0.4, flanger_depth: 0.7, flanger_feedback: 0.5, flanger_mix: 0.5, ..off.clone() },
            r#"{"type":"flanger","rate_hz":0.4,"depth":0.7,"feedback":0.5,"mix":0.5}"#.into(),
        ),
        (
            "tremolo",
            EngineState { tremolo_enabled: true, tremolo_rate_hz: 5.0, tremolo_depth: 0.6, ..off.clone() },
            r#"{"type":"tremolo","rate_hz":5.0,"depth":0.6}"#.into(),
        ),
        (
            "delay",
            EngineState { delay_enabled: true, delay_time_ms: 300.0, delay_feedback: 0.45, delay_mix: 0.35, delay_duck: 0.5, ..off.clone() },
            r#"{"type":"echo","time_ms":300.0,"feedback":0.45,"mix":0.35,"duck":0.5}"#.into(),
        ),
        (
            "reverb",
            EngineState { reverb_enabled: true, reverb_decay_seconds: 3.0, reverb_mix: 0.45, reverb_duck: 0.3, ..off.clone() },
            r#"{"type":"reverb","decay_seconds":3.0,"mix":0.45,"duck":0.3}"#.into(),
        ),
        (
            "dehiss",
            EngineState { dehiss_enabled: true, dehiss_threshold_db: -50.0, dehiss_frequency_hz: 4000.0, dehiss_range_db: 20.0, ..off.clone() },
            r#"{"type":"dehiss","threshold_db":-50.0,"frequency_hz":4000.0,"range_db":20.0}"#.into(),
        ),
        (
            "de-mud",
            EngineState { demud_enabled: true, demud_threshold_db: -6.0, demud_frequency_hz: 250.0, demud_range_db: 6.0, ..off.clone() },
            r#"{"type":"demud","threshold_db":-6.0,"frequency_hz":250.0,"range_db":6.0}"#.into(),
        ),
        (
            "harmony",
            EngineState { harmonizer_enabled: true, harmonizer_key: 9.0, harmonizer_scale: 0.0, harmonizer_interval: 2.0, harmonizer_mix: 0.5, ..off.clone() },
            r#"{"type":"harmony","key":9,"scale":0,"steps":2,"mix":0.5}"#.into(),
        ),
        (
            "eq",
            EngineState { eq_enabled: true, eq_low_db: 4.0, eq_mid_db: -3.0, eq_high_db: 2.0, ..off.clone() },
            r#"{"type":"eq","low_db":4.0,"mid_db":-3.0,"high_db":2.0}"#.into(),
        ),
        (
            "compressor",
            EngineState {
                compressor_enabled: true,
                compressor_threshold_db: -30.0,
                compressor_ratio: 6.0,
                compressor_attack_ms: 5.0,
                compressor_release_ms: 120.0,
                compressor_level_db: 2.0,
                compressor_mix: 0.8,
                compressor_auto_makeup: false,
                ..off.clone()
            },
            r#"{"type":"compressor","threshold_db":-30.0,"ratio":6.0,"attack_ms":5.0,"release_ms":120.0,"level_db":2.0,"mix":0.8,"auto_makeup":false}"#.into(),
        ),
        (
            "gate",
            EngineState {
                gate_enabled: true,
                gate_threshold_db: -45.0,
                gate_hysteresis_db: 6.0,
                gate_hold_ms: 20.0,
                gate_release_ms: 150.0,
                gate_range_db: 40.0,
                ..off.clone()
            },
            r#"{"type":"gate","threshold_db":-45.0,"hysteresis_db":6.0,"hold_ms":20.0,"release_ms":150.0,"range_db":40.0}"#.into(),
        ),
    ];
    for (name, state, json) in cases {
        let a = pedal(state, &source);
        let b = patch(&json, &source);
        assert_ne!(a, source, "{name} should change the signal");
        assert_eq!(a, b, "{name}: pedalboard and Patch Lab differ");
    }
}
