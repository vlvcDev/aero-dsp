part of 'main.dart';

// The command bar's tone vocabulary: describing words ("darker", "too
// fizzy", "more space") read as moves of the rig's own controls, with no
// model. See docs/command-bar-plan.md, layer 3.

/// Moves the first of [keys] the rig has, by [sign], or sets it [to].
class _ToneMove {
  const _ToneMove(this.keys, this.sign, {this.to, this.big = false});
  final List<String> keys;
  final int sign;
  final double? to;

  /// Always a big step ("drown it in reverb").
  final bool big;
}

/// Phrases that mean the same moves. A [complaint] names a problem
/// ("fizzy"): its moves fix it, and "too" doesn't flip it.
class _ToneWord {
  const _ToneWord(this.phrases, this.moves, {this.complaint = false});
  final List<String> phrases;
  final List<_ToneMove> moves;
  final bool complaint;
}

const _bright = ['amp_treble_db', 'eq_high_db'];
const _bass = ['amp_bass_db', 'eq_low_db'];
const _mids = ['amp_mid_db', 'eq_mid_db'];
const _gain = ['pedal_drive_db'];
const _volume = ['amp_volume_db', 'cabinet_gain_db', 'pedal_level_db'];
const _space = ['reverb_mix'];
const _tail = ['reverb_decay_seconds'];
const _echo = ['delay_mix'];
const _repeats = ['delay_feedback'];
const _tight = ['amp_tight_hz'];
const _squash = ['compressor_threshold_db'];
const _gate = ['gate_threshold_db', 'dehiss_threshold_db'];
const _movement = ['chorus_mix', 'flanger_mix', 'tremolo_depth'];

