//! TEMPORARY feasibility check (database project): how much faster is a
//! what-if answered from a materialized intermediate signal than by
//! re-rendering the whole rig? Delete after the check.
//!
//! whatif_bench ENGINE_STATE.json INPUT.wav START END OUT_DIR
use nam_bridge::{ModelMetadata, alignment::AlignmentEstimate};
use pedal_engine::{
    EngineState,
    audio_file::{AudioFile, write_float_wav},
    cabinet::CabinetImpulse,
    dsp::{AmpProcessor, MonoProcessor, RealtimeTelemetry},
    quality, rig,
};
use std::{cell::RefCell, path::Path, rc::Rc, sync::Arc, time::Instant};

const RATE: u32 = 48_000;
const BLOCK: usize = 64;

/// Runs a real capture and records its raw output: the materialized view.
struct Recorder {
    inner: AmpProcessor,
    log: Rc<RefCell<Vec<f32>>>,
}
impl MonoProcessor for Recorder {
    fn dry_wet_alignment(&self) -> Option<AlignmentEstimate> {
        self.inner.dry_wet_alignment()
    }
    fn model_metadata(&self) -> Option<ModelMetadata> {
        self.inner.model_metadata()
    }
    fn discontinuity(&mut self) {
        self.inner.discontinuity();
    }
    fn process(&mut self, samples: &mut [f32]) {
        self.inner.process(samples);
        self.log.borrow_mut().extend_from_slice(samples);
    }
}

/// Stands in for a capture by replaying its recorded output.
struct Replay {
    data: Rc<Vec<f32>>,
    pos: usize,
    meta: Option<ModelMetadata>,
    align: Option<AlignmentEstimate>,
}
impl MonoProcessor for Replay {
    fn dry_wet_alignment(&self) -> Option<AlignmentEstimate> {
        self.align
    }
    fn model_metadata(&self) -> Option<ModelMetadata> {
        self.meta
    }
    fn process(&mut self, samples: &mut [f32]) {
        let n = samples.len();
        samples.copy_from_slice(&self.data[self.pos..self.pos + n]);
        self.pos += n;
    }
}

fn load(state: &EngineState, path: &str, pre: bool) -> AmpProcessor {
    AmpProcessor::Nam(
        quality::load_nam(
            path,
            f64::from(RATE),
            BLOCK,
            quality::render_nam_size(state),
            pre,
            quality::render_nam_oversampling(state),
        )
        .expect("model"),
    )
}

fn cabinet(state: &EngineState) -> Option<CabinetImpulse> {
    let profile = if state.render_quality_profile == 3 {
        state.quality_profile
    } else {
        state.render_quality_profile
    };
    state.cabinet_ir.as_deref().map(|p| {
        CabinetImpulse::load_with_duration(Path::new(p), RATE, quality::ir_seconds(profile))
            .expect("ir")
    })
}

/// Processing time only (models and IRs are loaded beforehand in every path).
fn render(
    state: &EngineState,
    pre: impl MonoProcessor,
    amp: impl MonoProcessor,
    input: &[f32],
) -> (Vec<[f32; 2]>, f64) {
    let cab = cabinet(state);
    let mut chain = rig::build(
        pre,
        amp,
        cab,
        rig::RigControls::from_state_at_rate(state, RATE),
        RATE,
        BLOCK,
        Arc::new(RealtimeTelemetry::default()),
    );
    let mut samples = input.to_vec();
    let mut out = vec![[0.0f32; 2]; samples.len()];
    let t = Instant::now();
    for (block, o) in samples.chunks_mut(BLOCK).zip(out.chunks_mut(BLOCK)) {
        chain.process_stereo(block, o);
    }
    (out, t.elapsed().as_secs_f64() * 1000.0)
}

