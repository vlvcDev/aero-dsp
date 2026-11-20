part of 'main.dart';

/// One "?" explanation: what it is, what each control does, and tips.
class HelpTopic {
  const HelpTopic(this.title, this.summary,
      {this.controls = const [], this.tips = const []});

  final String title;
  final String summary;

  /// (control label, what it does).
  final List<(String, String)> controls;
  final List<String> tips;
}

/// A small "?" that opens [topic]. Put it where an explanation is needed
/// instead of filling the screen with help text.
class HelpButton extends StatelessWidget {
  const HelpButton(this.topic, {this.color, super.key});

  final HelpTopic topic;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: 'What does this do?',
        // Fits inside a heading line so adding it never pushes controls down
        // on the 480x320 screen.
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const Size(30, 20)),
        constraints: const BoxConstraints.tightFor(width: 30, height: 20),
        padding: EdgeInsets.zero,
        iconSize: 18,
        color: color ?? LostChrome.ice,
        icon: const Icon(Icons.help_outline),
        onPressed: () => showHelp(context, topic),
      );
}

Future<void> showHelp(BuildContext context, HelpTopic topic) =>
    showDialog<void>(
      context: context,
      builder: (context) => _HelpDialog(topic: topic),
    );

class _HelpDialog extends StatelessWidget {
  const _HelpDialog({required this.topic});

  final HelpTopic topic;

