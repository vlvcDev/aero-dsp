//! Tone Match search on a tiny library: two amp captures, two cabs, a few
//! seconds of synthetic playing. The search must recover the capture and cab
//! that made the target. Skips when the local captures (data/models and
//! data/irs, not in git) are missing.
use pedal_engine::{
    EngineState,
    tone_match::{self, Library, Mode, SearchOptions, Snippet},
};
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};

fn data(path: &str) -> Option<String> {
    let p = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../data")
        .join(path);
    p.exists().then(|| p.to_string_lossy().into_owned())
}

/// Plucked notes (decaying harmonic tones), a new note every `spacing`
/// seconds, at a DI-like level.
fn plucks(seconds: f32, spacing: f32) -> Vec<f32> {
    let rate = tone_match::RATE as f32;
    let n = (seconds * rate) as usize;
    let mut out = vec![0.0f32; n];
    let freqs = [82.4f32, 110.0, 146.8, 196.0, 123.5, 164.8];
    let mut start = 0.0;
    let mut k = 0;
    while start < seconds - 0.2 {
        let f = freqs[k % freqs.len()];
        let s0 = (start * rate) as usize;
        for (j, o) in out[s0..].iter_mut().enumerate() {
            let t = j as f32 / rate;
            let mut v = 0.0;
            for h in 1..14 {
                v += (std::f32::consts::TAU * f * h as f32 * t).sin() / (h * h) as f32;
            }
            *o += 0.12 * v * (-t * 2.0).exp();
        }
        start += spacing;
        k += 1;
    }
    out
}

#[test]
fn a_tiny_library_search_recovers_the_capture_and_cab() {
    let (Some(high_gain), Some(clean), Some(cab_a), Some(cab_b)) = (
        data("models/ENGL-SAVAGE-RED-RHYTHM-2-383696.nam"),
        data("models/Fender-Pro-Reverb-1965---Clean-672913.nam"),
        data("irs/Mesa_OS_4x12_57_m160-81565.wav"),
        data("irs/Eden-4x10-e602-AH-241726.wav"),
    ) else {
        eprintln!("skipping: local captures not present");
        return;
    };
    let library = Library {
        captures: [&high_gain, &clean]
            .iter()
            .map(|p| Library::capture(p))
            .collect(),
        cabs: vec![cab_a.clone(), cab_b.clone()],
    };
    // Removing a capture works whatever the spelling of its path.
    let absolute = std::fs::canonicalize(&clean).unwrap();
    let fewer = library.without(&[absolute.to_str().unwrap()]);
    assert_eq!(fewer.captures.len(), 1);
    assert_eq!(fewer.captures[0].path, high_gain);
    let di = plucks(4.0, 0.5);
    let snippets = [Snippet::same(1.0, 2.5), Snippet::same(2.5, 4.0)];
    let base = EngineState::default();
    let truth = EngineState {
        model: Some(high_gain.clone()),
        cabinet_enabled: true,
        cabinet_ir: Some(cab_b.clone()),
        input_trim_db: 3.0,
        amp_bass_db: -2.0,
        amp_treble_db: 2.0,
        ..base.clone()
    };
    let options = SearchOptions {
        mode: Mode::Exact,
        threads: 8,
        keep: 2,
        drive_amps: 0,
        refine_first: 12,
        refine_evaluations: 36,
        results: 2,
        ..SearchOptions::default()
    };
    let audio = tone_match::render_snippets(&truth, &di, &snippets, options.preroll_seconds)
        .expect("render the target");
    // The target recording holds just the snippets, end to end.
    let target: Vec<f32> = audio.concat();
    let mut offset = 0.0;
    let paired: Vec<Snippet> = snippets
        .iter()
        .zip(&audio)
        .map(|(s, a)| {
            let length = a.len() as f32 / tone_match::RATE as f32;
            let range = (offset, offset + length);
            offset += length;
            Snippet {
                target: range,
                candidate: s.candidate,
            }
        })
        .collect();
    let stages = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&stages);
    let report = tone_match::search(
        &target,
        &di,
        &paired,
        &base,
        &library,
        &options,
        &move |p| seen.lock().unwrap().push(p.stage),
        &AtomicBool::new(false),
    )
    .expect("search");
    let best = &report.candidates[0];
    assert_eq!(best.capture, high_gain, "{}", best.summary);
    assert_eq!(
        best.cab.as_deref(),
        Some(cab_b.as_str()),
        "{}",
        best.summary
    );
    assert_eq!(report.candidates.len(), 2);
    assert_ne!(report.candidates[1].capture, best.capture);
    // Exact mode: the true rig scores 0, and the match comes close.
    assert!(
        best.score.total < 1.5,
        "{} ({})",
        best.score.total,
        best.summary
    );
    assert!(stages.lock().unwrap().contains(&tone_match::Stage::Choose));

    // Cancelling stops the search.
    let cancelled = tone_match::search(
        &target,
        &di,
        &paired,
        &base,
        &library,
        &options,
        &|_| {},
        &AtomicBool::new(true),
    );
    assert_eq!(cancelled.err().as_deref(), Some("cancelled"));
}
