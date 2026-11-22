//! Tone Match, milestone 1: does the match score rank the true rig first?
//!
//! For each Riff Vault clean take, two true rigs (one of your presets and a
//! random rig) render the take's DI into a **target**. Near-miss rigs (one
//! thing changed) render the same DI, and each is scored against the target
//! with `tone_match::score`, as is the true rig:
//! - **Exact:** candidates from the same DI (the true rig scores 0).
//! - **Replayed:** candidates from a perturbed DI that mimics a second
//!   performance (±2 dB gain, 10–40 ms later, each snippet's window ±150 ms).
//!
//! Prints win rates (true rig better than the near miss) per class and per
//! feature, and writes `summary.json` and `records.jsonl` to the output dir.
//!
//! cargo run --release --example tonematch_eval -- [--quick] [--takes N] [--out DIR]
mod tonematch_common;

use pedal_engine::{
    EngineState,
    tone_match::{self, Features, Mode, PART_NAMES},
};
use serde_json::json;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use tonematch_common::*;

struct Unit {
    take: String,
    rig_kind: &'static str,
    rig_name: String,
    truth: EngineState,
    near: Vec<NearMiss>,
    di: Arc<Vec<f32>>,
    replayed_di: Arc<Vec<f32>>,
    snippets: Vec<(f32, f32)>,
    replayed_windows: Vec<(f32, f32)>,
    perturbation: Perturbation,
    /// The true rig's render of the snippets (rendered first, in parallel).
    target_audio: Vec<Vec<f32>>,
    /// Its features while the unit's jobs run.
    target: Mutex<Option<Arc<Vec<Features>>>>,
    remaining: AtomicUsize,
}