fn max_diff_db(a: &[[f32; 2]], b: &[[f32; 2]]) -> f64 {
    let peak = a.iter().flatten().fold(0.0f32, |m, x| m.max(x.abs())) as f64;
    let diff = a
        .iter()
        .flatten()
        .zip(b.iter().flatten())
        .fold(0.0f32, |m, (x, y)| m.max((x - y).abs())) as f64;
    if diff == 0.0 {
        f64::NEG_INFINITY
    } else {
        20.0 * (diff / peak).log10()
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let base: EngineState =
        serde_json::from_str(&std::fs::read_to_string(&a[1]).expect("state")).expect("json");
    let audio = AudioFile::load(Path::new(&a[2])).expect("input");
    assert_eq!(audio.sample_rate, RATE);
    let mono = audio.mono();
    let (s, e) = (a[3].parse::<f32>().unwrap(), a[4].parse::<f32>().unwrap());
    let input = &mono[(s * RATE as f32) as usize..(e * RATE as f32) as usize];
    let out_dir = Path::new(&a[5]);
    let pre_path = base.pre_model.clone().expect("rig has a pedal capture");
    let amp_path = base.model.clone().expect("rig has an amp capture");

    // Base render: run both captures for real and materialize their outputs.
    let pre_log = Rc::new(RefCell::new(Vec::new()));
    let amp_log = Rc::new(RefCell::new(Vec::new()));
    let pre_cap = load(&base, &pre_path, true);
    let amp_cap = load(&base, &amp_path, false);
    let (pre_meta, pre_align) = (pre_cap.model_metadata(), pre_cap.dry_wet_alignment());
    let (amp_meta, amp_align) = (amp_cap.model_metadata(), amp_cap.dry_wet_alignment());
    let (base_out, base_ms) = render(
        &base,
        Recorder {
            inner: pre_cap,
            log: Rc::clone(&pre_log),
        },
        Recorder {
            inner: amp_cap,
            log: Rc::clone(&amp_log),
        },
        input,
    );
    let pre_view = Rc::new(pre_log.take());
    let amp_view = Rc::new(amp_log.take());
    write_float_wav(
        &out_dir.join("base.wav"),
        2,
        RATE,
        base_out.iter().flatten().copied(),
    )
    .unwrap();
    println!(
        "base render {:.0} ms for {:.1} s of audio; views: pedal output {} samples, amp output {} samples ({:.1} MB)",
        base_ms,
        input.len() as f32 / RATE as f32,
        pre_view.len(),
        amp_view.len(),
        (pre_view.len() + amp_view.len()) as f64 * 4.0 / 1e6
    );

    let replay = |data: &Rc<Vec<f32>>, meta, align| Replay {
        data: Rc::clone(data),
        pos: 0,
        meta,
        align,
    };
    // (name, settings change, which views stay valid)
    type Edit = fn(&mut EngineState);
    let whatifs: [(&str, Edit, &str); 7] = [
        ("TREBLE +3 dB", |s| s.amp_treble_db += 3.0, "amp"),
        ("MID -3 dB", |s| s.amp_mid_db -= 3.0, "amp"),
        ("BASS +3 dB", |s| s.amp_bass_db += 3.0, "amp"),
        (
            "cab HIGH CUT 8 kHz",
            |s| s.cabinet_high_cut_hz = 8_000.0,
            "amp",
        ),
        (
            "cab IR swap",
            |s| {
                s.cabinet_ir = Some(
                    "/home/vlvcdev/Documents/aero-dsp/data/irs/Mesa_OS_4x12_57_m160-81565.wav"
                        .into(),
                )
            },
            "amp",
        ),
        ("TIGHT 190 -> 140 Hz", |s| s.amp_tight_hz = 140.0, "pedal"),
        ("pedal DRIVE +6 dB", |s| s.pedal_drive_db += 6.0, "none"),
    ];
    println!(
        "\n{:<22} {:>9} {:>11} {:>8}  {:<26} {}",
        "what-if", "full ms", "incr. ms", "speedup", "plan", "max diff vs full"
    );
    for (name, edit, valid) in whatifs {
        let mut st = base.clone();
        edit(&mut st);
        let (full, full_ms) = render(
            &st,
            load(&st, &pre_path, true),
            load(&st, &amp_path, false),
            input,
        );
        let ((incr, incr_ms), plan) = match valid {
            "amp" => (
                render(
                    &st,
                    replay(&pre_view, pre_meta, pre_align),
                    replay(&amp_view, amp_meta, amp_align),
                    input,
                ),
                "reuse amp view; rerun after",
            ),
            "pedal" => (
                render(
                    &st,
                    replay(&pre_view, pre_meta, pre_align),
                    load(&st, &amp_path, false),
                    input,
                ),
                "reuse pedal view; rerun amp",
            ),
            _ => ((full.clone(), full_ms), "no valid view: full render"),
        };
        let d = max_diff_db(&full, &incr);
        println!(
            "{:<22} {:>9.0} {:>11.0} {:>7.1}x  {:<26} {}",
            name,
            full_ms,
            incr_ms,
            full_ms / incr_ms,
            plan,
            if d.is_infinite() {
                "identical".to_string()
            } else {
                format!("{d:.0} dB")
            }
        );
        let file = name.replace([' ', '>', '/'], "_");
        write_float_wav(
            &out_dir.join(format!("full_{file}.wav")),
            2,
            RATE,
            full.iter().flatten().copied(),
        )
        .unwrap();
    }
}