  @override
  Widget build(BuildContext context) {
    const heading = TextStyle(
        color: LostChrome.lime,
        fontWeight: FontWeight.w900,
        fontSize: 12,
        letterSpacing: 1.1);
    const body =
        TextStyle(color: Color(0xffd9f4ff), fontSize: 14, height: 1.35);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      backgroundColor: const Color(0xf00b2552),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: LostChrome.ice)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
            child: Row(children: [
              const Icon(Icons.help_outline, color: LostChrome.lime, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(topic.title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 17,
                        letterSpacing: .8)),
              ),
              IconButton(
                tooltip: 'Close help',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(topic.summary, style: body),
                  if (topic.controls.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('CONTROLS', style: heading),
                    for (final (label, text) in topic.controls)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text.rich(TextSpan(style: body, children: [
                          TextSpan(
                              text: '$label  ',
                              style: const TextStyle(
                                  color: LostChrome.pearl,
                                  fontWeight: FontWeight.w900)),
                          TextSpan(text: text),
                        ])),
                      ),
                  ],
                  if (topic.tips.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('TIPS', style: heading),
                    for (final tip in topic.tips)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('•  $tip', style: body),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

const _savedWithPreset =
    'Every setting here is saved with your preset. Drag a slider up or down to change it.';

HelpTopic effectHelp(EffectKind effect, EngineSnapshot snapshot) =>
    switch (effect) {
      EffectKind.gate => const HelpTopic(
            'Noise gate',
            'Silences hiss and hum when you stop playing. It listens to your clean guitar (before the amp), '
                'so it knows the difference between a note fading and amp noise, then mutes the amp\'s output.',
            controls: [
              (
                'THRESHOLD',
                'How loud your guitar must be to open the gate. Lower = more sensitive.'
              ),
              (
                'HYSTERESIS',
                'How far a ringing note may fade below THRESHOLD before the gate closes. More = longer sustain.'
              ),
              (
                'HOLD',
                'Keeps the gate open this long after the note drops, bridging short gaps between notes.'
              ),
              (
                'RELEASE',
                'How quickly the gate fades shut. Short = tight and choppy; long = natural.'
              ),
              (
                'REDUCTION',
                'How much noise is removed when closed. 90 dB is silence; 20–30 dB just tames it.'
              ),
              (
                'FEEL buttons',
                'TIGHT RHYTHM, NATURAL SUSTAIN and GENTLE CLEANUP set hold, release, hysteresis and reduction. They keep your THRESHOLD.'
              ),
            ],
            tips: [
              'Use the noise-floor LEARN on the board to set THRESHOLD for you.',
              'For staccato metal riffs: TIGHT RHYTHM. For leads and cleans: NATURAL SUSTAIN.',
              _savedWithPreset,
            ]),
      EffectKind.dehiss => const HelpTopic(
            'DEHISS',
            'Removes high-gain amp hiss as notes fade, but only in the treble above ABOVE, so the body of each note stays. '
                'Unlike the gate it works while notes are still ringing.',
            controls: [
              (
                'THRESHOLD',
                'Hiss quieter than this is removed. LEARN sets it from your actual hiss.'
              ),
              (
                'ABOVE',
                'Only frequencies above this are cleaned. Raise it if fading notes lose brightness.'
              ),
              ('REDUCTION', 'How much the hiss is turned down.'),
              (
                'LEARN',
                'Press it and don\'t play for 2 seconds; it measures your hiss and sets THRESHOLD.'
              ),
            ],
            tips: [
              'Run LEARN again after changing amp gain or captures.',
              _savedWithPreset,
            ]),
      EffectKind.demud => const HelpTopic(
            'DE-MUD',
            'Cuts the low mids (the "boom" around 250 Hz) only while palm mutes and low chords boom, so fast riffs stay separate '
                'without thinning out single notes.',
            controls: [
              (
                'THRESHOLD',
                'How far the low mids may stand out from the rest of the tone before cutting. LOWER it for more cut. It\'s relative, so it works the same on any capture.'
              ),
              (
                'FREQ',
                'Centre of the band that gets cut. 200–300 Hz for most high gain.'
              ),
              ('MAX CUT', 'The most it will ever cut.'),
              ('CUT meter', 'How much it is cutting right now.'),
            ],
            tips: [
              'Aim for CUT 3–6 dB on chugs and about 0 on single notes.',
              _savedWithPreset,
            ]),
      EffectKind.compressor => const HelpTopic(
            'Compressor',
            'Evens out your picking before the amp: loud notes are turned down, so quiet ones sit closer to them. '
                'More sustain, tighter rhythm, smoother cleans.',
            controls: [
              (
                'THRESHOLD',
                'Level where it starts working. Lower = more compression.'
              ),
              (
                'RATIO',
                'How hard it squeezes above THRESHOLD. 2:1 gentle, 4:1 firm, 8:1+ heavy.'
              ),
              (
                'ATTACK',
                'How fast it grabs a note. Slow (10–30 ms) lets the pick click through.'
              ),
              ('RELEASE', 'How fast it lets go after a note.'),
              (
                'MIX',
                'Blends in your uncompressed signal (parallel compression).'
              ),
              ('LEVEL', 'Extra output volume.'),
              (
                'AUTO MAKEUP',
                'Adds back the volume it took away, so engaging it doesn\'t change how hard the amp is driven.'
              ),
              (
                'GR',
                'Gain reduction: how much it is turning you down right now.'
              ),
              (
                'FEEL buttons',
                'SUSTAIN evens out long notes; SNAP lets the pick through for articulate cleans and crunch; TRANSPARENT blends in the dry signal.'
              ),
            ],
            tips: [
              'For high gain, keep it gentle (SNAP); the amp already compresses.',
              _savedWithPreset,
            ]),
      EffectKind.eq => const HelpTopic(
            'EQ', 'A three-band tone control after the amp and cab.',
            controls: [
              ('LOW', 'Bass shelf at 150 Hz.'),
              (
                'MID',
                'Mid bell at 425 Hz: cut for scooped, boost to cut through a mix.'
              ),
              ('HIGH', 'Treble shelf at 1.8 kHz.'),
            ],
            tips: [
              'Cut before you boost: small cuts usually sound better than big boosts.',
              _savedWithPreset,
            ]),
      EffectKind.chorus => const HelpTopic('Chorus',
            'Adds a slightly detuned, moving copy of your sound for width and shimmer. Great on cleans.',
            controls: [
              ('RATE', 'Speed of the movement.'),
              ('DEPTH', 'How much the copy detunes.'),
              ('MIX', 'How loud the copy is.'),
            ],
            tips: [
              _savedWithPreset
            ]),
      EffectKind.flanger => const HelpTopic(
            'Flanger', 'A sweeping, metallic "jet plane" whoosh.',
            controls: [
              ('RATE', 'Speed of the sweep.'),
              ('DEPTH', 'How wide the sweep is.'),
              (
                'FEEDBACK',
                'Sharpness and ring of the effect. Negative values sound hollower.'
              ),
              ('MIX', 'How much effect is blended in.'),
            ],
            tips: [
              _savedWithPreset
            ]),
      EffectKind.tremolo => const HelpTopic(
            'Tremolo', 'Pulses your volume up and down.',
            controls: [
              ('RATE', 'Pulses per second.'),
              (
                'DEPTH',
                'How far the volume dips. 100% chops fully to silence.'
              ),
            ],
            tips: [
              _savedWithPreset
            ]),
      EffectKind.octaver => HelpTopic('Octaver',
            'Adds a voice one octave below what you play, before the amp, for huge low riffs.',
            controls: [
              (
                'ANALOG',
                'Classic octave-down grit. Single notes only, no added delay.'
              ),
              (
                'CLEAN',
                'Works with chords and sounds cleaner. The octave voice trails by '
                    '${snapshot.octaverCleanLatencyMs.toStringAsFixed(0)} ms; your dry note stays immediate.'
              ),
              ('OCTAVE MIX', 'How loud the octave voice is.'),
            ],
            tips: const [
              _savedWithPreset
            ]),
      EffectKind.delay =>
        const HelpTopic('Delay', 'Echoes of what you play.', controls: [
          ('TIME', 'Time between echoes.'),
          ('FEEDBACK', 'How many echoes. High values repeat for a long time.'),
          ('MIX', 'How loud the echoes are.'),
          (
            'DUCK',
            'Pushes the echoes down while you play and lets them swell back when you stop. Fast runs stay tight; the echoes fill the gaps.'
          ),
        ], tips: [
          'For leads, try DUCK 50–70% with a higher MIX than usual.',
          _savedWithPreset,
        ]),
      EffectKind.reverb => const HelpTopic(
            'Reverb', 'The sound of a room or hall around your guitar.',
            controls: [
              ('DECAY', 'How long the reverb rings.'),
              ('MIX', 'How much reverb you hear.'),
              (
                'DUCK',
                'Pushes the reverb down while you play and lets it swell back when you stop.'
              ),
            ],
            tips: [
              'For high gain, keep MIX low or use DUCK so palm mutes stay tight.',
              _savedWithPreset,
            ]),
      EffectKind.harmonizer => HelpTopic(
            'HARMONY',
            'Adds a second guitar that follows your notes a set distance away, staying in key, '
                'so a 3RD UP is minor or major as the key needs. Play single notes; chords confuse it.',
            controls: [
              (
                'KEY',
                'The key you\'re playing in. HARMONY IN THIS KEY on the SCALES page sets it for you.'
              ),
              ('SCALE', 'Which notes count as "in key".'),
              (
                'INTERVAL',
                'How far away the harmony is, in scale steps (3RD UP, 5TH UP, OCT DOWN…).'
              ),
              ('HARMONY', 'Volume of the second voice.'),
            ],
            tips: [
              if (snapshot.harmonizerLatencyMs > 0)
                'The second voice trails by about ${snapshot.harmonizerLatencyMs.toStringAsFixed(0)} ms, like a tight double-track.',
              '3RD UP and 5TH UP are the classic twin-guitar sounds.',
              _savedWithPreset,
            ]),
    };

HelpTopic slotHelp(ModelSlot slot) => slot == ModelSlot.pre
    ? const HelpTopic('Pedal slot',
        'A NAM capture of a drive pedal (overdrive, boost, fuzz) placed before the amp.',
        controls: [
            (
              'DRIVE',
              'Level going into the capture. It\'s not the pedal\'s own gain knob (that\'s baked into the capture); more DRIVE just hits it harder.'
            ),
            ('MIX', 'Blends the pedal with your clean signal.'),
            (
              'LEVEL',
              'Output volume of the pedal into the amp. A "boost" is low gain with LEVEL up.'
            ),
            (
              'NORMALIZE',
              'Matches loudness between captures using their loudness data (-18 LUFS). Captures without that data are left alone.'
            ),
            (
              'AUTO DRY/WET ALIGN',
              'When MIX is between dry and wet, lines up the dry signal with the capture\'s delay so they don\'t cancel. Rechecked when a capture loads.'
            ),
            (
              '6-BAND EQ',
              'PRE shapes what goes into the distortion, POST shapes what comes out.'
            ),
          ],
        tips: [
            'For tight metal: a low-gain boost (DRIVE low, LEVEL up) in front of a high-gain amp.',
          ])
    : const HelpTopic('Amp slot',
        'A NAM capture of an amp (or a full rig). These controls shape it like an amp\'s front panel.',
        controls: [
            (
              'BASS / MID / TREBLE',
              'Tone stack after the amp, matched to TONE3000\'s controls so their settings carry over.'
            ),
            ('VOLUME', 'Output level of the amp.'),
            (
              'TIGHT',
              'Low cut before the amp\'s gain stage, for tighter palm mutes. 100–150 Hz is the classic "tight boost" setting. Tap to turn off.'
            ),
            (
              'NORMALIZE',
              'Matches loudness between captures using their loudness data (-18 LUFS).'
            ),
            (
              '6-BAND EQ',
              'PRE shapes what goes into the amp, POST shapes what comes out.'
            ),
          ],
        tips: [
            'Muddy palm mutes: raise TIGHT before cutting BASS.',
          ]);

const namEqHelp = HelpTopic(
  '6-band EQ',
  'A detailed EQ around the capture.',
  controls: [
    (
      'PRE NAM',
      'EQ before the capture: changes what gets distorted, so it changes the character of the gain.'
    ),
    (
      'POST NAM',
      'EQ after the capture: shapes the final tone like a studio EQ.'
    ),
    (
      'Bands',
      'Pick LOW, LOW MID, MID, HIGH MID, BITE or HIGH, then set its FREQUENCY and GAIN.'
    ),
    ('WIDTH / Q', 'Width of the band. Higher = narrower and more resonant.'),
    (
      'SHELF / CUT',
      'LOW and HIGH can be a shelf (boost or cut everything beyond FREQUENCY) or a cut filter (remove everything beyond it).'
    ),
    (
      'EQ ACTIVE / RESET EQ',
      'Turn the whole EQ on or off, or set every band back to flat.'
    ),
  ],
  tips: [
    'The dry part of a pedal MIX is not EQ\'d.',
    'Boosts raise the volume; trim LEVEL or VOLUME after.',
  ],
);

const cabinetHelp = HelpTopic(
  'Cabinet',
  'An impulse response (IR): a recording of a speaker cabinet and microphone. It turns the amp\'s raw, fizzy output into a '
      'speaker sound. Loudness is matched automatically.',
  controls: [
    ('CHANGE IR', 'Load a single IR (WAV file).'),
    (
      'FOLDER',
      'Load a folder of WAVs as one cab with switchable presets; the arrows step through them.'
    ),
    ('CLEAR', 'Remove the cab.'),
    ('LEVEL', 'Output volume after the cab.'),
    ('LOW CUT', 'Removes rumble below this frequency. Tap to turn off.'),
    ('HIGH CUT', 'Removes fizz above this frequency. Tap to turn off.'),
  ],
  tips: [
    'Fizzy or harsh: HIGH CUT around 6–8 kHz. Boomy: LOW CUT around 80–100 Hz.',
    'Use only one cab: if your amp capture is a full rig (with a cab), turn this off.',
  ],
);

const looperHelp = HelpTopic(
  'Looper',
  'Records what you play and loops it so you can play over it. Up to 30 seconds; loops are cleared when the app restarts.',
  controls: [
    ('BPM / BARS', 'Tempo and loop length (1, 2, 4 or 8 bars).'),
    (
      'COUNT IN + RECORD',
      'Four clicks, then it records exactly on beat one and switches to playback at the end of the bars you chose.'
    ),
    ('PLAY', 'Plays the loop.'),
    ('OVERDUB', 'Layers new playing on top of the loop.'),
    ('STOP', 'Stops playback.'),
  ],
);

const tunerHelp = HelpTopic(
  'Tuner',
  'Play any single string: it shows the nearest note, with the notes either side above it. '
      'It listens to your clean guitar before the amp, so your sound doesn\'t change while tuning.',
  controls: [
    (
      'Needle',
      'Left of centre = flat (tune up), right = sharp (tune down). Green = in tune (within 3 cents).'
    ),
    ('Lights', 'Left arrow: flat. Dot: in tune. Right arrow: sharp.'),
    (
      'A4',
      'Reference pitch. Leave at 440 unless matching a recording; double-tap to reset.'
    ),
  ],
);
