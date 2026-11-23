//! Zero-added-latency convolution: direct early taps and a partitioned FFT tail.
//! All plans, spectra, history, and scratch are prepared before playback.
//!
//! Two layouts, both without added latency:
//! - **live** (the default): one partition size (128), so every block costs
//!   the same and the audio callback never spikes;
//! - **offline** (convolvers built inside [`offline`]): partitions that grow
//!   along the IR (64, 512, 4096 samples), far cheaper per sample for long
//!   IRs, but the occasional large FFT lands on a single sample. For renders
//!   that are not real time (Tone Match's search), where only the total
//!   cost matters. The two agree to float rounding.
use rustfft::{Fft, FftPlanner, num_complex::Complex32};
use std::cell::Cell;
use std::sync::Arc;

const PARTITION: usize = 128;
const FFT_SIZE: usize = PARTITION * 2;

thread_local! {
    static OFFLINE: Cell<bool> = const { Cell::new(false) };
}

/// Runs `f` with every [`Convolver`] built on this thread (directly or by
/// preparing a rig) in the offline layout. Not for audio callbacks.
pub fn offline<T>(f: impl FnOnce() -> T) -> T {
    struct Restore(bool);
    impl Drop for Restore {
        fn drop(&mut self) {
            OFFLINE.with(|o| o.set(self.0));
        }
    }
    let _restore = Restore(OFFLINE.with(|o| o.replace(true)));
    f()
}

/// A convolver in the layout chosen where it was built (see [`offline`]).
pub struct Convolver(Layout);

// The live layout stays inline: it is the one an audio callback plays.
#[allow(clippy::large_enum_variant)]
enum Layout {
    Live(Live),
    Offline(Box<Offline>),
}

impl Convolver {
    pub fn new(impulse: &[f32]) -> Self {
        if OFFLINE.with(Cell::get) {
            Self::new_offline(impulse)
        } else {
            Self::new_live(impulse)
        }
    }

    /// The live layout, wherever it is built.
    pub fn new_live(impulse: &[f32]) -> Self {
        Self(Layout::Live(Live::new(impulse)))
    }

    /// The offline layout, wherever it is built.
    pub fn new_offline(impulse: &[f32]) -> Self {
        Self(Layout::Offline(Box::new(Offline::new(impulse))))
    }

    /// Clear history without rebuilding FFT plans or allocating on the callback.
    pub fn clear(&mut self) {
        match &mut self.0 {
            Layout::Live(c) => c.clear(),
            Layout::Offline(c) => c.clear(),
        }
    }

    #[inline]
    pub fn tick(&mut self, sample: f32) -> f32 {
        match &mut self.0 {
            Layout::Live(c) => c.tick(sample),
            Layout::Offline(c) => c.tick(sample),
        }
    }
}

struct Live {
    head: Vec<f32>,
    history: [f32; PARTITION],
    position: usize,
    filters: Vec<Vec<Complex32>>,
    spectra: Vec<Vec<Complex32>>,
    spectrum_position: usize,
    input: Vec<Complex32>,
    sum: Vec<Complex32>,
    scratch: Vec<Complex32>,
    overlap: [f32; PARTITION],
    tail: [f32; PARTITION],
    forward: Arc<dyn Fft<f32>>,
    inverse: Arc<dyn Fft<f32>>,
}

impl Live {
    fn clear(&mut self) {
        self.history.fill(0.0);
        self.position = 0;
        self.spectrum_position = 0;
        for spectrum in &mut self.spectra {
            spectrum.fill(Complex32::default());
        }
        self.input.fill(Complex32::default());
        self.sum.fill(Complex32::default());
        self.scratch.fill(Complex32::default());
        self.overlap.fill(0.0);
        self.tail.fill(0.0);
    }
    fn new(impulse: &[f32]) -> Self {
        let mut planner = FftPlanner::new();
        let forward = planner.plan_fft_forward(FFT_SIZE);
        let inverse = planner.plan_fft_inverse(FFT_SIZE);
        let scratch_len = forward
            .get_inplace_scratch_len()
            .max(inverse.get_inplace_scratch_len());
        let mut scratch = vec![Complex32::default(); scratch_len];
        let filters: Vec<_> = impulse
            .get(PARTITION..)
            .unwrap_or_default()
            .chunks(PARTITION)
            .map(|part| {
                let mut spectrum = vec![Complex32::default(); FFT_SIZE];
                for (frequency, sample) in spectrum.iter_mut().zip(part) {
                    frequency.re = *sample;
                }
                forward.process_with_scratch(&mut spectrum, &mut scratch);
                spectrum
            })
            .collect();
        Self {
            head: impulse[..impulse.len().min(PARTITION)].to_vec(),
            history: [0.0; PARTITION],
            position: 0,
            spectra: vec![vec![Complex32::default(); FFT_SIZE]; filters.len()],
            filters,
            spectrum_position: 0,
            input: vec![Complex32::default(); FFT_SIZE],
            sum: vec![Complex32::default(); FFT_SIZE],
            scratch,
            overlap: [0.0; PARTITION],
            tail: [0.0; PARTITION],
            forward,
            inverse,
        }
    }

