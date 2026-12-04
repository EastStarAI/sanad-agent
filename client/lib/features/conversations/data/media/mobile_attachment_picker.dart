import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart' as image_picker;

/// Platform photo surfaces for the mobile attach flow.
///
/// Every surface returns [XFile]s, so the shared composer routing matrix stays
/// the only owner of attachment admission, limits, and ordering. The document
/// browser (`openFiles`) is untouched and stays the `Files` choice.
class MobileAttachmentPicker {
  MobileAttachmentPicker({
    Future<XFile?> Function()? pickCamera,
    Future<List<XFile>> Function()? pickGallery,
    Future<List<XFile>> Function()? recoverCapture,
  })  : _pickCamera = pickCamera ?? _pickCameraFromSystem,
        _pickGallery = pickGallery ?? _pickGalleryFromSystem,
        _recoverCapture = recoverCapture ?? _recoverCaptureFromSystem;

  static final image_picker.ImagePicker _picker = image_picker.ImagePicker();

  /// Camera captures leave the platform as full-resolution JPEG at the highest
  /// quality, which is routinely larger than the shared 5 MiB attachment cap
  /// (and a HEIC gallery original is converted to JPEG by the plugin anyway).
  /// Bounding the long edge and the JPEG quality keeps every capture inside the
  /// cap without changing what the routing matrix admits.
  static const double maxImageDimension = 2560;
  static const int jpegQuality = 85;

  /// The platform hands a lost capture back exactly once. A second attempt in
  /// the same process can only return an empty result, so it is skipped.
  static bool _lostCaptureConsumed = false;

  final Future<XFile?> Function() _pickCamera;
  final Future<List<XFile>> Function() _pickGallery;
  final Future<List<XFile>> Function() _recoverCapture;

  Future<List<XFile>> pickFromCamera() async {
    final file = await _pickCamera();
    return file == null ? const <XFile>[] : <XFile>[file];
  }

  Future<List<XFile>> pickFromGallery() => _pickGallery();

  /// Recovers a capture the operating system kept while it destroyed the
  /// activity that started the camera intent.
  Future<List<XFile>> recoverLostCapture() async {
    if (_lostCaptureConsumed) return const <XFile>[];
    _lostCaptureConsumed = true;
    try {
      return await _recoverCapture();
    } catch (_) {
      return const <XFile>[];
    }
  }

  /// Restores the one-shot capture guard so a test can own the first delivery.
  @visibleForTesting
  static void resetLostCaptureState() => _lostCaptureConsumed = false;

  static Future<XFile?> _pickCameraFromSystem() => _picker.pickImage(
        source: image_picker.ImageSource.camera,
        maxWidth: maxImageDimension,
        maxHeight: maxImageDimension,
        imageQuality: jpegQuality,
      );

  static Future<List<XFile>> _pickGalleryFromSystem() => _picker.pickMultiImage(
        maxWidth: maxImageDimension,
        maxHeight: maxImageDimension,
        imageQuality: jpegQuality,
      );

  static Future<List<XFile>> _recoverCaptureFromSystem() async {
    final response = await _picker.retrieveLostData();
    if (response.isEmpty) return const <XFile>[];
    return response.files ?? const <XFile>[];
  }
}