const _toneWords = [
  // Brightness.
  _ToneWord([
    'bright',
    'brighter',
    'sparkle',
    'sparkly',
    'sparklier',
    'crisp',
    'crisper',
    'clear',
    'clearer',
    'more top',
    'more top end',
    'more treble',
    'more high end',
    'more highs',
    'more bite',
    'airy',
    'airier',
    'more air',
    'glassy',
    'glassier',
    'shimmery',
    'chimey',
    'chimier',
    'jangly',
  ], [
    _ToneMove(_bright, 1)
  ]),
  _ToneWord([
    'dark',
    'darker',
    'mellow',
    'mellower',
    'smooth',
    'smoother',
    'less treble',
    'less highs',
    'less high end',
    'less top end',
    'rounder',
    'softer top',
    'jazzier',
  ], [
    _ToneMove(_bright, -1)
  ]),
  _ToneWord([
    'fizzy',
    'fizz',
    'harsh',
    'shrill',
    'ice pick',
    'icepick',
    'piercing',
    'sharp',
    'tinny',
    'brittle',
    'scratchy',
    'spiky',
    'trebly',
    'too much treble',
    'too much top end',
  ], [
    _ToneMove(_bright, -1)
  ], complaint: true),
  _ToneWord([
    'muffled',
    'dull',
    'lifeless',
    'flat',
    'veiled',
    'blanket'
  ], [
    _ToneMove(_bright, 1)
  ], complaint: true),
  // Warmth and body.
  _ToneWord(['warm', 'warmer', 'creamy', 'creamier', 'vintage', 'woman tone'],
      [_ToneMove(_bass, 1), _ToneMove(_bright, -1)]),
  _ToneWord([
    'cold',
    'sterile',
    'clinical'
  ], [
    _ToneMove(_bass, 1),
    _ToneMove(_bright, -1)
  ], complaint: true),
  _ToneWord([
    'full',
    'fuller',
    'thick',
    'thicker',
    'fat',
    'fatter',
    'beefy',
    'beefier',
    'more body',
    'more bass',
    'more low end',
    'more lows',
    'more bottom',
    'chunky',
    'chunkier',
    'meaty',
    'meatier',
    'girthy',
  ], [
    _ToneMove(_bass, 1)
  ]),
  _ToneWord(['thinner', 'less bass', 'less low end', 'less lows', 'leaner'],
      [_ToneMove(_bass, -1)]),
  _ToneWord([
    'boomy',
    'muddy',
    'mud',
    'flubby',
    'woofy',
    'bloated',
    'too much bass',
    'too much low end',
    'farty',
    'loose low end',
    'wooly',
    'woolly',
  ], [
    _ToneMove(_bass, -1),
    _ToneMove(_tight, 1)
  ], complaint: true),
  _ToneWord([
    'thin',
    'weedy',
    'weak',
    'no bottom',
    'no low end'
  ], [
    _ToneMove(_bass, 1)
  ], complaint: true),
  // Mids.
  _ToneWord([
    'more mids',
    'more mid',
    'more midrange',
    'cut through',
    'cuts through',
    'more presence',
    'honkier',
    'vocal',
    'vocalish',
    'punchier mids',
  ], [
    _ToneMove(_mids, 1)
  ]),
  _ToneWord([
    'lost in the mix',
    'lost in the band mix',
    'lost in the band',
    'gets lost',
    'get lost',
    'cant hear it',
    'buried in the mix',
    'buried',
    'disappears'
  ], [
    _ToneMove(_mids, 1)
  ], complaint: true),
  _ToneWord([
    'scoop',
    'scooped',
    'scoop the mids',
    'less mids',
    'less mid',
    'less midrange'
  ], [
    _ToneMove(_mids, -1)
  ]),
  _ToneWord([
    'honky',
    'honk',
    'nasal',
    'boxy',
    'quacky',
    'telephone',
    'cardboard'
  ], [
    _ToneMove(_mids, -1)
  ], complaint: true),
  // Tightness.
  _ToneWord([
    'tight',
    'tighter',
    'tighten',
    'tighten up',
    'djent',
    'chuggy',
    'chuggier',
    'focused',
    'more focused',
  ], [
    _ToneMove(_tight, 1)
  ]),
  _ToneWord(['looser', 'loose', 'saggy', 'saggier', 'more sag'],
      [_ToneMove(_tight, -1)]),
  // Gain.
  _ToneWord([
    'more gain',
    'gain',
    'dirty',
    'dirtier',
    'crunch',
    'crunchy',
    'crunchier',
    'distorted',
    'more distortion',
    'more drive',
    'heavy',
    'heavier',
    'saturated',
    'more saturation',
    'hairy',
    'hairier',
    'gritty',
    'grittier',
    'aggressive',
    'more aggressive',
    'meaner',
    'nastier',
    'fuzzier',
    'brutal',
  ], [
    _ToneMove(_gain, 1)
  ]),
  _ToneWord([
    'clean',
    'cleaner',
    'clean it up',
    'less gain',
    'less distortion',
    'less drive',
    'less dirt',
    'less fuzz',
    'edge of breakup',
    'polite',
  ], [
    _ToneMove(_gain, -1)
  ]),
  _ToneWord([
    'overdriven',
    'compressed to death',
    'too much gain'
  ], [
    _ToneMove(_gain, -1)
  ], complaint: true),
  // Volume.
  _ToneWord([
    'loud',
    'louder',
    'more volume',
    'turn it up',
    'volume up',
    'boost it',
  ], [
    _ToneMove(_volume, 1)
  ]),
  _ToneWord([
    'quiet',
    'quieter',
    'softer',
    'less volume',
    'turn it down',
    'volume down',
    'lower volume',
  ], [
    _ToneMove(_volume, -1)
  ]),
  _ToneWord([
    'barely hear',
    'hardly hear',
    'can barely hear',
    'cant hear myself'
  ], [
    _ToneMove(_volume, 1)
  ], complaint: true),
  _ToneWord(['drown it in reverb', 'drown it in verb', 'drench it', 'soak it'],
      [_ToneMove(_space, 1, big: true)]),
  // Space.
  _ToneWord([
    'space',
    'more space',
    'spacious',
    'spacey',
    'spacier',
    'wet',
    'wetter',
    'more reverb',
    'more verb',
    'ambient',
    'ambience',
    'atmospheric',
    'lush',
    'lusher',
    'bigger',
    'huge',
    'cathedral',
    'dreamy',
    'dreamier',
    'roomy',
  ], [
    _ToneMove(_space, 1)
  ]),
  _ToneWord([
    'dry',
    'drier',
    'dryer',
    'less reverb',
    'less verb',
    'less space',
    'in your face',
    'upfront',
    'up front',
    'closer',
  ], [
    _ToneMove(_space, -1)
  ]),
  _ToneWord([
    'washy',
    'washed out',
    'drowning',
    'too much reverb',
    'too much verb'
  ], [
    _ToneMove(_space, -1)
  ], complaint: true),
  _ToneWord([
    'longer reverb',
    'longer tail',
    'longer decay',
    'bigger hall',
    'longer verb',
    'reverb longer',
    'tail longer',
  ], [
    _ToneMove(_tail, 1)
  ]),
  _ToneWord([
    'shorter reverb',
    'shorter tail',
    'shorter decay',
    'smaller room',
    'small room',
    'tiny room',
    'shorter verb',
    'reverb shorter',
    'tail shorter',
  ], [
    _ToneMove(_tail, -1)
  ]),
  // Echo.
  _ToneWord(['more echo', 'more delay', 'more echoes', 'echoey', 'echoier'],
      [_ToneMove(_echo, 1)]),
  _ToneWord(['less echo', 'less delay', 'less echoes'], [_ToneMove(_echo, -1)]),
  _ToneWord([
    'more repeats',
    'more feedback',
    'longer echoes',
    'echoes longer',
    'repeats longer',
    'more trails',
  ], [
    _ToneMove(_repeats, 1)
  ]),
  _ToneWord([
    'fewer repeats',
    'fewer echoes',
    'less feedback',
    'less repeats',
    'one repeat',
    'shorter echoes',
    'shorter trails',
  ], [
    _ToneMove(_repeats, -1)
  ]),
  _ToneWord([
    'slapback',
    'slap back',
    'slap echo',
    'rockabilly echo'
  ], [
    _ToneMove(['delay_time_ms'], 0, to: 110),
    _ToneMove(_repeats, 0, to: .1),
    _ToneMove(_echo, 0, to: .3),
  ]),
  // Dynamics.
  _ToneWord([
    'sustain',
    'more sustain',
    'squash',
    'squashed',
    'squashier',
    'more compression',
    'more compressed',
    'compressed',
    'even it out',
    'evener',
    'more even',
    'smoother dynamics',
  ], [
    _ToneMove(_squash, -1)
  ]),
  _ToneWord([
    'more dynamic',
    'dynamic',
    'less compression',
    'less squash',
    'less compressed',
    'more punch',
    'punchier',
    'more attack',
  ], [
    _ToneMove(_squash, 1)
  ]),
  // Noise.
  _ToneWord([
    'clean up the noise',
    'clean up the hiss',
    'clean up the hum',
    'get rid of the noise',
    'kill the noise',
    'kill the hum',
  ], [
    _ToneMove(_gate, 1)
  ]),
  _ToneWord([
    'hiss',
    'hissy',
    'noise',
    'noisy',
    'hum',
    'humming',
    'buzz',
    'buzzing',
    'noise floor',
  ], [
    _ToneMove(_gate, 1)
  ], complaint: true),
  _ToneWord([
    'choking',
    'choked',
    'sustain is being choked',
    'sustain is choked',
    'choking my sustain',
    'chokes my sustain',
    'cutting off',
    'cuts off',
    'chopping',
    'chopped',
    'gate is too strong',
    'cutting my sustain',
    'cuts my sustain',
    'cutting off my sustain',
    'cuts off my sustain',
    'kills my sustain',
    'killing my sustain',
    'cutting off my notes',
    'cuts off my notes',
  ], [
    _ToneMove(_gate, -1)
  ], complaint: true),
  // Movement.
  _ToneWord([
    'wider',
    'wide',
    'more chorus',
    'more movement',
    'swirly',
    'swirlier',
    'more shimmer',
    'more modulation',
    'more wobble',
  ], [
    _ToneMove(_movement, 1)
  ]),
  _ToneWord(['less chorus', 'less movement', 'less wobble', 'less modulation'],
      [_ToneMove(_movement, -1)]),
  _ToneWord([
    'seasick',
    'warbly',
    'wobbly',
    'too much chorus'
  ], [
    _ToneMove(_movement, -1)
  ], complaint: true),
];

