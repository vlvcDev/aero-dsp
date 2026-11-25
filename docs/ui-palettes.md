# UI palettes

Every colour in the app comes from the current palette, `Aero.c`
(`apps/pedal_ui/lib/palette.dart`). Colours are named by job, not hue, so a
whole look swaps by choosing another palette.

## Trying them

- In the app: press `/` and type "colors" (Colors: Deep Blue, Liquid Chrome,
  Aqua Frost). The choice is remembered.
- At launch: `AERO_PALETTE=liquid-chrome tools/dev.sh`.

## The roles

| Role | Used for |
| --- | --- |
| `canvas` | The window background |
| `well` | The deepest insets: meter wells, sunken fields |
| `surface`, `surfaceAlt`, `surfaceHigh` | Panels; raised panels and headers; selected or hovered parts |
| `line`, `lineStrong` | Hairlines; borders that need to read |
| `inkFaint`, `inkMuted`, `inkSoft`, `ink` | Disabled; captions; secondary text and icons; primary text |
| `accent`, `accentDeep` | The main action colour; a deeper fill behind it |
| `highlight` | On, active, armed |
| `danger`, `warning` | Record, delete, clipping; "check this" |
| `metal` | The brushed-metal gradient on raised panels (light palettes) |
| `screen`, `onScreen` | LCD readouts (capture names): dark on dark palettes, a pale backlit LCD on light ones |
| `pop`, `onPop` | The strongest fill (selected tab, ON switches, filled buttons, selected chips) and the text on it |
| `knob`, `knobRim` | Knob caps (a radial gradient) and their ring |
| `logo` | The wordmark as a chrome gradient; empty keeps the glowing outline |

Pedal and capture identity colours (drive orange, gate teal, ...) and
shadows are not roles: they stay the same in every palette.

## Adding or changing a palette

Add an `AeroPalette` constant next to the others in `palette.dart` and list it
in `AeroPalette.all`; it appears in the command bar automatically. A light
palette (`brightness: Brightness.light`) gets the `metal` sheen and soft
shadows on its main panels; a dark one keeps the glow gradients.

Never fill a control with `ink` and put `canvas` text on it to make it stand
out: that reads as a light pill on a dark palette but a black one on a light
palette. Use `pop`/`onPop` (or `popSheen`) instead.

When writing UI, use `Aero.c.<role>` (with `.withAlpha(...)` or
`.withValues(alpha: ...)` for transparency) rather than a `Color(0x...)`
literal, unless it is an identity colour.
