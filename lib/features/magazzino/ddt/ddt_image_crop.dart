// dart format width=100
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Thrown when the pure-Dart decoder cannot read the picked image (e.g. a HEIC the bundled
/// decoder does not support). The crop screen surfaces it as a plain message and keeps the page.
class DdtCropUnsupportedException implements Exception {
  const DdtCropUnsupportedException();

  @override
  String toString() => 'Formato immagine non supportato per il ritaglio.';
}

class DdtCropPixels {
  const DdtCropPixels({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int x;
  final int y;
  final int width;
  final int height;
}

/// Refuse to decode absurdly large files even before trying: a DDT page is capped at 10 MB.
const int kDdtCropDecodeMaxBytes = 15 * 1024 * 1024;

/// Decompression-bomb bounds. A compressed page of a few KB can declare massive dimensions, so
/// the byte size alone is not a safe decode bound.
const int kDdtCropMaxDimension = 16000;
const int kDdtCropMaxPixels = 40000000;

/// Whether header dimensions are plausible for a phone-photographed DDT page.
bool ddtImageDimensionsAllowed(int width, int height) {
  if (width <= 0 || height <= 0) return false;
  if (width > kDdtCropMaxDimension || height > kDdtCropMaxDimension) return false;
  // Safe from int overflow because both sides are already <= 16000 (max product 256M).
  return width * height <= kDdtCropMaxPixels;
}

/// Reads the image header dimensions without decoding pixels. Returns null when the bytes are not
/// a decodable image, the header is unreadable, or the dimensions exceed the crop pixel bound.
({int width, int height})? ddtImageHeaderDimensions(Uint8List bytes) {
  try {
    final decoder = img.findDecoderForData(bytes);
    if (decoder == null) return null;
    final info = decoder.startDecode(bytes);
    if (info == null) return null;
    if (!ddtImageDimensionsAllowed(info.width, info.height)) return null;
    // Only a single static page is ever cropped: an animated/multi-frame file would multiply the
    // pixel budget by its frame count and is not a delivery note photo.
    if (decoder.numFrames() != 1) return null;
    return (width: info.width, height: info.height);
  } catch (_) {
    return null;
  }
}

/// Converts a normalized crop rect (0..1, relative to the displayed image) into a clamped pixel
/// rect for [cropDdtImageBytes]. Kept pure so the geometry is testable without files.
DdtCropPixels ddtCropPixelsForNormalizedRect({
  required double left,
  required double top,
  required double right,
  required double bottom,
  required int imageWidth,
  required int imageHeight,
}) {
  int clampInt(int value, int min, int max) => value < min ? min : (value > max ? max : value);
  final imgW = imageWidth < 1 ? 1 : imageWidth;
  final imgH = imageHeight < 1 ? 1 : imageHeight;
  final l = clampInt((left * imgW).round(), 0, imgW - 1);
  final t = clampInt((top * imgH).round(), 0, imgH - 1);
  final r = clampInt((right * imgW).round(), l + 1, imgW);
  final b = clampInt((bottom * imgH).round(), t + 1, imgH);
  return DdtCropPixels(x: l, y: t, width: r - l, height: b - t);
}

img.Image? _tryDecodeBaked(Uint8List bytes) {
  try {
    // Validate the header dimensions BEFORE decodeImage so a tiny compressed bomb (e.g. a PNG
    // declaring 50000x50000) is rejected without allocating pixel buffers.
    if (ddtImageHeaderDimensions(bytes) == null) return null;
    final decoded = img.decodeImage(bytes, frame: 0);
    if (decoded == null) return null;
    if (!ddtImageDimensionsAllowed(decoded.width, decoded.height)) return null;
    // The picker preview (`Image.file`) honours EXIF orientation, while raw pixel space does not.
    // Bake orientation into the pixels first so measuring and cropping happen in the same
    // coordinate system the technician sees, and drop the EXIF (including orientation) so the
    // re-encoded JPEG cannot rotate a second time in another viewer.
    final baked = img.bakeOrientation(decoded);
    if (!ddtImageDimensionsAllowed(baked.width, baked.height)) return null;
    baked.exif = img.ExifData();
    return baked;
  } catch (_) {
    // Any decode/allocation/format-probe failure (including short unknown byte sequences that
    // throw RangeError) is reported as "undecodable" — never allowed to crash the caller.
    return null;
  }
}

/// Reads width/height of an image file with the pure-Dart decoder, in the same EXIF-baked space
/// the crop uses. Runs in an isolate and refuses files above [kDdtCropDecodeMaxBytes].
Future<DdtCropPixels?> readDdtImageSize(String path) async {
  try {
    final length = await File(path).length();
    if (length <= 0 || length > kDdtCropDecodeMaxBytes) return null;
  } catch (_) {
    return null;
  }
  try {
    return await Isolate.run(() async {
      try {
        final bytes = await File(path).readAsBytes();
        final decoded = _tryDecodeBaked(bytes);
        if (decoded == null) return null;
        return DdtCropPixels(x: 0, y: 0, width: decoded.width, height: decoded.height);
      } catch (_) {
        return null;
      }
    });
  } catch (_) {
    return null;
  }
}

/// Crops [bytes] to the given pixel rect (in EXIF-baked coordinates) and returns JPEG bytes
/// (quality [jpegQuality]).
///
/// Always re-encodes to JPEG so the upload's declared `image/jpeg` matches the actual bytes (the
/// backend sniffs content). Throws [DdtCropUnsupportedException] when decoding fails.
Uint8List cropDdtImageBytes(
  Uint8List bytes, {
  required int x,
  required int y,
  required int width,
  required int height,
  int jpegQuality = 90,
}) {
  final decoded = _tryDecodeBaked(bytes);
  if (decoded == null) throw const DdtCropUnsupportedException();
  final px = ddtCropPixelsForNormalizedRect(
    left: x / decoded.width,
    top: y / decoded.height,
    right: (x + width) / decoded.width,
    bottom: (y + height) / decoded.height,
    imageWidth: decoded.width,
    imageHeight: decoded.height,
  );
  final cropped = img.copyCrop(
    decoded,
    x: px.x,
    y: px.y,
    width: px.width,
    height: px.height,
  );
  cropped.exif = img.ExifData();
  return Uint8List.fromList(img.encodeJpg(cropped, quality: jpegQuality));
}

/// Decode + crop + encode off the UI isolate for a file on disk. Null means unsupported/too large.
Future<Uint8List?> cropDdtImageFileInIsolate(
  String path, {
  required int x,
  required int y,
  required int width,
  required int height,
  int jpegQuality = 90,
}) async {
  try {
    final length = await File(path).length();
    if (length <= 0 || length > kDdtCropDecodeMaxBytes) return null;
  } catch (_) {
    return null;
  }
  try {
    return await Isolate.run(() async {
      try {
        final bytes = await File(path).readAsBytes();
        return cropDdtImageBytes(
          bytes,
          x: x,
          y: y,
          width: width,
          height: height,
          jpegQuality: jpegQuality,
        );
      } catch (_) {
        // Unsupported, too large, out-of-memory or any decode failure: fall back to plain page.
        return null;
      }
    });
  } catch (_) {
    return null;
  }
}