/// With a unit named ("the delay is too loud"), volume words mean that
/// unit's amount; "longer"/"shorter" its time; "faster"/"slower" its rate.
const _unitAmount = {
  'reverb': 'reverb_mix',
  'delay': 'delay_mix',
  'chorus': 'chorus_mix',
  'flanger': 'flanger_mix',
  'tremolo': 'tremolo_depth',
  'octaver': 'octaver_mix',
  'harmonizer': 'harmonizer_mix',
  'compressor': 'compressor_level_db',
  'drive': 'pedal_level_db',
  'amp': 'amp_volume_db',
  'cab': 'cabinet_gain_db',
};

/// How strongly a unit acts, and which way is stronger: a gate with a
/// higher threshold, a compressor with a lower one.
const _unitStrength = {
  'gate': ('gate_threshold_db', 1),
  'compressor': ('compressor_threshold_db', -1),
  'dehiss': ('dehiss_threshold_db', 1),
};
const _unitLength = {
  'reverb': 'reverb_decay_seconds',
  'delay': 'delay_time_ms',
  'gate': 'gate_hold_ms',
};
const _unitRate = {
  'chorus': 'chorus_rate_hz',
  'flanger': 'flanger_rate_hz',
  'tremolo': 'tremolo_rate_hz',
};
const _longer = ['longer', 'long', 'more decay', 'slower repeats'];
const _shorter = ['shorter', 'short', 'less decay'];
const _faster = ['faster', 'quicker', 'speed up', 'speedier'];
const _slower = ['slower', 'slow down'];
const _louder = ['louder', 'loud', 'more', 'up', 'turn it up', 'stronger'];
const _quieter = [
  'quieter',
  'quiet',
  'softer',
  'less',
  'down',
  'turn it down',
  'weaker',
];

