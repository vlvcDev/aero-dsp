# Command bar: plan

Status: plan, not started.

Press **/** anywhere in AERO>>DSP to open a search bar that reaches everything:
- **screens**, e.g. "chords", "advanced", "studio";
- **actions**, e.g. "tuner", "save riff", "undo";
- **settings and controls**, e.g. "reverb off", "delay mix 30", "gain up 3".

The bar also takes optional voice input. Blender's F3 menu search is the model: one place to type the name of anything instead of remembering where it lives.

## Goals

- Every screen, dialog and action the UI offers can be found from the bar, by name or by a common synonym.
- Every knob and switch on the current rig can be set from the bar, with values and units.
- Typing is instant and fully local: no network and no model in the typing path.
- Natural language, such as "make it darker and add a slapback", is an optional upper layer. It always shows what it will do before doing it.
- Voice is optional, push-to-talk, local where possible, and never touches the audio engine or its interface.
- Everything the bar changes can be undone.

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
| 3. Intent model | "make it darker and add a slapback", "something like early Van Halen" | A model maps the text to a short list of registry commands, shown for confirmation | about 0.3–3 s | depends on the model (see below) |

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
  - **Ctrl+K** opens as well;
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
- **Loudness guard:** level controls (gain, master, drive) move at most +6 dB per command. An absolute jump above that asks for confirmation.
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
- It is validated against the registry (unknown ids or out-of-range values are dropped) and shown as a checklist ("Treble −3 · Bass +2 · Delay on, 110 ms, mix 20%").
- **Apply** runs the whole list as one undo step. Nothing runs without that confirmation, except single navigation commands at high confidence.

#### Model options

| Option | Fit | Offline | Cost and latency | Notes |
|---|---|---|---|---|
| **Jev (TypeSafe)**, already integrated for ranking | Picks among candidate commands from layers 1 and 2, with a calibrated confidence. Strong at "which of these did they mean". | no | One small request; fast (to measure) | Best as a **reranker and disambiguator**. It already returns per-option score and confidence, and falls back cleanly when uncertain. Less suited to composing multi-step plans from scratch. |
| **The catalog service's planner** (OpenAI, already used by Tone Maker) | Free-form → JSON list of commands under a strict schema | no | ~1–3 s | Reuses the existing key handling in the catalog service. Flutter never holds a key. |
| **A local model** (llama.cpp; a 1–4B instruct model, grammar-constrained to the registry's JSON schema) | Both, offline | yes | Desktop: likely well under 1 s. Pi 5: slower (to measure); a 1B q4 model may be borderline. | Fully private and offline. Needs a model download (~1–3 GB) and runs in a sidecar, never in the engine. |

**Recommendation:**
- Layer 3 v1 asks Jev to choose among the top 10 candidates from layers 1 and 2. That covers fuzzy phrasings and voice mis-hearings cheaply.
- It falls back to the planner for multi-step requests.
- A local model comes in v2, behind the same sidecar interface (`interpret(text, registry, screen) -> plan`), so swapping models is a config change.
- With no network and no local model, layer 3 is shown as unavailable; layers 1–2 still work.

### Voice

- **Input:**
  - a mic button in the bar;
  - holding **/** for push-to-talk (release to send);
  - tapping the mic on the touchscreen.
- **Speech to text:**
  - whisper.cpp (tiny.en or base.en) in the catalog service, which already runs as a separate process;
  - the prompt is biased with the registry's vocabulary (pedal names, captures, presets, "TIGHT", "DE-MUD") so "dehiss" and "5153" come out right;
  - audio never leaves the machine.
- **Mic device:**
  - a separate input (laptop mic, USB or headset mic), chosen in settings;
  - never the audio interface the engine has open, and never the audio thread;
  - while recording, the bar shows a level meter and the live transcript.
- **Safety:**
  - a guitar through an amp is loud and the mic will hear it, so voice is push-to-talk only;
  - voice commands follow the same confirm rules as typed ones, plus a confirmation for any change to a level control.
- The transcript lands in the bar's text field, so a wrong word can be fixed by typing.

## Architecture

```
Flutter                                   catalog service (sidecar)
┌──────────────────────────────┐          ┌────────────────────────────┐
│ CommandBar (overlay, "/")    │  text    │ interpret(): Jev / planner │
│  ├ Layer 1 fuzzy  (local)    │ ───────▶ │ / local model              │
│  ├ Layer 2 grammar (local)   │ ◀─────── │ returns plan (registry ids)│
│  └ Layer 3 client            │  plan    │                            │
│ CommandRegistry              │          │ transcribe(): whisper.cpp  │
│  ├ static: nav, dialogs      │  audio   │                            │
│  └ dynamic: BoardView, rig,  │ ───────▶ │                            │
│    presets, studio           │ (mic)    └────────────────────────────┘
│ RigHistory (undo)            │
└──────────────────────────────┘
        │ existing client calls (setNodeControl, toggles…)
        ▼
pedal-engine (unchanged; the bar uses the same requests as the UI)
```

The bar adds no new engine requests. It calls the same methods the buttons call, so there's no second path to keep in sync.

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
   - Vocabulary biasing; mic device selection.
   - **Measure:** word accuracy on a recorded set of 50 spoken commands (to record), and latency from release to text.
4. **Intent model**
   - `interpret` in the catalog service; Jev reranker; planner fallback; checklist confirmation.
   - **Measure:** the phrasings test set's free-form half (top-1 command list, and how often it says "not sure").
5. **Local model (optional)**
   - llama.cpp sidecar option, schema-constrained.
   - **Measure:** latency and accuracy on desktop and Pi.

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
- **Wrong-but-confident actions** from voice or the model. Mitigations: everything goes through the registry; confirmation; the loudness guard; one undo step per command.
- **Mic picks up the guitar:** push-to-talk only; voice is off by default.
- **Pi performance:** layers 1–2 are cheap. Voice and the local model are measured before being enabled there.

## Open questions

1. Should Jev and the planner be allowed at all when offline mode is on, or should layer 3 be off unless a local model is installed?
2. Which mic should voice use on the touchscreen unit: built-in, USB, or headset?
3. Should single navigation commands from voice run without confirmation? Plan: yes, when the match is confident.
4. Is Ctrl+K wanted as well as "/", for people used to other apps' palettes?
