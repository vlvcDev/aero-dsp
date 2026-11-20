import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('tab grid takes direct keyboard entry', (tester) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    PracticeTab? saved;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (c) => TextButton(
                    onPressed: () => Navigator.of(c).push(MaterialPageRoute(
                        builder: (_) => Scaffold(
                            body: PracticeTabEditor(
                                tab: const PracticeTab(id: 't', name: 'Riff'),
                                onSave: (tab) async => saved = tab)))),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Finder cell(int tick, int string) => find.bySemanticsLabel(
        RegExp('^Bar 1, tick $tick, string $string(\\n.*)?\$'));
    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
    }

    // Click selects, digit sets the fret.
    await tester.tap(cell(0, 2));
    await tester.pump();
    await key(LogicalKeyboardKey.digit5);
    expect(find.text('5'), findsOneWidget);

    // Two quick digits combine to 12.
    await tester.tap(cell(0, 1));
    await tester.pump();
    await key(LogicalKeyboardKey.digit1);
    await key(LogicalKeyboardKey.digit2);
    expect(find.text('12'), findsOneWidget);
    // One note per tick: the earlier note on string 2 was replaced.
    expect(find.text('5'), findsNothing);

    // Over 24 starts a new entry.
    await key(LogicalKeyboardKey.digit3);
    await key(LogicalKeyboardKey.digit5);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('35'), findsNothing);

    // Right arrow moves to the next position.
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.digit3);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    // Down then 7 on the same tick replaces the note there.
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.digit7);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('3'), findsNothing);

    // Backspace off the note's string does nothing; on it, deletes.
    await key(LogicalKeyboardKey.arrowUp);
    await key(LogicalKeyboardKey.backspace);
    expect(find.text('7'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.backspace);
    expect(find.text('7'), findsNothing);

    // Right-click removes a note.
    await tester.tap(cell(0, 1));
    await tester.pump();
    await key(LogicalKeyboardKey.digit9);
    expect(find.text('9'), findsOneWidget);
    await tester.tap(cell(0, 1), buttons: kSecondaryButton);
    await tester.pump();
    expect(find.text('9'), findsNothing);

    // Save keeps the expected notes.
    await tester.tap(cell(4, 3));
    await tester.pump();
    await key(LogicalKeyboardKey.digit0);
    await key(LogicalKeyboardKey.digit7);
    await tester.tap(find.text('SAVE TAB'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.notes.map((n) => (n.tick, n.string, n.fret)).toList(),
        [(4, 3, 7)]);
  });
}