#[derive(Clone)]
struct Outcome {
    unit: usize,
    /// None = the true rig.
    near: Option<usize>,
    mode: Mode,
    total: f64,
    parts: [f64; 7],
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let quick = args.iter().any(|a| a == "--quick");
    // Per-snippet features of each replayed true rig, for diagnosis.
    let detail = args.iter().any(|a| a == "--detail");
    let value = |flag: &str| {
        args.iter()
            .position(|a| a == flag)
            .and_then(|i| args.get(i + 1).cloned())
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let out_dir = PathBuf::from(value("--out").unwrap_or_else(|| {
        "/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch".into()
    }));
    std::fs::create_dir_all(&out_dir).expect("output dir");
    let started = Instant::now();

    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let base: EngineState = base_state(&root);
    let lib = library(&root);
    println!(
        "library: {} amps, {} drives, {} cabs; {} presets",
        lib.amps.len(),
        lib.drives.len(),
        lib.irs.len(),
        store.presets.len()
    );

    let limit = value("--takes")
        .and_then(|v| v.parse().ok())
        .unwrap_or(if quick { 8 } else { usize::MAX });
    let takes = takes(&root, limit);

    // Phase 1: takes, snippets, rigs, near misses.
    let mut failed = Vec::new();
    let mut units: Vec<Unit> = Vec::new();
    for (t, path) in takes.iter().enumerate() {
        let name = path
            .file_name()
            .unwrap()
            .to_string_lossy()
            .replace("-clean.wav", "");
        let di = match load_take(path) {
            Ok(di) => Arc::new(di),
            Err(e) => {
                failed.push(format!("{name}: {e}"));
                continue;
            }
        };
        let snippets = choose_snippets(&di);
        if snippets.is_empty() {
            failed.push(format!("{name}: no playing found"));
            continue;
        }
        for rig in true_rigs(t, &base, &store, &lib, &di, &snippets) {
            let TrueRig {
                kind,
                name: rig_name,
                truth,
                near,
                perturbation,
                replayed_di,
                replayed_windows,
            } = rig;
            let jobs = 2 * (near.len() + 1);
            units.push(Unit {
                take: name.clone(),
                rig_kind: kind,
                rig_name,
                truth,
                near,
                di: Arc::clone(&di),
                replayed_di: Arc::new(replayed_di),
                snippets: snippets.clone(),
                replayed_windows,
                perturbation,
                target_audio: Vec::new(),
                target: Mutex::new(None),
                remaining: AtomicUsize::new(jobs),
            });
        }
    }
    for f in &failed {
        println!("skipped {f}");
    }

    // Phase 2: one job per (unit, candidate, mode), unit by unit, so only a
    // few targets are held at once.
    let mut jobs: Vec<(usize, Option<usize>, Mode)> = Vec::new();
    for (u, unit) in units.iter().enumerate() {
        for near in std::iter::once(None).chain((0..unit.near.len()).map(Some)) {
            for mode in [Mode::Exact, Mode::Replayed] {
                jobs.push((u, near, mode));
            }
        }
    }
    println!(
        "{} takes, {} true rigs, {} renders",
        takes.len() - failed.len(),
        units.len(),
        jobs.len() + units.len()
    );
    let renders = AtomicUsize::new(0);
    let done = AtomicUsize::new(0);
    let render_started = Instant::now();
    let targets = parallel(units.len(), |u| {
        renders.fetch_add(1, Ordering::Relaxed);
        render(&units[u].truth, &units[u].di, &units[u].snippets)
    });
    for (unit, target) in units.iter_mut().zip(targets) {
        match target {
            Ok(audio) => unit.target_audio = audio,
            Err(e) => eprintln!("{} {}: target failed: {e}", unit.take, unit.rig_name),
        }
    }
    eprintln!(
        "  targets rendered in {:.1} s",
        render_started.elapsed().as_secs_f64()
    );
    let outcomes: Vec<Option<Outcome>> = parallel(jobs.len(), |j| {
        let (u, near, mode) = jobs[j];
        let unit = &units[u];
        let target = {
            let mut slot = unit.target.lock().expect("target");
            if unit.target_audio.is_empty() {
                return None;
            }
            if slot.is_none() {
                *slot = Some(Arc::new(
                    unit.target_audio
                        .iter()
                        .map(|a| Features::analyze(a))
                        .collect(),
                ));
            }
            Arc::clone(slot.as_ref().unwrap())
        };
        let state = near.map_or(&unit.truth, |n| &unit.near[n].2);
        let (di, windows) = match mode {
            Mode::Exact => (&unit.di, &unit.snippets),
            Mode::Replayed => (&unit.replayed_di, &unit.replayed_windows),
        };
        let result = render(state, di, windows);
        renders.fetch_add(1, Ordering::Relaxed);
        let outcome = result.ok().map(|audio| {
            let candidate: Vec<Features> = audio.iter().map(|a| Features::analyze(a)).collect();
            let s = tone_match::score_features(target.iter().zip(&candidate), mode);
            if detail && near.is_none() && mode == Mode::Replayed {
                let mut text = format!("{} / {}\n", unit.take, unit.rig_name);
                for ((t, c), p) in target.iter().zip(&candidate).zip(&s.per_snippet) {
                    text.push_str(&format!(
                        "  parts {:?}\n   target {:?} tail {:?}\n   replay {:?} tail {:?}\n",
                        p.parts.to_array().map(|v| (v * 100.0).round() / 100.0),
                        t.dynamics,
                        t.tail.as_ref().map(|t| (t.offset_seconds, t.echo)),
                        c.dynamics,
                        c.tail.as_ref().map(|t| (t.offset_seconds, t.echo)),
                    ));
                }
                eprint!("{text}");
            }
            Outcome {
                unit: u,
                near,
                mode,
                total: s.total,
                parts: s.parts.to_array(),
            }
        });
        if unit.remaining.fetch_sub(1, Ordering::AcqRel) == 1 {
            *unit.target.lock().expect("target") = None;
        }
        let d = done.fetch_add(1, Ordering::Relaxed) + 1;
        if d.is_multiple_of(200) {
            eprintln!(
                "  {d}/{} jobs, {:.1} renders/s",
                jobs.len(),
                renders.load(Ordering::Relaxed) as f64 / render_started.elapsed().as_secs_f64()
            );
        }
        outcome
    });
    let render_seconds = render_started.elapsed().as_secs_f64();
    let total_renders = renders.load(Ordering::Relaxed);

    // Pair each near miss with the true rig of its unit and mode.
    let mut truth: BTreeMap<(usize, &str), Outcome> = BTreeMap::new();
    let mode_name = |m: Mode| match m {
        Mode::Exact => "exact",
        Mode::Replayed => "replayed",
    };
    for o in outcomes.iter().flatten() {
        if o.near.is_none() {
            truth.insert((o.unit, mode_name(o.mode)), o.clone());
        }
    }
    let mut records = String::new();
    // (class, mode) -> [n, wins, ties, per-feature wins x7, per-feature ties x7, margins]
    #[derive(Default)]
    struct Tally {
        n: usize,
        wins: usize,
        ties: usize,
        feature_wins: [usize; 7],
        feature_ties: [usize; 7],
        margins: Vec<f64>,
    }
    let mut tallies: BTreeMap<(String, &str), Tally> = BTreeMap::new();
    let mut exact_true_max = 0.0f64;
    // A near miss that renders exactly like the truth from the same DI (a
    // change with no effect, such as a compressor that never engages, or a
    // cab change on a rig with the cab off) is not a near miss: left out.
    let no_ops: std::collections::BTreeSet<(usize, usize)> = outcomes
        .iter()
        .flatten()
        .filter(|o| o.mode == Mode::Exact && o.parts.iter().all(|p| *p == 0.0))
        .filter_map(|o| Some((o.unit, o.near?)))
        .collect();
    let mut no_op_labels: Vec<String> = no_ops
        .iter()
        .map(|(u, n)| {
            format!(
                "{} / {}: {}",
                units[*u].take, units[*u].rig_name, units[*u].near[*n].1
            )
        })
        .collect();
    no_op_labels.sort();
    for o in outcomes.iter().flatten() {
        if o.near.is_some_and(|n| no_ops.contains(&(o.unit, n))) {
            continue;
        }
        let Some(n) = o.near else {
            if o.mode == Mode::Exact {
                exact_true_max = exact_true_max.max(o.total);
            }
            continue;
        };
        let mode = mode_name(o.mode);
        let Some(t) = truth.get(&(o.unit, mode)) else {
            continue;
        };
        let unit = &units[o.unit];
        let (class, label, _) = &unit.near[n];
        // A trim near miss whose net input level is closer to the target's
        // than the replayed truth's (the replay's gain moved the other way).
        let mut class = class.to_string();
        if mode == "replayed" && class.starts_with("trim") {
            let delta: f32 = label.trim_start_matches("trim ").parse().unwrap_or(0.0);
            let g = unit.perturbation.gain_db;
            if (g + delta).abs() < g.abs() {
                class.push_str("_closer");
            }
        }
        records.push_str(
            &json!({
                "take": unit.take, "rig_kind": unit.rig_kind, "rig": unit.rig_name,
                "class": class, "label": label, "mode": mode,
                "gain_db": unit.perturbation.gain_db,
                "true_total": t.total, "true_parts": t.parts,
                "near_total": o.total, "near_parts": o.parts,
            })
            .to_string(),
        );
        records.push('\n');
        for key in [class.clone(), "ALL".to_string()] {
            let tally = tallies.entry((key, mode)).or_default();
            tally.n += 1;
            if o.total > t.total {
                tally.wins += 1;
            } else if o.total == t.total {
                tally.ties += 1;
            }
            for f in 0..7 {
                if o.parts[f] > t.parts[f] {
                    tally.feature_wins[f] += 1;
                } else if o.parts[f] == t.parts[f] {
                    tally.feature_ties[f] += 1;
                }
            }
            tally.margins.push(o.total - t.total);
        }
    }

    let pct = |a: usize, n: usize| 100.0 * a as f64 / n.max(1) as f64;
    let median = |v: &[f64]| {
        let mut v = v.to_vec();
        v.sort_by(f64::total_cmp);
        v.get(v.len() / 2).copied().unwrap_or(0.0)
    };
    let mut summary = Vec::new();
    for mode in ["exact", "replayed"] {
        println!(
            "\n== {mode}: win rate of the true rig; each feature alone (over the pairs it separates) =="
        );
        print!(
            "{:22} {:>5} {:>7} {:>6} {:>8}",
            "class", "n", "win%", "tie%", "margin"
        );
        for name in PART_NAMES {
            print!(" {:>9}", &name[..name.len().min(9)]);
        }
        println!();
        for ((class, m), t) in &tallies {
            if *m != mode {
                continue;
            }
            print!(
                "{:22} {:>5} {:>7.1} {:>6.1} {:>8.3}",
                class,
                t.n,
                pct(t.wins, t.n),
                pct(t.ties, t.n),
                median(&t.margins)
            );
            // Each feature alone, over the pairs it tells apart (the tail
            // only exists where the target has a clean stop).
            for f in 0..7 {
                print!(" {:>9.1}", pct(t.feature_wins[f], t.n - t.feature_ties[f]));
            }
            println!();
            summary.push(json!({
                "mode": mode, "class": class, "n": t.n,
                "win_rate": pct(t.wins, t.n), "tie_rate": pct(t.ties, t.n),
                "median_margin": median(&t.margins),
                "feature_win_rates": PART_NAMES.iter().enumerate()
                    .map(|(f, name)| (name.to_string(), json!(pct(t.feature_wins[f], t.n - t.feature_ties[f]))))
                    .collect::<serde_json::Map<_, _>>(),
                "feature_tie_rates": PART_NAMES.iter().enumerate()
                    .map(|(f, name)| (name.to_string(), json!(pct(t.feature_ties[f], t.n))))
                    .collect::<serde_json::Map<_, _>>(),
            }));
        }
    }
    let total_seconds = started.elapsed().as_secs_f64();
    println!(
        "\n{} renders in {:.1} s ({:.2} renders/s on {} threads); total {:.1} s; \
         largest exact true-rig score {:.2e}",
        total_renders,
        render_seconds,
        total_renders as f64 / render_seconds,
        THREADS,
        total_seconds,
        exact_true_max
    );
    let snippet_seconds: f32 = units
        .iter()
        .map(|u| {
            u.snippets
                .iter()
                .map(|(a, b)| b - a + PREROLL_SECONDS)
                .sum::<f32>()
        })
        .sum::<f32>()
        / units.len().max(1) as f32;
    let doc = json!({
        "takes": takes.len() - failed.len(),
        "skipped": failed,
        "true_rigs": units.len(),
        "renders": total_renders,
        "render_seconds": render_seconds,
        "renders_per_second": total_renders as f64 / render_seconds,
        "rendered_seconds_per_render": snippet_seconds,
        "threads": THREADS,
        "total_seconds": total_seconds,
        "exact_true_max": exact_true_max,
        "no_op_near_misses": no_op_labels,
        "weights_exact": tone_match::WEIGHTS_EXACT,
        "weights_replayed": tone_match::WEIGHTS_REPLAYED,
        "parts": PART_NAMES,
        "results": summary,
        "units": units.iter().map(|u| json!({
            "take": u.take, "kind": u.rig_kind, "rig": u.rig_name,
            "snippets": u.snippets, "near_misses": u.near.len(),
            "gain_db": u.perturbation.gain_db, "delay_ms": u.perturbation.delay_ms,
            "jitter_ms": u.perturbation.jitter_ms,
            "drive": short(&u.truth.pre_model), "compressor": u.truth.compressor_enabled,
            "reverb": u.truth.reverb_enabled, "delay": u.truth.delay_enabled,
        })).collect::<Vec<_>>(),
    });
    std::fs::write(
        out_dir.join("summary.json"),
        serde_json::to_string_pretty(&doc).unwrap(),
    )
    .expect("summary");
    std::fs::write(out_dir.join("records.jsonl"), records).expect("records");
    println!(
        "{} near misses had no effect and were left out",
        no_ops.len()
    );
    println!("wrote {}", out_dir.display());
}
