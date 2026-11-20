import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('a play button turns into STOP only for its own clip',
      (tester) async {
    final playing = ValueNotifier<String?>(null);
    final played = <String>[];
    var stopped = 0;
    Widget button(String owner) => PlayStopButton(
        owner: owner,
        tooltip: 'Play $owner',
        onPlay: () {
          played.add(owner);
          playing.value = owner;
        },
        playing: playing,
        onStop: () {
          stopped++;
          playing.value = null;
        });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Row(children: [button('a'), button('b')]))));
    await tester.tap(find.byTooltip('Play a'));
    await tester.pump();
    expect(find.byTooltip('Stop'), findsOneWidget);
    expect(find.byTooltip('Play b'), findsOneWidget);
    // Starting another clip moves STOP to that button.
    await tester.tap(find.byTooltip('Play b'));
    await tester.pump();
    expect(find.byTooltip('Play a'), findsOneWidget);
    await tester.tap(find.byTooltip('Stop'));
    await tester.pump();
    expect(stopped, 1);
    expect(find.byIcon(Icons.stop), findsNothing);
    expect(played, ['a', 'b']);
  });
}
