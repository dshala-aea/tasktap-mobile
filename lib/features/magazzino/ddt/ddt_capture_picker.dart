// dart format width=100
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

/// Thin wrapper around the camera/gallery/document pickers used by the DDT capture screen.
///
/// Injected through [ddtCapturePickerProvider] so widget tests can supply deterministic pages
/// without touching platform channels. Camera stays single (one capture = one page); gallery and
/// documents are multi-select so a multi-page DDT can be added in one trip.
class DdtCapturePicker {
  DdtCapturePicker({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  Future<List<XFile>> pickImages({required ImageSource source}) async {
    if (source == ImageSource.gallery) {
      return _picker.pickMultiImage(imageQuality: 85);
    }
    final shot = await _picker.pickImage(source: source, imageQuality: 85);
    return shot == null ? const <XFile>[] : <XFile>[shot];
  }

  /// Picks PDFs and images from the device files app. Only paths are used (this app ships
  /// mobile-only, where FilePicker always returns a real path).
  Future<List<PlatformFile>> pickDocuments() async {
    final dynamic result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'],
    );
    // file_picker's static pickFiles has returned both a FilePickerResult and, in 12.x+, the
    // picked list directly (see step_materiali_fold.dart for the same defensive handling).
    final List<PlatformFile> files;
    if (result is List<PlatformFile>) {
      files = result;
    } else {
      files = (result?.files as List<PlatformFile>?) ?? const <PlatformFile>[];
    }
    return files.where((f) => f.path != null).toList(growable: false);
  }
}

final ddtCapturePickerProvider = Provider<DdtCapturePicker>((ref) => DdtCapturePicker());
