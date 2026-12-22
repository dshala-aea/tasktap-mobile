// dart format width=100
import 'dart:io';

import 'package:path/path.dart' as p;

/// Content sniffing for DDT uploads — mirrors the backend's `DdtFileSniffer`: the declared
/// `contentType` must be what the actual bytes are. The picker can silently re-encode an image
/// (Android `imageQuality` turns a PNG/WebP/HEIC into JPEG bytes while keeping the old file name),
/// so the extension-based guess cannot be trusted for the upload.
const Set<String> kDdtSniffableContentTypes = {
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/heic',
  'application/pdf',
};

String? sniffDdtContentTypeBytes(List<int> b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47 &&
      b[4] == 0x0D &&
      b[5] == 0x0A &&
      b[6] == 0x1A &&
      b[7] == 0x0A) {
    return 'image/png';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return 'image/webp';
  }
  if (b.length >= 5 &&
      b[0] == 0x25 &&
      b[1] == 0x50 &&
      b[2] == 0x44 &&
      b[3] == 0x46 &&
      b[4] == 0x2D) {
    return 'application/pdf';
  }
  if (b.length >= 12 &&
      b[4] == 0x66 &&
      b[5] == 0x74 &&
      b[6] == 0x79 &&
      b[7] == 0x70) {
    final brand = String.fromCharCodes(b.sublist(8, 12));
    if (const {'heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'mif1', 'msf1'}.contains(brand)) {
      return 'image/heic';
    }
  }
  return null;
}

/// Sniffs at most the first 16 bytes of [path]. Null when the file cannot be read or the header
/// matches none of the allowed types.
Future<String?> sniffDdtFileContentType(String path) async {
  RandomAccessFile? raf;
  try {
    raf = await File(path).open();
    final head = await raf.read(16);
    return sniffDdtContentTypeBytes(head);
  } catch (_) {
    return null;
  } finally {
    try {
      await raf?.close();
    } catch (_) {
      // best effort
    }
  }
}

/// The canonical file extension for an allowed DDT content type.
String? ddtExtensionForContentType(String contentType) => switch (contentType) {
  'image/jpeg' => '.jpg',
  'image/png' => '.png',
  'image/webp' => '.webp',
  'image/heic' => '.heic',
  'application/pdf' => '.pdf',
  _ => null,
};

/// Returns a [CapturedFile]-shaped record whose `fileName`/`contentType`/path extension match the
/// actual bytes at [savedPath]. Keeps the saved path when the content cannot be sniffed (the
/// caller rejects it as unsupported rather than sending a mismatched type).
class DdtSniffedFile {
  const DdtSniffedFile({
    required this.path,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
  });

  final String path;
  final String fileName;
  final String contentType;
  final int sizeBytes;
}

Future<DdtSniffedFile> sniffAndNormalizeDdtFile({
  required String path,
  required String originalFileName,
  required String fallbackContentType,
  required int sizeBytes,
}) async {
  final actual = await sniffDdtFileContentType(path);
  if (actual == null) {
    return DdtSniffedFile(
      path: path,
      fileName: originalFileName,
      // Deliberately not an allowed DDT type: the caller rejects it as unsupported instead of
      // declaring a type the backend's content sniff will refuse with a permanent 400.
      contentType: 'application/octet-stream',
      sizeBytes: sizeBytes,
    );
  }
  final ext = ddtExtensionForContentType(actual);
  final base = p.basenameWithoutExtension(originalFileName);
  final correctedName = '${base.isEmpty ? 'allegato' : base}$ext';
  var correctedPath = path;
  if (ext != null && p.extension(path).toLowerCase() != ext) {
    final target = p.setExtension(path, ext);
    if (target != path) {
      try {
        await File(path).rename(target);
        correctedPath = target;
      } catch (_) {
        // Keep the existing path; the upload uses the declared contentType + fileName.
      }
    }
  }
  return DdtSniffedFile(
    path: correctedPath,
    fileName: correctedName,
    contentType: actual,
    sizeBytes: sizeBytes,
  );
}