/// Things a request can name, for the thing-and-direction pass: the
/// controls, and whether "more" of the thing raises them (1) or lowers
/// them (-1: more compression is a lower threshold).
const _things = <String, (List<String>, int)>{
  'treble': (_bright, 1),
  'top end': (_bright, 1),
  'top': (_bright, 1),
  'highs': (_bright, 1),
  'high end': (_bright, 1),
  'brightness': (_bright, 1),
  'harshness': (_bright, 1),
  'fizz': (_bright, 1),
  'bite': (_bright, 1),
  'sparkle': (_bright, 1),
  'sizzle': (_bright, 1),
  'presence': (_bright, 1),
  'bass': (_bass, 1),
  'low end': (_bass, 1),
  'lows': (_bass, 1),
  'bottom': (_bass, 1),
  'bottom end': (_bass, 1),
  'boom': (_bass, 1),
  'body': (_bass, 1),
  'thump': (_bass, 1),
  'mids': (_mids, 1),
  'mid': (_mids, 1),
  'midrange': (_mids, 1),
  'middle': (_mids, 1),
  'gain': (_gain, 1),
  'distortion': (_gain, 1),
  'drive': (_gain, 1),
  'dirt': (_gain, 1),
  'fuzz': (_gain, 1),
  'breakup': (_gain, 1),
  'break up': (_gain, 1),
  'grit': (_gain, 1),
  'crunch': (_gain, 1),
  'saturation': (_gain, 1),
  'volume': (_volume, 1),
  'level': (_volume, 1),
  'output': (_volume, 1),
  'reverb': (_space, 1),
  'verb': (_space, 1),
  'space': (_space, 1),
  'wash': (_space, 1),
  'room': (_space, 1),
  'ambience': (_space, 1),
  'tail': (_tail, 1),
  'decay': (_tail, 1),
  'delay': (_echo, 1),
  'echo': (_echo, 1),
  'repeats': (_repeats, 1),
  'feedback': (_repeats, 1),
  'echoes': (_echo, 1),
  'compression': (_squash, -1),
  'squash': (_squash, -1),
  'sustain': (_squash, -1),
  'dynamics': (_squash, 1),
  'snap': (_squash, 1),
  'punch': (_squash, 1),
  'attack': (_squash, 1),
  'chorus': (_movement, 1),
  'modulation': (_movement, 1),
  'movement': (_movement, 1),
  'wobble': (_movement, 1),
  'noise': (_gate, 1),
  'hum': (_gate, 1),
  'hiss': (_gate, 1),
  'buzz': (_gate, 1),
};

/// Directions for the thing-and-direction pass. A problem word ("hurts",
/// "too much", "forever") asks for less of the thing.
const _upWords = [
  'too short',
  'more',
  'add',
  'push',
  'boost',
  'crank',
  'raise',
  'increase',
  'up',
  'bump',
  'extra',
  'bring up',
  'needs',
  'need',
  'want',
  'big',
  'bigger',
  'huge',
  'longer',
  'louder',
  'stronger',
  'not enough',
  'missing',
  'lacks',
  'lacking',
  'give me',
  'pump',
];
const _downWords = [
  'back',
  'never stop',
  'never ends',
  'pull out',
  'take out',
  'flatten',
  'flatten out',
  'squash',
  'too long',
  'less',
  'roll off',
  'roll back',
  'mushy',
  'muddy',
  'drowning',
  'overwhelming',
  'cut',
  'reduce',
  'back off',
  'lower',
  'take off',
  'take some',
  'remove',
  'down',
  'tame',
  'too much',
  'too many',
  'kill',
  'drop',
  'hurts',
  'hurt',
  'annoying',
  'forever',
  'too long',
  'shorter',
  'smaller',
  'quieter',
  'softer',
  'weaker',
  'dial back',
  'pull back',
  'ease off',
  'get rid',
  'way too',
  'too',
  'fewer',
  'stop',
];

