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
  PreparedImage._({
    required Uint8List? bytes,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.detail,
    required this.base64,
  }) : _bytes = bytes;

  final Uint8List? _bytes;
  final String mimeType;
  final int? width;
  final int? height;
  final ToolImageDetail detail;
  final String base64;
  String? _dataUri;

  /// Prepared bytes as a read-only view, or null for canonical-block replay.
  Uint8List? get bytes => _bytes?.asUnmodifiableView();

  /// Lazily cached data URI; base64-only protocols never allocate it.
  String get dataUri => _dataUri ??= 'data:$mimeType;base64,$base64';

  static PreparedImage fromBytes({
    required Uint8List bytes,
    required String mimeType,
    required int? width,
    required int? height,
    required ToolImageDetail detail,
  }) {
    final owned = Uint8List.fromList(bytes);
    return PreparedImage._(
      bytes: owned,
      mimeType: mimeType,
      width: width,
      height: height,
      detail: detail,
      base64: base64Encode(owned),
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
    );
  }

  /// Drops raw source bytes after wire material has been built for request
  /// memoization, keeping only normalized metadata and base64.
  PreparedImage withoutSourceBytes() {
    if (_bytes == null) return this;
    return PreparedImage._(
      bytes: null,
      mimeType: mimeType,
      width: width,
      height: height,
      detail: detail,
      base64: base64,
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

/// Verified attachment bytes did not match their declared image format.
final class ImageFormatMismatchException extends FormatException
    implements LocalAttachmentFailure {
  ImageFormatMismatchException(super.message);

  @override
  String get safeMessage => message;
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

  Future<ImagePreparationResult> prepareBytes(
    Uint8List bytes, {
    required ToolImageDetail detail,
    ImageProcessingCancellation? cancellation,
    String? declaredMime,
  }) async {
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    final actualMime = ImagePolicy.sniffMimeType(bytes);
    final declared = declaredMime?.toLowerCase().trim();
    if (declared != null) {
      final matches = actualMime == 'image/jpeg'
          ? (declared == 'image/jpeg' || declared == 'image/jpg')
          : (actualMime != null && declared == actualMime);
      if (!matches) {
        throw ImageFormatMismatchException(
          'Attachment bytes do not match declared $declaredMime format.',
        );
      }
    }
    if (actualMime == 'image/gif') {
      if (declared != 'image/gif') {
        return const ImagePreparationFailure(
          code: ToolResultErrorCode.unsupportedFormat,
          message:
              'Image format is unsupported or does not match valid magic bytes.',
        );
      }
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
    if (actualMime == null) {
      return const ImagePreparationFailure(
        code: ToolResultErrorCode.unsupportedFormat,
        message:
            'Image format is unsupported or does not match valid magic bytes.',
      );
    }
    final processed = await _worker.process(
      bytes,
      detail: detail,
      cancellation: cancellation,
      sourceMimeType: actualMime,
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

  /// Validates one uploaded source picture with the shared decode safety
  /// limits while keeping its original bytes and MIME unchanged.
  Future<ImagePreparationResult> prepareSourceBytes(
    Uint8List bytes, {
    ImageProcessingCancellation? cancellation,
  }) async {
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    final actualMime = ImagePolicy.sniffMimeType(bytes);
    if (actualMime == null || actualMime == 'image/gif') {
      return const ImagePreparationFailure(
        code: ToolResultErrorCode.unsupportedFormat,
        message:
            'Image format is unsupported or does not match valid magic bytes.',
      );
    }
    final processed = await _worker.verify(
      bytes,
      cancellation: cancellation,
      sourceMimeType: actualMime,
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
        detail: ToolImageDetail.original,
      ),
    );
  }

  PreparedImage projectPreparedBlock(ToolImageBlock block) =>
      PreparedImage.fromCanonicalBlock(block);
}
