//! Tone Match, milestone 2: does the search find the rig?
//!
//! For each Riff Vault clean take, the same two true rigs as milestone 1
//! (`tonematch_eval`, seeded) render the take's DI into a **target**, and
//! `tone_match::search` looks for a rig that turns a DI into it:
//! - **Replayed** (main): the search gets the perturbed DI that mimics a
//!   second performance (±2 dB, 10–40 ms later, windows ±150 ms).
//! - **Exact** (reference): the search gets the same DI.
//!
//! Library conditions: **A**, everything (the true captures are in it); **B**,
//! the true amp and drive captures removed.
//!
//! Prints and writes (`summary.json`, `searches.jsonl`) score recovery, how
//! often the true capture (and its family) is in the top 3 and in stage 2's
//! shortlist, the audio distance of the best match, parameter errors and
//! time; and writes a listening pack for the first `--pack` takes
//! (Replayed, A) under `OUT/pack`.
//!
//! Runs on 6 threads unless `--threads` says otherwise; run it under
//! `nice -n 19`.
//!
//! cargo run --release --example tonematch_search -- [--quick] [--takes N]
//!     [--modes replayed,exact] [--conditions a,b] [--rigs preset,random]
//!     [--pack 6] [--budget 200] [--first 0] [--threads 6] [--take NAME]
//!     [--indices 0,5,11] [--cache DIR]
//!     [--out DIR]
//!
//! `--cache DIR`: stage 2 screens from the pre-render cache built there
//! (`tonematch_prerender`, milestone 2c).
#![recursion_limit = "256"]
mod tonematch_common;

use pedal_engine::{
    EngineState,
    audio_file::write_float_wav,
    tone_lab,
    tone_match::{
        self, Features, Library, Mode, SearchOptions, Snippet, prerender::PrerenderCache,
    },
};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::Instant;
use tonematch_common::*;

/// A short name for a path, or "none".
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

/// Frame-wise multi-resolution STFT distance (dB) of `candidate` against
/// `target`, snippet by snippet (the Exact score's STFT part).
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

