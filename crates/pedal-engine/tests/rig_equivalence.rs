//! The NAM amp and cab IR as the pedalboard builds them (`rig::build`) and
//! as Patch Lab nodes, with the same settings, give the same audio.
use pedal_engine::{
    EngineState,
    audio_file::AudioFile,
    dsp::{MonoProcessor, Passthrough, RealtimeTelemetry},
    nam_oversampling::OversampledNam,
    node_document::RigDocument,
    rig::{RigControls, build},
};
use std::{f32::consts::TAU, sync::Arc};

const RATE: u32 = 48_000;

fn fixture() -> tempfile_dir::Dir {
    let dir = tempfile_dir::Dir::new();
    // A tiny NAM capture with loudness data, so level matching has work.
    std::fs::write(
        dir.path().join("amp.nam"),
        r#"{"version":"0.5.0","architecture":"Linear","sample_rate":48000,
            "metadata":{"loudness":-12.0},
            "config":{"receptive_field":3,"bias":false},"weights":[0.6,-0.2,0.1]}"#,
    )
    .unwrap();
    // A short decaying IR.
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: RATE,
        bits_per_sample: 32,
        sample_format: hound::SampleFormat::Float,
    };
    let mut w = hound::WavWriter::create(dir.path().join("cab.wav"), spec).unwrap();
    for i in 0..2400 {
        let t = i as f32 / RATE as f32;
        w.write_sample((-t * 900.0).exp() * (TAU * 2_000.0 * t).cos())
            .unwrap();
    }
    w.finalize().unwrap();
    dir
}

/// Minimal self-cleaning temp directory (no extra dev-dependency).
mod tempfile_dir {
    pub struct Dir(std::path::PathBuf);
    impl Dir {
        pub fn new() -> Self {
            let path = std::env::temp_dir().join(format!(
                "aero-rig-eq-{}-{:?}",
                std::process::id(),
                std::thread::current().id()
            ));
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
        pub fn path(&self) -> &std::path::Path {
            &self.0
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

fn input() -> Vec<f32> {
    (0..RATE as usize / 2)
        .map(|i| {
            let t = i as f32 / RATE as f32;
            0.3 * (-4.0 * t).exp() * (TAU * 110.0 * t).sin()
        })
        .collect()
}

#[test]
fn pedalboard_amp_and_cab_match_patch_lab_nodes() {
    let dir = fixture();
    let mut state = EngineState {
        squelch_enabled: false,
        amp_bass_db: 3.0,
        amp_mid_db: -4.0,
        amp_treble_db: 2.0,
        amp_volume_db: -3.0,
        amp_tight_hz: 120.0,
        amp_normalize_enabled: true,
        cabinet_enabled: true,
        cabinet_gain_db: -2.0,
        cabinet_low_cut_hz: 90.0,
        cabinet_high_cut_hz: 6_000.0,
        ..EngineState::default()
    };
    state.amp_eq.enabled = true;
    state.amp_eq.bands[2].gain_db = -5.0;
    state.amp_eq.bands[4].gain_db = 3.0;

    // Pedalboard: the live rig, as audio.rs builds it.
    let model = OversampledNam::load(
        &dir.path().join("amp.nam"),
        RATE as f64,
        128,
        nam_bridge::NamQuality::Full,
        false,
        1,
    )
    .unwrap();
    let cab = pedal_engine::cabinet::CabinetImpulse::load_with_duration(
        &dir.path().join("cab.wav"),
        RATE,
        0.5,
    )
    .unwrap();
    let mut rig = build(
        Passthrough,
        model,
        Some(cab),
        RigControls::from_state_at_rate(&state, RATE),
        RATE,
        128,
        Arc::new(RealtimeTelemetry::default()),
    );
    let source = input();
    // Live audio runs the rig's stereo path (mono guitar in, stereo out).
    let mut pedal = Vec::with_capacity(source.len());
    for block in source.chunks(128) {
        let mut mono = block.to_vec();
        let mut frames = vec![[0.0; 2]; block.len()];
        rig.process_stereo(&mut mono, &mut frames);
        pedal.extend(frames.iter().map(|f| f[0]));
    }

    // Patch Lab: Input -> NAM (as an amp) -> cab -> Output.
    let eq = serde_json::to_string(&state.amp_eq).unwrap();
    let document: RigDocument = serde_json::from_str(&format!(
        r#"{{"version":1,"sample_rate":{RATE},"graph":{{"version":1,"nodes":[
            {{"id":1,"inputs":[],"processor":{{"type":"input"}}}},
            {{"id":3,"inputs":[1],"processor":{{"type":"external"}}}},
            {{"id":4,"inputs":[3],"processor":{{"type":"external"}}}},
            {{"id":2,"inputs":[4],"processor":{{"type":"output"}}}}]}},
          "processors":{{
            "3":{{"type":"nam","path":"amp.nam","input":"left","normalize":true,"eq":{eq},
                  "amp":{{"bass_db":3.0,"mid_db":-4.0,"treble_db":2.0,"volume_db":-3.0,"tight_hz":120.0}}}},
            "4":{{"type":"cabinet","path":"cab.wav","duration_seconds":0.5,
                  "gain_db":-2.0,"low_cut_hz":90.0,"high_cut_hz":6000.0}}}}}}"#
    ))
    .unwrap();
    let audio = AudioFile {
        samples: source.clone(),
        channels: 1,
        sample_rate: RATE,
    };
    let patch: Vec<f32> = document
        .render(dir.path(), &audio, 0.0)
        .unwrap()
        .iter()
        .take(source.len())
        .map(|f| f[0])
        .collect();
    // The rig's final safety stage (DC blocker, limiter) wraps the whole
    // chain, not the amp; Phase 2 puts it around the graph's output too.
    let mut safety = pedal_engine::dsp::SafetyProcessor::new(
        Passthrough,
        Arc::new(RealtimeTelemetry::default()),
        RATE,
    );
    let mut safe = Vec::with_capacity(patch.len());
    for block in patch.chunks(128) {
        let mut mono = block.to_vec();
        let mut frames = vec![[0.0; 2]; block.len()];
        safety.process_stereo(&mut mono, &mut frames);
        safe.extend(frames.iter().map(|f| f[0]));
    }
    let patch = safe;

    let peak = pedal.iter().fold(0.0_f32, |m, x| m.max(x.abs()));
    assert!(peak > 1e-4, "the rig should make sound");
    let worst = pedal
        .iter()
        .zip(&patch)
        .fold(0.0_f32, |m, (a, b)| m.max((a - b).abs()));
    // Same processors on both sides; the rig's bypass and calibration
    // stages (×1.0 when idle) leave float-rounding differences only.
    // Measured: about -92 dB at worst. Anything near audible fails.
    assert!(
        worst < 1e-4 * peak,
        "worst difference {worst} (peak {peak})"
    );
}
