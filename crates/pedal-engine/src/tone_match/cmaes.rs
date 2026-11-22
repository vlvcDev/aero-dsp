//! A small CMA-ES (covariance matrix adaptation evolution strategy), for Tone
//! Match's refinement stage. (μ/μ_w, λ) with rank-one and rank-μ updates and
//! cumulative step-size adaptation, after Hansen, "The CMA Evolution
//! Strategy: A Tutorial" (arXiv:1604.00772), with its default parameters.
//!
//! It is ask/tell, so a caller can evaluate a generation in parallel (or
//! several optimizers' generations together):
//!
//! ```
//! use pedal_engine::tone_match::cmaes::Cmaes;
//! let mut es = Cmaes::new(&[0.5, 0.5], 0.2, 1);
//! for _ in 0..40 {
//!     let xs = es.ask();
//!     let fs: Vec<f64> = xs.iter().map(|x| (x[0] - 0.3).powi(2) + (x[1] - 0.7).powi(2)).collect();
//!     es.tell(&xs, &fs);
//! }
//! assert!(es.best().1 < 1e-6);
//! ```
//!
//! Bounds are the caller's business; Tone Match searches the unit box and
//! clamps when it maps a point to settings (see `search.rs`).

/// SplitMix64 with a Box–Muller normal: seeded, no crate needed.
#[derive(Clone)]
pub struct Rng {
    state: u64,
    spare: Option<f64>,
}

impl Rng {
    pub fn new(seed: u64) -> Self {
        Self {
            state: seed ^ 0x5DEE_CE66_D1CE_4E5B,
            spare: None,
        }
    }

    pub fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Uniform in (0, 1).
    pub fn unit(&mut self) -> f64 {
        ((self.next_u64() >> 11) as f64 + 0.5) / (1u64 << 53) as f64
    }

    pub fn normal(&mut self) -> f64 {
        if let Some(z) = self.spare.take() {
            return z;
        }
        let (u, v) = (self.unit(), self.unit());
        let r = (-2.0 * u.ln()).sqrt();
        let (s, c) = (std::f64::consts::TAU * v).sin_cos();
        self.spare = Some(r * s);
        r * c
    }
}

pub struct Cmaes {
    n: usize,
    lambda: usize,
    mu: usize,
    weights: Vec<f64>,
    mu_eff: f64,
    c_sigma: f64,
    d_sigma: f64,
    c_c: f64,
    c_1: f64,
    c_mu: f64,
    chi_n: f64,
    mean: Vec<f64>,
    sigma: f64,
    /// Covariance, its eigenvectors (columns of `b`) and the square roots of
    /// its eigenvalues.
    c: Vec<Vec<f64>>,
    b: Vec<Vec<f64>>,
    d: Vec<f64>,
    p_sigma: Vec<f64>,
    p_c: Vec<f64>,
    generation: usize,
    evaluations: usize,
    eigen_at: usize,
    rng: Rng,
    best: (Vec<f64>, f64),
}

impl Cmaes {
    /// Starts at `mean` with step size `sigma` and the default population
    /// size, 4 + ⌊3 ln n⌋.
    pub fn new(mean: &[f64], sigma: f64, seed: u64) -> Self {
        let n = mean.len().max(1);
        Self::with_population(
            mean,
            sigma,
            4 + (3.0 * (n as f64).ln()).floor() as usize,
            seed,
        )
    }

