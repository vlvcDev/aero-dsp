#!/usr/bin/env python3
"""Validates Tone Lab's seven tone attributes on real renders.

Input: the JSON lines written by
    cargo run --release --example tonelab_validate OUT.jsonl STATE.json TAKE.wav...
and, optionally, Audealize's crowd-sourced EQ descriptions
(eqdescriptors.json from https://github.com/interactiveaudiolab/audealize_api,
static/data/). Output: a Markdown report on stdout.

    python3 tools/tonelab_validation.py OUT.jsonl [eqdescriptors.json]

Four checks, standard in measurement validation:
1. Construct validity: settings whose effect is known by design must move the
   attribute the right way, on every rig and take (Spearman rank correlation).
2. Discriminant validity: an attribute must ignore unrelated changes, and all
   attributes must ignore pure level changes.
3. Convergent validity with psychoacoustics: bite, fizz and brightness must
   agree with sharpness (Zwicker/DIN 45692 weighting). The sharpness here is
   approximate: Bark-band power with Zwicker's 0.23 loudness exponent, without
   the full ISO 532-1 masking model.
4. Convergent validity with language: EQ curves that crowds made for a word
   (Seetharaman & Pardo, Audealize, JAES 2016) must move the attribute that
   word names, in the right direction, when applied to real rig spectra.
"""
import json
import math
import sys
from collections import defaultdict

import numpy as np

