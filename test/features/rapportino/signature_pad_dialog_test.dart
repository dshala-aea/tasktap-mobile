// The one signature pad both signing screens open (audit D05, D22, D26).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signature/signature.dart';
import 'package:tasktap_mobile/core/theme/app_theme.dart';
import 'package:tasktap_mobile/features/rapportino/signature_pad_dialog.dart';

void main() {
  Future<List<Object?>> openPad(WidgetTester tester) async {
    final orientations = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientations.add(call.arguments);
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness: Brightness.dark),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<Uint8List?>(
              context: context,
              builder: (_) => const SignaturePadDialog(title: 'Firma del cliente'),
            ),
            child: const Text('apri'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    return orientations;
  }

  TextButton confirm(WidgetTester tester) =>
      tester.widget<TextButton>(find.widgetWithText(TextButton, 'Conferma'));

  testWidgets('the pad is white in the dark theme, so the ink is visible', (tester) async {
    await openPad(tester);
    expect(tester.widget<Signature>(find.byType(Signature)).backgroundColor, Colors.white);
  });

  testWidgets('Conferma is disabled until something is drawn, and again after Cancella', (
    tester,
  ) async {
    await openPad(tester);
    expect(confirm(tester).onPressed, isNull);

    await tester.drag(find.byType(Signature), const Offset(80, 30));
    await tester.pump();
    expect(confirm(tester).onPressed, isNotNull);

    await tester.tap(find.text('Cancella'));
    await tester.pump();
    expect(confirm(tester).onPressed, isNull);
  });

  testWidgets('closing the pad puts the portrait lock back', (tester) async {
    final orientations = await openPad(tester);
    await tester.tap(find.byTooltip('Chiudi'));
    await tester.pumpAndSettle();
    expect(orientations.last, [
      'DeviceOrientation.portraitUp',
      'DeviceOrientation.portraitDown',
    ]);
  });
}
