import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

import 'tone_vocab_test.dart' show rig, direction;

Map<String, dynamic> phrasings() =>
    jsonDecode(File('test/command_phrasings.json').readAsStringSync())
        as Map<String, dynamic>;

const sets = ['cases', 'held_out', 'fresh', 'fresh2', 'fresh3'];

void main() {
  // DUMP_BAR_TEXTS=path writes the texts that need vectors, for
  // tools/command_bar_embeddings.py, and skips the rest.
  final dump = Platform.environment['DUMP_BAR_TEXTS'];
  if (dump != null) {
    test('dump the texts to embed', () {
      final data = phrasings();
      File(dump).writeAsStringSync(jsonEncode({
        'examples': [for (final e in barToneExamples) e.phrase],
        'clauses': [
          for (final set in sets)
            for (final c in (data[set] as List).cast<Map<String, dynamic>>())
              ...barToneClauses(c['text'] as String),
          // Navigation: whole requests and the commands' titles.
          for (final set in sets)
            for (final c in (data[set] as List).cast<Map<String, dynamic>>())
              if (c['command'] != null) barNormalText(c['text'] as String),
          for (final c
              in (data['commands'] as List).cast<Map<String, dynamic>>()) ...[
            c['title'] as String,
            ...(c['aliases'] as List).cast<String>()
          ],
        ],
      }));
    });
    return;
  }

  final examples = barDecodeVectors(
      jsonDecode(File('assets/command_bar/examples.json').readAsStringSync())
          as Map<String, dynamic>);
  final clauses = barDecodeVectors(
      jsonDecode(File('test/fixtures/clause_vectors.json').readAsStringSync())
          as Map<String, dynamic>);

  test('every vocabulary phrase has a vector (else rerun the tool)', () {
    final missing = [
      for (final e in barToneExamples)
        if (!examples.containsKey(e.phrase)) e.phrase
    ];
    expect(missing, isEmpty,
        reason: 'run tools/command_bar_embeddings.py (see its header)');
  });

  (int, int, int) score(String set, BarSense? sense) {
    var right = 0, wrong = 0, none = 0;
    for (final c in (phrasings()[set] as List).cast<Map<String, dynamic>>()) {
      final adjust = (c['adjust'] as Map?)?.cast<String, String>();
      if (adjust == null) continue;
      final want = {
        for (final MapEntry(:key, :value) in adjust.entries)
          key.split('/').last: value.split('_').first,
      };
      final got = {
        for (final m in barToneMoves(c['text'] as String, rig(), sense: sense))
          m.key: direction(m),
      };
      if (got.isEmpty) {
        none++;
      } else if (got.entries.every((e) => want[e.key] == e.value)) {
        right++;
      } else {
        wrong++;
        if (sense != null) {
          // ignore: avoid_print
          print('  $set wrong: ${c['text']}: got $got, want $want');
        }
      }
    }
    return (right, wrong, none);
  }

  test('navigation by meaning', () {
    final data = phrasings();
    final commands = [
      for (final c in (data['commands'] as List).cast<Map<String, dynamic>>())
        BarCommand(
            id: c['id'] as String,
            title: c['title'] as String,
            aliases: (c['aliases'] as List).cast<String>(),
            section: 'GO TO',
            icon: const IconData(0),
            run: () {}),
    ];
    final report = StringBuffer('navigation, by command titles and aliases:\n');
    for (final set in sets) {
      var right = 0, total = 0;
      for (final c in (data[set] as List).cast<Map<String, dynamic>>()) {
        final want = c['command'] as String?;
        if (want == null) continue;
        total++;
        final v = clauses[barNormalText(c['text'] as String)];
        final got = v == null ? null : barMeaningMatch(v, commands, clauses);
        if (got?.id == want) {
          right++;
        } else {
          report.writeln('    $set: ${c['text']} -> ${got?.title}');
        }
      }
      if (total > 0) report.writeln('  $set: $right/$total');
    }
    // ignore: avoid_print
    print(report);
  });

  test('the hybrid against the vocabulary alone', () {
    final sense = BarSense(examples, clauses);
    final report = StringBuffer('right / wrong / nothing\n');
    for (final set in sets) {
      final alone = score(set, null);
      final both = score(set, sense);
      report.writeln('  $set: vocabulary $alone, hybrid $both');
      // The model only fills gaps: it never makes the vocabulary worse.
      expect(both.$1, greaterThanOrEqualTo(alone.$1), reason: set);
    }
    // ignore: avoid_print
    print(report);
  });
}