    fn tick(&mut self, sample: f32) -> f32 {
        self.history[self.position] = sample;
        let mut output = self.tail[self.position];
        for (tap, coefficient) in self.head.iter().enumerate() {
            output += coefficient * self.history[(self.position + PARTITION - tap) % PARTITION];
        }
        self.input[self.position] = Complex32::new(sample, 0.0);
        self.position += 1;
        if self.position == PARTITION {
            self.position = 0;
            if !self.filters.is_empty() {
                self.finish_partition();
            }
        }
        output
    }

    fn finish_partition(&mut self) {
        self.input[PARTITION..].fill(Complex32::default());
        self.forward
            .process_with_scratch(&mut self.input, &mut self.scratch);
        self.spectra[self.spectrum_position].copy_from_slice(&self.input);
        self.sum.fill(Complex32::default());
        for (part, filter) in self.filters.iter().enumerate() {
            let spectrum = &self.spectra
                [(self.spectrum_position + self.spectra.len() - part) % self.spectra.len()];
            for ((sum, sample), coefficient) in self.sum.iter_mut().zip(spectrum).zip(filter) {
                *sum += sample * coefficient;
            }
        }
        self.inverse
            .process_with_scratch(&mut self.sum, &mut self.scratch);
        for i in 0..PARTITION {
            self.tail[i] = self.sum[i].re / FFT_SIZE as f32 + self.overlap[i];
            self.overlap[i] = self.sum[i + PARTITION].re / FFT_SIZE as f32;
        }
        self.spectrum_position = (self.spectrum_position + 1) % self.spectra.len();
    }
}

/// Direct taps at the start of the offline layout, and its first partition.
const OFFLINE_HEAD: usize = 64;
/// Each partition size is this many times the previous, up to the largest.
const OFFLINE_GROWTH: usize = 8;
const OFFLINE_LARGEST: usize = 4096;

/// One partition size of the offline layout: the IR from `start` in
/// partitions of `block`, each input block convolved once it is complete.
/// `start >= block`, so its output always lands in the future.
struct Level {
    block: usize,
    start: usize,
    filters: Vec<Vec<Complex32>>,
    /// The last `filters.len()` input blocks' spectra (a ring).
    spectra: Vec<Vec<Complex32>>,
    position: usize,
    buffer: Vec<Complex32>,
    sum: Vec<Complex32>,
    scratch: Vec<Complex32>,
    forward: Arc<dyn Fft<f32>>,
    inverse: Arc<dyn Fft<f32>>,
}

/// Non-uniformly partitioned convolution: direct taps for the first
/// [`OFFLINE_HEAD`] samples, then partitions of 64, 512 and 4096 samples.
struct Offline {
    /// The direct taps, reversed, so the head is one contiguous dot product
    /// with `recent`.
    head: Vec<f32>,
    /// The last `head.len()` inputs, twice over (`recent[i]` and
    /// `recent[i + head.len()]`), oldest first from `recent_position + 1`.
    recent: Vec<f32>,
    recent_position: usize,
    /// Input history (a ring, power-of-two length).
    input: Vec<f32>,
    /// Output accumulated ahead of time (a ring, power-of-two length).
    output: Vec<f32>,
    time: usize,
    levels: Vec<Level>,
}

