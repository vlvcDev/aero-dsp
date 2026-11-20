//! Tone Lab attribute validation: renders knob sweeps whose perceptual
//! direction is known by design, through several rigs and takes, and writes
//! every render's attributes and power spectrum as JSON lines for analysis
//! (tools/tonelab_validation.py).
//!
//! tonelab_validate OUT.jsonl SAVED_STATE.json TAKE.wav [TAKE.wav ...]
use pedal_engine::{
    EngineState,
    audio_file::{AudioFile, resample},
    tone_lab,
};
use serde_json::{Map, Value, json};
use std::io::Write;
use std::path::Path;

fn data(path: &str) -> String {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../data")
        .join(path)
        .to_string_lossy()
        .into_owned()
}

/// (sweep name, setting, values, settings applied to the whole sweep)
type Sweep = (&'static str, &'static str, Vec<f32>, Map<String, Value>);

fn sweeps(base: &EngineState) -> Vec<Sweep> {
    let mut demud = Map::new();
    demud.insert("demud_enabled".into(), json!(true));
    demud.insert("demud_frequency_hz".into(), json!(250.0));
    let cab = base.cabinet_ir.is_some();
    let mut out = vec![
        (
            "mid",
            "amp_mid_db",
            vec![-9.0, -6.0, -3.0, 0.0, 3.0, 6.0, 9.0],
            Map::new(),
        ),
        (
            "treble",
            "amp_treble_db",
            vec![-9.0, -6.0, -3.0, 0.0, 3.0, 6.0, 9.0],
            Map::new(),
        ),
        (
            "bass",
            "amp_bass_db",
            vec![-9.0, -6.0, -3.0, 0.0, 3.0, 6.0, 9.0],
            Map::new(),
        ),
        // Lower threshold = more DE-MUD cut.
        (
            "demud_threshold",
            "demud_threshold_db",
            vec![6.0, 2.0, -2.0, -6.0, -10.0],
            demud,
        ),
        // Level only: every attribute should stay put.
        (
            "volume",
            "amp_volume_db",
            vec![-6.0, -3.0, 0.0, 3.0, 6.0],
            Map::new(),
        ),
        (
            "tight",
            "amp_tight_hz",
            vec![0.0, 80.0, 140.0, 200.0, 260.0],
            Map::new(),
        ),
        // Amp EQ bells after the amp: 650 Hz (the middle) and 3.5 kHz (bite).
        (
            "eq_650",
            "amp_eq_band_2_gain_db",
            vec![-6.0, -3.0, 0.0, 3.0, 6.0],
            Map::new(),
        ),
        (
            "eq_3500",
            "amp_eq_band_4_gain_db",
            vec![-6.0, -3.0, 0.0, 3.0, 6.0],
            Map::new(),
        ),
    ];
    if cab {
        // 0 = off (no cut); then progressively lower cut-offs.
        out.push((
            "high_cut",
            "cabinet_high_cut_hz",
            vec![0.0, 12_000.0, 9_000.0, 7_000.0, 5_500.0, 4_500.0],
            Map::new(),
        ));
    }
    out
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let mut out = std::io::BufWriter::new(std::fs::File::create(&a[1]).expect("out"));
    let saved: EngineState =
        serde_json::from_str(&std::fs::read_to_string(&a[2]).expect("state")).expect("json");
    let ir = data("irs/Mesa_OS_4x12_57_m160-81565.wav");
    let plain = |model: &str| {
        let mut state = EngineState {
            model: Some(data(&format!("models/{model}.nam"))),
            cabinet_enabled: true,
            cabinet_ir: Some(ir.clone()),
            ..EngineState::default()
        };
        state.amp_eq = Default::default();
        state
    };
    // The saved rig (with its own effects) plus four plain amp captures.
    let mut gorppen = saved.clone();
    gorppen.cabinet_folder = None;
    // The sweeps set amp EQ bands 2 and 4 by index: keep them at 650 Hz and
    // 3.5 kHz bells, as on a default EQ.
    let default_eq = pedal_engine::nam_eq::NamEqSettings::default();
    for i in [2, 4] {
        gorppen.amp_eq.bands[i] = default_eq.bands[i];
    }
    gorppen.amp_eq.enabled = true;
    gorppen.amp_eq.pre = false;
    let rigs: Vec<(&str, EngineState)> = vec![
        ("saved rig", gorppen),
        (
            "Peavey 6505 crunch",
            plain("PEAVEY-6505-II-120W-CH-Crunch-387410"),
        ),
        ("ENGL E530", plain("ENGL-E530-NECROPHAGIST-EQ-802494")),
        (
            "Mesa Rectifier",
            plain("3.-MESA-DUAL-RECTIFIER-2025-RHYTHM-3-382709"),
        ),
        (
            "Randall Satan",
            plain("Randall-Satan-120-Duality-Blue-761236"),
        ),
    ];
    for take_path in &a[3..] {
        let audio = AudioFile::load(Path::new(take_path)).expect("take");
        let take = resample(&audio.mono(), 1, audio.sample_rate, tone_lab::RATE).expect("resample");
        for (rig_name, rig) in &rigs {
            let lab = tone_lab::ToneLab::open(rig, &take).expect("open");
            for (sweep, key, values, extra) in sweeps(rig) {
                let states: Vec<EngineState> = values
                    .iter()
                    .map(|v| {
                        let mut m = extra.clone();
                        m.insert(key.into(), json!(v));
                        tone_lab::apply(rig, &m).expect("apply")
                    })
                    .collect();
                let spectra: Vec<(f32, tone_lab::Attributes, Vec<f64>)> = std::thread::scope(|s| {
                    let handles: Vec<_> = states
                        .iter()
                        .zip(&values)
                        .map(|(state, v)| {
                            let lab = &lab;
                            s.spawn(move || {
                                let e = lab.evaluate(state).expect("evaluate");
                                let mono: Vec<f32> =
                                    e.output.iter().map(|[l, r]| 0.5 * (l + r)).collect();
                                (*v, e.attributes, tone_lab::power_spectrum(&mono))
                            })
                        })
                        .collect();
                    handles
                        .into_iter()
                        .map(|h| h.join().expect("thread"))
                        .collect()
                });
                for (value, attributes, power) in spectra {
                    let line = json!({
                        "take": Path::new(take_path).file_name().unwrap().to_string_lossy(),
                        "rig": rig_name, "sweep": sweep, "value": value,
                        "attributes": attributes,
                        "power": power.iter().map(|p| *p as f32).collect::<Vec<f32>>(),
                    });
                    writeln!(out, "{line}").expect("write");
                }
            }
            eprintln!(
                "{} / {rig_name}: done",
                Path::new(take_path).file_name().unwrap().to_string_lossy()
            );
        }
    }
}
