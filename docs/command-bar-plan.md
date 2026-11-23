# Command bar: plan

Status: milestones 1–2 mostly done (`apps/pedal_ui/lib/command_bar.dart`). The bar covers navigation, the header menus (built from the menus themselves), loading presets by name, and pedal, drive, amp and cab controls with a preview on their own deck controls. Changes are undoable with a labelled snackbar, and there is a loudness confirmation. Studio actions (transport, record, loop, metronome, clips) are in too, and the current screen's commands rank a little higher. Still to come: advanced-graph node commands. Milestone 4 is built and tested against a fake model; it needs Laya installed (and bound to localhost) to be measured.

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
| 3. Intent model | "make it darker and add a slapback", "turn the echo thing down a bit" | A local decision model (Laya) picks registry commands and step sizes | about 0.3–1 s (to measure) | no |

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

#### Model: Laya (local)

Checked on 2026-11-23 against the model card (huggingface.co/convaiinnovations/laya) and the repo (github.com/NandhaKishorM/laya):
- **Licence and size:** Apache-2.0. The English checkpoint has 421M parameters (ModernBERT-large plus a decision head), about 808 MB as safetensors. Version 0.5's default engine adds a 0.8B reader; the plain checkpoint is what's used here.
- **Questions:** the app sends a `state` and typed `questions`:
  - `choice` with `criteria`;
  - `score`, which is ordinal and the weakest type;
  - `noul`, a yes/no probability.

  Answers come back as `choice`, `probabilities`, `route` ("auto" or "review"), `prediction_set` and `abstain`.
- **Server:** `laya-serve` provides `POST /v1/systemone`, the same protocol as TypeSafe Jev. It binds 0.0.0.0:8000 with no authentication unless `LAYA_API_KEY` is set, so it **must be run bound to 127.0.0.1**.
- **Limits that shape the design:**
  - About 512 tokens of context, roughly 320 of them for the state.
  - Weak with many options (77 labels: 0.43).
  - Over-confident as shipped. The authors say to gate on `route`, not on the probability, and to refit temperatures on your own data.
  - Zero-shot is weak on typed decisions; fine-tuning helps a lot.
- **Speed (stated):** 0.2–0.45 s per request on CPU; about 40 ms on a T4 GPU.

**How the bar uses it** (`services/catalog/pedal_catalog/intent.py`, `apps/pedal_ui/lib/command_bar.dart`):
- **Command:** one `choice` among at most 8 of the bar's best matches, plus "none".
- **Controls:** one `choice` per candidate control, at most 10, among five steps: down a lot, down a little, keep, up a little, up a lot.
  - The candidates come from the rig's controls that the request's tone words point to ("darker" → treble, cab high cut, EQ high), plus every control of any unit it names. With no match, the amp's tone stack is used.
  - The app turns a step into a value: a tenth or a quarter of the knob's travel, snapped to its steps. Levels move 2 or 5 dB. A cut that is off comes on at its usual frequency.
- **When it runs:**
  - If every answer comes back sure (route "auto" and above the confidence floor), it runs at once as one undo step.
  - Otherwise the answers come back as suggestions, each previewed on the unit's own controls, plus "Apply all". Nothing runs that wasn't asked for.
- **When it's not running:** the Ask row is shown greyed out with the reason.
- **Measuring it:** `services/catalog/tests/intent_phrasings.json` has 40 everyday requests, and `tests/intent_eval.py` scores a running model on them: command accuracy, move direction, and how often "sure" answers were right.

**Fallbacks:**
- If Laya isn't installed or isn't confident, layer 3 says "not sure" and shows the layer 1–2 results. It never guesses.
- A small generative model (llama.cpp, schema-constrained) is a later option for requests Laya's question structure can't express.
- Tone design ("something like early Van Halen") is handed to Tone Maker, not done by the bar.

All of it runs in the sidecar behind one interface (`interpret(text, registry, screen) -> plan`), so swapping models is a config change. Nothing leaves the machine.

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
  - The bar always uses **the input mic chosen in settings**, even when that's the recording mic. It's the same setting that vocal recording will use (the studio already has a VOCAL lane type).
  - Vocal takes and voice commands never happen at the same time, so sharing is fine.
  - **When the mic is on the audio interface the engine has open,** the engine captures it:
    - the audio thread copies the mic channel into a lock-free ring buffer, and does nothing else;
    - a worker thread streams it to the sidecar while push-to-talk is held.
    - This is the same path vocal recording will need, so it is built once.
  - **When the mic is a separate device** (laptop or USB mic), the sidecar opens it directly.
  - While listening, the bar shows a level meter and the live transcript.
- **Safety:**
  - push-to-talk only, so a loud amp can't trigger commands;
  - voice follows the same confirm rules as typing.
- The transcript lands in the bar's text field, so a wrong word can be fixed by typing.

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
│ CommandBar (overlay, "/")    │  text    │ interpret(): Laya (local)  │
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
   - Laya research first: license, question types, latency on desktop and Pi, ONNX/int8.
   - `interpret` in the catalog service, built from Laya questions; "not sure" fallback; the undo snackbar.
   - **Measure:** the phrasings test set's free-form half (top-1 command list, and how often it says "not sure").
5. **Generative fallback (optional)**
   - A small llama.cpp model, schema-constrained, for requests Laya's questions can't express. Only if milestone 4 shows a real gap.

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
- **Pi performance:** layers 1–2 are cheap. Whisper and Laya are measured before being enabled there.

## Decisions

1. **Local model, not Jev.** Layer 3 uses a local model; Laya is the candidate, pending research. It works offline, and nothing leaves the machine.
2. **Mic:** always the input mic chosen in settings, even when it's the recording mic. Voice commands and vocal takes don't overlap.
3. **Confirmation:** run immediately, including navigation. Confirm only actions that would really hurt by accident (see "When to confirm").
4. **Keys:** "/" only, no Ctrl+K.
