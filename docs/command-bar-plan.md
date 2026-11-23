# Command bar: plan

Status: milestones 1–2 done (`apps/pedal_ui/lib/command_bar.dart`). Layer 3 has the tone vocabulary built in (`tone_vocab.dart`); with a small embedded sentence model filling its gaps (tone and navigation). Laya was dropped. Voice (milestone 3) is postponed.

Press **/** anywhere in AERO>>DSP to open a search bar that reaches everything:
- **screens**, e.g. "chords", "advanced", "studio";
- **actions**, e.g. "tuner", "save riff", "undo";
- **settings and controls**, e.g. "reverb off", "delay mix 30", "gain up 3".

The bar also takes optional voice input. Blender's F3 menu search is the model: one place to type the name of anything instead of remembering where it lives.

## Goals

- Every screen, dialog and action the UI offers can be found from the bar, by name or by a common synonym.
- Every knob and switch on the current rig can be set from the bar, with values and units.
- Typing is instant and fully local: no network and no model in the typing path.
- Natural language, such as "make it darker and add a slapback", is an optional upper layer, run by a local model.
- Voice is optional, push-to-talk and fully local. It uses the input mic chosen in settings, even when that's the recording mic.
- Everything the bar changes can be undone. Commands run without confirmation, except the few that would really hurt to do by accident.

## Non-goals (for now)

- A wake word, or always-listening voice.
- Commands that span sessions, such as "every morning do X".
- Replacing the UI's own controls: the bar is a shortcut, not a second UI.

## The layers

Each layer runs only when the one below can't settle the input. Everything a layer produces comes from the same **registry**, so no layer can invent an action the app doesn't have.

| Layer | Input it handles | How | Speed | Needs network |
|---|---|---|---|---|
| 0. Registry | – | Every destination and action, described once | – | no |
| 1. Fuzzy search | "chords", "adv", "rvb", "tuner" | Ranked text match over names, aliases and context | < 16 ms per keystroke | no |
| 2. Command grammar | "reverb off", "delay mix 30", "gain +3 dB", "bpm 120", "preset clean fender" | A small parser over the registry's parameters | < 16 ms | no |
| 3. Describing words | "make it darker and add a slapback", "the delay is too loud" | The built-in tone vocabulary (and, next, a small embedded sentence model) turns them into control moves | < 16 ms (model: about 6 ms) | no |

Voice feeds text into the same pipeline: transcript → layer 1/2 → layer 3.

### Layer 0: the command registry

A new `command_bar.dart` holds a `CommandRegistry`, and each area of the app registers its commands with it. A command is:

```dart
class Command {
  final String id;              // 'nav.practice.chords', 'pedal.44.toggle'
  final String title;           // 'Go to Chords'
  final String section;         // 'Go to', 'Pedals', 'Presets', 'Settings', 'Studio' …
  final List<String> aliases;   // ['chord chart', 'chord library']
  final IconData icon;          // same icons as the board (Mdi / EffectKind.icon)
  final String? disabledReason; // 'Engine offline' → shown greyed, not hidden
  final List<Param> params;     // e.g. Param.number('mix', 0..100, unit: '%')
  final Set<String> contexts;   // screens where it ranks higher
  final bool destructive;       // asks to confirm (delete preset, discard patch)
  final Future<void> Function(Map<String, Object> args) run;
}
```

**Static commands** come from what the app already has:
- **Workspaces:** PEDALS, STUDIO, PRACTICE (`_WorkspaceTabs`); Advanced on/off (`_setAdvanced`).
- **Practice sections:** DRILL, TABS, SCALES, CHORDS, TUNER (`PracticeSection`); scale views GROUPS, SHAPES, NAVIGATE, SHRED (`ScaleView`).
- **Header menus:**
  - TONE: tone browser, TONE3000, Tone Maker, Tone Lab, presets;
  - TAKES: Riff Vault, save last riff, history;
  - TOOLS: tuner, audio outputs, metronome, test audio.
- **Dialogs:** all the `_show…` entry points in `main.dart`: capture and cab pickers, add pedal, looper, custom tabs, tempo verify, backing generator and so on.
- **Global actions:** undo, quick save, save riff, plus the existing shortcuts (Ctrl+S, Ctrl+Z, Ctrl+R, T). The bar shows their keys, as Blender does.
- **Studio:** the studio's `keyBindings` actions (transport, record, loop and so on), registered while the studio is open.

**Dynamic commands** are generated from live state and rebuilt when it changes:
- **Board:** one entry per pedal and rack unit (`BoardView.pedals`, `BoardView.rack`, with #n when a rig has several). Each has:
  - **toggle**;
  - **open**;
  - **one parameter command per control**, with range, unit and step taken from the existing control definitions (`_ControlDefinition`, `setNodeControl`).
- **Library:**
  - presets: load, save over, rename, delete (destructive);
  - captures and IRs: load into a slot;
  - riffs in the Riff Vault: open, play.
- **Advanced graph:** add a node of any type, select a node, toggle or delete it.

A coverage test walks the registry and fails when a header menu item, practice section or workspace has no command. This keeps the bar complete as the UI grows.

### Layer 1: fuzzy search

- **Matching:** words, prefixes and initials ("dly" → delay), fuzzy subsequences, and aliases from a small synonym table: verb → reverb, dist → drive, od → overdrive, cab → cabinet, comp → compressor, hall/room → reverb, echo → delay.
- **Ranking:** match quality, then context (commands for the current screen first), then recent and frequent use (stored locally).
- **Results** are grouped by section, with icon, title, the path to it ("Practice › Chords"), the shortcut, and the current value for parameters ("Reverb mix · 25%").
- **Keys:**
  - **/** opens (ignored while a text field has focus, like the existing single-key shortcuts);
  - Esc closes;
  - ↑/↓ move the selection;
  - Enter runs the selected command;
  - Tab moves to the selected command's first parameter.