fn s_trim(s: &EngineState) -> f32 {
    s.input_trim_db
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

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let quick = args.iter().any(|a| a == "--quick");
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
        "/tmp/claude-1000/-home-vlvcdev-Documents-aero-dsp/7bbb7eb7-26a8-49fc-8446-ff550efd995e/scratchpad/tonematch/m2b".into()
    }));
    std::fs::create_dir_all(&out_dir).expect("output dir");
    let modes: Vec<Mode> = list("--modes", "replayed,exact")
        .iter()
        .map(|m| {
            if m == "exact" {
                Mode::Exact
            } else {
                Mode::Replayed
            }
        })
        .collect();
    let conditions = list("--conditions", "a,b");
    let rigs = list("--rigs", "preset,random");
    let pack: usize = value("--pack").and_then(|v| v.parse().ok()).unwrap_or(6);
    let limit = value("--takes")
        .and_then(|v| v.parse().ok())
        .unwrap_or(if quick { 8 } else { usize::MAX });
    let mut options = SearchOptions {
        threads: 6,
        ..SearchOptions::default()
    };
    if let Some(b) = value("--budget").and_then(|v| v.parse().ok()) {
        options.refine_evaluations = b;
    }
    if let Some(b) = value("--first").and_then(|v| v.parse().ok()) {
        options.refine_first = b;
    }
    if let Some(t) = value("--screen-seconds").and_then(|v| v.parse().ok()) {
        options.screen_seconds = t;
    }
    if let Some(t) = value("--threads").and_then(|v| v.parse().ok()) {
        options.threads = t;
    }
    if let Some(dir) = value("--cache") {
        let cache = PrerenderCache::open(dir).expect("cache");
        assert!(cache.manifest().is_some(), "--cache: build it first");
        options.prerender = Some(std::sync::Arc::new(cache));
    }

    let store = pedal_engine::presets::load_or_default(&root.join(".pedal-dev/presets.json"));
    let base: EngineState = base_state(&root);
    let lib = library(&root);
    let full = Library::scan(&root.join("data/models"), &root.join("data/irs"));
    println!(
        "search library: {} captures ({} drives), {} cabs",
        full.captures.len(),
        full.captures.iter().filter(|c| c.drive).count(),
        full.cabs.len()
    );
    // Seeded by each take's index among all the takes, so `--quick` judges
    // the same true rigs as the full run.
    let mut takes = takes_indexed(&root, limit);
    // `--indices 0,5,11`: just these takes (by index among all the takes).
    if let Some(list) = value("--indices") {
        let wanted: Vec<usize> = list
            .split(',')
            .filter_map(|v| v.trim().parse().ok())
            .collect();
        takes = takes_indexed(&root, usize::MAX)
            .into_iter()
            .filter(|(k, _)| wanted.contains(k))
            .collect();
    }
    let started = Instant::now();
    let mut records: Vec<Value> = Vec::new();
    let mut jsonl = String::new();
    let mut packed = 0usize;
    let mut key: Vec<Value> = Vec::new();
    let pack_dir = out_dir.join("pack");
    let never = AtomicBool::new(false);

    for (pack_index, (t, path)) in takes.iter().enumerate() {
        let t = *t;
        let take = path
            .file_name()
            .unwrap()
            .to_string_lossy()
            .replace("-clean.wav", "");
        if value("--take").is_some_and(|only| !take.contains(&only)) {
            continue;
        }
        let Ok(di) = load_take(path) else {
            println!("skipped {take}: unreadable");
            continue;
        };
        let windows = choose_snippets(&di);
        if windows.is_empty() {
            println!("skipped {take}: no playing found");
            continue;
        }
        let same: Vec<Snippet> = windows.iter().map(|&(a, b)| Snippet::same(a, b)).collect();
        let truths = true_rigs(t, &base, &store, &lib, &di, &windows);
        // Each rig's output on the original DI: the target, and the "other
        // rig" reference distance.
        let outputs: Vec<Vec<Vec<f32>>> = truths
            .iter()
            .map(|r| {
                tone_match::render_snippets(&r.truth, &di, &same, options.preroll_seconds)
                    .expect("render truth")
            })
            .collect();
        for (r, rig) in truths.iter().enumerate() {
            if !rigs.contains(&rig.kind.to_string()) {
                continue;
            }
            let target_snippets = &outputs[r];
            let other_rig_mrstft = mr_stft(target_snippets, &outputs[1 - r]);
            let target = concat(target_snippets, 0.0);
            let mut offset = 0.0f32;
            let ranges: Vec<(f32, f32)> = target_snippets
                .iter()
                .map(|s| {
                    let range = (offset, offset + s.len() as f32 / HZ);
                    offset = range.1;
                    range
                })
                .collect();
            let truth = &rig.truth;
            let true_amp = truth.model.clone();
            let true_drive = truth.pre_model.clone().filter(|_| !truth.pre_bypassed);
            for &mode in &modes {
                let (search_di, cand_windows): (&[f32], &[(f32, f32)]) = match mode {
                    Mode::Exact => (&di, &windows),
                    Mode::Replayed => (&rig.replayed_di, &rig.replayed_windows),
                };
                let snippets: Vec<Snippet> = ranges
                    .iter()
                    .zip(cand_windows)
                    .map(|(&target, &candidate)| Snippet { target, candidate })
                    .collect();
                let options = SearchOptions {
                    mode,
                    ..options.clone()
                };
                let (true_score, true_audio) =
                    tone_match::evaluate(truth, &target, search_di, &snippets, &options)
                        .expect("true rig");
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
                    let clock = Instant::now();
                    let report = match tone_match::search(
                        &target,
                        search_di,
                        &snippets,
                        &base,
                        &library,
                        &options,
                        &|_| {},
                        &never,
                    ) {
                        Ok(r) => r,
                        Err(e) => {
                            println!("{take} {}: search failed: {e}", rig.name);
                            continue;
                        }
                    };
                    let seconds = clock.elapsed().as_secs_f64();
                    let Some(best) = report.candidates.first() else {
                        println!("{take} {}: no candidates", rig.name);
                        continue;
                    };
                    // The best rig on the original DI (its trim moved by the
                    // replay's gain, which the search had matched), frame by
                    // frame against the target.
                    let mut on_original = best.state.clone();
                    if mode == Mode::Replayed {
                        on_original.input_trim_db += rig.perturbation.gain_db;
                    }
                    let best_audio = tone_match::render_snippets(
                        &on_original,
                        &di,
                        &same,
                        options.preroll_seconds,
                    )
                    .expect("render best");
                    let best_mrstft = mr_stft(target_snippets, &best_audio);
                    let s = &best.state;
                    let mode_name = match mode {
                        Mode::Exact => "exact",
                        Mode::Replayed => "replayed",
                    };
                    // Paths can be spelled differently (presets store
                    // absolute paths): compare captures by file name.
                    let true_name = name_of(true_amp.as_deref());
                    let rank = report
                        .candidates
                        .iter()
                        .position(|c| name_of(Some(&c.capture)) == true_name);
                    let screen_rank = report.screened.iter().position(|e| e.capture == true_name);
                    // The true capture's family (condition A; in B it was
                    // removed from the library).
                    let true_family = report
                        .families
                        .iter()
                        .position(|f| f.members.contains(&true_name));
                    let family_shortlisted = true_family.map(|f| report.families[f].shortlisted);
                    let family_rank =
                        true_family.map(|f| report.candidates.iter().position(|c| c.family == f));
                    let cache = report.cache.as_ref();
                    let true_cache_rank =
                        cache.and_then(|c| c.ranked.iter().position(|r| r.capture == true_name));
                    let true_cache_entry =
                        true_cache_rank.and_then(|r| cache.map(|c| c.ranked[r].clone()));
                    let family_rendered = match (cache, true_family) {
                        (Some(c), Some(f)) => Some(c.rendered_families.contains(&f)),
                        _ => None,
                    };
                    let stage2_seconds = report
                        .seconds
                        .iter()
                        .find(|(st, _)| *st == tone_match::Stage::Captures)
                        .map(|(_, v)| *v);
                    let true_trim = truth.input_trim_db
                        - if mode == Mode::Replayed {
                            rig.perturbation.gain_db
                        } else {
                            0.0
                        };
                    let trim_error = (s_trim(&best.state) - true_trim).abs();
                    // The true rig's front as stage 2 screens it (condition
                    // A), against the best screened capture's cost.
                    let (true_screen, true_screen_wet) = if condition == "a" {
                        let mut front = truth.clone();
                        front.input_trim_db = true_trim;
                        let cost = |effects| {
                            tone_match::screen_cost(
                                &target, search_di, &snippets, &base, &library, &options, &front,
                                effects,
                            )
                            .ok()
                        };
                        (cost(false), cost(true))
                    } else {
                        (None, None)
                    };
                    let true_cab = truth.cabinet_ir.clone().filter(|_| truth.cabinet_enabled);
                    let found_cab = s.cabinet_ir.clone().filter(|_| s.cabinet_enabled);
                    let record = json!({
                        "take": take, "rig_kind": rig.kind, "rig": rig.name, "mode": mode_name,
                        "condition": condition, "gain_db": rig.perturbation.gain_db,
                        "true_score": true_score.total, "found_score": best.score.total,
                        "found_scores": report.candidates.iter().map(|c| c.score.total).collect::<Vec<_>>(),
                        "found_per_snippet": best.score.per_snippet.iter().map(|p| p.total).collect::<Vec<_>>(),
                        "true_parts": true_score.parts.to_array(), "found_parts": best.score.parts.to_array(),
                        "true_capture": name_of(true_amp.as_deref()),
                        "true_drive": name_of(true_drive.as_deref()),
                        "found_captures": report.candidates.iter().map(|c| name_of(Some(&c.capture))).collect::<Vec<_>>(),
                        "found_drive": name_of(best.drive.as_deref()),
                        "true_rank": rank, "screen_rank": screen_rank,
                        "true_family": true_family,
                        "true_family_members": true_family.map(|f| report.families[f].members.clone()),
                        "true_family_shortlisted": family_shortlisted,
                        "true_family_rank": family_rank.flatten(),
                        "true_family_rendered": family_rendered,
                        "true_cache_rank": true_cache_rank,
                        "true_cache_entry": true_cache_entry,
                        "stage2_seconds": stage2_seconds,
                        "cache_seconds": cache.map(|c| c.cache_seconds),
                        "cache_render_seconds": cache.map(|c| c.render_seconds),
                        "cache_missing": cache.map(|c| c.missing),
                        "screen": if cache.is_some() { "cache" } else { "old" },
                        "families": report.families.len(),
                        "shortlist": report.families.iter().filter(|f| f.shortlisted).map(|f| f.members[0].clone()).collect::<Vec<_>>(),
                        "trim_error": trim_error,
                        "true_screen_cost": true_screen,
                        "true_screen_cost_with_effects": true_screen_wet,
                        "best_screen_cost": report.screened.first().map(|e| e.score),
                        "shortlist_screen_cost": report.screened.iter().map(|e| e.score).nth(5),
                        "true_drive_mix": truth.pedal_mix, "found_drive_mix": s.pedal_mix,
                        "true_compressor_settings": truth.compressor_enabled.then_some((truth.compressor_threshold_db, truth.compressor_ratio, truth.compressor_attack_ms, truth.compressor_release_ms)),
                        "found_compressor_settings": s.compressor_enabled.then_some((s.compressor_threshold_db, s.compressor_ratio, s.compressor_attack_ms, s.compressor_release_ms)),
                        "evidence": report.evidence,
                        "true_cab": name_of(true_cab.as_deref()), "found_cab": name_of(found_cab.as_deref()),
                        "true_trim": truth.input_trim_db, "found_trim": s.input_trim_db,
                        "true_reverb": truth.reverb_enabled.then_some((truth.reverb_decay_seconds, truth.reverb_mix)),
                        "found_reverb": s.reverb_enabled.then_some((s.reverb_decay_seconds, s.reverb_mix)),
                        "true_delay": truth.delay_enabled.then_some((truth.delay_time_ms, truth.delay_feedback, truth.delay_mix)),
                        "found_delay": s.delay_enabled.then_some((s.delay_time_ms, s.delay_feedback, s.delay_mix)),
                        "true_compressor": truth.compressor_enabled, "found_compressor": s.compressor_enabled,
                        "tails": report.tails, "drives_kept": report.drives_kept,
                        "best_mrstft": best_mrstft, "other_rig_mrstft": other_rig_mrstft,
                        "seconds": seconds, "stage_seconds": report.seconds,
                        "counts": report.counts, "trace": report.trace,
                        "summary": best.summary, "true_summary": tone_match::summary(truth),
                        "comparison": best.comparison,
                    });
                    println!(
                        "{take} {:6} {:8} {} | true {:.2} found {:.2} | capture {} (rank {:?}, screen {:?}, family {:?} shortlisted {:?}) | trim error {:.1} | cab {} | mrstft {:.2} (other rig {:.2}) | {:.1} s",
                        rig.kind,
                        mode_name,
                        condition.to_uppercase(),
                        true_score.total,
                        best.score.total,
                        name_of(Some(&best.capture)),
                        rank,
                        screen_rank,
                        true_family,
                        family_shortlisted,
                        trim_error,
                        name_of(found_cab.as_deref()),
                        best_mrstft,
                        other_rig_mrstft,
                        seconds
                    );
                    println!(
                        "    found: {}\n    true:  {}",
                        best.summary,
                        tone_match::summary(truth)
                    );
                    println!(
                        "    trace: {}",
                        report
                            .trace
                            .iter()
                            .map(|(k, v)| format!("{k} {v:.2}"))
                            .collect::<Vec<_>>()
                            .join(" > ")
                    );
                    jsonl.push_str(&record.to_string());
                    jsonl.push('\n');
                    std::fs::write(out_dir.join("searches.jsonl"), &jsonl).expect("jsonl");
                    records.push(record);

                    // Listening pack: Replayed, condition A, one rig per take.
                    let wanted = if pack_index % 2 == 0 {
                        "random"
                    } else {
                        "preset"
                    };
                    if mode == Mode::Replayed
                        && condition == "a"
                        && packed < pack
                        && (rig.kind == wanted || !rigs.contains(&wanted.to_string()))
                    {
                        let dir = pack_dir.join(format!("{:02}-{take}", packed + 1));
                        std::fs::create_dir_all(&dir).expect("pack dir");
                        let reference = concat(target_snippets, 0.5);
                        write_wav(&dir.join("target.wav"), &reference, &reference);
                        write_wav(
                            &dir.join("true-rig.wav"),
                            &concat(&true_audio, 0.5),
                            &reference,
                        );
                        let mut rendered = Vec::new();
                        for (i, c) in report.candidates.iter().enumerate() {
                            let audio = tone_match::render_snippets(
                                &c.state,
                                search_di,
                                &snippets,
                                options.preroll_seconds,
                            )
                            .expect("render candidate");
                            let audio = concat(&audio, 0.5);
                            write_wav(
                                &dir.join(format!("match-{}.wav", i + 1)),
                                &audio,
                                &reference,
                            );
                            rendered.push(audio);
                        }
                        let true_first =
                            (pedal_engine::tone_match::cmaes::Rng::new(0xB11D ^ packed as u64)
                                .next_u64()
                                & 1)
                                == 1;
                        let true_clip = concat(&true_audio, 0.5);
                        let (a, b) = if true_first {
                            (&true_clip, &rendered[0])
                        } else {
                            (&rendered[0], &true_clip)
                        };
                        write_wav(&dir.join("blind-A.wav"), a, &reference);
                        write_wav(&dir.join("blind-B.wav"), b, &reference);
                        std::fs::write(
                            dir.join("README.txt"),
                            format!(
                                "Take {take}, true rig ({}): {}\n\ntarget.wav: the target (true rig on the original DI)\n\
                                 true-rig.wav: the true rig on the replayed DI\nmatch-1..3.wav: the search's candidates on the replayed DI\n\
                                 blind-A/B.wav: the true rig and match 1 in random order (answer in ../answer_key.json)\n\n\
                                 match 1: {} (score {:.2}; true rig {:.2})\n{}\n",
                                rig.kind,
                                tone_match::summary(truth),
                                best.summary,
                                best.score.total,
                                true_score.total,
                                report
                                    .candidates
                                    .iter()
                                    .enumerate()
                                    .skip(1)
                                    .map(|(i, c)| format!("match {}: {} (score {:.2})", i + 1, c.summary, c.score.total))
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
    }

    // ---------------------------------------------------------- summary
    let mut groups: BTreeMap<(String, String), Vec<&Value>> = BTreeMap::new();
    for r in &records {
        groups
            .entry((
                r["mode"].as_str().unwrap().to_owned(),
                r["condition"].as_str().unwrap().to_owned(),
            ))
            .or_default()
            .push(r);
    }
    let f = |r: &Value, k: &str| r[k].as_f64().unwrap_or(f64::NAN);
    let mut summary = Vec::new();
    for ((mode, condition), rs) in &groups {
        let n = rs.len();
        let ratios: Vec<f64> = rs
            .iter()
            .map(|r| f(r, "found_score") / f(r, "true_score").max(1e-9))
            .collect();
        let diffs: Vec<f64> = rs
            .iter()
            .map(|r| f(r, "found_score") - f(r, "true_score"))
            .collect();
        let found: Vec<f64> = rs.iter().map(|r| f(r, "found_score")).collect();
        let truth: Vec<f64> = rs.iter().map(|r| f(r, "true_score")).collect();
        let beat = rs
            .iter()
            .filter(|r| f(r, "found_score") <= f(r, "true_score"))
            .count();
        let ranked: Vec<Option<u64>> = rs.iter().map(|r| r["true_rank"].as_u64()).collect();
        let top3 = ranked.iter().filter(|r| r.is_some()).count();
        let top1 = ranked.iter().filter(|r| **r == Some(0)).count();
        let screen5 = rs
            .iter()
            .filter(|r| r["screen_rank"].as_u64().is_some_and(|k| k < 5))
            .count();
        let screen_ranks: Vec<f64> = rs
            .iter()
            .filter_map(|r| r["screen_rank"].as_u64().map(|k| k as f64 + 1.0))
            .collect();
        let family_shortlisted = rs
            .iter()
            .filter(|r| r["true_family_shortlisted"].as_bool() == Some(true))
            .count();
        let family_top3 = rs
            .iter()
            .filter(|r| r["true_family_rank"].as_u64().is_some())
            .count();
        let trim_errors: Vec<f64> = rs.iter().map(|r| f(r, "trim_error")).collect();
        let mrstft: Vec<f64> = rs.iter().map(|r| f(r, "best_mrstft")).collect();
        let other: Vec<f64> = rs.iter().map(|r| f(r, "other_rig_mrstft")).collect();
        let cab_cases: Vec<&&Value> = rs.iter().filter(|r| r["true_cab"] != "none").collect();
        let cab_right = cab_cases
            .iter()
            .filter(|r| r["true_cab"] == r["found_cab"])
            .count();
        let reverb_right = rs
            .iter()
            .filter(|r| r["true_reverb"].is_null() == r["found_reverb"].is_null())
            .count();
        let delay_right = rs
            .iter()
            .filter(|r| r["true_delay"].is_null() == r["found_delay"].is_null())
            .count();
        let comp_right = rs
            .iter()
            .filter(|r| r["true_compressor"] == r["found_compressor"])
            .count();
        let drive_right = rs
            .iter()
            .filter(|r| (r["true_drive"] == "none") == (r["found_drive"] == "none"))
            .count();
        let delay_errors: Vec<f64> = rs
            .iter()
            .filter_map(|r| {
                let t = r["true_delay"][0].as_f64()?;
                let x = r["found_delay"][0].as_f64()?;
                Some((x - t).abs())
            })
            .collect();
        let delay_close = delay_errors.iter().filter(|e| **e <= 20.0).count();
        let tail_cases: Vec<&&Value> = rs
            .iter()
            .filter(|r| r["tails"]["tails"].as_u64().unwrap_or(0) > 0)
            .collect();
        let seconds: Vec<f64> = rs.iter().map(|r| f(r, "seconds")).collect();
        let mut stages: BTreeMap<String, Vec<f64>> = BTreeMap::new();
        for r in rs {
            for s in r["stage_seconds"].as_array().unwrap() {
                stages
                    .entry(s[0].as_str().unwrap().to_owned())
                    .or_default()
                    .push(s[1].as_f64().unwrap());
            }
        }
        println!(
            "\n== {mode}, condition {} ({n} searches) ==",
            condition.to_uppercase()
        );
        println!(
            "score: found {:.2} vs true {:.2} (medians); found/true median {:.2}; found - true median {:+.2}; found <= true {}",
            median(&found),
            median(&truth),
            median(&ratios),
            median(&diffs),
            pct(beat, n)
        );
        if condition == "a" {
            println!(
                "true capture: best {}, in top 3 {}; in stage 2's top 5 {} (median stage-2 rank {:.0}); family shortlisted {}, family in top 3 {}",
                pct(top1, n),
                pct(top3, n),
                pct(screen5, n),
                median(&screen_ranks),
                pct(family_shortlisted, n),
                pct(family_top3, n)
            );
        }
        println!("trim error: median {:.1} dB", median(&trim_errors));
        println!(
            "MR-STFT of the best vs the target: median {:.2} dB (another true rig: {:.2} dB)",
            median(&mrstft),
            median(&other)
        );
        println!(
            "cab right {}; reverb on/off right {}; delay on/off right {}; delay time within 20 ms {} (median error {:.0} ms); compressor on/off right {}; drive yes/no right {}; snippets with a tail in {} searches",
            pct(cab_right, cab_cases.len()),
            pct(reverb_right, n),
            pct(delay_right, n),
            pct(delay_close, delay_errors.len()),
            median(&delay_errors),
            pct(comp_right, n),
            pct(drive_right, n),
            tail_cases.len()
        );
        println!(
            "time per search: median {:.1} s, max {:.1} s; stages (median s): {}",
            median(&seconds),
            seconds.iter().copied().fold(0.0, f64::max),
            stages
                .iter()
                .map(|(k, v)| format!("{k} {:.1}", median(v)))
                .collect::<Vec<_>>()
                .join(", ")
        );
        summary.push(json!({
            "mode": mode, "condition": condition, "n": n,
            "found_median": median(&found), "true_median": median(&truth),
            "ratio_median": median(&ratios), "diff_median": median(&diffs),
            "found_le_true": beat,
            "true_capture_best": top1, "true_capture_top3": top3, "true_capture_screen_top5": screen5,
            "true_capture_screen_rank_median": median(&screen_ranks),
            "true_family_shortlisted": family_shortlisted, "true_family_top3": family_top3,
            "trim_error_median": median(&trim_errors),
            "mrstft_median": median(&mrstft), "other_rig_mrstft_median": median(&other),
            "cab_right": cab_right, "cab_cases": cab_cases.len(),
            "reverb_right": reverb_right, "delay_right": delay_right,
            "delay_time_within_20ms": delay_close, "delay_time_cases": delay_errors.len(),
            "delay_time_error_median_ms": median(&delay_errors),
            "compressor_right": comp_right, "drive_right": drive_right,
            "seconds_median": median(&seconds),
            "seconds_max": seconds.iter().copied().fold(0.0, f64::max),
            "stage_seconds_median": stages.iter().map(|(k, v)| (k.clone(), json!(median(v)))).collect::<serde_json::Map<_, _>>(),
        }));
    }
    println!("\ntotal {:.1} min", started.elapsed().as_secs_f64() / 60.0);
    std::fs::write(
        out_dir.join("summary.json"),
        serde_json::to_string_pretty(&json!({
            "options": options,
            "takes": takes.len(),
            "results": summary,
        }))
        .unwrap(),
    )
    .expect("summary");
    println!("wrote {}", out_dir.display());
}