    pub fn with_population(mean: &[f64], sigma: f64, lambda: usize, seed: u64) -> Self {
        let n = mean.len().max(1);
        let lambda = lambda.max(4);
        let mu = lambda / 2;
        let raw: Vec<f64> = (0..mu)
            .map(|i| ((lambda as f64 + 1.0) / 2.0).ln() - ((i + 1) as f64).ln())
            .collect();
        let sum: f64 = raw.iter().sum();
        let weights: Vec<f64> = raw.iter().map(|w| w / sum).collect();
        let mu_eff = 1.0 / weights.iter().map(|w| w * w).sum::<f64>();
        let nf = n as f64;
        let c_sigma = (mu_eff + 2.0) / (nf + mu_eff + 5.0);
        let d_sigma = 1.0 + 2.0 * (((mu_eff - 1.0) / (nf + 1.0)).sqrt() - 1.0).max(0.0) + c_sigma;
        let c_c = (4.0 + mu_eff / nf) / (nf + 4.0 + 2.0 * mu_eff / nf);
        let c_1 = 2.0 / ((nf + 1.3).powi(2) + mu_eff);
        let c_mu =
            (1.0 - c_1).min(2.0 * (mu_eff - 2.0 + 1.0 / mu_eff) / ((nf + 2.0).powi(2) + mu_eff));
        let chi_n = nf.sqrt() * (1.0 - 1.0 / (4.0 * nf) + 1.0 / (21.0 * nf * nf));
        let identity: Vec<Vec<f64>> = (0..n)
            .map(|i| (0..n).map(|j| f64::from(u8::from(i == j))).collect())
            .collect();
        Self {
            n,
            lambda,
            mu,
            weights,
            mu_eff,
            c_sigma,
            d_sigma,
            c_c,
            c_1,
            c_mu,
            chi_n,
            mean: mean.to_vec(),
            sigma,
            c: identity.clone(),
            b: identity,
            d: vec![1.0; n],
            p_sigma: vec![0.0; n],
            p_c: vec![0.0; n],
            generation: 0,
            evaluations: 0,
            eigen_at: 0,
            rng: Rng::new(seed),
            best: (mean.to_vec(), f64::INFINITY),
        }
    }

    pub fn population(&self) -> usize {
        self.lambda
    }

    pub fn evaluations(&self) -> usize {
        self.evaluations
    }

    pub fn sigma(&self) -> f64 {
        self.sigma
    }

    pub fn mean(&self) -> &[f64] {
        &self.mean
    }

    /// The best point told so far and its value.
    pub fn best(&self) -> (&[f64], f64) {
        (&self.best.0, self.best.1)
    }

    /// Records an outside evaluation (such as the starting point) so
    /// [`Cmaes::best`] can return it.
    pub fn consider(&mut self, x: &[f64], f: f64) {
        if f < self.best.1 {
            self.best = (x.to_vec(), f);
        }
    }

    /// A new generation of `population()` points: mean + σ·B·D·z.
    pub fn ask(&mut self) -> Vec<Vec<f64>> {
        (0..self.lambda)
            .map(|_| {
                let z: Vec<f64> = (0..self.n).map(|_| self.rng.normal()).collect();
                let y = self.bd(&z);
                self.mean
                    .iter()
                    .zip(&y)
                    .map(|(m, v)| m + self.sigma * v)
                    .collect()
            })
            .collect()
    }

    fn bd(&self, z: &[f64]) -> Vec<f64> {
        (0..self.n)
            .map(|i| (0..self.n).map(|j| self.b[i][j] * self.d[j] * z[j]).sum())
            .collect()
    }

    /// C^(−1/2) v = B D⁻¹ Bᵀ v.
    fn inverse_sqrt(&self, v: &[f64]) -> Vec<f64> {
        let bt: Vec<f64> = (0..self.n)
            .map(|j| (0..self.n).map(|i| self.b[i][j] * v[i]).sum::<f64>() / self.d[j])
            .collect();
        (0..self.n)
            .map(|i| (0..self.n).map(|j| self.b[i][j] * bt[j]).sum())
            .collect()
    }

