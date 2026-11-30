// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/widgets/pdf_viewer_screen.dart';

Widget _viewer(String filePath) => const Text('pdf-preview');

void main() {
  testWidgets('shows the document title and opens the injected viewer', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: PdfViewerScreen(
          filePath: '/tmp/bolla.pdf',
          title: 'Bolla 123',
          viewerBuilder: _viewer,
        ),
      ),
    );

    expect(find.text('Bolla 123'), findsOneWidget);
    expect(find.text('pdf-preview'), findsOneWidget);
  });
}