impl Offline {
    fn new(impulse: &[f32]) -> Self {
        let mut planner = FftPlanner::new();
        let mut levels = Vec::new();
        let (mut start, mut block) = (OFFLINE_HEAD, OFFLINE_HEAD);
        while start < impulse.len() {
            let end = if block < OFFLINE_LARGEST {
                impulse.len().min(block * OFFLINE_GROWTH)
            } else {
                impulse.len()
            };
            let size = 2 * block;
            let forward = planner.plan_fft_forward(size);
            let inverse = planner.plan_fft_inverse(size);
            let mut scratch = vec![
                Complex32::default();
                forward
                    .get_inplace_scratch_len()
                    .max(inverse.get_inplace_scratch_len())
            ];
            let filters: Vec<Vec<Complex32>> = impulse[start..end]
                .chunks(block)
                .map(|part| {
                    let mut spectrum = vec![Complex32::default(); size];
                    for (frequency, sample) in spectrum.iter_mut().zip(part) {
                        frequency.re = *sample;
                    }
                    forward.process_with_scratch(&mut spectrum, &mut scratch);
                    spectrum
                })
                .collect();
            let parts = filters.len();
            levels.push(Level {
                block,
                start,
                spectra: vec![vec![Complex32::default(); size]; parts],
                filters,
                position: 0,
                buffer: vec![Complex32::default(); size],
                sum: vec![Complex32::default(); size],
                scratch,
                forward,
                inverse,
            });
            start += parts * block;
            block = (block * OFFLINE_GROWTH).min(OFFLINE_LARGEST);
        }
        let largest = levels.iter().map(|l| l.block).max().unwrap_or(1);
        let reach = levels
            .iter()
            .map(|l| l.start + l.block + 1)
            .max()
            .unwrap_or(1);
        let head: Vec<f32> = impulse[..impulse.len().min(OFFLINE_HEAD)]
            .iter()
            .rev()
            .copied()
            .collect();
        Self {
            recent: vec![0.0; 2 * head.len()],
            recent_position: 0,
            head,
            input: vec![0.0; largest.max(OFFLINE_HEAD).next_power_of_two()],
            output: vec![0.0; reach.next_power_of_two()],
            time: 0,
            levels,
        }
    }

    fn clear(&mut self) {
        self.recent.fill(0.0);
        self.recent_position = 0;
        self.input.fill(0.0);
        self.output.fill(0.0);
        self.time = 0;
        for level in &mut self.levels {
            for spectrum in &mut level.spectra {
                spectrum.fill(Complex32::default());
            }
            level.position = 0;
        }
    }

