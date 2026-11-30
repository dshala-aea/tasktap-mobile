// dart format width=100
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:tasktap_mobile/features/rapportino/report_image_picker.dart';

class _FakePicker extends ImagePicker {
  _FakePicker({this.gallery = const [], this.camera});

  final List<XFile> gallery;
  final XFile? camera;
  int multiCalls = 0;
  int singleCalls = 0;

  @override
  Future<List<XFile>> pickMultiImage({
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    int? limit,
    bool requestFullMetadata = true,
  }) async {
    multiCalls++;
    return gallery;
  }

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async {
    singleCalls++;
    return camera;
  }
}

void main() {
  test('gallery returns every selected photo', () async {
    final picker = _FakePicker(gallery: [XFile('a.jpg'), XFile('b.jpg')]);

    final files = await pickReportImages(source: ImageSource.gallery, picker: picker);

    expect(files.map((f) => f.path), <String>['a.jpg', 'b.jpg']);
    expect(picker.multiCalls, 1);
    expect(picker.singleCalls, 0);
  });

  test('camera returns at most the one photo', () async {
    final picker = _FakePicker(camera: XFile('camera.jpg'));

    final files = await pickReportImages(source: ImageSource.camera, picker: picker);

    expect(files.map((f) => f.path), <String>['camera.jpg']);
    expect(picker.singleCalls, 1);
    expect(picker.multiCalls, 0);
  });

  test('a cancelled camera returns no photos', () async {
    final picker = _FakePicker();

    final files = await pickReportImages(source: ImageSource.camera, picker: picker);

    expect(files, isEmpty);
  });
}