    /// Updates the distribution from a generation's points and values (lower
    /// is better). `xs` should be what [`Cmaes::ask`] returned.
    pub fn tell(&mut self, xs: &[Vec<f64>], fs: &[f64]) {
        let n = self.n;
        self.evaluations += xs.len();
        for (x, f) in xs.iter().zip(fs) {
            self.consider(x, *f);
        }
        let mut order: Vec<usize> = (0..xs.len()).collect();
        order.sort_by(|&a, &b| fs[a].total_cmp(&fs[b]));
        let old = self.mean.clone();
        let mu = self.mu.min(xs.len());
        let mut mean = vec![0.0; n];
        for (k, &i) in order.iter().take(mu).enumerate() {
            for (m, x) in mean.iter_mut().zip(&xs[i]) {
                *m += self.weights[k] * x;
            }
        }
        self.mean = mean;
        let step: Vec<f64> = self
            .mean
            .iter()
            .zip(&old)
            .map(|(m, o)| (m - o) / self.sigma)
            .collect();
        let whitened = self.inverse_sqrt(&step);
        let cs = (self.c_sigma * (2.0 - self.c_sigma) * self.mu_eff).sqrt();
        for (p, w) in self.p_sigma.iter_mut().zip(&whitened) {
            *p = (1.0 - self.c_sigma) * *p + cs * w;
        }
        let norm = self.p_sigma.iter().map(|p| p * p).sum::<f64>().sqrt();
        self.generation += 1;
        let decay = 1.0 - (1.0 - self.c_sigma).powi(2 * self.generation as i32);
        let h_sigma = norm / decay.sqrt() / self.chi_n < 1.4 + 2.0 / (n as f64 + 1.0);
        let cc = (self.c_c * (2.0 - self.c_c) * self.mu_eff).sqrt();
        for (p, s) in self.p_c.iter_mut().zip(&step) {
            *p = (1.0 - self.c_c) * *p + if h_sigma { cc * s } else { 0.0 };
        }
        let delta = if h_sigma {
            0.0
        } else {
            self.c_c * (2.0 - self.c_c)
        };
        let ys: Vec<Vec<f64>> = order
            .iter()
            .take(mu)
            .map(|&i| {
                xs[i]
                    .iter()
                    .zip(&old)
                    .map(|(x, o)| (x - o) / self.sigma)
                    .collect()
            })
            .collect();
        for i in 0..n {
            for j in 0..=i {
                let rank_mu: f64 = ys
                    .iter()
                    .zip(&self.weights)
                    .map(|(y, w)| w * y[i] * y[j])
                    .sum();
                let value = (1.0 - self.c_1 - self.c_mu + self.c_1 * delta) * self.c[i][j]
                    + self.c_1 * self.p_c[i] * self.p_c[j]
                    + self.c_mu * rank_mu;
                self.c[i][j] = value;
                self.c[j][i] = value;
            }
        }
        self.sigma *= ((self.c_sigma / self.d_sigma) * (norm / self.chi_n - 1.0))
            .min(1.0)
            .exp();
        // Re-decompose every few generations, as the tutorial suggests.
        let gap = (self.lambda as f64) / ((self.c_1 + self.c_mu) * n as f64 * 10.0);
        if (self.evaluations - self.eigen_at) as f64 >= gap {
            self.eigen_at = self.evaluations;
            let (values, vectors) = jacobi_eigen(&self.c);
            self.d = values.iter().map(|v| v.max(1e-20).sqrt()).collect();
            self.b = vectors;
        }
    }
}

/// Eigen-decomposition of a symmetric matrix by cyclic Jacobi rotations:
/// (eigenvalues, eigenvectors as columns).
#[allow(clippy::needless_range_loop)] // the rotations read clearest as index math
fn jacobi_eigen(matrix: &[Vec<f64>]) -> (Vec<f64>, Vec<Vec<f64>>) {
    let n = matrix.len();
    let mut a: Vec<Vec<f64>> = matrix.to_vec();
    let mut v: Vec<Vec<f64>> = (0..n)
        .map(|i| (0..n).map(|j| f64::from(u8::from(i == j))).collect())
        .collect();
    for _ in 0..100 {
        let off: f64 = (0..n)
            .flat_map(|i| (0..n).filter(move |&j| j != i).map(move |j| (i, j)))
            .map(|(i, j)| a[i][j] * a[i][j])
            .sum();
        let scale: f64 = (0..n).map(|i| a[i][i] * a[i][i]).sum::<f64>().max(1e-300);
        if off <= 1e-24 * scale {
            break;
        }
        for p in 0..n {
            for q in p + 1..n {
                if a[p][q].abs() < 1e-300 {
                    continue;
                }
                let theta = (a[q][q] - a[p][p]) / (2.0 * a[p][q]);
                let t = theta.signum() / (theta.abs() + (theta * theta + 1.0).sqrt());
                let t = if theta == 0.0 { 1.0 } else { t };
                let c = 1.0 / (t * t + 1.0).sqrt();
                let s = t * c;
                for k in 0..n {
                    let (akp, akq) = (a[k][p], a[k][q]);
                    a[k][p] = c * akp - s * akq;
                    a[k][q] = s * akp + c * akq;
                }
                for k in 0..n {
                    let (apk, aqk) = (a[p][k], a[q][k]);
                    a[p][k] = c * apk - s * aqk;
                    a[q][k] = s * apk + c * aqk;
                }
                for row in v.iter_mut() {
                    let (vkp, vkq) = (row[p], row[q]);
                    row[p] = c * vkp - s * vkq;
                    row[q] = s * vkp + c * vkq;
                }
            }
        }
    }
    ((0..n).map(|i| a[i][i]).collect(), v)
}

