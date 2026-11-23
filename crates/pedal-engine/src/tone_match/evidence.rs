//! Tone Match: is there a reverb or a delay in the target at all?
//!
//! The search switches a time effect on only when the target shows it
//! compared with the same rig rendered dry (no reverb, no delay) on the
//! player's DI. Without that evidence the score alone would switch effects on
//! to shape the dynamics part, which is how milestone 2 got reverb on/off
//! right only half the time (docs/tone-match-plan.md, "Milestone 2b").
//!
//! - **With a clean stop** in a snippet, the tail decides: the target's tail
//!   level above the dry render's at the same stop ([`TAIL_EXCESS_DB`]), and
//!   an echo in the target's tail that the dry tail lacks.
//! - **Without one**, the notes decide: the target's notes decay slower than
//!   the dry render's ([`DECAY_EXCESS_DB_PER_S`]) while the level between
//!   them sits higher ([`FLOOR_EXCESS_DB`]) for a reverb; a repeat in the
//!   target's envelope at a lag where the dry render's has none
//!   ([`ECHO_EXCESS`]) for a delay.

use super::{ENVELOPE_FLOOR_DB, Features, OFFSET_SEARCH_SECONDS, candidate_tail};
use serde::Serialize;

/// A tail this much louder than the dry render's (dB, mean over the lags
/// both have) shows a time effect.
pub const TAIL_EXCESS_DB: f32 = 4.0;
/// Notes decaying this much slower than the dry render's (dB/s, median over
/// snippets)...
pub const DECAY_EXCESS_DB_PER_S: f32 = 8.0;
/// ...while the envelope's 10th percentile is this much higher (dB) show a
/// reverb. Both are strict: on dev takes without a stop (4 takes outside the
/// evaluation's 12, 64 cases) a reverb hardly moved either against the true
/// rig rendered dry (the base's gate keeps the gaps quiet), while a wrong
/// amp moved both by up to 10 dB/s and 10 dB.
pub const FLOOR_EXCESS_DB: f32 = 4.0;
/// A repeat this much stronger (normalized autocorrelation of the dB
/// envelope) than the dry render's at the same lag shows a delay. On those
/// dev cases no delay-free target reached 0.17 against its own rig dry; a
/// wrong amp reached 0.3 at times, which the score check then has to catch.
pub const ECHO_EXCESS: f32 = 0.25;
/// Lags searched for repeats (ms); shorter lags mostly showed differences
/// between amps' envelopes, not echoes.
const ECHO_LAGS_MS: (usize, usize) = (100, 1_200);

/// What the target shows against the dry render.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct EffectEvidence {
    /// Snippets with a clean stop in the target.
    pub tails: usize,
    /// The target's tail level above the dry render's (dB, median over
    /// snippets with a stop).
    pub tail_excess_db: Option<f32>,
    /// An echo in the target's tails that the dry tails lack (ms).
    pub tail_echo_ms: Option<f32>,
    /// How much slower the target's notes decay (dB/s, median).
    pub decay_excess_db_per_s: Option<f32>,
    /// How much higher the target's envelope floor (10th percentile) sits
    /// (dB, median).
    pub floor_excess_db: Option<f32>,
    /// The strongest repeat in the target's envelope beyond the dry
    /// render's: (lag ms, autocorrelation excess).
    pub envelope_echo: Option<(f32, f32)>,
    /// The verdicts.
    pub reverb: bool,
    /// A delay, at this time (ms).
    pub delay_ms: Option<f32>,
}

fn median(mut values: Vec<f32>) -> Option<f32> {
    if values.is_empty() {
        return None;
    }
    values.sort_by(f32::total_cmp);
    Some(values[values.len() / 2])
}

/// Normalized autocorrelation of a dB envelope (1 ms steps, floored at
/// [`ENVELOPE_FLOOR_DB`], mean removed) at lags `ECHO_LAGS_MS`, index 0 at the
/// first lag; empty if the envelope is too short.
fn envelope_autocorrelation(env: &[f32]) -> Vec<f32> {
    let n = env.len();
    let (first, last) = ECHO_LAGS_MS;
    let last = last.min(n / 2);
    if last <= first {
        return Vec::new();
    }
    let floored: Vec<f32> = env.iter().map(|v| v.max(ENVELOPE_FLOOR_DB)).collect();
    let mean = floored.iter().sum::<f32>() / n as f32;
    let d: Vec<f32> = floored.iter().map(|v| v - mean).collect();
    (first..=last)
        .map(|lag| {
            let (mut num, mut a, mut b) = (0.0f64, 0.0f64, 0.0f64);
            for i in 0..n - lag {
                num += f64::from(d[i] * d[i + lag]);
                a += f64::from(d[i] * d[i]);
                b += f64::from(d[i + lag] * d[i + lag]);
            }
            (num / (a * b).sqrt().max(1e-9)) as f32
        })
        .collect()
}

