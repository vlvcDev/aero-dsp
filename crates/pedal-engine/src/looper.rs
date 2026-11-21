//! The looper stage: count-in click, record, play, overdub. It runs after the
//! effects, either inside `EffectChainProcessor` or as `LooperProcessor`.

use crate::dsp::MonoProcessor;
use crate::effects::{EffectsParameters, LooperMode};
use std::f32::consts::TAU;
use std::sync::Arc;

pub struct Looper {
    sample_rate: f32,
    looper_right: Vec<f32>,
    looper_buffer: Vec<f32>,
    looper_position: usize,
    looper_length: usize,
    previous_looper_mode: LooperMode,
    looper_generation: u64,
    count_in_remaining: usize,
    count_in_elapsed: usize,
    looper_target_length: usize,
}

impl Looper {
    pub fn new(sample_rate: u32, max_loop_seconds: usize) -> Self {
        Self {
            sample_rate: sample_rate as f32,
            looper_right: vec![0.0; sample_rate as usize * max_loop_seconds],
            looper_buffer: vec![0.0; sample_rate as usize * max_loop_seconds],
            looper_position: 0,
            looper_length: 0,
            previous_looper_mode: LooperMode::Stopped,
            looper_generation: 0,
            count_in_remaining: 0,
            count_in_elapsed: 0,
            looper_target_length: 0,
        }
    }

    pub fn process(
        &mut self,
        parameters: &EffectsParameters,
        samples: &mut [f32],
        mut right: Option<&mut [f32]>,
    ) {
        let (_, bpm, bars, generation) = parameters.looper_schedule();
        if generation != self.looper_generation {
            self.looper_generation = generation;
            let frames_per_beat = (self.sample_rate * 60.0 / bpm.max(30) as f32).round() as usize;
            self.count_in_remaining = frames_per_beat * 4;
            self.count_in_elapsed = 0;
            self.looper_target_length =
                (frames_per_beat * 4 * bars as usize).min(self.looper_buffer.len());
        }
        let frames_per_beat = (self.sample_rate * 60.0 / bpm.max(30) as f32).round() as usize;
        let click_frames = (self.sample_rate * 0.030) as usize;
        let mut previous = self.previous_looper_mode;
        for (i, sample) in samples.iter_mut().enumerate() {
            let mode = parameters.looper_mode();
            if mode == LooperMode::CountIn {
                let beat_frame = self.count_in_elapsed % frames_per_beat.max(1);
                if beat_frame < click_frames {
                    let beat = self.count_in_elapsed / frames_per_beat.max(1);
                    let frequency = if beat == 0 { 1_760.0 } else { 1_180.0 };
                    let envelope = 1.0 - beat_frame as f32 / click_frames as f32;
                    let click = (TAU * frequency * beat_frame as f32 / self.sample_rate).sin()
                        * envelope
                        * 0.18;
                    *sample += click;
                    if let Some(r) = right.as_deref_mut() {
                        r[i] += click;
                    }
                }
                self.count_in_elapsed += 1;
                self.count_in_remaining = self.count_in_remaining.saturating_sub(1);
                if self.count_in_remaining == 0 {
                    parameters.set_looper_mode(LooperMode::Recording);
                }
                previous = LooperMode::CountIn;
                continue;
            }
            if mode == LooperMode::Recording && previous != LooperMode::Recording {
                self.looper_position = 0;
                self.looper_length = 0;
            }
            if mode == LooperMode::Playing || mode == LooperMode::Overdubbing {
                if self.looper_length > 0 {
                    self.looper_position %= self.looper_length;
                } else {
                    self.looper_position = 0;
                }
            }
            match mode {
                LooperMode::Recording => {
                    self.looper_buffer[self.looper_position] = *sample;
                    self.looper_right[self.looper_position] =
                        right.as_deref().map_or(*sample, |r| r[i]);
                    self.looper_position += 1;
                    self.looper_length = self.looper_length.max(self.looper_position);
                    if self.looper_position == self.looper_buffer.len() {
                        self.looper_position = 0;
                        self.looper_length = self.looper_buffer.len();
                    }
                    if self.looper_target_length > 0
                        && self.looper_length >= self.looper_target_length
                    {
                        self.looper_position = 0;
                        parameters.set_looper_mode(LooperMode::Playing);
                    }
                }
                LooperMode::Playing if self.looper_length > 0 => {
                    *sample += self.looper_buffer[self.looper_position];
                    if let Some(r) = right.as_deref_mut() {
                        r[i] += self.looper_right[self.looper_position];
                    }
                    self.looper_position = (self.looper_position + 1) % self.looper_length;
                }
                LooperMode::Overdubbing if self.looper_length > 0 => {
                    let loop_sample = self.looper_buffer[self.looper_position];
                    self.looper_buffer[self.looper_position] = loop_sample + *sample * 0.5;
                    *sample += loop_sample;
                    if let Some(r) = right.as_deref_mut() {
                        let previous = self.looper_right[self.looper_position];
                        self.looper_right[self.looper_position] += r[i] * 0.5;
                        r[i] += previous;
                    }
                    self.looper_position = (self.looper_position + 1) % self.looper_length;
                }
                _ => {}
            }
            previous = mode;
        }
        self.previous_looper_mode = previous;
    }
}

