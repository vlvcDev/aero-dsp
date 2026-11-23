//! Tone Match, milestone 2c: the standard benchmark.
//!
//! The target is the app's clean DI test clip (guitarjam) through a hidden
//! rig, and the search gets the same clip as its DI (the "exact" situation,
//! `Mode::Exact`). The rigs are fixed: the user's presets (as in the earlier
//! evaluations) and seeded random rigs, at least 6 of all with a drive in
//! front of the amp. Each rig is searched with the library whole (condition
//! A) and without its amp and drive (B), with stage 2 screening from the
//! pre-render cache (`--cache`) and/or the old way.
//!
//! Caveat: the cache was rendered from this very clip, so the cache screen
//! has it easier here than in real use, where the target's notes differ.
//! `tonematch_search --cache` on the Replayed takes measures that case.
//!
//! Writes `searches.jsonl`, `summary.json`, and a listening pack (cache
//! screen, condition A) for `--pack` rigs under `OUT/pack`. Run it under
//! `nice -n 19`.
//!
//! cargo run --release --example tonematch_bench -- --cache DIR [--out DIR]
//!     [--screens cache,old] [--conditions a,b] [--rigs 0,3,5] [--pack 6]
//!     [--threads 6]
#![recursion_limit = "256"]
mod tonematch_common;

use pedal_engine::{
    EngineState,
    audio_file::write_float_wav,
    tone_lab,
    tone_match::{
        self, Features, Library, Mode, SearchOptions, SearchReport, Snippet,
        prerender::PrerenderCache,
    },
};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use std::time::Instant;
use tonematch_common::*;

/// Random rigs after the presets; the first `FORCED_DRIVES` always have a
/// drive.
const RANDOM_RIGS: usize = 14;
const FORCED_DRIVES: usize = 4;
const SEED: u64 = 0xBE7C_2C00;

fn name_of(path: Option<&str>) -> String {
    short(&path.map(str::to_owned))
}

fn concat(snippets: &[Vec<f32>], gap: f32) -> Vec<f32> {
    let mut out = Vec::new();
    for s in snippets {
        out.extend_from_slice(s);
        out.extend(std::iter::repeat_n(0.0, (gap * HZ) as usize));
    }
    out
}

fn write_wav(path: &Path, mono: &[f32], reference: &[f32]) {
    let stereo: Vec<[f32; 2]> = mono.iter().map(|s| [*s, *s]).collect();
    let reference: Vec<[f32; 2]> = reference.iter().map(|s| [*s, *s]).collect();
    let matched = tone_lab::match_loudness(&stereo, &reference);
    write_float_wav(path, 2, RATE, matched.iter().flatten().copied()).expect("write wav");
}

/// Frame-wise multi-resolution STFT distance (dB), snippet by snippet.
fn mr_stft(target: &[Vec<f32>], candidate: &[Vec<f32>]) -> f64 {
    let pairs: Vec<(Features, Features)> = target
        .iter()
        .zip(candidate)
        .map(|(t, c)| (Features::analyze(t), Features::analyze(c)))
        .collect();
    tone_match::score_features(pairs.iter().map(|(t, c)| (t, c)), Mode::Exact)
        .parts
        .stft
}

fn median(v: &[f64]) -> f64 {
    if v.is_empty() {
        return f64::NAN;
    }
    let mut v = v.to_vec();
    v.sort_by(f64::total_cmp);
    v[v.len() / 2]
}

fn pct(hits: usize, n: usize) -> String {
    if n == 0 {
        "-".into()
    } else {
        format!("{:.0} % ({hits}/{n})", 100.0 * hits as f64 / n as f64)
    }
}

