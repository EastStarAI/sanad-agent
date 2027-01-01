import 'dart:io';

import 'package:logging/logging.dart';

import '../../../core/models/tool_execution_result.dart';
import '../../../core/models/view_image_media_metadata.dart';
import '../../../core/provider_runtime/image_generation/image_generation_binding.dart';
import '../../../evolution/media/tool_result_media_store.dart';
import '../../image/image_preparation.dart';
import '../../image/image_worker.dart';
import '../../models/local_tool_spec.dart';
import '../../permissions/permission_manager.dart';
import '../../tools/base_tool.dart';
import '../../tools/tool_image_preparation.dart';
import '../workspace_path_resolver.dart';
import 'view_image_handler.dart';

/// Executes the model-facing `generate_image` tool.
///
/// Validation runs before permission; default permission asks through
/// [PermissionManager] (denial sends nothing), full access runs without asking,
/// and a call is dispatched at most once. A successful answer is stored through
/// the existing [ToolResultMediaStore] and returned as text then image blocks,
/// matching `view_image`'s result shape.
class GenerateImageHandler {
  GenerateImageHandler({
    required ImageGenerationBinding binding,
    required PermissionManager permissionManager,
    required LocalToolSpec toolSpec,
    ToolResultMediaStore? mediaStore,
    ImagePreparation? preparation,
    ImageByteReader? readBytes,
    void Function(String path)? onPictureStored,
    WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
    String? workspacePath,
    List<String> admittedAttachmentPaths = const [],
    ExternalImagePathAuthorizer? authorizeExternal,
  }) : _onPictureStored = onPictureStored,
       _binding = binding,
       _permissionManager = permissionManager,
       _toolSpec = toolSpec,
       _mediaStore = mediaStore,
       _preparation = preparation ?? ImagePreparation(),
       _readBytes = readBytes ?? readLocalImageBytes,
       _pathResolver = pathResolver,
       _workspacePath = workspacePath,
       _admittedAttachmentPaths = admittedAttachmentPaths,
       _authorizeExternal = authorizeExternal;

  static final Logger _logger = Logger('ImageGenerationHandler');

  /// Tool result block position of the generated image (text is position 0).
  static const int imageBlockIndex = 1;

  final ImageGenerationBinding _binding;
  final PermissionManager _permissionManager;
  final LocalToolSpec _toolSpec;
  final ToolResultMediaStore? _mediaStore;
  final ImagePreparation _preparation;
  final ImageByteReader _readBytes;
  final WorkspacePathResolver _pathResolver;
  final String? _workspacePath;
  final List<String> _admittedAttachmentPaths;
  final ExternalImagePathAuthorizer? _authorizeExternal;