/// The strongest local peak of `target - dry` autocorrelation over the
/// snippets (averaged lag by lag): (lag ms, excess).
fn envelope_echo(targets: &[&Features], dry: &[&Features]) -> Option<(f32, f32)> {
    let mut sum: Vec<f32> = Vec::new();
    let mut count: Vec<usize> = Vec::new();
    for (t, d) in targets.iter().zip(dry) {
        let (a, b) = (
            envelope_autocorrelation(&t.envelope_db),
            envelope_autocorrelation(&d.envelope_db),
        );
        let n = a.len().min(b.len());
        if sum.len() < n {
            sum.resize(n, 0.0);
            count.resize(n, 0);
        }
        for i in 0..n {
            sum[i] += a[i] - b[i];
            count[i] += 1;
        }
    }
    let excess: Vec<f32> = sum
        .iter()
        .zip(&count)
        .map(|(s, c)| s / (*c).max(1) as f32)
        .collect();
    (1..excess.len().saturating_sub(1))
        .filter(|&i| excess[i] >= excess[i - 1] && excess[i] >= excess[i + 1])
        .max_by(|&a, &b| excess[a].total_cmp(&excess[b]))
        .map(|i| ((ECHO_LAGS_MS.0 + i) as f32, excess[i]))
}

/// The evidence for a reverb and a delay in `targets` (the target's
/// snippets) against `dry` (the same snippets rendered without time
/// effects), snippet by snippet.
pub fn effect_evidence(targets: &[Features], dry: &[Features]) -> EffectEvidence {
    let pairs: Vec<(&Features, &Features)> = targets.iter().zip(dry).collect();
    let mut tail_excess = Vec::new();
    let mut echoes = Vec::new();
    for (t, d) in &pairs {
        let Some(tail) = &t.tail else { continue };
        let other = candidate_tail(&d.envelope_db, tail.offset_seconds, OFFSET_SEARCH_SECONDS);
        let both: Vec<f32> = tail
            .levels_db
            .iter()
            .zip(&other.levels_db)
            .filter_map(|(a, b)| Some(a.as_ref()? - b.as_ref()?))
            .collect();
        if !both.is_empty() {
            tail_excess.push(both.iter().sum::<f32>() / both.len() as f32);
        }
        // Repeats shorter than the shortest lag searched in the envelope are
        // a reverb's or the note's own ringing more often than a delay (in
        // milestone 2b's first run, a 70 ms "echo" in a reverb's tail hid
        // the reverb).
        if let Some((lag, strength)) = tail.echo
            && lag * 1000.0 >= ECHO_LAGS_MS.0 as f32
        {
            let matched = other
                .echo
                .is_some_and(|(l, r)| (l / lag).log2().abs() < 0.2 && strength - r < ECHO_EXCESS);
            if !matched {
                echoes.push(lag * 1000.0);
            }
        }
    }
    let tails = pairs.iter().filter(|(t, _)| t.tail.is_some()).count();
    let decay: Vec<f32> = pairs
        .iter()
        .filter_map(|(t, d)| Some(t.dynamics.sustain_db_per_s? - d.dynamics.sustain_db_per_s?))
        .collect();
    let floor: Vec<f32> = pairs
        .iter()
        .map(|(t, d)| t.dynamics.percentiles_db[0] - d.dynamics.percentiles_db[0])
        .collect();
    let (ts, ds): (Vec<&Features>, Vec<&Features>) = pairs.iter().copied().unzip();
    let envelope_echo = envelope_echo(&ts, &ds);
    let tail_excess_db = median(tail_excess);
    let tail_echo_ms = median(echoes);
    let decay_excess_db_per_s = median(decay);
    let floor_excess_db = median(floor);
    let reverb = match tail_excess_db {
        Some(excess) => excess >= TAIL_EXCESS_DB && tail_echo_ms.is_none(),
        None => {
            decay_excess_db_per_s.is_some_and(|d| d >= DECAY_EXCESS_DB_PER_S)
                && floor_excess_db.is_some_and(|f| f >= FLOOR_EXCESS_DB)
        }
    };
    let delay_ms = if tails > 0 {
        tail_echo_ms
    } else {
        envelope_echo
            .filter(|(_, excess)| *excess >= ECHO_EXCESS)
            .map(|(lag, _)| lag)
    };
    EffectEvidence {
        tails,
        tail_excess_db,
        tail_echo_ms,
        decay_excess_db_per_s,
        floor_excess_db,
        envelope_echo,
        reverb,
        delay_ms,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tone_match::RATE;

    const HZ: f32 = RATE as f32;

    /// Notes every 0.35 s for 1.5 s, then a dead stop and near silence
    /// until 2.8 s.
    fn dry() -> Vec<f32> {
        let n = (2.8 * HZ) as usize;
        let stop = (1.5 * HZ) as usize;
        let mut out = vec![0.0f32; n];
        let mut start = 0;
        let mut k = 0;
        while start < stop {
            let f = [110.0f32, 146.8, 196.0, 164.8][k % 4];
            for (j, o) in out[start..stop].iter_mut().enumerate() {
                let t = j as f32 / HZ;
                let mut v = 0.0;
                for h in 1..8 {
                    v += (std::f32::consts::TAU * f * h as f32 * t).sin() / h as f32;
                }
                *o += 0.2 * v * (-t * 1.5).exp();
            }
            start += (0.35 * HZ) as usize;
            k += 1;
        }
        // A 5 ms fade at the stop.
        let fade = (0.005 * HZ) as usize;
        for i in 0..fade {
            out[stop - fade + i] *= 1.0 - i as f32 / fade as f32;
        }
        let mut state = 0x1234_5678u32;
        for o in &mut out {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            *o += 1e-5 * (state as f32 / u32::MAX as f32 - 0.5);
        }
        out
    }

    /// `x` plus a diffuse tail: noise shaped by the signal's level, decaying
    /// at 60 dB per `decay` seconds, `mix` of the level.
    fn reverberant(x: &[f32], decay: f32, mix: f32) -> Vec<f32> {
        let rate = (-6.9 / (decay * HZ)).exp();
        let mut level = 0.0f32;
        let mut state = 0x9E37_79B9u32;
        x.iter()
            .map(|&v| {
                level = (level * rate).max(v.abs());
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                let noise = state as f32 / u32::MAX as f32 - 0.5;
                v + mix * 2.0 * level * noise
            })
            .collect()
    }

    /// `x` with repeats `seconds` apart, each `gain` times the last.
    fn echoed(x: &[f32], seconds: f32, gain: f32) -> Vec<f32> {
        let lag = (seconds * HZ) as usize;
        let mut out = x.to_vec();
        for i in lag..out.len() {
            out[i] += gain * out[i - lag];
        }
        out
    }

    fn evidence(target: &[f32], dry: &[f32]) -> EffectEvidence {
        effect_evidence(&[Features::analyze(target)], &[Features::analyze(dry)])
    }

    #[test]
    fn the_same_rig_shows_no_effects() {
        let x = dry();
        let e = evidence(&x, &x);
        assert_eq!(e.tails, 1, "{e:?}");
        assert!(!e.reverb && e.delay_ms.is_none(), "{e:?}");
    }

    #[test]
    fn a_tail_louder_than_the_dry_rigs_shows_a_reverb() {
        let x = dry();
        let e = evidence(&reverberant(&x, 1.5, 0.3), &x);
        assert_eq!(e.tails, 1, "{e:?}");
        assert!(e.tail_excess_db.unwrap() >= TAIL_EXCESS_DB, "{e:?}");
        assert!(e.reverb && e.delay_ms.is_none(), "{e:?}");
    }

    #[test]
    fn repeats_in_the_tail_show_a_delay_at_their_time() {
        let x = dry();
        let e = evidence(&echoed(&x, 0.3, 0.35), &x);
        assert_eq!(e.tails, 1, "{e:?}");
        let time = e.delay_ms.expect("a delay");
        assert!((time - 300.0).abs() < 15.0, "{e:?}");
        assert!(!e.reverb, "{e:?}");
    }

    #[test]
    fn without_a_stop_only_strong_differences_count() {
        // The notes go on to the end: no tail to read.
        let x: Vec<f32> = dry().into_iter().take((1.45 * HZ) as usize).collect();
        assert_eq!(evidence(&x, &x).tails, 0);
        let e = evidence(&reverberant(&x, 0.4, 0.05), &x);
        assert!(!e.reverb && e.delay_ms.is_none(), "{e:?}");
    }
}