- **Touch:** a search pill in the header opens the bar on the touchscreen.

### Layer 2: command grammar

A deterministic parser for "<target> <verb or parameter> <value>". It covers most short commands, typed or spoken.

- **Targets** are registry entries found by layer 1: "reverb", "delay #2", "amp", "preset clean fender".
- **Verbs and values:**
  - on/off/toggle/bypass;
  - a number with an optional unit: `30`, `30%`, `-6 dB`, `350 ms`, `120 bpm`;
  - relative changes: `up 3`, `+3`, `down`, `more`, `less`;
  - named steps: `max`, `min`, `half`, `default`.
- **Units** are converted to each control's own units, and values are clamped to its range.
- The bar shows the parsed result before Enter ("Reverb › Mix: 25% → 30%") and runs it on Enter. An unparseable value is shown as such, not guessed.
- **Loudness guard:** a rise of more than 6 dB in output, gain or drive in one command asks for confirmation (see "When to confirm").
- **Undo:** each change goes through `RigHistory` with a label ("Bar: reverb mix 30%"), so Ctrl+Z and the snackbar UNDO work.

### Layer 3: the intent model

Used only when layers 1–2 have no confident match, or when the user picks "Ask AERO…" (the last result row, and the default for long voice input).

- **Input:**
  - the text;
  - the current screen;
  - a compact description of the registry: command ids, titles, parameter ranges and current values for the active rig. That's a few KB, and no audio.
- **Output:**
  - a short list of registry commands with arguments, or a navigation target;
  - a confidence score.
- It is validated against the registry: unknown ids or out-of-range values are dropped.
- It **runs straight away** (see "When to confirm"), as one undo step. A snackbar lists what changed ("Treble −3 · Bass +2 · Delay on, 110 ms, mix 20%") with UNDO.

#### Tone vocabulary, then a small embedded model (Laya dropped)

Laya was checked and dropped (2026-11-23): a 2 GB Python/PyTorch install running as a separate server is no way to ship a product. Layer 3 is now built into the app.

**1. The tone vocabulary** (`apps/pedal_ui/lib/tone_vocab.dart`), with no model:
- **Phrase lists** map describing words and complaints to control moves: "darker", "too fizzy", "more space", "boomy", "slapback".
- **Modifiers** set the direction and size:
  - "too", "less", "not so" flip a desire word; a complaint is fixed either way;
  - "not … enough" keeps the direction;
  - "a bit" means a small step; "way" or "a lot" a big one.
