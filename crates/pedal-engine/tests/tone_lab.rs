//! Tone Lab against real captures: every what-if answered from a stored view
//! must equal a full render bit for bit. Skips when the local model library
//! (data/models, not in git) or the test audio is missing.
use pedal_engine::{EngineState, audio_file::AudioFile, tone_lab};
use std::path::PathBuf;

fn data(path: &str) -> Option<String> {
    let p = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../data")
        .join(path);
    p.exists().then(|| p.to_string_lossy().into_owned())
}

#[test]
fn stored_views_answer_what_ifs_exactly_on_a_real_rig() {
    let (Some(pedal), Some(amp), Some(ir), Some(ir2), Some(take)) = (
        data("models/IBANEZ-TUBESCREAMER-808-BOOST-773720.nam"),
        data("models/ENGL-SAVAGE-RED-RHYTHM-2-383696.nam"),
        data("irs/Modern-HIGH-GAIN---Mix-Ready-174178.wav"),
        data("irs/Mesa_OS_4x12_57_m160-81565.wav"),
        data("test-audio/guitarjam-184.wav"),
    ) else {
        eprintln!("skipping: local captures or test audio not present");
        return;
    };
    let audio = AudioFile::load(std::path::Path::new(&take)).unwrap();
    let mono =
        pedal_engine::audio_file::resample(&audio.mono(), 1, audio.sample_rate, tone_lab::RATE)
            .unwrap();
    let clip: Vec<f32> = mono
        .into_iter()
        .take(tone_lab::RATE as usize * 3 / 2)
        .collect();
    let base = EngineState {
        pre_model: Some(pedal),
        model: Some(amp.clone()),
        cabinet_enabled: true,
        cabinet_ir: Some(ir),
        cabinet_low_cut_hz: 90.0,
        amp_tight_hz: 190.0,
        pedal_drive_db: -9.0,
        pedal_mix: 0.2,
        compressor_enabled: true,
        gate_enabled: true,
        demud_enabled: true,
        dehiss_enabled: true,
        reverb_enabled: true,
        ..EngineState::default()
    };
    let lab = tone_lab::ToneLab::open(&base, &clip).unwrap();
    type Edit = Box<dyn Fn(&mut EngineState)>;
    let cases: Vec<(&str, Edit, tone_lab::Plan)> = vec![
        (
            "treble",
            Box::new(|s| s.amp_treble_db = 4.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "mid",
            Box::new(|s| s.amp_mid_db = -5.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "bass",
            Box::new(|s| s.amp_bass_db = 3.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "volume",
            Box::new(|s| s.amp_volume_db = -3.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "cab ir",
            Box::new(move |s| s.cabinet_ir = Some(ir2.clone())),
            tone_lab::Plan::AmpView,
        ),
        (
            "cab cuts",
            Box::new(|s| {
                s.cabinet_low_cut_hz = 120.0;
                s.cabinet_high_cut_hz = 7_000.0;
            }),
            tone_lab::Plan::AmpView,
        ),
        (
            "cab gain",
            Box::new(|s| s.cabinet_gain_db = -4.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "de-mud",
            Box::new(|s| {
                s.demud_frequency_hz = 250.0;
                s.demud_threshold_db = -4.0;
            }),
            tone_lab::Plan::AmpView,
        ),
        (
            "dehiss",
            Box::new(|s| s.dehiss_threshold_db = -60.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "gate",
            Box::new(|s| s.gate_threshold_db = -55.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "eq pedal",
            Box::new(|s| {
                s.eq_enabled = true;
                s.eq_mid_db = 4.0;
            }),
            tone_lab::Plan::AmpView,
        ),
        (
            "reverb",
            Box::new(|s| s.reverb_mix = 0.5),
            tone_lab::Plan::AmpView,
        ),
        (
            "delay",
            Box::new(|s| {
                s.delay_enabled = true;
                s.delay_duck = 0.5;
            }),
            tone_lab::Plan::AmpView,
        ),
        (
            "rig level",
            Box::new(|s| s.rig_level_db = -6.0),
            tone_lab::Plan::AmpView,
        ),
        (
            "amp EQ after the amp",
            Box::new(|s| {
                s.amp_eq.pre = false;
                s.amp_eq.enabled = true;
                s.amp_eq.bands[2].gain_db = 4.5;
                s.amp_eq.bands[4].gain_db = -3.0;
            }),
            tone_lab::Plan::AmpView,
        ),
        (
            "amp EQ before the amp",
            Box::new(|s| {
                s.amp_eq.pre = true;
                s.amp_eq.bands[2].gain_db = 4.5;
            }),
            tone_lab::Plan::PedalView,
        ),
        (
            "tight",
            Box::new(|s| s.amp_tight_hz = 120.0),
            tone_lab::Plan::PedalView,
        ),
        (
            "pedal mix",
            Box::new(|s| s.pedal_mix = 0.6),
            tone_lab::Plan::PedalView,
        ),
        (
            "pedal level",
            Box::new(|s| s.pedal_level_db = 3.0),
            tone_lab::Plan::PedalView,
        ),
        (
            "amp normalize",
            Box::new(|s| s.amp_normalize_enabled = !s.amp_normalize_enabled),
            tone_lab::Plan::PedalView,
        ),
    ];
    for (name, edit, expected) in cases {
        let mut next = base.clone();
        edit(&mut next);
        let view = lab.evaluate(&next).unwrap();
        assert_eq!(view.plan, expected, "{name}");
        let full = lab.evaluate_with(&next, tone_lab::Plan::Full).unwrap();
        assert!(
            view.output == full.output,
            "{name}: stored-view answer differs from a full render"
        );
        assert!(
            view.milliseconds < full.milliseconds,
            "{name}: the view plan should be faster"
        );
    }

    // A batch mixing capture inputs (compressor, boost, TIGHT) with settings
    // after the amp must match evaluating each what-if on its own.
    let mixed: Vec<EngineState> = vec![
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
            pre_bypassed: true,
            reverb_enabled: false,
            ..base.clone()
        },
        EngineState {
            amp_tight_hz: 0.0,
            amp_mid_db: -4.0,
            ..base.clone()
        },
        EngineState {
            amp_treble_db: 2.0,
            ..base.clone()
        },
    ];
    for (state, batched) in mixed.iter().zip(lab.evaluate_many(&mixed)) {
        let one = lab.evaluate(state).unwrap();
        assert_eq!(batched.unwrap(), (one.plan, one.attributes));
    }
}
