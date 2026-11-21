//! The pedalboard played as a compiled graph sounds like the classic chain.
//!
//! `real_presets_match` renders your saved presets with their captures and a
//! guitar recording through both (opt-in: it needs local files):
//! `cargo test --release --test pedalboard_graph -- --ignored --nocapture`
use pedal_engine::{
    EngineState,
    cabinet::CabinetImpulse,
    dsp::{AmpProcessor, MonoProcessor, RealtimeTelemetry},
    pedalboard::{self, GraphProcessor},
    rig::{RigControls, build, finish},
};
use std::{path::Path, sync::Arc};

const RATE: u32 = 48_000;

fn load_nam(path: &Option<String>, state: &EngineState, drive: bool) -> AmpProcessor {
    match path {
        Some(p) => AmpProcessor::Nam(
            pedal_engine::quality::load_nam(
                p,
                RATE as f64,
                128,
                pedal_engine::quality::nam_size(state.nam_quality),
                drive,
                state.nam_oversampling.max(1),
            )
            .expect("capture loads"),
        ),
        None => AmpProcessor::Clean,
    }
}

fn render(mut processor: impl MonoProcessor, input: &[f32]) -> Vec<f32> {
    let mut out = Vec::with_capacity(input.len() * 2);
    for block in input.chunks(128) {
        let mut mono = block.to_vec();
        let mut frames = vec![[0.0; 2]; block.len()];
        processor.process_stereo(&mut mono, &mut frames);
        out.extend(frames.iter().flatten());
    }
    out
}

/// (worst sample difference, RMS difference) in dB below the signal's RMS,
/// skipping the first half second.
fn compare(classic: &[f32], graph: &[f32]) -> (f32, f32) {
    let skip = RATE as usize; // half a second of stereo frames
    let a = &classic[skip..];
    let b = &graph[skip..];
    let rms = (a.iter().map(|x| x * x).sum::<f32>() / a.len() as f32).sqrt();
    let worst = a
        .iter()
        .zip(b)
        .fold(0.0_f32, |m, (x, y)| m.max((x - y).abs()));
    let diff =
        (a.iter().zip(b).map(|(x, y)| (x - y) * (x - y)).sum::<f32>() / a.len() as f32).sqrt();
    let db = |v: f32| 20.0 * (v.max(1e-12) / rms.max(1e-12)).log10();
    (db(worst), db(diff))
}

fn both(state: &EngineState, input: &[f32]) -> (Vec<f32>, Vec<f32>) {
    let cabinet = |s: &EngineState| {
        s.cabinet_ir.as_ref().and_then(|p| {
            CabinetImpulse::load_with_duration(
                Path::new(p),
                RATE,
                pedal_engine::quality::ir_seconds(s.quality_profile),
            )
            .ok()
        })
    };
    let classic = build(
        load_nam(&state.pre_model, state, true),
        load_nam(&state.model, state, false),
        cabinet(state),
        RigControls::from_state_at_rate(state, RATE),
        RATE,
        128,
        Arc::new(RealtimeTelemetry::default()),
    );
    let controls = RigControls::from_state_at_rate(state, RATE);
    let graph = pedalboard::document(state, RATE)
        .prepare_with_telemetry(Path::new(pedalboard::ASSET_ROOT), &controls.effects)
        .expect("compiled pedalboard prepares");
    let graph = finish(
        GraphProcessor::new(graph).with_squelch(Arc::clone(&controls.effects), RATE),
        controls.effects,
        controls.calibration,
        controls.bypass,
        RATE,
        Arc::new(RealtimeTelemetry::default()),
    );
    (render(classic, input), render(graph, input))
}

fn guitar() -> Vec<f32> {
    let path =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data/test-audio/guitarjam-184.wav");
    let mut reader = hound::WavReader::open(path).expect("test audio");
    let spec = reader.spec();
    let channels = spec.channels as usize;
    let samples: Vec<f32> = match spec.sample_format {
        hound::SampleFormat::Float => reader.samples::<f32>().map(|s| s.unwrap()).collect(),
        hound::SampleFormat::Int => {
            let scale = (1_i64 << (spec.bits_per_sample - 1)) as f32;
            reader
                .samples::<i32>()
                .map(|s| s.unwrap() as f32 / scale)
                .collect()
        }
    };
    // Played as 48 kHz whatever its rate: both sides get the same samples.
    samples
        .chunks(channels)
        .map(|f| f[0])
        .take(RATE as usize * 6)
        .collect()
}

#[test]
#[ignore = "uses your saved presets and captures"]
fn real_presets_match() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let base: EngineState = std::fs::read_to_string(root.join(".pedal-dev/engine-state.json"))
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    let input = guitar();
    let mut worst_seen = f32::NEG_INFINITY;
    for preset in &store.presets {
        let mut state = base.clone();
        preset.rig.apply_to(&mut state);
        state.sample_rate = RATE;
        // A missing asset is skipped by both sides.
        for path in [
            &mut state.pre_model,
            &mut state.model,
            &mut state.cabinet_ir,
        ] {
            if path.as_ref().is_some_and(|p| !Path::new(p).exists()) {
                *path = None;
            }
        }
        let (classic, graph) = both(&state, &input);
        let (worst, rms) = compare(&classic, &graph);
        let level = (classic.iter().map(|x| x * x).sum::<f32>() / classic.len() as f32).sqrt();
        assert!(level > 1e-3, "{} renders silence", preset.name);
        println!(
            "{:20} level {:6.1} dBFS   worst {:7.1} dB   rms {:7.1} dB   (below the signal)",
            preset.name,
            20.0 * level.log10(),
            worst,
            rms
        );
        worst_seen = worst_seen.max(worst);
    }
    // Same shared code on both sides: only float rounding may differ.
    assert!(worst_seen < -120.0, "a preset differs: {worst_seen} dB");
}

