import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('UNDO notices time out after 3 s instead of staying up',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(showCloseIcon: true)),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showUndoSnackBar(context, 'Loaded “Clean”'),
                    child: const Text('go'))))));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.persist, isFalse);
    expect(bar.duration, const Duration(seconds: 3));
    expect(find.byIcon(Icons.close), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Loaded “Clean”'), findsNothing);
  });
}