/// Things that name a whole unit; a more specific thing beside them wins.
const _generalThings = {'reverb', 'verb', 'delay', 'echo', 'space', 'room'};

const _lengthWords = [
  'forever',
  'too long',
  'goes on',
  'longer',
  'shorter',
  'lasts',
  'never stop',
  'never ends',
  'keep going'
];

const _bigWords = [
  'a lot',
  'lots',
  'much',
  'way',
  'really',
  'very',
  'super',
  'tons',
  'loads',
  'heaps',
  'massively',
  'a ton',
  'far',
  'so',
  'hugely',
  'seriously',
];
const _smallWords = [
  'a bit',
  'a little',
  'slightly',
  'a touch',
  'a tad',
  'a hair',
  'little bit',
  'somewhat',
  'bit',
  'touch',
  'tad',
  'little',
];

/// A move the vocabulary reads from a request, on the rig.
class BarToneMove {
  BarToneMove(this.pedal, this.key, this.value,
      {required this.turnOn, required this.phrase});
  final BarPedal pedal;
  final String key;
  final double value;

  /// The pedal is off and this brings it in ("more space" with the reverb
  /// bypassed): switch it on too.
  final bool turnOn;

  /// The words it came from.
  final String phrase;
}

/// What [text] asks of the rig's [pedals], in the vocabulary's terms; empty
/// when it has no describing words the vocabulary knows.
///
/// With [sense] (the sentence model's vectors), a clause the vocabulary
/// can't place is matched to the nearest known phrase or thing, and the
/// direction rules decide which way it goes.
List<BarToneMove> barToneMoves(String text, List<BarPedal> pedals,
    {BarSense? sense}) {
  final wanted = <String, ({int sign, bool big, double? to, String phrase})>{};
  final conflicted = <String>{};
  var placed = false;
  void want(String key, int sign, bool big, double? to, String phrase) {
    placed = true;
    final had = wanted[key];
    if (had != null && had.sign != sign) {
      conflicted.add(key);
      return;
    }
    wanted[key] = (
      sign: sign,
      big: big || (had?.big ?? false),
      to: to,
      phrase: had == null ? phrase : '${had.phrase}, $phrase'
    );
  }

  for (final clause in _clauses(text)) {
    placed = false;
    // A unit named in the clause scopes its volume, length and rate words.
    final unit = _namedUnit(clause, pedals);
    var rest = ' $clause ';
    // Longest phrases first, so "more space" wins over "space".
    final matches = <(String, _ToneWord)>[
      for (final word in _toneWords)
        for (final phrase in word.phrases) (phrase, word),
    ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));
    for (final (phrase, word) in matches) {
      final at = rest.indexOf(' $phrase ');
      if (at < 0) continue;
      final before = rest.substring(0, at).trim();
      final after = rest.substring(at + phrase.length + 1).trim();
      rest = '${rest.substring(0, at)} ${'_' * phrase.length} '
          '${rest.substring(at + phrase.length + 2)}';
      // "it sounds dark" states a problem: less of a wished-for quality
      // unless it's asked for ("darker", "more space").
      final stated = !word.complaint &&
          !phrase.endsWith('er') &&
          _cue(phrase, statements: false) == 0 &&
          _cue(before, statements: true) < 0 &&
          _cue(before, statements: false) == 0;
      final flip = !word.complaint && (_flips(before, after) || stated);
      final big = _big(before) || _big(after);
      for (final move in word.moves) {
        var keys = move.keys;
        var sign = move.sign;
        // "the delay is too loud", "the delay is drowning everything": the
        // delay's amount, not the amp's or the reverb's.
        if (unit != null &&
            (identical(keys, _volume) ||
                (identical(keys, _space) && unit != 'reverb'))) {
          final amount = _unitAmount[unit];
          if (amount != null) keys = [amount];
        }
        // "the gate is too aggressive": the unit's strength, not gain.
        if (unit != null && identical(keys, _gain)) {
          final strength = _unitStrength[unit];
          if (strength != null) {
            keys = [strength.$1];
            sign *= strength.$2;
          }
        }
        for (final key in keys) {
          if (_rigHas(pedals, key) == null) continue;
          want(key, flip ? -sign : sign, big || move.big, move.to, phrase);
          break;
        }
      }
    }
    // A thing and a direction anywhere in what's left of the clause:
    // "push the mids", "back off the distortion", "the top end hurts".
    if (!rest.contains('_')) {
      // The most specific thing named wins: "the reverb tail" is the
      // tail; among equals, the longest name.
      int rank(MapEntry<String, (List<String>, int)> e) =>
          _generalThings.contains(e.key) ? 0 : 1;
      final thing = _things.entries
          .where((e) => rest.contains(' ${e.key} '))
          .fold<MapEntry<String, (List<String>, int)>?>(
              null,
              (best, e) => best == null ||
                      rank(e) > rank(best) ||
                      (rank(e) == rank(best) && e.key.length > best.key.length)
                  ? e
                  : best);
      if (thing != null) {
        final at = rest.indexOf(' ${thing.key} ');
        final around =
            '${rest.substring(0, at)} ${rest.substring(at + thing.key.length + 1)}';
        // The direction word nearest the thing wins ("I want it to break
        // up less": less).
        final before = rest.substring(0, at).trim().split(' ');
        final after =
            rest.substring(at + thing.key.length + 2).trim().split(' ');
        // Distance from the thing in words, minus a little for a longer
        // phrase, so "too short" beats "too" at the same place.
        double? nearest(List<String> words) {
          double? best;
          for (final w in words) {
            final n = w.split(' ').length;
            for (var i = 0; i + n <= before.length; i++) {
              if (before.sublist(i, i + n).join(' ') == w) {
                final d = before.length - i - n - n * .01;
                if (best == null || d < best) best = d;
              }
            }
            for (var i = 0; i + n <= after.length; i++) {
              if (after.sublist(i, i + n).join(' ') == w) {
                final d = i - n * .01;
                if (best == null || d < best) best = d;
              }
            }
          }
          return best;
        }

        final upAt = nearest(_upWords), downAt = nearest(_downWords);
        final up = upAt != null && (downAt == null || upAt < downAt);
        final down = downAt != null && (upAt == null || downAt < upAt);
        if (up != down) {
          var (keys, polarity) = thing.value;
          // How long it lasts, not how much: "goes on forever".
          final lasting = _lengthWords.any((w) => ' $around '.contains(' $w '));
          if (identical(keys, _space) && lasting) keys = _tail;
          // "the echoes never stop": how many, not how loud.
          if (identical(keys, _echo) && lasting) keys = _repeats;
          final sign = (up ? 1 : -1) * polarity;
          var targets = keys;
          if (unit != null && identical(keys, _volume)) {
            final amount = _unitAmount[unit];
            if (amount != null) targets = [amount];
          }
          for (final key in targets) {
            if (_rigHas(pedals, key) == null) continue;
            want(key, sign, _big(around), null, thing.key);
            break;
          }
          rest = rest.replaceFirst(
              ' ${thing.key} ', ' ${'_' * thing.key.length} ');
        }
      }
    }
    // Nothing the vocabulary knows: the nearest example by meaning.
    if (!placed && sense != null) {
      final hit = sense.nearest(clause);
      if (hit != null) {
        final e = hit.example;
        final cue = _cue(clause);
        for (final move in e._moves) {
          var keys = move.keys;
          if (unit != null && identical(keys, _volume)) {
            final amount = _unitAmount[unit];
            if (amount != null) keys = [amount];
          }
          // The phrase's own direction, unless the clause says which way:
          // then that way, applied to the thing the phrase is about.
          final sign = cue == 0 || move.to != null
              ? move.sign
              : move.sign * e.direction * cue;
          if (move.to != null && cue < 0) continue;
          for (final key in keys) {
            if (_rigHas(pedals, key) == null) continue;
            want(key, sign, _big(clause), move.to, '≈ ${e.phrase}');
            break;
          }
        }
        if (placed) continue;
      }
    }
    // The unit's own words only when nothing in the vocabulary matched
    // ("more distortion" is gain, not the drive's level).
    if (unit == null || rest.contains('_') || placed) continue;
    // The unit's own words: louder/quieter, longer/shorter, faster/slower.
    for (final (table, up, down) in [
      (_unitAmount, _louder, _quieter),
      (_unitLength, _longer, _shorter),
      (_unitRate, _faster, _slower),
    ]) {
      final key = table[unit];
      if (key == null || _rigHas(pedals, key) == null) continue;
      if (wanted.containsKey(key)) continue;
      for (final (words, sign) in [(up, 1), (down, -1)]) {
        final hit =
            words.firstWhere((w) => rest.contains(' $w '), orElse: () => '');
        if (hit.isEmpty) continue;
        final at = rest.indexOf(' $hit ');
        final before = rest.substring(0, at).trim();
        final after = rest.substring(at + hit.length + 1).trim();
        final flip = _flips(before, after) && hit != 'less' && hit != 'more';
        want(key, flip ? -sign : sign, _big(before) || _big(after), null,
            '$unit $hit');
        break;
      }
    }
  }
  for (final key in conflicted) {
    wanted.remove(key);
  }

  final out = <BarToneMove>[];
  for (final MapEntry(:key, value: w) in wanted.entries) {
    final pedal = _rigHas(pedals, key)!;
    final c = pedal._controls.firstWhere((c) => c.keyName == key);
    final now = pedal.values[key] ?? c.minimum;
    final to = w.to;
    final value = to ??
        _barStepValue(
            c,
            now,
            '${w.sign > 0 ? 'raise' : 'lower'}'
            '${w.big ? '_lot' : ''}');
    if (value == null || value == now) continue;
    final raises = to != null || w.sign > 0;
    out.add(BarToneMove(pedal, key, value,
        turnOn: !pedal.on && (raises || to != null), phrase: w.phrase));
  }
  return out;
}