/// Minimizes `f` from `start` with at most `budget` evaluations; returns the
/// best point, its value and the evaluations used.
pub fn minimize(
    f: impl Fn(&[f64]) -> f64,
    start: &[f64],
    sigma: f64,
    budget: usize,
    seed: u64,
) -> (Vec<f64>, f64, usize) {
    let mut es = Cmaes::new(start, sigma, seed);
    while es.evaluations() + es.population() <= budget {
        let xs = es.ask();
        let fs: Vec<f64> = xs.iter().map(|x| f(x)).collect();
        es.tell(&xs, &fs);
        if es.sigma() < 1e-12 {
            break;
        }
    }
    let (x, value) = es.best();
    (x.to_vec(), value, es.evaluations())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_minimum_of_a_quadratic() {
        // A 6-dimensional quadratic, axes scaled 1 to 6, slightly coupled;
        // minimum at `target`. (The reference implementation in Hansen's
        // tutorial reaches 1e-4 to 2e-3 in 400 evaluations.)
        let target = [0.3, -0.2, 0.8, 0.1, -0.5, 0.4];
        let f = |x: &[f64]| {
            x.iter()
                .zip(&target)
                .enumerate()
                .map(|(i, (v, t))| (1 + i) as f64 * (v - t).powi(2))
                .sum::<f64>()
                + 0.5 * (x[0] - target[0]) * (x[1] - target[1])
        };
        for seed in 1..=5 {
            let (x, value, used) = minimize(f, &[0.0; 6], 0.3, 400, seed);
            assert!(used <= 400);
            assert!(value < 1e-2, "seed {seed}: f = {value} after {used}");
            for (v, t) in x.iter().zip(&target) {
                assert!((v - t).abs() < 0.1, "seed {seed}: {x:?}");
            }
        }
    }

    #[test]
    fn finds_the_minimum_of_rosenbrock() {
        // The banana valley from (-1, 1); minimum 0 at (1, 1). Like the
        // reference implementation, an occasional run is still walking the
        // valley at 900 evaluations, so most runs must be done and all close.
        let f = |x: &[f64]| 100.0 * (x[1] - x[0] * x[0]).powi(2) + (1.0 - x[0]).powi(2);
        let mut done = 0;
        for seed in 1..=12 {
            let (x, value, used) = minimize(f, &[-1.0, 1.0], 0.5, 900, seed);
            assert!(
                value < 1e-2,
                "seed {seed}: f = {value} at {x:?} after {used}"
            );
            if value < 1e-4 {
                assert!(
                    (x[0] - 1.0).abs() < 0.02 && (x[1] - 1.0).abs() < 0.04,
                    "{x:?}"
                );
                done += 1;
            }
        }
        assert!(done >= 10, "{done} of 12 runs reached 1e-4");
    }

    #[test]
    fn eigen_decomposition_reconstructs_the_matrix() {
        let m = vec![
            vec![4.0, 1.0, 0.5],
            vec![1.0, 3.0, 0.2],
            vec![0.5, 0.2, 1.0],
        ];
        let (values, vectors) = jacobi_eigen(&m);
        for i in 0..3 {
            for j in 0..3 {
                let r: f64 = (0..3)
                    .map(|k| vectors[i][k] * values[k] * vectors[j][k])
                    .sum();
                assert!((r - m[i][j]).abs() < 1e-9);
            }
        }
    }
}
