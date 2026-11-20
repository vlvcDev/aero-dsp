//! Tone Lab listening pack: runs a shape search for some goals on a take and
//! writes the original and every candidate tone, level-matched, as plain WAV
//! files, plus blind A/B pairs whose answers are in a separate key.
//!
//! tonelab_listen ENGINE_STATE.json TAKE.wav OUT_DIR [strong] GOAL...
//!
//! A goal is an attribute and + or -: `mud-`, `brightness+`, `boom-`.
//! Attributes: boom, body, mud, honk, bite, fizz, brightness.
use pedal_engine::{
    EngineState,
    audio_file::{AudioFile, resample, write_float_wav},
    tone_lab::{self, Attribute, Goal, Strength, ToneLab, match_loudness},
};
use std::{fmt::Write as _, path::Path};

const WORDS: [(&str, &str, &str); 7] = [
    ("boom", "tighter", "boomier"),
    ("body", "thinner", "thicker"),
    ("mud", "clearer", "muddier"),
    ("honk", "more scooped", "more mid-forward"),
    ("bite", "smoother", "more biting"),
    ("fizz", "less fizzy", "fizzier"),
    ("brightness", "darker", "brighter"),
];

fn slug(label: &str) -> String {
    let mut out = String::new();
    for c in label.chars() {
        if c.is_ascii_alphanumeric() || c == '-' || c == '.' {
            out.push(c);
        } else if !out.ends_with('_') {
            out.push('_');
        }
    }
    out.trim_matches('_').chars().take(60).collect()
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let state: EngineState =
        serde_json::from_str(&std::fs::read_to_string(&a[1]).expect("state")).expect("json");
    let audio = AudioFile::load(Path::new(&a[2])).expect("take");
    let take = resample(&audio.mono(), 1, audio.sample_rate, tone_lab::RATE).expect("resample");
    let out = Path::new(&a[3]);
    let strong = a.get(4).is_some_and(|s| s == "strong");
    let goals: Vec<Goal> = a[if strong { 5 } else { 4 }..]
        .iter()
        .map(|g| {
            let (name, sign) = g.split_at(g.len() - 1);
            let index = WORDS.iter().position(|w| w.0 == name).expect("attribute");
            Goal {
                attribute: Attribute::ALL[index],
                direction: if sign == "+" { 1 } else { -1 },
            }
        })
        .collect();
    std::fs::create_dir_all(out.join("blind")).expect("out dir");
    let lab = ToneLab::open(&state, &take).expect("open");
    let base = lab.base_output().to_vec();
    let write = |path: &Path, audio: &[[f32; 2]]| {
        write_float_wav(path, 2, tone_lab::RATE, audio.iter().flatten().copied()).expect("write")
    };
    write(&out.join("00-original.wav"), &base);
    let shaped = lab
        .shape(
            &goals,
            if strong {
                Strength::Strong
            } else {
                Strength::Subtle
            },
        )
        .expect("shape");
    let wanted: Vec<&str> = goals
        .iter()
        .map(|g| {
            let w = WORDS[g.attribute as usize];
            if g.direction > 0 { w.2 } else { w.1 }
        })
        .collect();
    let b = lab.base_attributes;
    let mut readme = format!(
        "Take: {}, {:.0}–{:.0} s. Asked for: {} ({}).\n\
         {} settings estimated, {} rendered, {:.1} s.\n\
         Every file is level-matched to 00-original.wav (BS.1770 loudness), so differences are tone, not volume.\n\n",
        Path::new(&a[2]).file_name().unwrap().to_string_lossy(),
        lab.start_seconds,
        lab.start_seconds + lab.seconds(),
        wanted.join(", "),
        if strong { "strong" } else { "subtle" },
        shaped.estimated,
        shaped.rendered,
        shaped.milliseconds / 1e3
    );
    let mut key = String::from(
        "Answer key: which file in each pair is the CANDIDATE (the other is the original).\n\n",
    );
    let mut questions = String::new();
    for (n, c) in shaped.candidates.iter().enumerate() {
        let next = tone_lab::apply(lab.base(), &c.changes).expect("apply");
        let e = lab.evaluate(&next).expect("evaluate");
        let matched = match_loudness(&e.output, &base);
        let file = format!("{:02}-{}.wav", n + 1, slug(&c.label));
        write(&out.join(&file), &matched);
        let _ = writeln!(readme, "{file}  {}  {}", c.label, c.tags.join(", "));
        for step in &c.steps {
            let _ = writeln!(readme, "  {step}");
        }
        for (attribute, words) in Attribute::ALL.iter().zip(WORDS) {
            let moved = attribute.steps(&b, &c.attributes);
            let goal = goals.iter().position(|g| g.attribute == *attribute);
            if goal.is_some() || moved.abs() >= 1.0 {
                let _ = writeln!(
                    readme,
                    "    {:<10} {:+.1} steps{}",
                    words.0,
                    moved,
                    goal.map(|i| format!("  (goal reached {:.0}%)", 100.0 * c.progress[i]))
                        .unwrap_or_default()
                );
            }
        }
        readme.push('\n');
        let pair = n + 1;
        let fix_is_a = c
            .label
            .bytes()
            .fold(7u32, |h, x| h.wrapping_mul(31) ^ u32::from(x))
            % 2
            == 0;
        let (first, second) = if fix_is_a {
            (&matched, &base)
        } else {
            (&base, &matched)
        };
        write(&out.join(format!("blind/pair{pair:02}-A.wav")), first);
        write(&out.join(format!("blind/pair{pair:02}-B.wav")), second);
        let _ = writeln!(
            questions,
            "pair{pair:02}: which is {}?  A / B / can't tell",
            wanted.join(" and ")
        );
        let _ = writeln!(
            key,
            "pair{pair:02}: candidate is {}  ({})",
            if fix_is_a { "A" } else { "B" },
            c.label
        );
    }
    std::fs::write(out.join("README.txt"), &readme).expect("readme");
    std::fs::write(out.join("blind/ANSWER-KEY.txt"), key).expect("key");
    std::fs::write(out.join("blind/QUESTIONS.txt"), questions).expect("questions");
    println!("{readme}");
}
