import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Adds a [type] node from Patch Lab's node library, opening the drawer
/// first when it is collapsed to its rail.
Future<void> addPatchNode(WidgetTester tester, String type) async {
  final open = find.byKey(const Key('library-open'));
  if (open.evaluate().isNotEmpty) {
    await tester.tap(open);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byKey(const Key('library-tab-add')));
  await tester.pumpAndSettle();
  final tile = find.byKey(ValueKey('library-add-$type'));
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}