BarPedal? _rigHas(List<BarPedal> pedals, String key) {
  for (final p in pedals) {
    if (p._controls.any((c) => c.keyName == key)) return p;
  }
  return null;
}

/// Splits a request at "and", "but", commas and the like.
List<String> _clauses(String text) => _barNormal(text)
    .replaceAll(RegExp(r'[.,;!?]'), ' , ')
    .split(RegExp(r' (?:and|but|then|also|plus|with|,) '))
    .map((c) => c.replaceAll(',', ' ').replaceAll(RegExp(r'\s+'), ' ').trim())
    .where((c) => c.isNotEmpty)
    .toList();

/// The unit a clause names ("the delay", "my reverb"), by its wire name.
String? _namedUnit(String clause, List<BarPedal> pedals) {
  final padded = ' $clause ';
  for (final p in pedals) {
    for (final name in [p.title, ...p.aliases]) {
      final n = _barNormal(name);
      if (n.isEmpty || !padded.contains(' $n ')) continue;
      final effect = p.effect;
      if (effect != null) return effect.name;
      return switch (p.title) {
        'DRIVE' => 'drive',
        'AMP' => 'amp',
        'CAB' => 'cab',
        _ => null,
      };
    }
  }
  return null;
}

/// "too bright", "less bright", "not so bright" want less of it; "not
/// bright enough" wants more.
bool _flips(String before, String after) {
  final words = before.split(' ');
  final last = words.isEmpty ? '' : words.last;
  final two =
      words.length >= 2 ? '${words[words.length - 2]} ${words.last}' : last;
  if (after.startsWith('enough')) return false;
  // "treble down", "gain lower".
  if (after.startsWith('down') || after.startsWith('lower')) return true;
  return last == 'too' ||
      last == 'less' ||
      last == 'fewer' ||
      two == 'not so' ||
      two == 'not as' ||
      last == 'not' ||
      last == 'reduce' ||
      last == 'remove' ||
      two == 'get rid' ||
      two == 'rid of' ||
      last == 'without';
}