    fn tick(&mut self, sample: f32) -> f32 {
        let (in_mask, out_mask) = (self.input.len() - 1, self.output.len() - 1);
        let t = self.time;
        self.input[t & in_mask] = sample;
        let slot = &mut self.output[t & out_mask];
        let mut output = *slot;
        *slot = 0.0;
        let taps = self.head.len();
        if taps > 0 {
            // recent[p + 1 ..= p + taps] holds x[t - taps + 1 ..= t].
            let p = self.recent_position;
            self.recent[p] = sample;
            self.recent[p + taps] = sample;
            let window = &self.recent[p + 1..=p + taps];
            output += window
                .iter()
                .zip(&self.head)
                .map(|(x, h)| x * h)
                .sum::<f32>();
            self.recent_position = (p + 1) % taps;
        }
        let next = t + 1;
        for level in &mut self.levels {
            if !next.is_multiple_of(level.block) {
                continue;
            }
            let block = level.block;
            let first = next - block;
            for (i, value) in level.buffer.iter_mut().enumerate() {
                *value = if i < block {
                    Complex32::new(self.input[(first + i) & in_mask], 0.0)
                } else {
                    Complex32::default()
                };
            }
            level
                .forward
                .process_with_scratch(&mut level.buffer, &mut level.scratch);
            let parts = level.spectra.len();
            level.spectra[level.position].copy_from_slice(&level.buffer);
            level.sum.fill(Complex32::default());
            for (part, filter) in level.filters.iter().enumerate() {
                let spectrum = &level.spectra[(level.position + parts - part) % parts];
                for ((sum, x), h) in level.sum.iter_mut().zip(spectrum).zip(filter) {
                    *sum += x * h;
                }
            }
            level
                .inverse
                .process_with_scratch(&mut level.sum, &mut level.scratch);
            let scale = 1.0 / (2 * block) as f32;
            let base = first + level.start;
            for (i, value) in level.sum.iter().enumerate() {
                self.output[(base + i) & out_mask] += value.re * scale;
            }
            level.position = (level.position + 1) % parts;
        }
        self.time = next;
        output
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn agrees_with_direct_fir_across_all_partition_boundaries() {
        for length in [1, 127, 128, 129, 255, 256, 257, 1200, 9600] {
            let impulse: Vec<_> = (0..length)
                .map(|i| (i as f32 * 1.71).sin() * (-0.003 * i as f32).exp() * 0.1)
                .collect();
            let input: Vec<_> = (0..1800).map(|i| (i as f32 * 0.319).sin() * 0.3).collect();
            let mut convolver = Convolver::new(&impulse);
            for n in 0..input.len() + length {
                let actual = convolver.tick(input.get(n).copied().unwrap_or(0.0));
                let expected: f32 = impulse
                    .iter()
                    .enumerate()
                    .filter_map(|(k, h)| n.checked_sub(k).and_then(|i| input.get(i)).map(|x| x * h))
                    .sum();
                assert!(
                    (actual - expected).abs() < 2e-5,
                    "IR {length}, frame {n}: {actual} != {expected}"
                );
            }
        }
    }

    fn direct(impulse: &[f32], input: &[f32], n: usize) -> f32 {
        impulse
            .iter()
            .enumerate()
            .filter_map(|(k, h)| n.checked_sub(k).and_then(|i| input.get(i)).map(|x| x * h))
            .sum()
    }

    #[test]
    fn offline_layout_agrees_with_direct_fir_at_every_partition_edge() {
        for length in [1, 63, 64, 65, 511, 512, 513, 4095, 4096, 4097, 9000] {
            let impulse: Vec<_> = (0..length)
                .map(|i| (i as f32 * 1.71).sin() * (-0.0005 * i as f32).exp() * 0.05)
                .collect();
            let input: Vec<_> = (0..12_000)
                .map(|i| (i as f32 * 0.319).sin() * 0.3)
                .collect();
            let mut convolver = Convolver::new_offline(&impulse);
            for n in 0..input.len() + length {
                let actual = convolver.tick(input.get(n).copied().unwrap_or(0.0));
                if n % 3 == 0 || n % 64 < 2 {
                    let expected = direct(&impulse, &input, n);
                    assert!(
                        (actual - expected).abs() < 1e-4,
                        "IR {length}, frame {n}: {actual} != {expected}"
                    );
                }
            }
        }
    }

    /// The offline layout plays a half-second cab IR as the live one does
    /// (to float rounding), also after `clear`.
    #[test]
    fn offline_layout_matches_the_live_layout() {
        let impulse: Vec<_> = (0..24_000)
            .map(|i| {
                ((i as f32 * 0.37).sin() + 0.3 * (i as f32 * 2.1).cos())
                    * (-0.0004 * i as f32).exp()
                    * 0.05
            })
            .collect();
        let input: Vec<_> = (0..60_000)
            .map(|i| (i as f32 * 0.011).sin() * (i as f32 * 0.0007).cos() * 0.4)
            .collect();
        let mut live = Convolver::new_live(&impulse);
        let mut offline = offline(|| Convolver::new(&impulse));
        assert!(matches!(offline.0, Layout::Offline(_)));
        assert!(matches!(Convolver::new(&impulse).0, Layout::Live(_)));
        for round in 0..2 {
            let mut worst = 0.0f32;
            for x in &input {
                worst = worst.max((live.tick(*x) - offline.tick(*x)).abs());
            }
            assert!(worst < 2e-5, "round {round}: worst difference {worst}");
            live.clear();
            offline.clear();
        }
    }

    #[test]
    fn preserves_late_reflections_without_adding_latency() {
        let mut impulse = vec![0.0; 9600];
        impulse[0] = 1.0;
        impulse[2400] = 0.5;
        impulse[9599] = -0.2;
        let mut c = Convolver::new(&impulse);
        for (i, expected) in impulse.iter().enumerate() {
            assert!((c.tick(if i == 0 { 1.0 } else { 0.0 }) - expected).abs() < 1e-6);
        }
    }
}
