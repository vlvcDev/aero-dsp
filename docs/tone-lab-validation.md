# Tone Lab attribute validation

780 renders: 5 rigs × 3 takes × knob sweeps, rendered by the Tone Lab engine.

Rigs: ENGL E530, Mesa Rectifier, Peavey 6505 crunch, Randall Satan, saved rig. Takes: guitarjam-184.wav, riff-1790668780639-clean.wav, riff-1794624587986-clean.wav.

| Attribute | Measures | Less ↔ more |
| --- | --- | --- |
| low end (boom) | 40–150 Hz against the core mids (500 Hz–2 kHz) | tighter ↔ boomier |
| body | 80–500 Hz against 500 Hz–5 kHz | thinner ↔ thicker |
| mud | 200–500 Hz against the core mids | clearer ↔ muddier |
| mids (honk) | 600 Hz–1.6 kHz against 250–600 Hz and 1.6–4 kHz | scooped ↔ mid-forward |
| bite | 2–5 kHz against the core mids | smoother ↔ more bite |
| fizz | 5–10 kHz against 1–5 kHz | less ↔ more fizz |
| brightness | spectral centre of 60 Hz–10 kHz | darker ↔ brighter |

This report recomputes every attribute from the stored spectra; it matches the engine to 0.0000 dB.

## 1. Construct validity: known changes move the right attribute

Spearman ρ between the setting (in the direction noted) and the attribute, per rig and take. 1.0 = perfectly ordered.

| Check | Expected | Rig × take pairs with ρ ≥ 0.9 | Median ρ | Median size of the effect |
| --- | --- | --- | --- | --- |
| BASS −9 → +9 dB → low end (boom) | more bass → boomier | 15 / 15 | 1.00 | 12.3 steps |
| TIGHT 80 → 260 Hz → low end (boom) | higher cut-off → tighter | 15 / 15 | 1.00 | 4.9 steps |
| BASS −9 → +9 dB → body | more bass → thicker | 15 / 15 | 1.00 | 6.9 steps |
| MID (425 Hz) −9 → +9 dB → mud | more low mid → muddier | 15 / 15 | 1.00 | 2.8 steps |
| DE-MUD threshold +6 → −10 dB (more cut) → mud | more cut → clearer | 15 / 15 | 1.00 | 3.3 steps |
| Amp EQ 650 Hz −6 → +6 dB → mids (honk) | more middle → mid-forward | 15 / 15 | 1.00 | 5.4 steps |
| Amp EQ 3.5 kHz −6 → +6 dB → bite | more upper mids → more bite | 15 / 15 | 1.00 | 7.0 steps |
| Cab high cut off → 4.5 kHz → fizz | lower cut-off → less fizz | 15 / 15 | 1.00 | 4.6 steps |
| TREBLE −9 → +9 dB → brightness | more treble → brighter | 15 / 15 | 1.00 | 25.4 steps |

TIGHT from off to 80 Hz is not part of the check: on 8 of 15 rig × take pairs it makes the low end slightly boomier rather than tighter (by up to 1.1 dB; median change +0.0 dB), and only higher settings reliably tighten it. A gentle cut before a high-gain amp stops the deepest lows from driving it, so the amp's own low end comes through more. That is the rig behaving, and Shape measures it rather than assuming TIGHT always tightens.

## 2. Discriminant validity: unrelated changes leave the attribute alone

Largest movement, in noticeable steps, of an attribute across a sweep that should not affect it (median over rig × take, and worst case), next to what the right sweep does to it.

| Sweep | Attribute that should stay put | Median movement | Worst case | Its own sweep moves it |
| --- | --- | --- | --- | --- |
| cab high cut | mud | 0.03 | 0.03 | 2.8 |
| cab high cut | low end (boom) | 0.02 | 0.16 | 4.9 |
| amp EQ 3.5 kHz | low end (boom) | 0.69 | 0.87 | 4.9 |
| amp EQ 3.5 kHz | mud | 0.77 | 1.12 | 2.8 |
| TIGHT | fizz | 0.16 | 0.39 | 4.6 |
| TIGHT | bite | 0.21 | 0.76 | 7.0 |
| amp EQ 650 Hz | fizz | 1.22 | 1.73 | 4.6 |
| MID | fizz | 0.94 | 1.31 | 4.6 |
| volume ±6 dB (plain amp rigs) | low end (boom) | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | body | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | mud | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | mids (honk) | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | bite | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | fizz | 0.00 | 0.00 | — |
| volume ±6 dB (plain amp rigs) | brightness | 0.00 | 0.00 | — |

The saved rig is left out of the level rows: turned down 6 dB, its fizz falls by up to 8.6 steps, because its DEHISS threshold sits at the maximum (−30 dB) and quiet playing is treated as hiss. That is the rig, not the measure.

## 3. Convergent validity: agreement with psychoacoustic sharpness

Within each sweep, change from the sweep's first setting; correlation pooled over all sweeps, rigs and takes.