bool _big(String near) {
  final padded = ' $near ';
  return _bigWords.any((w) => padded.contains(' $w ')) &&
      !_smallWords.any((w) => padded.contains(' $w '));
}

/// Where a step ("lower", "raise_lot"…) takes [c] from [now]: a tenth or a
/// quarter of its travel, on its own steps; levels move 2 or 5 dB; cuts that
/// are off come on at their usual frequency (or a stronger one). Null when
/// the step can't move it.
double? _barStepValue(_ControlDefinition c, double now, String step) {
  final sign = switch (step) {
    'lower' || 'lower_lot' => -1,
    'raise' || 'raise_lot' => 1,
    _ => 0,
  };
  if (sign == 0) return null;
  final big = step.endsWith('_lot');
  if (_barOffable.contains(c.keyName) && now == 0) {
    // Off: turning it "down" (a high cut) or "up" (low cut, TIGHT) turns
    // it on; the other way it stays off.
    final high = c.keyName == 'cabinet_high_cut_hz';
    if ((sign < 0) != high) return null;
    final usual = _barCutDefaults[c.keyName]!;
    return high ? (big ? usual * .7 : usual) : (big ? usual * 1.6 : usual);
  }
  if (_barLoud.contains(c.keyName)) {
    return (now + sign * (big ? 5 : 2)).clamp(c.minimum, c.maximum).toDouble();
  }
  final lo = c.sliderValue(c.minimum), hi = c.sliderValue(c.maximum);
  var slider = (c.sliderValue(now) + sign * (big ? .25 : .1) * (hi - lo))
      .clamp(lo, hi)
      .toDouble();
  if (c.divisions > 0) {
    final stepSize = (hi - lo) / c.divisions;
    slider = lo + ((slider - lo) / stepSize).round() * stepSize;
  }
  final value = c.actualValue(slider);
  return c.logarithmic ? value : double.parse(value.toStringAsFixed(6));
}

