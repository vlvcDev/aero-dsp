import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

import 'patch_lab_helpers.dart';

/// Input → reverb (node 3) → output.
PatchDocument reverbRig() {
  final doc = PatchDocument();
  doc.nodes.add({
    'id': 3,
    'inputs': [1],
    'processor': {'type': 'external'}
  });
  doc.nodes[1]['inputs'] = [3];
  doc.processors['3'] = nativeNodeDefaults('reverb');
  return doc;
}

Future<void> pumpLab(WidgetTester tester, PatchDocument doc,
    {Size size = const Size(1310, 750),
    ValueListenable<MeterSnapshot>? meters}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PatchEditor(document: doc, meters: meters))));
  await tester.pump();
}

void main() {
  testWidgets('wide: the library is open beside the full-bleed graph',
      (tester) async {
    await pumpLab(tester, reverbRig());
    expect(find.byKey(const Key('node-library')), findsOneWidget);
    expect(find.byKey(const Key('library-open')), findsNothing);
    expect(find.byKey(const Key('patch-minimap')), findsOneWidget);
    expect(find.byKey(const Key('routing-status')), findsOneWidget);
    expect(find.text('ROUTING VALID'), findsOneWidget);
    // The canvas has no toolbar of its own: the zoom pill drives it.
    expect(find.byTooltip('Fit patch'), findsOneWidget);
    expect(find.byTooltip('Zoom in'), findsOneWidget);
    // Edge to edge: the graph fills the editor under the panels.
    expect(tester.getSize(find.byType(InteractiveViewer)),
        const Size(1310, 750));
    expect(tester.takeException(), isNull);
  });

  testWidgets('library search and category chips narrow the kinds',
      (tester) async {
    await pumpLab(tester, reverbRig());
    expect(find.byKey(const ValueKey('library-add-gain')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('library-search')), 'fuz');
    await tester.pump();
    expect(find.byKey(const ValueKey('library-add-fuzz')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-add-gain')), findsNothing);
    await tester.enterText(find.byKey(const Key('library-search')), '');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('library-category-Space')));
    await tester.pump();
    expect(find.byKey(const ValueKey('library-add-reverb')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-add-echo')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-add-gain')), findsNothing);
    // Again clears the filter.
    await tester.tap(find.byKey(const ValueKey('library-category-Space')));
    await tester.pump();
    expect(find.byKey(const ValueKey('library-add-gain')), findsOneWidget);
  });

  testWidgets('a library tile adds after the selected node', (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    expect(find.text('Adds before OUTPUT'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
    await tester.pump();
    expect(find.text('Adds after REVERB'), findsOneWidget);
    await addPatchNode(tester, 'gate');
    final gate = doc.nodes.firstWhere((n) => n['id'] == 4);
    expect(gate['inputs'], [3]);
    expect(doc.nodes.firstWhere((n) => n['id'] == 2)['inputs'], [4]);
    expect(doc.validate(), isNull);
  });

  testWidgets('starters replace the patch, and undo brings it back',
      (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    final before = doc.encode();
    await tester.tap(find.byKey(const Key('library-tab-starters')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('library-starter-split_drive')));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(doc.nodes.length, 6);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(doc.encode(), before);
  });

  testWidgets('the inspector docks top-right with an LCD for the control',
      (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
    await tester.pump();
    final inspector = find.byKey(const Key('node-inspector'));
    expect(inspector, findsOneWidget);
    expect(tester.getTopRight(inspector).dx, closeTo(1310 - 12, 1));
    await tester.drag(find.byType(Slider).first, const Offset(40, 0));
    await tester.pump();
    final decay = (doc.processors['3']['decay_seconds'] as num).toDouble();
    final lcdTexts = tester
        .widgetList<Text>(find.descendant(
            of: find.byKey(const Key('node-lcd')), matching: find.byType(Text)))
        .map((t) => t.data)
        .toList();
    expect(lcdTexts.first, 'DECAY');
    expect(lcdTexts.last, startsWith(decay.toStringAsFixed(1)));
    await tester.tap(find.byTooltip('Close controls'));
    await tester.pump();
    expect(inspector, findsNothing);
  });


  testWidgets('LCD resets after undo, redo, reload and document replacement',
      (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
    await tester.pump();
    List<String?> lcd() => tester.widgetList<Text>(find.descendant(
        of: find.byKey(const Key('node-lcd')), matching: find.byType(Text)))
        .map((t) => t.data).toList();
    Future<void> turn() async {
      await tester.drag(find.byType(Slider).first, const Offset(40, 0));
      await tester.pump();
      expect(lcd().first, 'DECAY');
    }
    await turn();
    final moved = doc.processors['3']['decay_seconds'];
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(doc.processors['3']['decay_seconds'], isNot(moved));
    expect(lcd().first, '3 · REVERB');
    expect(lcd().last, nodeFace(doc, doc.nodes.last as Map).summary.toUpperCase());
    await tester.tap(find.byTooltip('Redo'));
    await tester.pump();
    expect(doc.processors['3']['decay_seconds'], moved);
    expect(lcd().last, nodeFace(doc, doc.nodes.last as Map).summary.toUpperCase());
    await turn();
    final replacement = reverbRig();
    replacement.processors['3']['decay_seconds'] = 1.2;
    doc.loadRig(replacement.data, '/');
    await tester.pump();
    expect(lcd().first, '3 · REVERB');
    expect(lcd().last, contains('1.2'));
    await turn();
    final newDocument = reverbRig();
    newDocument.processors['3']['decay_seconds'] = 4.1;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PatchEditor(document: newDocument))));
    await tester.pump();
    expect(lcd().first, '3 · REVERB');
    expect(lcd().last, contains('4.1'));
    // The old document no longer invalidates this editor's active readout.
    await turn();
    final current = lcd();
    doc.changed();
    await tester.pump();
    expect(lcd(), current);
    await tester.pumpWidget(const SizedBox());
    newDocument.changed(); // Its listener is also removed on disposal.
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline drag updates minimap geometry and navigation immediately',
      (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    final map = find.byKey(const Key('patch-minimap'));
    dynamic painter() => tester.widget<CustomPaint>(find.descendant(
        of: map, matching: find.byType(CustomPaint))).painter;
    final initial = doc.positions[3]!;
    final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('patch-handle-3'))));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump(); // Let the drag-start history rebuild finish.
    final before = painter();
    await gesture.moveBy(const Offset(80, 180));
    await tester.pump();
    final moved = doc.positions[3]!;
    expect(moved, isNot(initial));
    final during = painter();
    expect(identical(during, before), isFalse);
    final rects = (during.nodes as List).map((n) => n.$1 as Rect).toList();
    expect(rects, contains(moved & const Size(patchNodeWidth, patchNodeHeight)));
    // Bounds must follow the moved node too, keeping the content centered.
    final bounds = rects.reduce((a, b) => a.expandToInclude(b)).inflate(60);
    final mapSize = tester.getSize(map);
    final projectedCenter = (during.origin as Offset) +
        bounds.center * (during.scale as double);
    expect(projectedCenter.dx, closeTo(mapSize.width / 2, .001));
    expect(projectedCenter.dy, closeTo(mapSize.height / 2, .001));
    expect(during.origin, isNot(before.origin));
    final edges = during.edges as List;
    expect(edges, contains((doc.positions[1]! + patchOutputAnchor,
        moved + patchInputAnchor)));
    expect(edges, contains((moved + patchOutputAnchor,
        doc.positions[2]! + patchInputAnchor)));
    await gesture.up();
    await tester.pump();
    await tester.tap(find.byTooltip('Zoom out'));
    await tester.pump();
    final current = painter();
    expect((current.nodes as List).map((n) => n.$1), contains(
        moved & const Size(patchNodeWidth, patchNodeHeight)));
    final center = moved + const Offset(patchNodeWidth / 2, patchNodeHeight / 2);
    final local = (current.origin as Offset) + center * (current.scale as double);
    await tester.tapAt(tester.getTopLeft(map) + local);
    await tester.pump();
    final controller = tester.widget<PatchCanvas>(find.byType(PatchCanvas)).controller!;
    final area = controller.fitPadding.deflateRect(
        Offset.zero & tester.getSize(find.byType(InteractiveViewer)));
    final scene = controller.view.toScene(area.center);
    expect(scene.dx, closeTo(center.dx, .001));
    expect(scene.dy, closeTo(center.dy, .001));
    // Fit rearranges moved nodes and refreshes the map too.
    await tester.tap(find.byTooltip('Fit patch'));
    await tester.pump();
    final arranged = arrangePatchNodes(doc.nodes)[3]!;
    expect(doc.positions[3], arranged);
    expect((painter().nodes as List).map((n) => n.$1), contains(
        arranged & const Size(patchNodeWidth, patchNodeHeight)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('inspector: fed-by chips, bypass and remove', (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc);
    await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
    await tester.pump();
    final reverb = doc.nodes.firstWhere((n) => n['id'] == 3);
    // Unplug the input, then plug it back.
    await tester.tap(find.byKey(const ValueKey('fed-by-3-1')));
    await tester.pump();
    expect(reverb['inputs'], isEmpty);
    await tester.tap(find.byKey(const ValueKey('fed-by-3-1')));
    await tester.pump();
    expect(reverb['inputs'], [1]);
    await tester.tap(find.byKey(const ValueKey('node-enabled-3')));
    await tester.pump();
    expect(doc.processors['3']['enabled'], isFalse);
    expect(doc.validate(), isNull);
    await tester.tap(find.byTooltip('Remove node'));
    await tester.pump();
    expect(doc.nodes.any((n) => n['id'] == 3), isFalse);
    expect(find.byKey(const Key('node-inspector')), findsNothing);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(doc.nodes.any((n) => n['id'] == 3), isTrue);
  });

  testWidgets('status pill: routing error, sample rate and live levels',
      (tester) async {
    final meters = ValueNotifier(const MeterSnapshot(
        inputDb: -20,
        outputDb: -6,
        clipped: false,
        cpuPercent: 0,
        xruns: 0,
        tunerHz: 0,
        tunerConfidence: 0));
    addTearDown(meters.dispose);
    final doc = reverbRig();
    doc.nodes[1]['inputs'] = <int>[];
    await pumpLab(tester, doc, meters: meters);
    expect(find.text('ROUTING VALID'), findsNothing);
    expect(
        tester.widget<Text>(find.byKey(const Key('routing-status'))).data,
        doc.validate());
    expect(find.text('48000 HZ'), findsOneWidget);
    expect(find.text('IN'), findsOneWidget);
    expect(find.text('OUT'), findsOneWidget);
  });

  testWidgets('zoom pill zooms and the mini-map pans', (tester) async {
    await pumpLab(tester, reverbRig());
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    final view = viewer.transformationController!;
    expect(find.text('100%'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom out'));
    await tester.pump();
    expect(view.value.storage[0], closeTo(1 / 1.2, .001));
    expect(find.text('83%'), findsOneWidget);
    final before = view.value.clone();
    final map = find.byKey(const Key('patch-minimap'));
    await tester.tapAt(tester.getTopLeft(map) + const Offset(10, 10));
    await tester.pump();
    expect(view.value, isNot(before));
  });

  testWidgets('cards view shows every node as a card', (tester) async {
    await pumpLab(tester, reverbRig());
    await tester.tap(find.byTooltip('Show connection cards'));
    await tester.pump();
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(find.text('REVERB'), findsWidgets);
    expect(find.byTooltip('Remove node'), findsOneWidget);
    await tester.tap(find.byTooltip('Show node canvas'));
    await tester.pump();
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('narrow: a rail, and controls float over the canvas',
      (tester) async {
    final doc = reverbRig();
    await pumpLab(tester, doc, size: const Size(700, 500));
    expect(find.byKey(const Key('node-library')), findsNothing);
    expect(find.byKey(const Key('patch-minimap')), findsNothing);
    await tester.tap(find.byKey(const Key('library-open')));
    await tester.pump();
    expect(find.byKey(const Key('node-library')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('library-add-gain')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-add-gain')));
    await tester.pump();
    // The new node is in, and the drawer gets out of the way.
    expect(doc.nodes.length, 4);
    expect(find.byKey(const Key('node-library')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('patch-handle-1')));
    await tester.pump();
    expect(find.byKey(const Key('node-inspector')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [
    Size(480, 320),
    Size(800, 480),
    Size(1310, 750),
    Size(1920, 1080),
  ]) {
    testWidgets('no overflow at ${size.width.round()}×${size.height.round()}',
        (tester) async {
      final previous = WidgetController.hitTestWarningShouldBeFatal;
      WidgetController.hitTestWarningShouldBeFatal = true;
      addTearDown(() => WidgetController.hitTestWarningShouldBeFatal = previous);
      final doc = reverbRig();
      await pumpLab(tester, doc, size: size);
      expect(tester.takeException(), isNull);
      // Fit into the free area before selecting: the initial reverb can be
      // outside a narrow viewport or covered by the open library.
      await tester.tap(find.byTooltip('Fit patch'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
      await tester.pump();
      expect(find.byKey(const Key('node-inspector')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Show connection cards'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}
