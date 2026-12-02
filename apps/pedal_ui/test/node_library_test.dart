import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

class CountingNodeLibrary extends CustomNodeLibrary {
  CountingNodeLibrary(super.directory);
  int reads = 0;
  bool failReads = false;

  @override
  List<CustomNodeRevision> latest() {
    reads++;
    if (failReads) throw const FormatException('Library unavailable');
    return super.latest();
  }
}

void main() {
  testWidgets('MY NODES caches reads across builds and refreshes on save',
      (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final root = Directory.systemTemp.createTempSync('aero-library-cache-');
    addTearDown(() => root.deleteSync(recursive: true));
    final library = CountingNodeLibrary(root);
    library.save(PatchDocument(), 'Saved voice');
    final doc = PatchDocument();
    doc.nodes.add({
      'id': 3,
      'inputs': [1],
      'processor': {'type': 'gain', 'db': -6.0}
    });
    doc.nodes[1]['inputs'] = [3];
    Widget editor() => MaterialApp(
        home: Scaffold(body: PatchEditor(document: doc, library: library)));
    await tester.pumpWidget(editor());
    expect(library.reads, 0);
    await tester.enterText(find.byKey(const Key('library-search')), 'gain');
    await tester.pump();
    expect(library.reads, 0);
    await tester.tap(find.byKey(const Key('library-tab-mine')));
    await tester.pumpAndSettle();
    expect(library.reads, 1);
    expect(find.text('Saved voice'), findsOneWidget);
    await tester.pumpWidget(editor());
    await tester.tap(find.byKey(const ValueKey('patch-handle-3')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Slider).first, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(doc.nodes.last['processor']['db'], isNot(-6.0));
    expect(library.reads, 1);

    // Selecting the tab again discovers changes made outside the editor.
    library.save(PatchDocument(), 'External voice');
    expect(find.text('External voice'), findsNothing);
    await tester.tap(find.byKey(const Key('library-tab-add')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('library-search')), 'delay');
    await tester.pump();
    expect(library.reads, 1);
    await tester.tap(find.byKey(const Key('library-tab-mine')));
    await tester.pumpAndSettle();
    expect(library.reads, 2);
    expect(find.text('External voice'), findsOneWidget);

    await tester.tap(find.byTooltip('Save as Custom Node'));
    await tester.pumpAndSettle();
    expect(library.reads, 3); // The save dialog reads existing revisions.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(library.reads, 3);
    await tester.tap(find.byTooltip('Save as Custom Node'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)).first,
        'Fresh voice');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(library.reads, 5); // Dialog read, then refresh after saving.
    expect(find.text('Fresh voice'), findsOneWidget);
    await tester.pumpWidget(editor());
    expect(library.reads, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MY NODES caches errors and retries on tab selection',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final root = Directory.systemTemp.createTempSync('aero-library-retry-');
    addTearDown(() => root.deleteSync(recursive: true));
    final library = CountingNodeLibrary(root)..failReads = true;
    final doc = PatchDocument();
    Widget editor() => MaterialApp(
        home: Scaffold(body: PatchEditor(document: doc, library: library)));
    await tester.pumpWidget(editor());
    await tester.tap(find.byKey(const Key('library-tab-mine')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Library unavailable'), findsOneWidget);
    expect(library.reads, 1);
    library.failReads = false;
    library.save(PatchDocument(), 'Recovered voice');
    await tester.pumpWidget(editor());
    expect(library.reads, 1);
    expect(find.textContaining('Library unavailable'), findsOneWidget);
    await tester.tap(find.byKey(const Key('library-tab-add')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('library-tab-mine')));
    await tester.pumpAndSettle();
    expect(library.reads, 2);
    expect(find.text('Recovered voice'), findsOneWidget);
    expect(find.textContaining('Library unavailable'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('saved nodes retain private asset copies after originals are removed',
      () {
    final root = Directory.systemTemp.createTempSync('aero-assets-');
    addTearDown(() => root.deleteSync(recursive: true));
    final file = File('${root.path}/capture.nam')
      ..writeAsStringSync('capture bytes');
    final doc = PatchDocument()..assetDirectory = root.path;
    doc.nodes[1]['inputs'] = [3];
    doc.nodes.add({
      'id': 3,
      'inputs': [1],
      'processor': {'type': 'external'}
    });
    doc.processors['3'] = {
      'type': 'nam',
      'path': 'capture.nam',
      'input': 'average'
    };
    final saved = CustomNodeLibrary(Directory('${root.path}/library'))
        .save(doc, 'Capture');
    file.deleteSync();
    expect(
        File('${saved.assetDirectory}/${saved.document['processors']['3']['path']}')
            .readAsStringSync(),
        'capture bytes');
    expect(saved.toProcessor().containsKey('version'), isFalse);
  });

  testWidgets('inserted custom node updates explicitly and can undo',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('aero-library-ui-');
    addTearDown(() => root.deleteSync(recursive: true));
    final library = CustomNodeLibrary(root);
    final child = PatchDocument();
    final first = library.save(child, 'Soft voice');
    final doc = PatchDocument();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PatchEditor(document: doc, library: library))));
    await tester.tap(find.byKey(const Key('library-tab-mine')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Soft voice'));
    await tester.pumpAndSettle();
    expect(doc.processors['3']['revision'], 1);
    child.nodes[1]['inputs'] = [3];
    child.nodes.add({
      'id': 3,
      'inputs': [1],
      'processor': {'type': 'gain', 'db': -6}
    });
    library.save(child, 'Soft voice', id: first.id);
    expect(doc.processors['3']['document']['graph']['nodes'].length, 2);
    // Finish wiring the draft so update validation can accept it.
    doc.nodes.last['inputs'] = [1];
    doc.nodes[1]['inputs'] = [3];
    await tester.tap(find.text('Update from library'));
    await tester.pumpAndSettle();
    expect(doc.processors['3']['revision'], 2);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(doc.processors['3']['revision'], 1);
    expect(tester.takeException(), isNull);
  });
  test(
      'library revisions preserve inserted snapshots across saves and restarts',
      () {
    final directory = Directory.systemTemp.createTempSync('aero-custom-node-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final library = CustomNodeLibrary(directory);
    final draft = PatchDocument();
    final first = library.save(draft, 'My sound');
    final instance = CustomNodeRevision.fromJson(first.toJson());
    draft.nodes[1]['inputs'] = [3];
    draft.nodes.add({
      'id': 3,
      'inputs': [1],
      'processor': {'type': 'gain', 'db': -6}
    });
    final second = library.save(draft, 'My sound', id: first.id);
    expect(instance.document['graph']['nodes'].length, 2);
    expect(second.revision, 2);
    final reopened = CustomNodeLibrary(directory).revisions();
    expect(reopened.length, 2);
    final updated = instance.updatedFrom(reopened.last);
    expect(updated.document['graph']['nodes'].length, 3);
    expect(instance.document['graph']['nodes'].length, 2);
    updated.document.clear();
    expect(updated.document['version'], 1);
    expect(() => library.save(draft, 'Bad', id: '../escape'),
        throwsFormatException);
  });
}