#[test]
fn every_pedal_on_matches_without_captures() {
    // All pedals visible and on, no captures (they need local files).
    let state = EngineState {
        compressor_visible: true,
        compressor_enabled: true,
        octaver_visible: true,
        octaver_enabled: true,
        demud_visible: true,
        demud_enabled: true,
        dehiss_visible: true,
        dehiss_enabled: true,
        gate_visible: true,
        gate_enabled: true,
        harmonizer_visible: true,
        harmonizer_enabled: true,
        eq_visible: true,
        eq_enabled: true,
        eq_low_db: 3.0,
        chorus_visible: true,
        chorus_enabled: true,
        flanger_visible: true,
        flanger_enabled: true,
        tremolo_visible: true,
        tremolo_enabled: true,
        delay_visible: true,
        delay_enabled: true,
        reverb_visible: true,
        reverb_enabled: true,
        input_trim_db: -2.0,
        rig_level_db: -1.0,
        sample_rate: RATE,
        ..EngineState::default()
    };
    let input = guitar();
    let (classic, graph) = both(&state, &input[..RATE as usize * 3]);
    let (worst, rms) = compare(&classic, &graph);
    println!("every pedal: worst {worst:.1} dB, rms {rms:.1} dB");
    // Same shared code on both sides: only float rounding may differ.
    assert!(worst < -120.0, "worst {worst} dB");
}

#[test]
fn everyday_pedalboard_edits_update_live_without_a_rebuild() {
    use pedal_engine::{dsp::Passthrough, node_live::PatchRoute};
    use std::sync::atomic::AtomicBool;
    let (route, control) = PatchRoute::new(Passthrough, RATE, Arc::new(AtomicBool::new(false)));
    let mut route = route.without_dc_blocker();
    let mut state = EngineState {
        compressor_visible: true,
        compressor_enabled: true,
        reverb_visible: true,
        reverb_enabled: true,
        sample_rate: RATE,
        ..EngineState::default()
    };
    let controls = RigControls::from_state_at_rate(&state, RATE);
    let root = Path::new(pedalboard::ASSET_ROOT);
    let prepared = pedalboard::document(&state, RATE)
        .prepare_with_telemetry(root, &controls.effects)
        .unwrap();
    let revision = control.submit(Some(prepared)).unwrap().to_string();
    // Let the swap happen.
    let mut out = vec![[0.0; 2]; 4_096];
    route.process_stereo(&mut [0.0; 4_096], &mut out);
    assert_eq!(control.revision().as_deref(), Some(revision.as_str()));

    let live =
        |state: &EngineState| control.update(&revision, &pedalboard::document(state, RATE), root);
    state.reverb_mix = 0.6; // a knob
    live(&state).unwrap();
    state.compressor_enabled = false; // a footswitch
    live(&state).unwrap();
    state.input_trim_db = -3.0; // calibration
    live(&state).unwrap();
    state.reverb_enabled = false;
    state.compressor_threshold_db = -30.0;
    live(&state).unwrap();
    // Adding a pedal changes the graph: that one needs a new graph.
    state.chorus_visible = true;
    assert!(live(&state).is_err());
}

#[test]
#[ignore = "timing; uses your saved presets and captures"]
fn cpu_classic_vs_graph() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let base: EngineState = std::fs::read_to_string(root.join(".pedal-dev/engine-state.json"))
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    let guitar = guitar();
    let input: Vec<f32> = guitar
        .iter()
        .cycle()
        .take(RATE as usize * 20)
        .copied()
        .collect();
    let time = |mut p: Box<dyn MonoProcessor>| {
        let mut frames = vec![[0.0; 2]; 128];
        let start = std::time::Instant::now();
        for block in input.chunks(128) {
            let mut mono = block.to_vec();
            p.process_stereo(&mut mono, &mut frames[..block.len()]);
        }
        start.elapsed().as_secs_f64()
    };
    for preset in &store.presets {
        let mut state = base.clone();
        preset.rig.apply_to(&mut state);
        for path in [
            &mut state.pre_model,
            &mut state.model,
            &mut state.cabinet_ir,
        ] {
            if path.as_ref().is_some_and(|p| !Path::new(p).exists()) {
                *path = None;
            }
        }
        let cab = state.cabinet_ir.as_ref().and_then(|p| {
            CabinetImpulse::load_with_duration(
                Path::new(p),
                RATE,
                pedal_engine::quality::ir_seconds(state.quality_profile),
            )
            .ok()
        });
        let classic = build(
            load_nam(&state.pre_model, &state, true),
            load_nam(&state.model, &state, false),
            cab,
            RigControls::from_state_at_rate(&state, RATE),
            RATE,
            128,
            Arc::new(RealtimeTelemetry::default()),
        );
        let graph = pedalboard::rig(&state, RATE, Arc::new(RealtimeTelemetry::default())).unwrap();
        // Alternate, twice each, to even out warm-up and frequency scaling.
        let (mut c, mut g) = (0.0, 0.0);
        let (mut classic, mut graph): (Box<dyn MonoProcessor>, Box<dyn MonoProcessor>) =
            (Box::new(classic), Box::new(graph));
        for _ in 0..2 {
            c += time(std::mem::replace(
                &mut classic,
                Box::new(pedal_engine::dsp::Passthrough),
            ));
            g += time(std::mem::replace(
                &mut graph,
                Box::new(pedal_engine::dsp::Passthrough),
            ));
            break;
        }
        println!(
            "{:20} classic {:5.2} s   graph {:5.2} s   ({:+.1}%) for 20 s of audio",
            preset.name,
            c,
            g,
            (g / c - 1.0) * 100.0
        );
    }
}