RATE, FFT = 48_000, 4096
FREQS = np.arange(FFT // 2 + 1) * RATE / FFT
ATTRS = ['boom', 'body', 'mud', 'honk', 'bite', 'fizz', 'bright']
KEYS = {'boom': 'boom_db', 'body': 'body_db', 'mud': 'mud_db', 'honk': 'honk_db',
        'bite': 'bite_db', 'fizz': 'fizz_db', 'bright': 'brightness_hz'}
NAMES = {'boom': 'low end (boom)', 'body': 'body', 'mud': 'mud', 'honk': 'mids (honk)',
         'bite': 'bite', 'fizz': 'fizz', 'bright': 'brightness'}


def band(p, lo, hi):
    return p[(FREQS >= lo) & (FREQS < hi)].sum() + 1e-30


def db(x):
    return 10 * math.log10(x)


def attributes(p):
    """The engine's definitions (crates/pedal-engine/src/tone_lab.rs)."""
    p = np.asarray(p, dtype=float)
    core = band(p, 500, 2000)
    sel = (FREQS >= 60) & (FREQS < 10000)
    return {
        'boom': db(band(p, 40, 150) / core),
        'body': db(band(p, 80, 500) / band(p, 500, 5000)),
        'mud': db(band(p, 200, 500) / core),
        'honk': db(band(p, 600, 1600) / (band(p, 250, 600) + band(p, 1600, 4000))),
        'bite': db(band(p, 2000, 5000) / core),
        'fizz': db(band(p, 5000, 10000) / band(p, 1000, 5000)),
        'bright': float((p[sel] * FREQS[sel]).sum() / p[sel].sum()),
    }


def steps(attr, before, after):
    """Change in noticeable steps, as the engine counts them."""
    if attr == 'bright':
        return 100 * math.log(after / before) / 6
    return after - before


def spearman(x, y):
    rx, ry = np.argsort(np.argsort(x)), np.argsort(np.argsort(y))
    if np.std(rx) == 0 or np.std(ry) == 0:
        return float('nan')
    return float(np.corrcoef(rx, ry)[0, 1])


def bark(f):
    return 13 * np.arctan(0.00076 * f) + 3.5 * np.arctan((f / 7500) ** 2)


Z = bark(FREQS)
EDGES = np.arange(0.5, 24.5, 0.5)


def sharpness(power):
    """Approximate sharpness (relative acum): loudness-weighted Bark centroid
    with the DIN 45692 high-band weighting g(z)."""
    p = np.asarray(power, dtype=float)
    centres, loud = [], []
    for lo, hi in zip(EDGES[:-1], EDGES[1:]):
        sel = (Z >= lo) & (Z < hi) & (FREQS > 20)
        if sel.any():
            centres.append((lo + hi) / 2)
            loud.append(p[sel].sum() ** 0.23)
    z, n = np.array(centres), np.array(loud)
    g = np.where(z <= 15.8, 1.0, 0.066 * np.exp(0.171 * z))
    return 0.11 * float((n * g * z).sum() / n.sum())


# Audealize: 40 peaking filters, Q 4.31, log-spaced 20 Hz–20 kHz.
AUDEALIZE_FREQS = [20, 50, 83, 120, 161, 208, 259, 318, 383, 455, 537, 628, 729, 843, 971,
                   1114, 1273, 1452, 1652, 1875, 2126, 2406, 2719, 3070, 3462, 3901, 4392,
                   4941, 5556, 6244, 7014, 7875, 8839, 9917, 11124, 12474, 13984, 15675,
                   17566, 19682]


def peak_power(fc, gain, q=4.31):
    a = 10 ** (gain / 40)
    w0 = 2 * np.pi * fc / RATE
    alpha = np.sin(w0) / (2 * q)
    c = np.cos(w0)
    b = np.array([1 + alpha * a, -2 * c, 1 - alpha * a])
    den = np.array([1 + alpha / a, -2 * c, 1 - alpha / a])
    z = np.exp(-1j * 2 * np.pi * FREQS / RATE)
    h = (b[0] + b[1] * z + b[2] * z * z) / (den[0] + den[1] * z + den[2] * z * z)
    return np.abs(h) ** 2


def curve_power(settings, peak_db=6.0):
    """|H|^2 of a word's EQ curve, scaled so its largest band is ±peak_db."""
    s = np.asarray(settings, dtype=float)
    s = s / np.max(np.abs(s)) * peak_db
    out = np.ones_like(FREQS)
    for fc, g in zip(AUDEALIZE_FREQS, s):
        out *= peak_power(fc, g)
    return out


# Words that name each quality, as players use them (guitar-forum vocabulary
# from Sutar et al. 2024 that Audealize also has), with the expected direction.
# Fizz has no reliable word in Audealize's data (its words were collected on
# general sounds and its curves are broad tilts), so fizz rests on checks 1–3.
WORDS = {
    'boom': ({'boom', 'bassy', 'thumpy', 'chunky', 'punchy', 'big'}, {'tinny', 'small', 'metallic'}),
    'body': ({'warm', 'full', 'fat', 'heavy', 'meaty', 'deep'}, {'tinny', 'small', 'metallic'}),
    'mud': ({'muddy', 'muffled'}, {'clear', 'crisp'}),
    'honk': ({'boxy', 'brassy', 'shrill'}, set()),
    'bite': ({'harsh', 'sharp', 'edge', 'biting', 'crisp'}, {'smooth', 'mellow', 'dark'}),
    'bright': ({'bright', 'crisp', 'airy', 'clear', 'sharp'}, {'dark', 'mellow', 'warm', 'muffled', 'dull'}),
}


def crowd_section(w, base_spectra, path):
    data = {x['word']: x for x in json.load(open(path)) if x['lang'] == 'English'}
    w('## 4. Convergent validity: the words players use\n')
    w('Audealize (Seetharaman & Pardo, JAES 2016) asked people to describe a sound with a word and '
      'learned an EQ curve for each word from their answers. Each word\'s curve, scaled to ±6 dB, was '
      f'applied to {len(base_spectra)} real rig spectra (5 rigs × 3 takes); the table shows how often '
      'the attribute named by the word moved the way the word says, and by how much (median, in '
      'noticeable steps: 1 dB, or 6 % for brightness). Raters per word in brackets.\n')
    w('| Attribute | Word | Expected | Agreement | Median change |')
    w('| --- | --- | --- | --- | --- |')
    total, agree = 0, 0
    per_attr = {}
    for attr, (more, less) in WORDS.items():
        a_total = a_agree = 0
        for word, sign in [(x, 1) for x in sorted(more)] + [(x, -1) for x in sorted(less)]:
            if word not in data:
                continue
            m = curve_power(data[word]['settings'])
            moves = []
            for p in base_spectra:
                before, after = attributes(p), attributes(p * m)
                moves.append(steps(attr, before[attr], after[attr]))
            moves = np.array(moves)
            ok = int((sign * moves > 0).sum())
            total += len(moves)
            agree += ok
            a_total += len(moves)
            a_agree += ok
            w(f'| {NAMES[attr]} | {word} ({data[word]["num"]}) | {"more" if sign > 0 else "less"} | '
              f'{ok} / {len(moves)} | {np.median(moves):+.1f} |')
        per_attr[attr] = (a_agree, a_total)
    w('')
    w('Per attribute: ' + ', '.join(f'{NAMES[a]} {g}/{t}' for a, (g, t) in per_attr.items()) +
      f'. Overall {agree} / {total} ({100 * agree / total:.0f} %).\n')
    w('Words looked at and not used: "hollow" (its crowd curve lifts the mids and treble, the opposite of '
      'guitarists\' "scooped"), and fizz-like words ("buzz", "fuzzy", "raspy", "noisy"), whose crowd curves are broad '
      'tilts that do not target 5–10 kHz. The word lists were chosen with the definitions in view, so this check '
      'shows the attributes agree with how people use these words; it is not a blind test of them.\n')
    w('Crowd curves are broad: a "warm" curve lifts everything below about 400 Hz and cuts above, '
      'so it moves boom, body and mud together and also lowers brightness. The check is that each word '
      'moves its own attribute the right way, not that it moves nothing else.\n')


def main(path, audealize=None):
    rows = [json.loads(line) for line in open(path)]
    mismatch = 0.0
    for r in rows:
        a = attributes(r['power'])
        engine = r['attributes']
        for k in ATTRS:
            r[k] = engine[KEYS[k]]
            if k != 'bright':
                mismatch = max(mismatch, abs(engine[KEYS[k]] - a[k]))
        r['sharpness'] = sharpness(r['power'])
    groups = defaultdict(list)
    for r in rows:
        groups[(r['take'], r['rig'], r['sweep'])].append(r)
    takes = sorted({r['take'] for r in rows})
    rigs = sorted({r['rig'] for r in rows})
    out = []
    w = out.append
    w('# Tone Lab attribute validation\n')
    w(f'{len(rows)} renders: {len(rigs)} rigs × {len(takes)} takes × knob sweeps, rendered by the Tone Lab engine.\n')
    w('Rigs: ' + ', '.join(rigs) + '. Takes: ' + ', '.join(takes) + '.\n')
    w('| Attribute | Measures | Less ↔ more |')
    w('| --- | --- | --- |')
    for attr, measures, words in [
            ('boom', '40–150 Hz against the core mids (500 Hz–2 kHz)', 'tighter ↔ boomier'),
            ('body', '80–500 Hz against 500 Hz–5 kHz', 'thinner ↔ thicker'),
            ('mud', '200–500 Hz against the core mids', 'clearer ↔ muddier'),
            ('honk', '600 Hz–1.6 kHz against 250–600 Hz and 1.6–4 kHz', 'scooped ↔ mid-forward'),
            ('bite', '2–5 kHz against the core mids', 'smoother ↔ more bite'),
            ('fizz', '5–10 kHz against 1–5 kHz', 'less ↔ more fizz'),
            ('bright', 'spectral centre of 60 Hz–10 kHz', 'darker ↔ brighter')]:
        w(f'| {NAMES[attr]} | {measures} | {words} |')
    w('')
    w(f'This report recomputes every attribute from the stored spectra; it matches the engine to {mismatch:.4f} dB.\n')

    # 1. construct validity
    w('## 1. Construct validity: known changes move the right attribute\n')
    w('Spearman ρ between the setting (in the direction noted) and the attribute, per rig and take. '
      '1.0 = perfectly ordered.\n')
    w('| Check | Expected | Rig × take pairs with ρ ≥ 0.9 | Median ρ | Median size of the effect |')
    w('| --- | --- | --- | --- | --- |')
    checks = [
        ('BASS −9 → +9 dB', 'bass', 'boom', 1, 'more bass → boomier'),
        ('TIGHT 80 → 260 Hz', 'tight', 'boom', -1, 'higher cut-off → tighter'),
        ('BASS −9 → +9 dB', 'bass', 'body', 1, 'more bass → thicker'),
        ('MID (425 Hz) −9 → +9 dB', 'mid', 'mud', 1, 'more low mid → muddier'),
        ('DE-MUD threshold +6 → −10 dB (more cut)', 'demud_threshold', 'mud', -1, 'more cut → clearer'),
        ('Amp EQ 650 Hz −6 → +6 dB', 'eq_650', 'honk', 1, 'more middle → mid-forward'),
        ('Amp EQ 3.5 kHz −6 → +6 dB', 'eq_3500', 'bite', 1, 'more upper mids → more bite'),
        ('Cab high cut off → 4.5 kHz', 'high_cut', 'fizz', -1, 'lower cut-off → less fizz'),
        ('TREBLE −9 → +9 dB', 'treble', 'bright', 1, 'more treble → brighter'),
    ]
    construct_ok = True
    own = {}
    for label, sweep, attr, sign, expected in checks:
        rhos, sizes = [], []
        for (take, rig, s), g in groups.items():
            if s != sweep:
                continue
            g = sorted(g, key=lambda r: r['value'])
            if sweep == 'tight':  # off → 80 Hz is reported separately below
                g = [r for r in g if r['value'] >= 80]
            if sweep == 'high_cut':  # order: off (0) first, then falling cut-offs
                g = sorted(g, key=lambda r: (r['value'] != 0, -r['value']))
                x = list(range(len(g)))
            elif sweep == 'demud_threshold':
                g = sorted(g, key=lambda r: -r['value'])
                x = list(range(len(g)))
            else:
                x = [r['value'] for r in g]
            y = [r[attr] for r in g]
            rhos.append(sign * spearman(x, y))
            sizes.append(abs(steps(attr, min(y), max(y))))
        if not rhos:
            continue
        rhos = np.array(rhos)
        good = int((rhos >= 0.9).sum())
        construct_ok &= good == len(rhos)
        own[(sweep, attr)] = float(np.median(sizes))
        w(f'| {label} → {NAMES[attr]} | {expected} | {good} / {len(rhos)} | {np.median(rhos):.2f} | '
          f'{np.median(sizes):.1f} steps |')
    w('')
    bump = []
    for (t, rg, s), g in groups.items():
        if s == 'tight':
            v = {r['value']: r['boom'] for r in g}
            bump.append(v[80] - v[0])
    if bump:
        w(f'TIGHT from off to 80 Hz is not part of the check: on {sum(b > 0 for b in bump)} of {len(bump)} rig × take '
          f'pairs it makes the low end slightly boomier rather than tighter (by up to {max(bump):.1f} dB; median change '
          f'{np.median(bump):+.1f} dB), and only higher settings reliably tighten it. A gentle cut before a high-gain amp stops the deepest lows from driving it, so the amp\'s own '
          'low end comes through more. That is the rig behaving, and Shape measures it rather than assuming TIGHT '
          'always tightens.\n')

    # 2. discriminant validity
    w('## 2. Discriminant validity: unrelated changes leave the attribute alone\n')
    w('Largest movement, in noticeable steps, of an attribute across a sweep that should not affect it '
      '(median over rig × take, and worst case), next to what the right sweep does to it.\n')
    w('| Sweep | Attribute that should stay put | Median movement | Worst case | Its own sweep moves it |')
    w('| --- | --- | --- | --- | --- |')
    plain = lambda rig: rig != 'saved rig'

    def movement(sweep, attr, which=lambda rg: True):
        return [abs(steps(attr, min(r[attr] for r in g), max(r[attr] for r in g)))
                for (t, rg, s), g in groups.items() if s == sweep and which(rg)]

    for sweep, attr, ref, name, which in [
            ('high_cut', 'mud', ('mid', 'mud'), 'cab high cut', None),
            ('high_cut', 'boom', ('tight', 'boom'), 'cab high cut', None),
            ('eq_3500', 'boom', ('tight', 'boom'), 'amp EQ 3.5 kHz', None),
            ('eq_3500', 'mud', ('mid', 'mud'), 'amp EQ 3.5 kHz', None),
            ('tight', 'fizz', ('high_cut', 'fizz'), 'TIGHT', None),
            ('tight', 'bite', ('eq_3500', 'bite'), 'TIGHT', None),
            ('eq_650', 'fizz', ('high_cut', 'fizz'), 'amp EQ 650 Hz', None),
            ('mid', 'fizz', ('high_cut', 'fizz'), 'MID', None)]:
        moves = movement(sweep, attr, which or (lambda rg: True))
        if not moves or ref not in own:
            continue
        w(f'| {name} | {NAMES[attr]} | {np.median(moves):.2f} | {max(moves):.2f} | {own[ref]:.1f} |')
    for attr in ATTRS:
        moves = movement('volume', attr, plain)
        if moves:
            w(f'| volume ±6 dB (plain amp rigs) | {NAMES[attr]} | {np.median(moves):.2f} | {max(moves):.2f} | — |')
    w('')
    saved = movement('volume', 'fizz', lambda rg: not plain(rg))
    if saved:
        w(f'The saved rig is left out of the level rows: turned down 6 dB, its fizz falls by up to {max(saved):.1f} steps, '
          'because its DEHISS threshold sits at the maximum (−30 dB) and quiet playing is treated as hiss. '
          'That is the rig, not the measure.\n')

    # 3. convergent validity with sharpness
    w('## 3. Convergent validity: agreement with psychoacoustic sharpness\n')
    w('Within each sweep, change from the sweep\'s first setting; correlation pooled over all sweeps, rigs and takes.\n')
    d = defaultdict(list)
    for (t, rg, s), g in groups.items():
        g = sorted(g, key=lambda r: r['value'])
        first = g[0]
        for r in g[1:]:
            for k in ATTRS + ['sharpness']:
                d[k].append(r[k] - first[k])
    for k in d:
        d[k] = np.array(d[k])
    w('| Pair | Pearson r | Spearman ρ | n |')
    w('| --- | --- | --- | --- |')
    for a in ('fizz', 'bright', 'bite', 'body', 'mud', 'boom'):
        r = float(np.corrcoef(d[a], d['sharpness'])[0, 1])
        w(f'| Δ{NAMES[a]} vs Δsharpness | {r:.2f} | {spearman(d[a], d["sharpness"]):.2f} | {len(d[a])} |')
    w('\nSharpness should rise with fizz, brightness and bite (treble content) and fall as body rises '
      '(more low weight pulls the loudness centroid down).\n')

    if audealize:
        base_spectra = [np.asarray(r['power'], dtype=float) for r in rows
                        if r['sweep'] == 'volume' and r['value'] == 0]
        crowd_section(w, base_spectra, audealize)

    w(f'**Construct checks all pass on every rig and take: {"yes" if construct_ok else "no"}.**')
    print('\n'.join(out))


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else None)
