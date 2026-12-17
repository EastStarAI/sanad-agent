import 'dart:convert';
import 'dart:typed_data';

import '../../core/media/canonical_base64.dart';
import '../../core/models/tool_execution_result.dart';
import 'image_policy.dart';
import 'image_worker.dart';

/// Immutable prepared image wire material built once by [ImagePreparation].
///
/// [bytes] is present for a freshly prepared source image and absent when an
/// already-prepared canonical [ToolImageBlock] is projected for the wire.
final class PreparedImage {
  const PreparedImage._({
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.detail,
    required this.base64,
    required this.dataUri,
  });

  final Uint8List? bytes;
  final String mimeType;
  final int? width;
  final int? height;
  final ToolImageDetail detail;
  final String base64;
  final String dataUri;

  static PreparedImage fromBytes({
    required Uint8List bytes,
    required String mimeType,
    required int? width,
    required int? height,
    required ToolImageDetail detail,
  }) {
    final encoded = base64Encode(bytes);
    return PreparedImage._(
      bytes: bytes,
      mimeType: mimeType,
      width: width,
      height: height,
      detail: detail,
      base64: encoded,
      dataUri: 'data:$mimeType;base64,$encoded',
    );
  }

  /// Projects an already-prepared canonical block without decoding, encoding,
  /// or lossy re-normalization. The wire cap is enforced before validation.
  static PreparedImage fromCanonicalBlock(ToolImageBlock block) {
    if (block.dataBase64.length > ImagePolicy.maxBase64Chars ||
        !CanonicalBase64.isCanonical(block.dataBase64)) {
      throw const FormatException('Malformed image tool result block.');
    }
    return PreparedImage._(
      bytes: null,
      mimeType: block.mimeType,
      width: block.width,
      height: block.height,
      detail: block.detail,
      base64: block.dataBase64,
      dataUri: 'data:${block.mimeType};base64,${block.dataBase64}',
    );
  }
}

sealed class ImagePreparationResult {
  const ImagePreparationResult();
}

final class ImagePreparationSuccess extends ImagePreparationResult {
  const ImagePreparationSuccess(this.image);

  final PreparedImage image;
}

final class ImagePreparationFailure extends ImagePreparationResult {
  const ImagePreparationFailure({required this.code, required this.message});

  final ToolResultErrorCode code;
  final String message;
}

/// Typed local attachment preparation/verification failure safe for
/// user-facing turn notices. It is never a provider failure and never
/// represents Stop cancellation.
abstract interface class LocalAttachmentFailure implements Exception {
  String get safeMessage;
}

/// Raised when an image cannot be prepared for the model wire. This is a local,
/// actionable, non-retryable failure carrying safe policy text only.
final class ImagePreparationException implements LocalAttachmentFailure {
  const ImagePreparationException(this.message, {this.code});

  final String message;
  final ToolResultErrorCode? code;

  @override
  String get safeMessage => message;

  @override
  String toString() => message;
}

/// Single owner for image preparation shared by direct user attachments and
/// tool/screenshot image producers.
///
/// Size/format policy, conditional downscale/re-encode, base64 encoding, and
/// data-URI building all live here; both paths call the same operation.
class ImagePreparation {
  ImagePreparation({ImageWorker? worker}) : _worker = worker ?? ImageWorker();

  final ImageWorker _worker;

  static bool _isGifSignature(Uint8List bytes) =>
      bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38;

  Future<ImagePreparationResult> prepareBytes(
    Uint8List bytes, {
    required ToolImageDetail detail,
    ImageProcessingCancellation? cancellation,
    bool allowGifWireCompatibility = false,
  }) async {
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    if (allowGifWireCompatibility && _isGifSignature(bytes)) {
      if (!ImagePolicy.isBase64WithinLimitForBytes(bytes.length)) {
        return const ImagePreparationFailure(
          code: ToolResultErrorCode.tooLarge,
          message: 'Image exceeds the 4 MiB encoded payload limit.',
        );
      }
      return ImagePreparationSuccess(
        PreparedImage.fromBytes(
          bytes: bytes,
          mimeType: 'image/gif',
          width: null,
          height: null,
          detail: detail,
        ),
      );
    }
    final processed = await _worker.process(
      bytes,
      detail: detail,
      cancellation: cancellation,
    );
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    if (processed is ImagePolicyFailure) {
      return ImagePreparationFailure(
        code: processed.code,
        message: processed.message,
      );
    }
    final success = processed as ImagePolicySuccess;
    return ImagePreparationSuccess(
      PreparedImage.fromBytes(
        bytes: success.bytes,
        mimeType: success.mimeType,
        width: success.width,
        height: success.height,
        detail: detail,
      ),
    );
  }

  PreparedImage projectPreparedBlock(ToolImageBlock block) =>
      PreparedImage.fromCanonicalBlock(block);
}