const BLOCK: usize = 1024;

/// Runs an inner processor, then the looper on its output.
pub struct LooperProcessor<P> {
    inner: P,
    parameters: Arc<EffectsParameters>,
    looper: Looper,
    left: Vec<f32>,
    right: Vec<f32>,
}

impl<P> LooperProcessor<P> {
    pub fn new(
        inner: P,
        parameters: Arc<EffectsParameters>,
        sample_rate: u32,
        max_loop_seconds: usize,
    ) -> Self {
        Self {
            inner,
            parameters,
            looper: Looper::new(sample_rate, max_loop_seconds),
            left: vec![0.0; BLOCK],
            right: vec![0.0; BLOCK],
        }
    }
}

impl<P: MonoProcessor> MonoProcessor for LooperProcessor<P> {
    fn dry_wet_alignment(&self) -> Option<nam_bridge::alignment::AlignmentEstimate> {
        self.inner.dry_wet_alignment()
    }
    fn discontinuity(&mut self) {
        self.inner.discontinuity();
    }
    fn process(&mut self, samples: &mut [f32]) {
        for chunk in samples.chunks_mut(BLOCK) {
            self.inner.process(chunk);
            self.looper.process(&self.parameters, chunk, None);
        }
    }
    fn process_stereo(&mut self, samples: &mut [f32], output: &mut [[f32; 2]]) {
        for (input, out) in samples.chunks_mut(BLOCK).zip(output.chunks_mut(BLOCK)) {
            self.inner.process_stereo(input, out);
            let n = input.len().min(out.len());
            let left = &mut self.left[..n];
            let right = &mut self.right[..n];
            for (i, f) in out[..n].iter().enumerate() {
                left[i] = f[0];
                right[i] = f[1];
            }
            self.looper.process(&self.parameters, left, Some(right));
            for (i, f) in out[..n].iter_mut().enumerate() {
                *f = [left[i], right[i]];
            }
        }
    }
    fn model_metadata(&self) -> Option<nam_bridge::ModelMetadata> {
        self.inner.model_metadata()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::EngineState;
    use crate::dsp::Passthrough;
    use crate::effects::EffectChainProcessor;

    fn params() -> Arc<EffectsParameters> {
        let p = Arc::new(EffectsParameters::from_state(&EngineState::default()));
        p.start_quantized_loop(120, 1);
        p
    }

    fn input(n: usize) -> Vec<f32> {
        (0..n).map(|i| ((i as f32) * 0.013).sin() * 0.3).collect()
    }

    #[test]
    fn matches_chain_looper_mono() {
        let (pa, pb) = (params(), params());
        let mut chain = EffectChainProcessor::new(Passthrough, pa, 1_000, 1);
        let mut wrapped = LooperProcessor::new(Passthrough, pb, 1_000, 1);
        let mut a = input(6_000);
        let mut b = a.clone();
        for (x, y) in a.chunks_mut(700).zip(b.chunks_mut(700)) {
            chain.process(x);
            wrapped.process(y);
        }
        assert_eq!(a, b);
        assert!(a[5_000..].iter().any(|s| s.abs() > 0.01));
    }

    #[test]
    fn matches_chain_looper_stereo() {
        let (pa, pb) = (params(), params());
        let mut chain = EffectChainProcessor::new(Passthrough, pa, 1_000, 1);
        let mut wrapped = LooperProcessor::new(Passthrough, pb, 1_000, 1);
        let mut x = input(6_000);
        let mut y = x.clone();
        let mut oa = vec![[0.0; 2]; 6_000];
        let mut ob = vec![[0.0; 2]; 6_000];
        // Includes a block larger than the scratch size.
        for (s, e) in [(0, 1_500), (1_500, 1_900), (1_900, 6_000)] {
            chain.process_stereo(&mut x[s..e], &mut oa[s..e]);
            wrapped.process_stereo(&mut y[s..e], &mut ob[s..e]);
        }
        assert_eq!(oa, ob);
        assert!(oa[5_000..].iter().any(|f| f[0].abs() > 0.01));
    }
}