- **Thing-and-direction pass:** a thing anywhere in the clause plus the nearest direction word: "push the mids", "back off the distortion", "the top end hurts".
- **Naming a unit scopes the words:** "the delay is too loud" means the delay's mix.
- **Steps:** a tenth or a quarter of a knob's travel, on its own steps; levels move 2 or 5 dB.
- **In the bar:** suggestions appear live as you type under SUGGESTED CHANGES, each previewed on its unit's controls, with an "Apply all" row that is one undo step. A pedal that is off is switched on when a request brings it in.

**Measured** (`test/tone_vocab_test.dart` on `test/command_phrasings.json`):

| Set | Right | Wrong move | Nothing |
|---|---:|---:|---:|
| `cases` (built against) | 25/25 | 0 | 0 |
| `held_out` (written next, then fixed against) | 25/25 | 0 | 0 |
| `fresh` (written after, never tuned against) | **11/25** | 5 | 9 |

The fresh number is the honest one: word lists don't generalize far. Its wrong moves:
- "sounds really dark, open it up" → darker;
- "the gate is too aggressive" → less gain;
- "small room" → more bass;
- "the delay is drowning everything" → less reverb;
- "mushy when I chug" → less gain.

**2. A small embedded sentence model, tried** (scratch experiment):
- **Model:** all-MiniLM-L6-v2, int8 ONNX, 23 MB, 6 ms per request on the laptop CPU.
- **Method:** each clause is matched to the nearest vocabulary phrase.
- **What it gets right:** it finds what the request is about very well ("roll off some highs" → highs, "the delay is drowning everything" → delay, "just one or two repeats" → one repeat).
- **What it gets wrong:** the direction, as sentence models do with negation ("roll off", "kill", "too" land next to their opposites).
- **On its own:** fresh 14 right and 11 wrong.
- **Navigation by command title alone:** 10/15.

**The hybrid (built):**
- **Tone:** clauses the vocabulary can't place go to the model (run in the engine, `embed_text`, about 20 ms after a 0.5 s first load). It finds the nearest vocabulary phrase or thing, and the direction rules decide which way.
- **Navigation:** when the search finds only loose matches for a request of a few words, the command whose title or alias is closest in meaning leads, as BEST GUESS.
- **Shipping:** phrase vectors ship as an asset (`assets/command_bar/examples.json`, built by `tools/command_bar_embeddings.py`). The model is fetched by `tools/fetch_sense_model.sh` for development and installs to `/usr/share/pedal/sense`. Without it, the bar uses the vocabulary alone.

**Measured on untouched sets** (`test/tone_sense_test.dart`), each before any fixes against it:

| Set | Vocabulary alone (right / wrong / nothing) | Hybrid | Navigation by meaning |
|---|---|---|---|
| `fresh2` | 15 / 2 / 8 | 21 / 3 / 1 | – |
| `fresh3` | 9 / 2 / 9 | 15 / 5 / 0 | 7 / 10 |

Every set has since been used for fixes, so all are now 0 wrong. Each new set shows new idioms ("pull out", "drown it in", "flatten out"), so the honest expectation for unseen wording is roughly 75–80 % right, with some wrong moves. The way to improve it is new phrasings from real use, each added as a fresh set and measured before it is fixed against. A wrong move is a previewed suggestion and one undo away.


## When to confirm

Commands run immediately, typed or spoken, from any layer. Navigation never asks. Everything goes through undo, and a snackbar says what happened.

A confirmation appears only for actions that would really hurt to do by accident:
- **Losing work:**
  - deleting a preset, riff, take, track, capture or IR;
  - overwriting a saved preset;
  - discarding a custom patch or unsaved edits;
  - clearing a recording.
- **Loudness:** raising output, gain or drive by more than 6 dB in one command.
- **Starting or stopping a recording** that would overwrite an existing take.
- **Anything layer 3 marks as low confidence:** these show as suggestions to click, not as confirm dialogs.

The registry's `destructive` flag marks these, and the coverage test checks that every delete, discard and overwrite has it.

## Architecture

