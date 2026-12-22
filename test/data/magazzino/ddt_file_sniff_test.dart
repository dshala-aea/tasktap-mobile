// dart format width=100
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_file_sniff.dart';

void main() {
  test('sniffs every allowed DDT content type from its magic bytes', () {
    expect(sniffDdtContentTypeBytes([0xFF, 0xD8, 0xFF, 0xE0]), 'image/jpeg');
    expect(
      sniffDdtContentTypeBytes([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
      'image/png',
    );
    expect(
      sniffDdtContentTypeBytes([
        0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
      ]),
      'image/webp',
    );
    expect(
      sniffDdtContentTypeBytes([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31]),
      'application/pdf',
    );
    expect(
      sniffDdtContentTypeBytes([
        0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63,
      ]),
      'image/heic',
    );
    expect(sniffDdtContentTypeBytes([1, 2, 3]), isNull);
  });

  test('normalizes a saved JPEG named .png to .jpg with image/jpeg', () async {
    final tmp = await Directory.systemTemp.createTemp('ddt-sniff-test');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final file = File('${tmp.path}/uuid.png')
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);

    final result = await sniffAndNormalizeDdtFile(
      path: file.path,
      originalFileName: 'photo.png',
      fallbackContentType: 'image/png',
      sizeBytes: 7,
    );

    expect(result.contentType, 'image/jpeg');
    expect(result.fileName, 'photo.jpg');
    expect(result.path.endsWith('.jpg'), isTrue);
    expect(File(result.path).existsSync(), isTrue);
    expect(File(file.path).existsSync(), isFalse);
  });

  test('unknown bytes are reported as an unsupported type rather than trusted', () async {
    final tmp = await Directory.systemTemp.createTemp('ddt-sniff-unknown');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final file = File('${tmp.path}/uuid.png')..writeAsBytesSync([1, 2, 3, 4]);

    final result = await sniffAndNormalizeDdtFile(
      path: file.path,
      originalFileName: 'photo.png',
      fallbackContentType: 'image/png',
      sizeBytes: 4,
    );

    expect(result.contentType, 'application/octet-stream');
    expect(kDdtSniffableContentTypes.contains(result.contentType), isFalse);
  });
}
