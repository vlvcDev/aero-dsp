import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

class BoardCalls {
  final selected = <String>[];
  final toggled = <String>[];
  final namAdds = <ToneTarget>[];
  final sizes = <double>[];
  final controls = <String, double>{};
  var adds = 0;
}

Future<BoardCalls> pumpBoard(WidgetTester tester, Map<String, dynamic> state,
    {String? selected, Size size = const Size(1280, 420)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final calls = BoardCalls();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SplitPedalboard(
        snapshot: EngineSnapshot.fromJson(state),
        selected: selected,
        pedalSize: pedalSizes[1],
        onSelect: calls.selected.add,
        onEffectToggle: (effect, bypassed) async =>
            calls.toggled.add('${effect.name}:$bypassed'),
        onSlotToggle: (slot, bypassed) async =>
            calls.toggled.add('${slot.name}:$bypassed'),
        onCabinetToggle: (bypassed) async => calls.toggled.add('cab:$bypassed'),
        onAdd: () => calls.adds++,
        onAddNam: calls.namAdds.add,
        onPedalSize: calls.sizes.add,
        onControlChanged: (key, value) async => calls.controls[key] = value,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return calls;
}

const empty = {'gate_visible': false, 'compressor_visible': false};

void main() {
  testWidgets('an empty preset shows one Add a NAM or effect button',
      (tester) async {
    final calls = await pumpBoard(tester, empty);
    expect(find.text('Add a NAM or effect'), findsOneWidget);
    expect(find.text('NAM RIG'), findsOneWidget);
    expect(find.text('EFFECTS'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-add-first')));
    expect(calls.adds, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('effects on the left in signal order, NAM rig on the right',
      (tester) async {
    final calls = await pumpBoard(tester, {
      ...empty,
      'gate_visible': true,
      'gate_enabled': true,
      'reverb_visible': true,
      'harmonizer_visible': true,
      'model': '/models/ENGL Savage.nam',
    });
    expect(find.text('Add a NAM or effect'), findsNothing);
    final x = {
      for (final label in ['GATE', 'HARMONY', 'REVERB'])
        label: tester.getCenter(find.text(label)).dx
    };
    expect(x['GATE']! < x['HARMONY']! && x['HARMONY']! < x['REVERB']!, isTrue);
    // The NAM column sits to the right of every effect.
    final amp = tester.getCenter(find.text('ENGL SAVAGE')).dx;
    expect(amp > x['REVERB']!, isTrue);
    // Empty slots offer their own "+".
    await tester.tap(find.text('ADD A DRIVE CAPTURE'));
    await tester.tap(find.text('ADD A CAB IR'));
    expect(calls.namAdds, [ToneTarget.pre, ToneTarget.cabinet]);

    await tester.tap(find.text('GATE'));
    await tester.tap(find.text('ENGL SAVAGE'));
    expect(calls.selected, ['effect:gate', 'amp']);
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('board-effect:gate')),
        matching: find.text('ON')));
    expect(calls.toggled, ['gate:true']);
    await tester.tap(find.byKey(const ValueKey('board-add-effect')));
    expect(calls.adds, 1);
    await tester.tap(find.byKey(const ValueKey('pedal-size-L')));
    expect(calls.sizes, [pedalSizes[2]]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pedals stay square and fit small boards', (tester) async {
    await pumpBoard(
        tester,
        {
          for (final p in [
            'gate',
            'compressor',
            'dehiss',
            'demud',
            'eq',
            'chorus',
            'delay',
            'reverb'
          ])
            '${p}_visible': true,
        },
        size: const Size(800, 220));
    final box = tester.getSize(find.byKey(const ValueKey('board-effect:gate')));
    expect(box.width, box.height);
    expect(tester.takeException(), isNull);
  });

  testWidgets('amp knobs turn on the slab and send when let go',
      (tester) async {
    final calls = await pumpBoard(
        tester, {...empty, 'model': '/amp.nam', 'amp_mid_db': 0.0},
        size: const Size(1280, 520));
    final mid = find.byTooltip('MID: 0.0 (drag up or down)');
    expect(mid, findsOneWidget);
    await tester.drag(mid, const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(calls.controls['amp_mid_db'], greaterThan(0));
    expect(calls.selected, isEmpty, reason: 'turning a knob does not select');
  });

  test('rack displays drop dashes and TONE3000 numbers', () {
    expect(
        lcdName('ENGL-SAVAGE-RED-RHYTHM-2-383696'), 'ENGL SAVAGE RED RHYTHM 2');
    expect(lcdName('Modern-HIGH-GAIN---Mix-Ready-174178'),
        'MODERN HIGH GAIN MIX READY');
    expect(lcdName('Plexi_1987'), 'PLEXI 1987');
  });

  testWidgets('a slow drag passes through snap points', (tester) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var fraction = .45;
    var ended = 0;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) => Column(children: [
          SizedBox(height: 400 * fraction),
          GrabBar(
            vertical: false,
            fraction: fraction,
            extent: 400,
            min: .1,
            max: .9,
            onChanged: (value) => setState(() => fraction = value),
            onEnd: () => ended++,
            onReset: () {},
          ),
        ]),
      ),
    ));
    final gesture = await tester.startGesture(
        tester.getCenter(find.byType(GrabBar)),
        kind: PointerDeviceKind.mouse);
    // 1 px at a time: the old bar stuck at ½ (200 px) forever.
    for (var i = 0; i < 80; i++) {
      await gesture.moveBy(const Offset(0, 1));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
    expect(fraction, closeTo(.65, .01));
    expect(ended, 1);
    // Let the double-click window lapse.
    await tester.pump(const Duration(seconds: 1));
  });

  test('grab bars snap to quarters when close', () {
    expect(snapFraction(.51), .5);
    expect(snapFraction(.74), .75);
    expect(snapFraction(.6), .6);
  });

  testWidgets('a board too tall to show at once has a scrollbar on the left',
      (tester) async {
    await pumpBoard(
        tester,
        {
          for (final p in ['gate', 'compressor', 'dehiss', 'demud', 'eq',
            'chorus', 'flanger', 'tremolo', 'octaver', 'delay', 'reverb'])
            '${p}_visible': true,
        },
        size: const Size(1280, 300));
    final bar = tester.widget<RawScrollbar>(find.byType(RawScrollbar));
    // Always shown, track and all, not only on hover.
    expect(bar.thumbVisibility, isTrue);
    expect(bar.trackVisibility, isTrue);
    // Laid out right-to-left, which puts the bar on the left edge...
    expect(
        Directionality.of(tester.element(find.byType(RawScrollbar))),
        TextDirection.rtl);
    // ...and there is something to scroll.
    final scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    // Pedals start clear of the bar.
    final barLeft = tester.getTopLeft(find.byType(RawScrollbar)).dx;
    expect(tester.getTopLeft(find.byKey(const ValueKey('board-effect:gate'))).dx,
        greaterThan(barLeft + 10));
  });

  testWidgets('pedals in several rows keep the cable and slats, row by row',
      (tester) async {
    await pumpBoard(
        tester,
        {
          for (final p in ['gate', 'compressor', 'dehiss', 'demud', 'eq',
            'chorus', 'flanger', 'tremolo', 'octaver', 'delay', 'reverb'])
            '${p}_visible': true,
        },
        size: const Size(1280, 640));
    final bed = tester.widget<CustomPaint>(find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_BoardBedPainter'));
    final rows = (bed.painter as dynamic).rowCentres as List<double>;
    expect(rows.length, greaterThan(1));
    // Rows run top to bottom, and pedals are left to right within a row.
    expect(rows, orderedEquals([...rows]..sort()));
    final gate = tester.getTopLeft(find.byKey(const ValueKey('board-effect:gate')));
    final comp =
        tester.getTopLeft(find.byKey(const ValueKey('board-effect:compressor')));
    expect(comp.dy, gate.dy);
    expect(comp.dx, greaterThan(gate.dx));
  });
}