| Pair | Pearson r | Spearman ρ | n |
| --- | --- | --- | --- |
| Δfizz vs Δsharpness | 0.83 | 0.63 | 645 |
| Δbrightness vs Δsharpness | 0.84 | 0.85 | 645 |
| Δbite vs Δsharpness | 0.93 | 0.85 | 645 |
| Δbody vs Δsharpness | -0.79 | -0.71 | 645 |
| Δmud vs Δsharpness | -0.49 | -0.59 | 645 |
| Δlow end (boom) vs Δsharpness | -0.15 | -0.16 | 645 |

Sharpness should rise with fizz, brightness and bite (treble content) and fall as body rises (more low weight pulls the loudness centroid down).

## 4. Convergent validity: the words players use

Audealize (Seetharaman & Pardo, JAES 2016) asked people to describe a sound with a word and learned an EQ curve for each word from their answers. Each word's curve, scaled to ±6 dB, was applied to 15 real rig spectra (5 rigs × 3 takes); the table shows how often the attribute named by the word moved the way the word says, and by how much (median, in noticeable steps: 1 dB, or 6 % for brightness). Raters per word in brackets.

| Attribute | Word | Expected | Agreement | Median change |
| --- | --- | --- | --- | --- |
| low end (boom) | bassy (2) | more | 15 / 15 | +12.2 |
| low end (boom) | big (2) | more | 15 / 15 | +5.9 |
| low end (boom) | boom (2) | more | 15 / 15 | +6.8 |
| low end (boom) | chunky (4) | more | 15 / 15 | +8.9 |
| low end (boom) | punchy (3) | more | 15 / 15 | +7.2 |
| low end (boom) | thumpy (2) | more | 15 / 15 | +6.4 |
| low end (boom) | metallic (4) | less | 15 / 15 | -8.6 |
| low end (boom) | small (2) | less | 15 / 15 | -5.1 |
| low end (boom) | tinny (16) | less | 15 / 15 | -8.2 |
| body | deep (12) | more | 15 / 15 | +11.0 |
| body | fat (4) | more | 15 / 15 | +10.7 |
| body | full (4) | more | 15 / 15 | +8.2 |
| body | heavy (26) | more | 15 / 15 | +9.3 |
| body | meaty (2) | more | 15 / 15 | +10.7 |
| body | warm (122) | more | 15 / 15 | +10.8 |
| body | metallic (4) | less | 15 / 15 | -10.6 |
| body | small (2) | less | 15 / 15 | -8.9 |
| body | tinny (16) | less | 15 / 15 | -8.6 |
| mud | muddy (3) | more | 15 / 15 | +6.0 |
| mud | muffled (9) | more | 15 / 15 | +10.4 |
| mud | clear (20) | less | 15 / 15 | -7.7 |
| mud | crisp (16) | less | 15 / 15 | -6.0 |
| mids (honk) | boxy (2) | more | 15 / 15 | +2.0 |
| mids (honk) | brassy (4) | more | 15 / 15 | +4.4 |
| mids (honk) | shrill (8) | more | 15 / 15 | +3.8 |
| bite | biting (2) | more | 15 / 15 | +5.3 |
| bite | crisp (16) | more | 15 / 15 | +8.7 |
| bite | edge (2) | more | 15 / 15 | +13.0 |
| bite | harsh (31) | more | 15 / 15 | +4.4 |
| bite | sharp (16) | more | 15 / 15 | +8.2 |
| bite | dark (14) | less | 15 / 15 | -5.8 |
| bite | mellow (15) | less | 15 / 15 | -2.2 |
| bite | smooth (23) | less | 15 / 15 | -6.0 |
| brightness | airy (6) | more | 15 / 15 | +25.5 |
| brightness | bright (35) | more | 15 / 15 | +20.7 |
| brightness | clear (20) | more | 15 / 15 | +17.4 |
| brightness | crisp (16) | more | 15 / 15 | +24.2 |
| brightness | sharp (16) | more | 15 / 15 | +23.4 |
| brightness | dark (14) | less | 15 / 15 | -18.1 |
| brightness | dull (5) | less | 15 / 15 | -12.2 |
| brightness | mellow (15) | less | 15 / 15 | -18.2 |
| brightness | muffled (9) | less | 15 / 15 | -17.1 |
| brightness | warm (122) | less | 15 / 15 | -16.9 |

Per attribute: low end (boom) 135/135, body 135/135, mud 60/60, mids (honk) 45/45, bite 120/120, brightness 150/150. Overall 645 / 645 (100 %).

Words looked at and not used: "hollow" (its crowd curve lifts the mids and treble, the opposite of guitarists' "scooped"), and fizz-like words ("buzz", "fuzzy", "raspy", "noisy"), whose crowd curves are broad tilts that do not target 5–10 kHz. The word lists were chosen with the definitions in view, so this check shows the attributes agree with how people use these words; it is not a blind test of them.

Crowd curves are broad: a "warm" curve lifts everything below about 400 Hz and cuts above, so it moves boom, body and mud together and also lowers brightness. The check is that each word moves its own attribute the right way, not that it moves nothing else.

**Construct checks all pass on every rig and take: yes.**
