// dart format width=100
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tasktap_mobile/core/files/capture_store.dart';
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_crop_screen.dart';

void main() {
  late Directory tmp;
  late CaptureStore store;
  late File source;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ddt-crop-screen-test');
    store = CaptureStore(Directory('${tmp.path}/captures'));
    final bytes = Uint8List.fromList(img.encodePng(img.Image(width: 60, height: 40)));
    source = File('${tmp.path}/page1.png')..writeAsBytesSync(bytes);
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> waitForIo(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  testWidgets('confirms a crop and returns a durable JPEG capture', (tester) async {
    CapturedFile? result;
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [captureStoreProvider.overrideWith((ref) async => store)],
        child: MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await Navigator.of(ctx).push<CapturedFile>(
                      MaterialPageRoute(
                        builder: (_) => DdtCropScreen(
                          imagePath: source.path,
                          fileName: 'page1.png',
                        ),
                      ),
                    );
                  },
                  child: const Text('apri'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('apri'));
    await tester.pump();
    await waitForIo(tester);

    expect(find.text('Ritaglia pagina'), findsOneWidget);

    await tester.tap(find.text('Usa ritaglio'));
    await tester.pump();
    await waitForIo(tester);

    expect(result, isNotNull);
    expect(result!.fileName, 'page1.jpg');
    expect(result!.contentType, 'image/jpeg');
    expect(File(result!.path).existsSync(), isTrue);
    expect(result!.path, startsWith(store.directory.path));
    final decoded = img.decodeJpg(File(result!.path).readAsBytesSync());
    expect(decoded, isNotNull);
    // Default crop is 4%..96% of the image, so it is strictly smaller than the source.
    expect(decoded!.width, lessThan(60));
    expect(decoded.height, lessThan(40));
  });

  testWidgets('falls back to the plain page when the header exceeds the pixel bound', (
    tester,
  ) async {
    // Same tiny-header PNG bomb as ddt_image_crop_test: 50000x50000 with no pixel data.
    int crc32(List<int> bytes) {
      var crc = 0xffffffff;
      for (final b in bytes) {
        crc ^= b;
        for (var i = 0; i < 8; i++) {
          crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
        }
      }
      return crc ^ 0xffffffff;
    }

    void u32(BytesBuilder out, int v) =>
        out.add([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);

    const w = 50000;
    const h = 50000;
    final ihdr = BytesBuilder()
      ..add('IHDR'.codeUnits)
      ..add([(w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF])
      ..add([(h >> 24) & 0xFF, (h >> 16) & 0xFF, (h >> 8) & 0xFF, h & 0xFF])
      ..add([8, 2, 0, 0, 0]);
    final ihdrBytes = ihdr.toBytes();
    final out = BytesBuilder()
      ..add([137, 80, 78, 71, 13, 10, 26, 10])
      ..add([0, 0, 0, 13])
      ..add(ihdrBytes);
    u32(out, crc32(ihdrBytes));
    final iend = 'IEND'.codeUnits;
    out
      ..add([0, 0, 0, 0])
      ..add(iend);
    u32(out, crc32(iend));
    final bomb = File('${tmp.path}/bomb.png')..writeAsBytesSync(out.toBytes());

    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [captureStoreProvider.overrideWith((ref) async => store)],
        child: MaterialApp(
          home: DdtCropScreen(imagePath: bomb.path, fileName: 'bomb.png'),
        ),
      ),
    );
    await tester.pump();
    await waitForIo(tester);
    expect(find.text('Ritaglio non disponibile'), findsOneWidget);
  });

  testWidgets('shows an honest message for undecodable bytes', (tester) async {
    final bad = File('${tmp.path}/bad.heic')..writeAsBytesSync([1, 2, 3, 4, 5]);
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [captureStoreProvider.overrideWith((ref) async => store)],
        child: MaterialApp(
          home: DdtCropScreen(imagePath: bad.path, fileName: 'bad.heic'),
        ),
      ),
    );
    await tester.pump();
    await waitForIo(tester);
    expect(find.text('Ritaglio non disponibile'), findsOneWidget);
  });
}