/// The benchmark's rigs: (kind, name, rig).
fn rigs(
    root: &Path,
    base: &EngineState,
    lib: &tonematch_common::Library,
) -> Vec<(&'static str, String, EngineState)> {
    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let mut out = Vec::new();
    for preset in &store.presets {
        let mut s = base.clone();
        preset.rig.apply_to(&mut s);
        s.sample_rate = RATE;
        for p in [&mut s.pre_model, &mut s.model, &mut s.cabinet_ir] {
            if p.as_ref().is_some_and(|p| !Path::new(p).exists()) {
                *p = None;
            }
        }
        out.push(("preset", preset.name.clone(), s));
    }
    let mut rng = Rng(SEED);
    for i in 0..RANDOM_RIGS {
        let mut s = random_rig(base, lib, &mut rng);
        if i < FORCED_DRIVES && s.pre_model.is_none() {
            s.pre_model = Some(lib.drives[rng.index(lib.drives.len())].clone());
            s.pre_bypassed = false;
        }
        let name = format!(
            "random {i}: {}{} / {}",
            s.pre_model
                .as_ref()
                .map(|d| format!("{} > ", short(&Some(d.clone()))))
                .unwrap_or_default(),
            short(&s.model),
            short(&s.cabinet_ir)
        );
        out.push(("random", name, s));
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn record(
    rig_index: usize,
    kind: &str,
    rig_name: &str,
    truth: &EngineState,
    screen: &str,
    condition: &str,
    report: &SearchReport,
    seconds: f64,
    best_mrstft: f64,
) -> Value {
    let best = &report.candidates[0];
    let s = &best.state;
    let true_amp = truth.model.clone();
    let true_drive = truth.pre_model.clone().filter(|_| !truth.pre_bypassed);
    let true_name = name_of(true_amp.as_deref());
    let true_drive_name = name_of(true_drive.as_deref());
    let rank = report
        .candidates
        .iter()
        .position(|c| name_of(Some(&c.capture)) == true_name);
    let true_family = report
        .families
        .iter()
        .position(|f| f.members.contains(&true_name));
    let family_shortlisted = true_family.map(|f| report.families[f].shortlisted);
    let family_rank =
        true_family.and_then(|f| report.candidates.iter().position(|c| c.family == f));
    let cache = report.cache.as_ref();
    let cache_rank = cache.and_then(|c| c.ranked.iter().position(|r| r.capture == true_name));
    let cache_entry = cache_rank.and_then(|r| cache.map(|c| c.ranked[r].clone()));
    let family_rendered = match (cache, true_family) {
        (Some(c), Some(f)) => Some(c.rendered_families.contains(&f)),
        _ => None,
    };
    let true_cab = truth.cabinet_ir.clone().filter(|_| truth.cabinet_enabled);
    let found_cab = s.cabinet_ir.clone().filter(|_| s.cabinet_enabled);
    let stage = |name: &str| {
        report
            .seconds
            .iter()
            .find(|(st, _)| serde_json::to_value(st).ok() == Some(json!(name)))
            .map(|(_, v)| *v)
    };
    json!({
        "rig_index": rig_index, "rig_kind": kind, "rig": rig_name, "screen": screen,
        "condition": condition, "mode": "exact",
        "true_has_drive": true_drive.is_some(),
        "found_score": best.score.total,
        "found_scores": report.candidates.iter().map(|c| c.score.total).collect::<Vec<_>>(),
        "found_parts": best.score.parts.to_array(),
        "true_capture": true_name, "true_drive": true_drive_name,
        "found_captures": report.candidates.iter().map(|c| name_of(Some(&c.capture))).collect::<Vec<_>>(),
        "found_drive": name_of(best.drive.as_deref()),
        "true_rank": rank,
        "screen_rank": report.screened.iter().position(|e| e.capture == true_name),
        "true_family": true_family,
        "true_family_members": true_family.map(|f| report.families[f].members.clone()),
        "true_family_shortlisted": family_shortlisted,
        "true_family_rank": family_rank,
        "true_family_rendered": family_rendered,
        "true_cache_rank": cache_rank,
        "true_cache_entry": cache_entry,
        "families": report.families.len(),
        "shortlist": report.families.iter().filter(|f| f.shortlisted).map(|f| f.members[0].clone()).collect::<Vec<_>>(),
        "drives_kept": report.drives_kept,
        "true_cab": name_of(true_cab.as_deref()), "found_cab": name_of(found_cab.as_deref()),
        "true_trim": truth.input_trim_db, "found_trim": s.input_trim_db,
        "true_compressor": truth.compressor_enabled, "found_compressor": s.compressor_enabled,
        "true_reverb": truth.reverb_enabled, "found_reverb": s.reverb_enabled,
        "true_delay": truth.delay_enabled, "found_delay": s.delay_enabled,
        "best_mrstft": best_mrstft,
        "seconds": seconds, "stage_seconds": report.seconds,
        "stage2_seconds": stage("captures"),
        "cache_seconds": cache.map(|c| c.cache_seconds),
        "cache_render_seconds": cache.map(|c| c.render_seconds),
        "cache_units": cache.map(|c| c.units), "cache_missing": cache.map(|c| c.missing),
        "counts": report.counts, "trace": report.trace,
        "summary": best.summary, "true_summary": tone_match::summary(truth),
    })
}

fn summarize(rs: &[&Value]) -> Value {
    let f = |r: &Value, k: &str| r[k].as_f64().unwrap_or(f64::NAN);
    let n = rs.len();
    let count = |p: &dyn Fn(&Value) -> bool| rs.iter().filter(|r| p(r)).count();
    let found: Vec<f64> = rs.iter().map(|r| f(r, "found_score")).collect();
    let mrstft: Vec<f64> = rs.iter().map(|r| f(r, "best_mrstft")).collect();
    let seconds: Vec<f64> = rs.iter().map(|r| f(r, "seconds")).collect();
    let stage2: Vec<f64> = rs.iter().map(|r| f(r, "stage2_seconds")).collect();
    let cache_s: Vec<f64> = rs
        .iter()
        .filter_map(|r| r["cache_seconds"].as_f64())
        .collect();
    let drive_rigs: Vec<&&Value> = rs.iter().filter(|r| r["true_has_drive"] == true).collect();
    let cab_cases = count(&|r| r["true_cab"] != "none");
    let mut stages: BTreeMap<String, Vec<f64>> = BTreeMap::new();
    for r in rs {
        for s in r["stage_seconds"].as_array().into_iter().flatten() {
            stages
                .entry(s[0].as_str().unwrap_or("?").to_owned())
                .or_default()
                .push(s[1].as_f64().unwrap_or(f64::NAN));
        }
    }
    json!({
        "n": n,
        "found_median": median(&found),
        "mrstft_median": median(&mrstft),
        "true_capture_best": count(&|r| r["true_rank"].as_u64() == Some(0)),
        "true_capture_top3": count(&|r| r["true_rank"].as_u64().is_some()),
        "true_family_shortlisted": count(&|r| r["true_family_shortlisted"] == true),
        "true_family_top3": count(&|r| r["true_family_rank"].as_u64().is_some()),
        "drive_rigs": drive_rigs.len(),
        "drive_rigs_family_shortlisted": drive_rigs.iter().filter(|r| r["true_family_shortlisted"] == true).count(),
        "drive_rigs_true_capture_top3": drive_rigs.iter().filter(|r| r["true_rank"].as_u64().is_some()).count(),
        "drive_rigs_found_drive": drive_rigs.iter().filter(|r| r["found_drive"] != "none").count(),
        "drive_rigs_drive_right": drive_rigs.iter().filter(|r| r["found_drive"] == r["true_drive"]).count(),
        "true_family_rendered": count(&|r| r["true_family_rendered"] == true),
        "true_cache_rank_median": median(&rs.iter().filter_map(|r| r["true_cache_rank"].as_u64().map(|k| k as f64 + 1.0)).collect::<Vec<_>>()),
        "drive_yes_no_right": count(&|r| (r["true_drive"] == "none") == (r["found_drive"] == "none")),
        "cab_right": count(&|r| r["true_cab"] != "none" && r["true_cab"] == r["found_cab"]),
        "cab_cases": cab_cases,
        "seconds_median": median(&seconds),
        "seconds_max": seconds.iter().copied().fold(0.0, f64::max),
        "stage2_seconds_median": median(&stage2),
        "cache_seconds_median": median(&cache_s),
        "stage_seconds_median": stages.iter().map(|(k, v)| (k.clone(), json!(median(v)))).collect::<serde_json::Map<_, _>>(),
    })
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let value = |flag: &str| {
        args.iter()
            .position(|a| a == flag)
            .and_then(|i| args.get(i + 1).cloned())
    };
    let list = |flag: &str, default: &str| -> Vec<String> {
        value(flag)
            .unwrap_or_else(|| default.into())
            .split(',')
            .map(|s| s.trim().to_lowercase())
            .collect()
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let out_dir = PathBuf::from(value("--out").unwrap_or_else(|| {
        "/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2c/bench".into()
    }));
    std::fs::create_dir_all(&out_dir).expect("output dir");
    let screens = list("--screens", "cache,old");
    let conditions = list("--conditions", "a,b");
    let pack: usize = value("--pack").and_then(|v| v.parse().ok()).unwrap_or(6);
    let cache = value("--cache").map(|d| Arc::new(PrerenderCache::open(d).expect("cache")));
    if screens.iter().any(|s| s == "cache") {
        assert!(
            cache.as_ref().is_some_and(|c| c.manifest().is_some()),
            "--cache DIR with a built cache (tonematch_prerender)"
        );
    }
    let threads = value("--threads").and_then(|v| v.parse().ok()).unwrap_or(6);
    let base_options = SearchOptions {
        mode: Mode::Exact,
        threads,
        ..SearchOptions::default()
    };
    let base = base_state(&root);
    let lib = library(&root);
    let full = Library::scan(&root.join("data/models"), &root.join("data/irs"));
    let di = load_take(&root.join("data/test-audio/guitarjam-184.wav")).expect("guitarjam");
    let windows = choose_snippets(&di);
    let snippets: Vec<Snippet> = windows.iter().map(|&(a, b)| Snippet::same(a, b)).collect();
    let all = rigs(&root, &base, &lib);
    let wanted: Option<Vec<usize>> =
        value("--rigs").map(|v| v.split(',').filter_map(|x| x.trim().parse().ok()).collect());
    println!(
        "{} rigs ({} with a drive), snippets {windows:?}, screens {screens:?}, conditions {conditions:?}",
        all.len(),
        all.iter()
            .filter(|r| r.2.pre_model.is_some() && !r.2.pre_bypassed)
            .count()
    );
    let started = Instant::now();
    let mut records: Vec<Value> = Vec::new();
    let mut jsonl = String::new();
    let mut key: Vec<Value> = Vec::new();
    let mut packed = 0usize;
    let pack_dir = out_dir.join("pack");
    let never = AtomicBool::new(false);
    for (i, (kind, name, truth)) in all.iter().enumerate() {
        if wanted.as_ref().is_some_and(|w| !w.contains(&i)) {
            continue;
        }
        let target_snippets =
            tone_match::render_snippets(truth, &di, &snippets, base_options.preroll_seconds)
                .expect("render truth");
        let target = concat(&target_snippets, 0.0);
        let mut offset = 0.0f32;
        let ranged: Vec<Snippet> = target_snippets
            .iter()
            .zip(&windows)
            .map(|(s, &w)| {
                let range = (offset, offset + s.len() as f32 / HZ);
                offset = range.1;
                Snippet {
                    target: range,
                    candidate: w,
                }
            })
            .collect();
        let true_amp = truth.model.clone();
        let true_drive = truth.pre_model.clone().filter(|_| !truth.pre_bypassed);
        for condition in &conditions {
            let library = if condition == "b" {
                let removed: Vec<&str> = [true_amp.as_deref(), true_drive.as_deref()]
                    .into_iter()
                    .flatten()
                    .collect();
                full.without(&removed)
            } else {
                full.clone()
            };
            for screen in &screens {
                let options = SearchOptions {
                    prerender: if screen == "cache" {
                        cache.clone()
                    } else {
                        None
                    },
                    ..base_options.clone()
                };
                let clock = Instant::now();
                let report = match tone_match::search(
                    &target,
                    &di,
                    &ranged,
                    &base,
                    &library,
                    &options,
                    &|_| {},
                    &never,
                ) {
                    Ok(r) if !r.candidates.is_empty() => r,
                    Ok(_) => {
                        println!("rig {i} {name}: no candidates");
                        continue;
                    }
                    Err(e) => {
                        println!("rig {i} {name}: search failed: {e}");
                        continue;
                    }
                };
                let seconds = clock.elapsed().as_secs_f64();
                let best = &report.candidates[0];
                let best_audio = tone_match::render_snippets(
                    &best.state,
                    &di,
                    &snippets,
                    options.preroll_seconds,
                )
                .expect("render best");
                let best_mrstft = mr_stft(&target_snippets, &best_audio);
                let r = record(
                    i,
                    kind,
                    name,
                    truth,
                    screen,
                    condition,
                    &report,
                    seconds,
                    best_mrstft,
                );
                println!(
                    "rig {i:2} {kind:6} {screen:5} {} | found {:.2} mrstft {:.2} | {} (rank {}, family shortlisted {}, cache rank {}) | drive {} (true {}) | cab {} | {:.1} s (stage 2 {:.1} s)",
                    condition.to_uppercase(),
                    best.score.total,
                    best_mrstft,
                    name_of(Some(&best.capture)),
                    r["true_rank"],
                    r["true_family_shortlisted"],
                    r["true_cache_rank"],
                    r["found_drive"],
                    r["true_drive"],
                    r["found_cab"],
                    seconds,
                    r["stage2_seconds"].as_f64().unwrap_or(f64::NAN),
                );
                println!(
                    "    found: {}\n    true:  {}",
                    best.summary,
                    tone_match::summary(truth)
                );
                jsonl.push_str(&r.to_string());
                jsonl.push('\n');
                std::fs::write(out_dir.join("searches.jsonl"), &jsonl).expect("jsonl");
                records.push(r);

                // Listening pack: cache screen (or the only one), A,
                // alternating presets and random rigs as they come.
                if condition == "a" && screen == &screens[0] && packed < pack {
                    let dir = pack_dir.join(format!("{:02}-rig{i}", packed + 1));
                    std::fs::create_dir_all(&dir).expect("pack dir");
                    let reference = concat(&target_snippets, 0.5);
                    write_wav(&dir.join("target.wav"), &reference, &reference);
                    // Exact situation: the true rig on the same DI is the
                    // target itself.
                    write_wav(&dir.join("true-rig.wav"), &reference, &reference);
                    let mut rendered = Vec::new();
                    for (m, c) in report.candidates.iter().enumerate() {
                        let audio = concat(
                            &tone_match::render_snippets(
                                &c.state,
                                &di,
                                &snippets,
                                options.preroll_seconds,
                            )
                            .expect("render candidate"),
                            0.5,
                        );
                        write_wav(
                            &dir.join(format!("match-{}.wav", m + 1)),
                            &audio,
                            &reference,
                        );
                        rendered.push(audio);
                    }
                    let true_first =
                        (tone_match::cmaes::Rng::new(0xB11D ^ packed as u64).next_u64() & 1) == 1;
                    let (a, b) = if true_first {
                        (&reference, &rendered[0])
                    } else {
                        (&rendered[0], &reference)
                    };
                    write_wav(&dir.join("blind-A.wav"), a, &reference);
                    write_wav(&dir.join("blind-B.wav"), b, &reference);
                    std::fs::write(
                        dir.join("README.txt"),
                        format!(
                            "Benchmark rig {i} ({kind}): {name}\nTrue rig: {}\n\n\
                             target.wav: guitarjam through the true rig\n\
                             true-rig.wav: the same (the search's DI is the target's DI)\n\
                             match-1..3.wav: the search's candidates on the same DI ({screen} screen)\n\
                             blind-A/B.wav: the true rig and match 1 in random order (answer in ../answer_key.json)\n\n{}\n",
                            tone_match::summary(truth),
                            report
                                .candidates
                                .iter()
                                .enumerate()
                                .map(|(m, c)| format!("match {}: {} (score {:.2})", m + 1, c.summary, c.score.total))
                                .collect::<Vec<_>>()
                                .join("\n")
                        ),
                    )
                    .expect("readme");
                    key.push(json!({
                        "dir": dir.file_name().unwrap().to_string_lossy(),
                        "true_rig": if true_first { "A" } else { "B" },
                        "match": if true_first { "B" } else { "A" },
                    }));
                    std::fs::write(
                        pack_dir.join("answer_key.json"),
                        serde_json::to_string_pretty(&key).unwrap(),
                    )
                    .expect("key");
                    packed += 1;
                }
            }
        }
    }

    let mut groups: BTreeMap<(String, String), Vec<&Value>> = BTreeMap::new();
    for r in &records {
        groups
            .entry((
                r["screen"].as_str().unwrap().to_owned(),
                r["condition"].as_str().unwrap().to_owned(),
            ))
            .or_default()
            .push(r);
    }
    let mut summary = Vec::new();
    for ((screen, condition), rs) in &groups {
        let s = summarize(rs);
        println!(
            "\n== {screen} screen, condition {} ==\n{}",
            condition.to_uppercase(),
            serde_json::to_string_pretty(&s).unwrap()
        );
        let n = rs.len();
        println!(
            "true capture best {}, top 3 {}; true family shortlisted {} (drive rigs {}); drive yes/no {}; found median {:.2}; seconds median {:.1} (stage 2 {:.1})",
            pct(s["true_capture_best"].as_u64().unwrap_or(0) as usize, n),
            pct(s["true_capture_top3"].as_u64().unwrap_or(0) as usize, n),
            pct(
                s["true_family_shortlisted"].as_u64().unwrap_or(0) as usize,
                n
            ),
            pct(
                s["drive_rigs_family_shortlisted"].as_u64().unwrap_or(0) as usize,
                s["drive_rigs"].as_u64().unwrap_or(0) as usize
            ),
            pct(s["drive_yes_no_right"].as_u64().unwrap_or(0) as usize, n),
            s["found_median"].as_f64().unwrap_or(f64::NAN),
            s["seconds_median"].as_f64().unwrap_or(f64::NAN),
            s["stage2_seconds_median"].as_f64().unwrap_or(f64::NAN),
        );
        let mut s = s;
        s["screen"] = json!(screen);
        s["condition"] = json!(condition);
        summary.push(s);
    }
    println!("\ntotal {:.1} min", started.elapsed().as_secs_f64() / 60.0);
    std::fs::write(
        out_dir.join("summary.json"),
        serde_json::to_string_pretty(&json!({
            "options": base_options,
            "rigs": all.iter().map(|(k, n, s)| json!({"kind": k, "name": n, "rig": tone_match::summary(s)})).collect::<Vec<_>>(),
            "snippets": windows,
            "cache": cache.as_ref().and_then(|c| c.manifest()),
            "results": summary,
        }))
        .unwrap(),
    )
    .expect("summary");
    println!("wrote {}", out_dir.display());
}