```
Flutter                                   catalog service (sidecar)
┌──────────────────────────────┐          ┌────────────────────────────┐
│ CommandBar (overlay, "/")    │  text    │                            │
│  ├ Layer 1 fuzzy  (local)    │ ───────▶ │                            │
│  ├ Layer 2 grammar (local)   │ ◀─────── │ returns plan (registry ids)│
│  └ Layer 3 client            │  plan    │                            │
│ CommandRegistry              │          │ transcribe(): whisper.cpp  │
│  ├ static: nav, dialogs      │  audio   │                            │
│  └ dynamic: BoardView, rig,  │ ───────▶ │                            │
│    presets, studio           │ (mic*)   └────────────────────────────┘
│ RigHistory (undo)            │
└──────────────────────────────┘
        │ existing client calls (setNodeControl, toggles…)
        ▼
pedal-engine (same requests as the UI; plus a mic stream for voice and vocals)
```

The bar adds no new engine requests for control. It calls the same methods the buttons call, so there's no second path to keep in sync.

\* The mic comes from the engine when it's on the engine's audio interface (ring buffer off the audio thread), or straight from the device otherwise. The engine's mic stream is shared with future vocal recording.

## Milestones

1. **Bar, registry, navigation**
   - "/" overlay, layer 1, and static commands: workspaces, Advanced, practice sections, header menus, dialogs, global actions.
   - Recent and frequent ranking; the coverage test.
   - **Done when** every header item, section and workspace is reachable in ≤ 3 keystrokes plus Enter, in tests.
2. **Rig control**
   - Dynamic pedal, rack, preset and capture commands; layer 2 grammar; the loudness guard; undo integration; parsed-result preview.
   - **Done when** a test set of about 150 typed commands (a phrasings table checked into tests) gets ≥ 95 % top-1 for layers 1–2.
3. **Voice**
   - The catalog service gains `transcribe` (whisper.cpp) and the bar gains push-to-talk.
   - A mic input setting, shared with vocal recording; an engine mic stream for when the mic is on the interface.
   - Vocabulary biasing.
   - **Measure:** word accuracy on a recorded set of 50 spoken commands (to record), and latency from release to text.
4. **Intent model**
   - Done: the tone vocabulary, built in, with suggestions previewed and Apply all as one undo step.
   - Next: the embedded-model hybrid (the model picks the thing, the rules the direction), measured on a fresh set.
   - **Measure:** the phrasings test set's free-form half (top-1 command list, and how often it says "not sure").
5. **Generative fallback (optional)**
   - Optional online assistant (a hosted model behind AERO's own server) for long, multi-step requests; the app works fully without it.

Milestones 1–2 need no network, models or new dependencies, and deliver most of the everyday value.

## Testing

- Widget tests:
  - "/" opens and closes;
  - "/" is ignored in text fields;
  - keyboard navigation;
  - each section's commands run their callbacks.
- **Phrasings table** (`test/command_phrasings.dart`): input → expected command id and args, used by milestones 2 and 4.
- Coverage test: everything in the header menus, workspaces and practice sections has a command.
- Grammar unit tests: units, clamping, relative changes, the loudness guard.
- Layer 3 and voice tests use a fake sidecar, so tests never need network, keys or a mic.

## Risks

- **Registry drift:** new UI without commands. Mitigation: the coverage test, plus registering commands next to the widgets that own them.
- **Wrong-but-confident actions** from voice or the model. Mitigations: everything goes through the registry; confirmation for costly actions; the loudness guard; one undo step per command with a visible UNDO.
- **Mic picks up the guitar:** push-to-talk only; voice is off by default.
- **Shared mic:** voice and vocal recording use the same input. Push-to-talk is disabled while a track is recording.
- **Pi performance:** layers 1–2 are cheap. Whisper and the embedded model are measured before being enabled there.

## Decisions

1. **Built in, not a server.** Layer 3 is the app's own tone vocabulary plus, if it earns its place, a small embedded model (ONNX, about 23 MB). Laya was tried on paper and dropped as too heavy to ship.
2. **Mic:** always the input mic chosen in settings, even when it's the recording mic. Voice commands and vocal takes don't overlap.
3. **Confirmation:** run immediately, including navigation. Confirm only actions that would really hurt by accident (see "When to confirm").
4. **Keys:** "/" only, no Ctrl+K.
