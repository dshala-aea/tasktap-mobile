// dart format width=100
import 'package:image_picker/image_picker.dart';

/// Picks the photos to attach to a rapportino.
///
/// Gallery is multi-select: a technician photographing a job usually has several photos of the
/// same intervention, and forcing one round trip per photo is the friction the client reported.
/// Camera stays single — a capture is one shot by definition — but returns the same list shape so
/// the caller has one path to copy, store and attach.
Future<List<XFile>> pickReportImages({required ImageSource source, ImagePicker? picker}) async {
  final imagePicker = picker ?? ImagePicker();
  if (source == ImageSource.gallery) {
    return imagePicker.pickMultiImage(imageQuality: 80);
  }
  final captured = await imagePicker.pickImage(source: source, imageQuality: 80);
  return captured == null ? const <XFile>[] : <XFile>[captured];
}