  /// Adds the stored picture to the turn's read scope.
  final void Function(String path)? _onPictureStored;

  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> arguments, {
    ToolContext? context,
  }) async {
    final parsed = _parse(arguments);
    if (parsed.failure != null) return parsed.failure!;
    final baseRequest = parsed.request!;
    final permissionContext =
        context ??
        ToolContext(
          sessionId: 'generate-image-session',
          toolCallId: null,
        );
    if (permissionContext.isCancellationRequested) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image generation was cancelled before a request was sent.',
      );
    }

    final hasSourcePicture = parsed.imagePath != null;
    final sourceLimits = _binding.sourcePictureLimits;
    if (hasSourcePicture &&
        (!_binding.acceptsSourcePicture || sourceLimits == null)) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        'The selected image provider does not accept a source picture.',
      );
    }
    // Path and content checks run before the paid permission, through the
    // shared view_image admission owner.
    PreparedImage? sourceImage;
    if (hasSourcePicture) {
      try {
        final loaded = await loadAdmittedSourcePicture(
          inputPath: parsed.imagePath,
          toolName: 'generate_image',
          arguments: arguments,
          pathResolver: _pathResolver,
          workspacePath: _workspacePath,
          admittedAttachmentPaths: _admittedAttachmentPaths,
          authorizeExternal: _authorizeExternal ?? _denyExternalImage,
          preparation: _preparation,
          readBytes: _readBytes,
          detail: ToolImageDetail.original,
          context: context,
          preserveBytes: true,
          uploadLimits: SourcePictureUploadLimits(
            mimeTypes: sourceLimits!.mimeTypes,
            maxDataUrlChars:
                sourceLimits.requestDataUrlBudget?.call(
                  baseRequest.prompt,
                  baseRequest.size,
                ) ??
                sourceLimits.maxEncodedDataUrlChars,
          ),
        );
        if (loaded is SourcePictureFailure) {
          return _failure(loaded.code, loaded.message);
        }
        sourceImage = (loaded as SourcePictureReady).image;
      } on ImageProcessingCancelled {
        return _failure(
          ToolResultErrorCode.executionFailed,
          'Image generation was cancelled before a request was sent.',
        );
      }
    }
    final request =
        sourceImage == null
            ? baseRequest
            : ImageGenerationRequest(
              prompt: baseRequest.prompt,
              quality: baseRequest.quality,
              size: baseRequest.size,
              sourcePicture: ImageGenerationSourcePicture(
                dataUri: sourceImage.dataUri,
              ),
            );

    // A real provider binding names its connection and spend in the card and
    // binds its nonsecret identity into the approval key and resumed decision.
    final provider = _binding is ImageGenerationProviderInfo
        ? _binding as ImageGenerationProviderInfo
        : null;
    final sourceNote =
        sourceImage == null
            ? ''
            : provider == null
            ? ' Your picture is sent to the image provider.'
            : ' Your picture is sent to ${provider.providerName}.';
    try {
      await _permissionManager.ensureAuthorized(
        tool: _toolSpec,
        arguments: arguments,
        approvalIdentity: provider?.providerIdentity,
        context: permissionContext,
        approvalKeyOverride: hasSourcePicture
            ? 'generate_image_edit::${provider?.providerIdentity ?? 'default'}'
            : provider == null
            ? null
            : 'generate_image::${provider.providerIdentity}',
        permissionDisplayArguments: {
          'prompt': request.prompt,
          'quality': request.quality.name,
          'size': request.size.name,
          'note': (provider?.isPaid == true
                  ? 'One paid image on your API key.'
                  : 'One paid image.') +
              sourceNote,
          'provider': ?provider?.providerName,
          'model': ?provider?.model,
          'place': ?provider?.providerPlace,
        },
      );
    } on ToolPermissionDeniedException {
      return _failure(
        ToolResultErrorCode.permissionDenied,
        'Permission to generate an image was denied.',
      );
    } catch (_) {
      return _failure(
        ToolResultErrorCode.permissionDenied,
        'Permission to generate an image was denied.',
      );
    }

    if (permissionContext.isCancellationRequested) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image generation was cancelled before a request was sent.',
      );
    }

    // The call's own permission gate has passed (or was never needed): the
    // picture really begins here. This additive progress is the Client's
    // positive evidence to reserve the loading frame.
    permissionContext.onExecutionProgress?.call({
      'tool_name': 'generate_image',
      'execution_started': true,
    });
    final stopwatch = Stopwatch()..start();
    ImageGenerationOutcome outcome;
    var requestSent = false;
    ToolExecutionResult failed(ToolResultErrorCode code, String message) =>
        _failure(code, '$message $imageGenerationRequestSentNotice');
    try {
      outcome = await _binding.generateImage(
        request,
        cancelSignal: permissionContext.cancellationScope?.whenCancelled,
        isCancelled: () => permissionContext.isCancellationRequested,
        onRequestSent: () {
          permissionContext.onExecutionProgress?.call({
            'tool_name': 'generate_image',
            'execution_started': true,
            'request_sent': true,
          });
          requestSent = true;
        },
      );
    } catch (_) {
      outcome = ImageGenerationFailure(
        kind: ImageGenerationFailureKind.transportError,
        message: requestSent
            ? imageGenerationUnknownOutcomeMessage
            : 'The image request could not be started safely.',
        unknownOutcome: requestSent,
      );
    }

    if (outcome is ImageGenerationFailure) {
      stopwatch.stop();
      _logFailure(outcome, request, stopwatch.elapsedMilliseconds);
      final message = outcome.unknownOutcome
          ? imageGenerationUnknownOutcomeMessage
          : outcome.message.trim().isEmpty
          ? 'Image generation failed.'
          : outcome.message;
      final code = _errorCodeFor(outcome.kind);
      if (outcome.unknownOutcome) return _failure(code, message);
      return switch (outcome.kind) {
        ImageGenerationFailureKind.unauthorized ||
        ImageGenerationFailureKind.paymentRequired ||
        ImageGenerationFailureKind.forbidden ||
        ImageGenerationFailureKind.rateLimited => _failure(
          code,
          '$message Ask the user to resolve this before trying again.',
          displayError: message,
        ),
        _ =>
          requestSent || outcome.statusCode == 200
              ? failed(code, message)
              : _failure(code, message),
      };
    }

    final success = outcome as ImageGenerationSuccess;
    ImagePreparationResult prepared;
    try {
      prepared = await prepareToolImageBytes(
        preparation: _preparation,
        bytes: success.bytes,
        detail: ToolImageDetail.auto,
        context: permissionContext,
      );
    } on ImageProcessingCancelled {
      stopwatch.stop();
      return _failure(
        ToolResultErrorCode.executionFailed,
        imageGenerationUnknownOutcomeMessage,
      );
    } on ImagePreparationException catch (error) {
      stopwatch.stop();
      final failure = ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: error.safeMessage,
      );
      _logFailure(failure, request, stopwatch.elapsedMilliseconds);
      return failed(
        error.code ?? ToolResultErrorCode.executionFailed,
        error.safeMessage,
      );
    } catch (_) {
      stopwatch.stop();
      const failure = ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'Image processing failed.',
      );
      _logFailure(failure, request, stopwatch.elapsedMilliseconds);
      return failed(
        ToolResultErrorCode.processingFailed,
        'Image processing failed.',
      );
    }

    if (prepared is ImagePreparationFailure) {
      stopwatch.stop();
      final failure = ImageGenerationFailure(
        kind:
            prepared.code == ToolResultErrorCode.tooLarge
                ? ImageGenerationFailureKind.tooLarge
                : ImageGenerationFailureKind.malformedImage,
        message: prepared.message,
      );
      _logFailure(failure, request, stopwatch.elapsedMilliseconds);
      return failed(prepared.code, prepared.message);
    }

    final image = (prepared as ImagePreparationSuccess).image;
    final width = image.width;
    final height = image.height;
    if (width == null || height == null || image.bytes == null) {
      stopwatch.stop();
      const failure = ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'Image processing failed.',
      );
      _logFailure(failure, request, stopwatch.elapsedMilliseconds);
      return failed(
        ToolResultErrorCode.processingFailed,
        'Image processing failed.',
      );
    }

    final storedPath = _persist(permissionContext, image, width, height);
    var summary = _summary(success, request, image, width, height);
    if (storedPath != null) {
      _onPictureStored?.call(storedPath);
      summary = '$summary Saved file: ${Uri.file(storedPath)}';
    }
    stopwatch.stop();
    _logger.info(
      'generate_image status=${success.statusCode} bytes=${success.bytes.length} '
      'width=$width height=$height quality=${request.quality.name} '
      'size=${request.size.name} elapsed_ms=${stopwatch.elapsedMilliseconds}',
    );
    return ToolExecutionResult(
      blocks: [
        ToolTextBlock(text: summary),
        ToolImageBlock(
          dataBase64: image.base64,
          mimeType: image.mimeType,
          width: width,
          height: height,
          detail: ToolImageDetail.auto,
        ),
      ],
    );
  }

  /// Returns the stored file's path, or null when nothing was stored.
  String? _persist(
    ToolContext context,
    PreparedImage image,
    int width,
    int height,
  ) {
    final store = _mediaStore;
    final toolCallId = context.toolCallId;
    final bytes = image.bytes;
    if (store == null ||
        toolCallId == null ||
        toolCallId.isEmpty ||
        context.sessionId.isEmpty ||
        bytes == null) {
      return null;
    }
    try {
      final mediaId = ViewImageMediaMetadata.mediaIdFor(
        sessionId: context.sessionId,
        toolCallId: toolCallId,
        blockIndex: imageBlockIndex,
      );
      final stored = store.persistVerifiedSync(
        sessionId: context.sessionId,
        mediaId: mediaId,
        bytes: bytes,
        mimeType: image.mimeType,
        width: width,
        height: height,
        blockIndex: imageBlockIndex,
        generated: true,
      );
      return stored == null
          ? null
          : store.filePath(context.sessionId, mediaId);
    } catch (_) {
      // Persistence is best-effort: a failed write keeps the inline block.
      return null;
    }
  }

  String _summary(
    ImageGenerationSuccess success,
    ImageGenerationRequest request,
    PreparedImage image,
    int width,
    int height,
  ) {
    final reported = <String>[];
    final reportedQuality = success.reportedQuality;
    final reportedSize = success.reportedSize;
    if (reportedQuality != null && reportedQuality != request.quality.name) {
      reported.add('reported quality $reportedQuality');
    }
    if (reportedSize != null && reportedSize != request.size.wirePixelSize) {
      reported.add('reported size $reportedSize');
    }
    final reportedSuffix =
        reported.isEmpty ? '' : ', ${reported.join(', ')}';
    return 'Generated image ($width×$height, ${image.mimeType}, '
        'quality ${request.quality.name}, size ${request.size.name}'
        '$reportedSuffix).';
  }

  void _logFailure(
    ImageGenerationFailure failure,
    ImageGenerationRequest request,
    int elapsedMs,
  ) {
    final status = failure.statusCode?.toString() ?? 'none';
    _logger.info(
      'generate_image status=$status kind=${failure.kind.name} '
      'quality=${request.quality.name} size=${request.size.name} '
      'elapsed_ms=$elapsedMs',
    );
  }

  ToolResultErrorCode _errorCodeFor(ImageGenerationFailureKind kind) {
    return switch (kind) {
      ImageGenerationFailureKind.invalidRequest =>
        ToolResultErrorCode.invalidInput,
      ImageGenerationFailureKind.malformedImage =>
        ToolResultErrorCode.unsupportedFormat,
      ImageGenerationFailureKind.tooLarge => ToolResultErrorCode.tooLarge,
      ImageGenerationFailureKind.timedOut => ToolResultErrorCode.timedOut,
      _ => ToolResultErrorCode.executionFailed,
    };
  }

  ToolExecutionResult _failure(
    ToolResultErrorCode code,
    String message, {
    String? displayError,
  }) => ToolExecutionResult.text(
    message,
    isError: true,
    errorCode: code,
    displayError: displayError,
  );

  _ParsedArguments _parse(Map<String, dynamic> arguments) {
    const allowed = {'prompt', 'quality', 'size', 'image_path'};
    if (arguments.keys.any((key) => !allowed.contains(key))) {
      return _ParsedArguments.failure(
        'generate_image accepts only prompt, quality, size, and image_path.',
      );
    }
    if (arguments.containsKey('image_path') &&
        arguments['image_path'] == null) {
      return _ParsedArguments.failure(
        'generate_image requires one local file path.',
      );
    }
    final prompt = arguments['prompt'];
    if (prompt is! String || prompt.trim().isEmpty) {
      return _ParsedArguments.failure(
        'generate_image requires a non-empty prompt.',
      );
    }
    final quality =
        arguments['quality'] == null
            ? ImageGenerationQuality.low
            : ImageGenerationQuality.tryParse(arguments['quality']);
    if (quality == null) {
      return _ParsedArguments.failure(
        'Image quality must be low, medium, or high.',
      );
    }
    final size =
        arguments['size'] == null
            ? ImageGenerationSize.square
            : ImageGenerationSize.tryParse(arguments['size']);
    if (size == null) {
      return _ParsedArguments.failure(
        'Image size must be square, portrait, or landscape.',
      );
    }
    return _ParsedArguments.success(
      ImageGenerationRequest(
        prompt: prompt.trim(),
        quality: quality,
        size: size,
      ),
      imagePath: arguments['image_path'],
    );
  }

  static Future<void> _denyExternalImage(
    String canonicalPath,
    Map<String, dynamic> arguments,
    ToolContext? context,
  ) async => throw const FileSystemException('External image path denied.');
}

class _ParsedArguments {
  const _ParsedArguments._(this.request, this.failure, this.imagePath);

  const _ParsedArguments.success(
    ImageGenerationRequest request, {
    Object? imagePath,
  }) : this._(request, null, imagePath);

  factory _ParsedArguments.failure(String message) => _ParsedArguments._(
    null,
    ToolExecutionResult.text(
      message,
      isError: true,
      errorCode: ToolResultErrorCode.invalidInput,
    ),
    null,
  );

  final ImageGenerationRequest? request;
  final ToolExecutionResult? failure;
  final Object? imagePath;
}
