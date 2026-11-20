//! TEMPORARY feasibility pilot (database project). Delete after the pilot.
//! render MODEL IR TIGHT_HZ BASS MID TREBLE TRIM_DB START END INPUT OUTPUT
//! eq BASS MID TREBLE OUTPUT.raw   (impulse response of the post-amp tone stack, f32 LE)
use pedal_engine::{EngineState, preview, tone_eq::ToneEq};
use std::path::Path;

fn f(a: &str) -> f32 {
    a.parse().expect("number")
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    match a.get(1).map(String::as_str) {
        Some("eq") => {
            let mut eq = ToneEq::new(48_000, [f(&a[2]), f(&a[3]), f(&a[4])]);
            // Let the 10 ms coefficient smoothing settle before the impulse.
            for _ in 0..48_000 {
                eq.tick(0.0);
            }
            let bytes: Vec<u8> = (0..65_536)
                .map(|i| eq.tick(if i == 0 { 1.0 } else { 0.0 }))
                .flat_map(f32::to_le_bytes)
                .collect();
            std::fs::write(&a[5], bytes).expect("write");
        }
        Some("render") => {
            let mut s = EngineState::default();
            s.model = Some(a[2].clone());
            s.cabinet_enabled = true;
            s.cabinet_ir = Some(a[3].clone());
            s.amp_tight_hz = f(&a[4]);
            s.amp_bass_db = f(&a[5]);
            s.amp_mid_db = f(&a[6]);
            s.amp_treble_db = f(&a[7]);
            s.input_trim_db = f(&a[8]);
            // Fixed, low output level: keeps the -1 dBFS peak limiters idle so
            // everything after the amp stays linear.
            s.rig_level_db = -12.0;
            s.squelch_enabled = false;
            s.amp_normalize_enabled = false;
            preview::render_source(
                &s,
                Path::new(&a[12]),
                Some(Path::new(&a[11])),
                true,
                Some(f(&a[9])),
                Some(f(&a[10])),
            )
            .expect("render");
        }
        _ => eprintln!("usage: see the file header"),
    }
}