/// A phrase the sentence model can match a request to, with the moves it
/// means and its own direction on the thing it's about (+1: more of it,
/// as "more highs" or "crisp"; -1: less, as "too much bass" or a
/// complaint like "fizzy").
class BarToneExample {
  const BarToneExample(this.phrase, this._moves, this.direction);
  final String phrase;
  final List<_ToneMove> _moves;
  final int direction;
}

/// Every example: the vocabulary's phrases, and the things on their own.
final List<BarToneExample> barToneExamples = [
  for (final word in _toneWords)
    for (final phrase in word.phrases)
      BarToneExample(
          phrase,
          word.moves,
          switch (_cue(phrase, statements: false)) {
            0 => word.complaint ? -1 : 1,
            final c => c,
          }),
  for (final MapEntry(key: thing, value: (keys, polarity)) in _things.entries)
    BarToneExample(thing, [_ToneMove(keys, polarity)], 1),
];

/// The clauses of a request, as the vocabulary splits them (the bar embeds
/// these for [BarSense]).
List<String> barToneClauses(String text) => _clauses(text);

/// The sentence model's view: example vectors (from the app's asset) and
/// the request's clause vectors, all unit length.
class BarSense {
  BarSense(this.examples, this.clauses, {this.floor = .5});

  /// Vectors of [barToneExamples], by phrase.
  final Map<String, List<double>> examples;

  /// Vectors of the request's clauses, by clause text.
  final Map<String, List<double>> clauses;

  /// Below this similarity a clause is not placed at all.
  final double floor;

  ({BarToneExample example, double similarity})? nearest(String clause) {
    final v = clauses[clause];
    if (v == null) return null;
    BarToneExample? best;
    var bestSim = floor;
    for (final e in barToneExamples) {
      final u = examples[e.phrase];
      if (u == null) continue;
      var dot = 0.0;
      for (var i = 0; i < v.length && i < u.length; i++) {
        dot += v[i] * u[i];
      }
      if (dot > bestSim) {
        bestSim = dot;
        best = e;
      }
    }
    return best == null ? null : (example: best, similarity: bestSim);
  }
}

/// Which way a clause leans: +1 (more, add, push…), -1 (less, too, kill,
/// or a statement of a problem: "it sounds…", "I hear…"), 0 unclear.
int _cue(String text, {bool statements = true}) {
  final padded = ' ${_barNormal(text)} ';
  final up = _upWords.any((w) => padded.contains(' $w '));
  final down = _downWords.any((w) => padded.contains(' $w '));
  if (up != down) return up ? 1 : -1;
  if (up && down) return 0;
  if (statements && _statementWords.any((w) => padded.contains(' $w '))) {
    return -1;
  }
  return 0;
}

/// A request that describes the sound as it is states a problem.
const _statementWords = [
  'sounds',
  'it is',
  'its',
  'is',
  'feels',
  'seems',
  'kind of',
  'kinda',
  'i hear',
  'im hearing',
  'there is',
  'theres',
  'being',
  'getting',
  'are',
];

/// Unpacks vectors stored by tools/command_bar_embeddings.py (int8 in
/// base64), at unit length.
Map<String, List<double>> barDecodeVectors(Map<String, dynamic> packed) {
  final scale = (packed['scale'] as num?)?.toDouble() ?? 127;
  return {
    for (final MapEntry(:key, :value)
        in (packed['vectors'] as Map<String, dynamic>).entries)
      key: () {
        final bytes = base64Decode(value as String);
        final v = [for (final b in bytes) (b > 127 ? b - 256 : b) / scale];
        final n = math.sqrt(v.fold<double>(0, (s, x) => s + x * x));
        return [for (final x in v) n == 0 ? 0.0 : x / n];
      }(),
  };
}
