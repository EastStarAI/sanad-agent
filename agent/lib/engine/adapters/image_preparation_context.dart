import '../../capabilities/image/image_policy.dart';
import '../../capabilities/image/image_preparation.dart';
import '../../capabilities/image/image_worker.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/user_attachment.dart';
import '../../evolution/attachments/attachment_store.dart';
import '../runtime/run_cancellation_scope.dart';

/// Runner-owned ephemeral preparation context for one model step.
///
/// It binds one verified attachment store and memoizes in-flight and successful
/// preparations by attachment id + SHA-256 + detail. It is disposed after the
/// step or cancellation and is never reused across steps, routes, or sessions.
/// Verified attachment data was missing, unavailable, or corrupt.
final class AttachmentVerificationException extends StateError
    implements LocalAttachmentFailure {
  AttachmentVerificationException(String message) : super(message);

  @override
  String get safeMessage => message;
}

/// Verified attachment bytes did not match their declared image format.
final class AttachmentFormatException extends FormatException
    implements LocalAttachmentFailure {
  AttachmentFormatException(String message) : super(message);

  @override
  String get safeMessage => message;
}

final class ImagePreparationContext {
  ImagePreparationContext({
    required AttachmentStore? attachmentStore,
    required Object generation,
    ImagePreparation? preparation,
  }) : _store = attachmentStore,
       _generation = generation,
       _preparation = preparation ?? ImagePreparation();

  final AttachmentStore? _store;
  final Object _generation;
  final ImagePreparation _preparation;
  final ImageProcessingCancellation _cancellation =
      ImageProcessingCancellation();
  final Map<_PreparationKey, Future<PreparedImage>> _memo = {};
  final Map<String, _AttachmentClaim> _claims = {};
  bool _disposed = false;

  Object get generation => _generation;
  ImageProcessingCancellation get cancellation => _cancellation;

  bool get isDisposed => _disposed;

  Future<PreparedImage> prepareVerifiedAttachment(
    UserAttachment attachment, {
    required AttachmentStore? attachmentStore,
  }) {
    if (_disposed) {
      throw StateError('Image preparation context was disposed.');
    }
    throwIfCancelled();
    if (!identical(attachmentStore, _store)) {
      throw StateError(
        'Image preparation context is bound to one verified attachment store.',
      );
    }
    final claim = _AttachmentClaim.from(attachment);
    final existingClaim = _claims[attachment.id];
    if (existingClaim != null && existingClaim != claim) {
      throw StateError(
        'Conflicting attachment claims for "${attachment.id}" in one preparation context.',
      );
    }
    _claims[attachment.id] = claim;
    const detail = ToolImageDetail.auto;
    final key = _PreparationKey(
      id: attachment.id,
      sha256: attachment.sha256,
      detail: detail,
    );
    final existing = _memo[key];
    if (existing != null) return existing;
    late final Future<PreparedImage> tracked;
    tracked = _prepare(attachment, detail).catchError(
      (Object error, StackTrace stackTrace) {
        if (identical(_memo[key], tracked)) _memo.remove(key);
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _memo[key] = tracked;
    return tracked;
  }

  Future<PreparedImage> _prepare(
    UserAttachment attachment,
    ToolImageDetail detail,
  ) async {
    final store = _store;
    if (store == null) {
      throw AttachmentVerificationException(
        'No AttachmentStore provided to verify user image attachment "${attachment.safeName}" (${attachment.id}).',
      );
    }
    final bytes = await store.readVerifiedAttachment(attachment);
    if (_cancellation.isCancelled) {
      throw const ImageProcessingCancelled();
    }
    if (bytes == null) {
      throw AttachmentVerificationException(
        'Failed to verify user image attachment "${attachment.safeName}" (${attachment.id}): '
        'attachment is missing, unavailable, corrupted, or outside private storage.',
      );
    }
    if (!ImagePolicy.matchesDeclaredImageMagicBytes(
      bytes,
      attachment.mimeType,
    )) {
      throw AttachmentFormatException(
        'Attachment bytes do not match declared ${attachment.mimeType} format.',
      );
    }
    final result = await _preparation.prepareBytes(
      bytes,
      detail: detail,
      cancellation: _cancellation,
      allowGifWireCompatibility:
          attachment.mimeType.toLowerCase() == 'image/gif',
    );
    if (_cancellation.isCancelled) {
      throw const ImageProcessingCancelled();
    }
    if (result is ImagePreparationFailure) {
      throw ImagePreparationException(result.message, code: result.code);
    }
    return (result as ImagePreparationSuccess).image;
  }

  void throwIfCancelled() {
    if (_cancellation.isCancelled) {
      throw const ImageProcessingCancelled();
    }
  }

  void cancel() {
    _cancellation.cancel();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancellation.cancel();
    _memo.clear();
    _claims.clear();
  }
}

final class _PreparationKey {
  const _PreparationKey({
    required this.id,
    required this.sha256,
    required this.detail,
  });

  final String id;
  final String sha256;
  final ToolImageDetail detail;

  @override
  bool operator ==(Object other) =>
      other is _PreparationKey &&
      other.id == id &&
      other.sha256 == sha256 &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(id, sha256, detail);
}

final class _AttachmentClaim {
  const _AttachmentClaim({
    required this.sha256,
    required this.sizeBytes,
    required this.mimeType,
    required this.status,
    required this.agentLocalReference,
    required this.storeIdentity,
  });

  factory _AttachmentClaim.from(UserAttachment attachment) => _AttachmentClaim(
    sha256: attachment.sha256,
    sizeBytes: attachment.sizeBytes,
    mimeType: attachment.mimeType,
    status: attachment.status,
    agentLocalReference: attachment.agentLocalReference,
    storeIdentity: attachment.mediaId,
  );

  final String sha256;
  final int sizeBytes;
  final String mimeType;
  final UserAttachmentStatus status;
  final String agentLocalReference;
  final String storeIdentity;

  @override
  bool operator ==(Object other) =>
      other is _AttachmentClaim &&
      other.sha256 == sha256 &&
      other.sizeBytes == sizeBytes &&
      other.mimeType == mimeType &&
      other.status == status &&
      other.agentLocalReference == agentLocalReference &&
      other.storeIdentity == storeIdentity;

  @override
  int get hashCode => Object.hash(
    sha256,
    sizeBytes,
    mimeType,
    status,
    agentLocalReference,
    storeIdentity,
  );
}

/// Runner mixin owning one ephemeral [ImagePreparationContext] per model step.
///
/// The runner binds it to the active verified attachment store and run
/// cancellation scope, then disposes it after the step or cancellation.
mixin ModelStepImagePreparationHost {
  ImagePreparationContext? _stepImagePreparationContext;
  RunCancellationResourceHandle? _stepImagePreparationHandle;

  ImagePreparationContext? get stepImagePreparationContext =>
      _stepImagePreparationContext;

  void beginModelStepImagePreparation(
    AttachmentStore? attachmentStore,
    RunCancellationScope? scope,
  ) {
    disposeModelStepImagePreparation();
    final context = ImagePreparationContext(
      attachmentStore: attachmentStore,
      generation: Object(),
    );
    _stepImagePreparationContext = context;
    if (scope != null) {
      _stepImagePreparationHandle = scope.register(
        'image_preparation',
        () async {
          context.cancel();
        },
      );
    }
  }

  void disposeModelStepImagePreparation() {
    _stepImagePreparationHandle?.release();
    _stepImagePreparationHandle = null;
    _stepImagePreparationContext?.dispose();
    _stepImagePreparationContext = null;
  }
}
