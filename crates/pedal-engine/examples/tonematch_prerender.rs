//! Tone Match, milestone 2c: builds the pre-render cache
//! (`tone_match::prerender`): the standard clean DI through every amp
//! capture at a few levels and every drive → amp pair, without a cab.
//! Incremental: only missing or stale units are rendered. Run it under
//! `nice -n 19`.
//!
//! cargo run --release --example tonematch_prerender -- --cache DIR
//!     [--threads 6] [--amps-only] [--amps N] [--drives N] [--full]
//!     [--di WAV]
use pedal_engine::tone_match::{
    Library,
    prerender::{BuildOptions, PrerenderCache},
};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::AtomicBool;
use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let value = |flag: &str| {
        args.iter()
            .position(|a| a == flag)
            .and_then(|i| args.get(i + 1).cloned())
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let dir = PathBuf::from(value("--cache").expect("--cache DIR"));
    let mut library = Library::scan(&root.join("data/models"), &root.join("data/irs"));
    // `--amps N` / `--drives N`: the first N of each (development).
    let limit = |flag: &str| value(flag).and_then(|v| v.parse::<usize>().ok());
    if limit("--amps").is_some() || limit("--drives").is_some() {
        let (mut amps, mut drives) = (0, 0);
        let (max_amps, max_drives) = (
            limit("--amps").unwrap_or(usize::MAX),
            limit("--drives").unwrap_or(usize::MAX),
        );
        library.captures.retain(|c| {
            let (n, max) = if c.drive {
                (&mut drives, max_drives)
            } else {
                (&mut amps, max_amps)
            };
            *n += 1;
            *n <= max
        });
    }
    let mut options = BuildOptions::new(value("--di").map_or_else(
        || root.join("data/test-audio/guitarjam-184.wav"),
        PathBuf::from,
    ));
    options.threads = value("--threads").and_then(|v| v.parse().ok()).unwrap_or(6);
    options.drives = !args.iter().any(|a| a == "--amps-only");
    if args.iter().any(|a| a == "--full") {
        options.settings.nam_quality = 1;
    }
    let amps = library.captures.iter().filter(|c| !c.drive).count();
    let drives = library.captures.len() - amps;
    println!(
        "library: {amps} amps, {drives} drives; settings {:?}; {} threads",
        options.settings, options.threads
    );
    let cache = PrerenderCache::open(&dir).expect("cache dir");
    let started = Instant::now();
    let last = Mutex::new(0usize);
    let never = AtomicBool::new(false);
    let report = cache
        .build(
            &library,
            &options,
            &|p| {
                let mut last = last.lock().unwrap();
                let step = (p.total / 50).max(1);
                if p.done >= *last + step || p.done == p.total {
                    *last = p.done;
                    let elapsed = started.elapsed().as_secs_f64();
                    println!(
                        "{:5}/{} units ({} rendered) {:.0} s",
                        p.done, p.total, p.rendered, elapsed
                    );
                }
            },
            &never,
        )
        .expect("build");
    println!(
        "built: {} units, {} rendered now ({} renders), {} fresh; {:.1} s; {:.1} MB in {}",
        report.units,
        report.rendered,
        report.renders,
        report.fresh,
        report.seconds,
        report.bytes as f64 / 1e6,
        dir.display()
    );
    std::fs::write(
        dir.join("build-report.json"),
        serde_json::to_string_pretty(&serde_json::json!({
            "report": report, "threads": options.threads, "amps": amps, "drives": drives,
        }))
        .unwrap(),
    )
    .expect("report");
}
