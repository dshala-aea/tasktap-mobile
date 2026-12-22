// dart format width=100
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_image_crop.dart';

void main() {
  test('ddtCropPixelsForNormalizedRect maps and clamps to pixel bounds', () {
    final px = ddtCropPixelsForNormalizedRect(
      left: 0.1,
      top: 0.2,
      right: 0.6,
      bottom: 0.8,
      imageWidth: 100,
      imageHeight: 50,
    );
    expect(px.x, 10);
    expect(px.y, 10);
    expect(px.width, 50);
    expect(px.height, 30);

    final clamped = ddtCropPixelsForNormalizedRect(
      left: -1,
      top: -1,
      right: 2,
      bottom: 2,
      imageWidth: 40,
      imageHeight: 20,
    );
    expect(clamped.x, 0);
    expect(clamped.y, 0);
    expect(clamped.width, 40);
    expect(clamped.height, 20);
  });

  test('cropDdtImageBytes crops to the requested rect and returns JPEG bytes', () {
    final source = img.Image(width: 100, height: 80);
    final png = Uint8List.fromList(img.encodePng(source));

    final cropped = cropDdtImageBytes(png, x: 10, y: 5, width: 30, height: 20);

    // JPEG magic bytes — the declared upload content type matches the bytes.
    expect(cropped[0], 0xFF);
    expect(cropped[1], 0xD8);
    expect(cropped[2], 0xFF);
    final decoded = img.decodeImage(cropped);
    expect(decoded, isNotNull);
    expect(decoded!.width, 30);
    expect(decoded.height, 20);
  });

  test('EXIF-oriented images are measured and cropped in baked orientation, without EXIF', () async {
    // Raw 40x20 pixels tagged with orientation 6 (rotate 90° clockwise for display) -> the
    // technician sees a 20x40 portrait page and crops in that coordinate system.
    final source = img.Image(width: 40, height: 20);
    source.exif = img.ExifData();
    source.exif.imageIfd.orientation = 6;
    final jpeg = Uint8List.fromList(img.encodeJpg(source));
    expect(img.decodeJpgExif(jpeg)?.imageIfd.orientation, 6);

    final tmp = await Directory.systemTemp.createTemp('ddt-crop-orientation');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final file = File('${tmp.path}/oriented.jpg')..writeAsBytesSync(jpeg);

    final size = await readDdtImageSize(file.path);
    expect(size, isNotNull);
    expect(size!.width, 20);
    expect(size.height, 40);

    final cropped = cropDdtImageBytes(jpeg, x: 0, y: 0, width: 10, height: 30);
    final decoded = img.decodeJpg(cropped);
    expect(decoded, isNotNull);
    expect(decoded!.width, 10);
    expect(decoded.height, 30);
    final orientation = decoded.exif.imageIfd.orientation;
    expect(orientation == null || orientation == 1, isTrue);
  });

  test('undecodable bytes throw DdtCropUnsupportedException', () {
    expect(
      () => cropDdtImageBytes(
        Uint8List.fromList([1, 2, 3, 4]),
        x: 0,
        y: 0,
        width: 1,
        height: 1,
      ),
      throwsA(isA<DdtCropUnsupportedException>()),
    );
  });
}
