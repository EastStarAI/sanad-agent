import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../core/models/tool_execution_result.dart';
import '../../../core/provider_runtime/route_capability_resolver.dart';
import '../../image/image_policy.dart';
import '../../image/image_preparation.dart';
import '../../image/image_worker.dart';
import '../../tools/base_tool.dart';
import '../../tools/tool_image_preparation.dart';
import '../workspace_path_resolver.dart';
import 'admitted_attachment_scope.dart';
import 'local_file_link.dart';

typedef ExternalImagePathAuthorizer =
    Future<void> Function(
      String canonicalPath,
      Map<String, dynamic> arguments,
      ToolContext? context,
    );
typedef ImageByteReader = Future<List<int>> Function(String canonicalPath);

/// Default reader for both the view-image handler and `generate_image`.
Future<List<int>> readLocalImageBytes(String path) => File(path).readAsBytes();

/// Outcome of loading one tool source picture under the shared admission rules.
sealed class SourcePictureLoad {
  const SourcePictureLoad();
}

/// Upload limits of the chosen provider, checked by the shared owner after
/// content sniffing and before decoding or any permission question.
class SourcePictureUploadLimits {
  const SourcePictureUploadLimits({
    required this.mimeTypes,
    required this.maxDataUrlChars,
  });

  final Set<String> mimeTypes;
  final int maxDataUrlChars;
}

final _networkPathPrefix = RegExp(r'^[/\\]{2}');

/// Shared path validation; the paid edit additionally refuses UNC paths.
SourcePictureFailure? validateSourcePicturePath(
  Object? inputPath,
  String toolName,
) {
  if (inputPath is! String || inputPath.trim().isEmpty) {
    return SourcePictureFailure(
      ToolResultErrorCode.invalidInput,
      '$toolName requires one local file path.',
    );
  }
  final trimmedPath = plainToolPath(inputPath);
  if (trimmedPath == null ||
      trimmedPath.isEmpty ||
      (toolName == 'generate_image' &&
          _networkPathPrefix.hasMatch(trimmedPath))) {
    return SourcePictureFailure(
      ToolResultErrorCode.invalidInput,
      '$toolName accepts local file paths only.',
    );
  }
  return null;
}

final class SourcePictureReady extends SourcePictureLoad {
  const SourcePictureReady(this.image);

  final PreparedImage image;
}

final class SourcePictureFailure extends SourcePictureLoad {
  const SourcePictureFailure(this.code, this.message);

  final ToolResultErrorCode code;
  final String message;
}

/// One owner for the source-picture rules shared by `view_image`, `show_image`,
/// and `generate_image`: local-link decoding, admitted-attachment matching,
/// workspace scope, external-path authorization, one-file check, the 20 MiB
/// input limit, and prepared content validation. [onBeforeRead] runs once the
/// admission gate passed, right before bytes are read.
Future<SourcePictureLoad> loadAdmittedSourcePicture({
  required Object? inputPath,
  required String toolName,
  required Map<String, dynamic> arguments,
  required WorkspacePathResolver pathResolver,
  required String? workspacePath,
  required List<String> admittedAttachmentPaths,
  required ExternalImagePathAuthorizer authorizeExternal,
  required ImagePreparation preparation,
  required ImageByteReader readBytes,
  required ToolImageDetail detail,
  ToolContext? context,
  void Function()? onBeforeRead,
  bool preserveBytes = false,
  SourcePictureUploadLimits? uploadLimits,
}) async {
  final invalidPath = validateSourcePicturePath(inputPath, toolName);
  if (invalidPath != null) return invalidPath;
  final trimmedPath = plainToolPath(inputPath as String)!;
  final attachmentMatch = matchAdmittedAttachment(
    trimmedPath,
    workspacePath,
    admittedAttachmentPaths,
  );
  if (attachmentMatch.matched && attachmentMatch.availablePath == null) {
    return const SourcePictureFailure(
      ToolResultErrorCode.notFound,
      attachmentNotAvailableMessage,
    );
  }
  WorkspacePathResolution resolution;
  try {
    resolution = _resolveTarget(
      pathResolver,
      trimmedPath,
      workspacePath: workspacePath,
      admittedAttachmentPaths: admittedAttachmentPaths,
    );
  } on FileSystemException {
    return const SourcePictureFailure(
      ToolResultErrorCode.notFound,
      'Image file was not found.',
    );
  } on FormatException {
    return SourcePictureFailure(
      ToolResultErrorCode.invalidInput,
      '$toolName requires one local file path.',
    );
  }

  final grantedByAttachment = attachmentMatch.availablePath != null;
  if (!grantedByAttachment &&
      (workspacePath == null || workspacePath.trim().isEmpty)) {
    return const SourcePictureFailure(
      ToolResultErrorCode.permissionDenied,
      'Image path is outside the admitted attachment scope.',
    );
  }
  if (!grantedByAttachment && resolution.isExternal) {
    try {
      await authorizeExternal(resolution.resolvedPath, arguments, context);
    } catch (_) {
      return const SourcePictureFailure(
        ToolResultErrorCode.permissionDenied,
        'Permission to read the image was denied.',
      );
    }
  }

  try {
    final type = FileSystemEntity.typeSync(
      resolution.resolvedPath,
      followLinks: true,
    );
    if (type == FileSystemEntityType.notFound) {
      return const SourcePictureFailure(
        ToolResultErrorCode.notFound,
        'Image file was not found.',
      );
    }
    if (type != FileSystemEntityType.file) {
      return SourcePictureFailure(
        ToolResultErrorCode.invalidInput,
        '$toolName accepts one file, not a directory.',
      );
    }
    final stat = await File(resolution.resolvedPath).stat();
    if (!ImagePolicy.isInputWithinLimit(stat.size)) {
      return const SourcePictureFailure(
        ToolResultErrorCode.tooLarge,
        'Image exceeds the 20 MiB input limit.',
      );
    }
    if (context?.isCancellationRequested == true) {
      throw const ImageProcessingCancelled();
    }
    onBeforeRead?.call();
    final bytes = Uint8List.fromList(
      await readBytes(resolution.resolvedPath),
    );
    final sniffedMime = ImagePolicy.sniffMimeType(bytes);
    if (uploadLimits != null && sniffedMime != null) {
      if (!uploadLimits.mimeTypes.contains(sniffedMime)) {
        return SourcePictureFailure(
          ToolResultErrorCode.unsupportedFormat,
          'The selected image provider does not accept $sniffedMime pictures.',
        );
      }
      final dataUrlChars =
          'data:$sniffedMime;base64,'.length +
          ImagePolicy.base64LengthForBytes(bytes.length);
      if (dataUrlChars > uploadLimits.maxDataUrlChars) {
        return const SourcePictureFailure(
          ToolResultErrorCode.tooLarge,
          'The source picture is too large for the selected image provider.',
        );
      }
    }
    final processed = await prepareToolImageBytes(
      preparation: preparation,
      bytes: bytes,
      detail: detail,
      context: context,
      preserveBytes: preserveBytes,
    );
    if (processed is ImagePreparationFailure) {
      return SourcePictureFailure(processed.code, processed.message);
    }
    return SourcePictureReady((processed as ImagePreparationSuccess).image);
  } on FileSystemException {
    return const SourcePictureFailure(
      ToolResultErrorCode.notFound,
      'Image file was not found.',
    );
  } on ImageProcessingCancelled {
    rethrow;
  } catch (_) {
    return const SourcePictureFailure(
      ToolResultErrorCode.processingFailed,
      'Image processing failed.',
    );
  }
}

WorkspacePathResolution _resolveTarget(
  WorkspacePathResolver pathResolver,
  String inputPath, {
  required String? workspacePath,
  required List<String> admittedAttachmentPaths,
}) {
  if (workspacePath != null && workspacePath.trim().isNotEmpty) {
    return pathResolver.classifyExistingPath(
      workspaceRoot: workspacePath,
      inputPath: inputPath,
    );
  }
  if (!p.isAbsolute(inputPath) || admittedAttachmentPaths.isEmpty) {
    throw const FormatException('Attachment-only paths must be absolute.');
  }
  return pathResolver.classifyExistingPath(
    workspaceRoot: p.dirname(admittedAttachmentPaths.first),
    inputPath: inputPath,
  );
}

class ViewImageHandler {
  ViewImageHandler(
    this._pathResolver, {
    ImageWorker? imageWorker,
    ImageByteReader? readBytes,
    bool showToUser = false,
  }) : _showToUser = showToUser,
       _preparation = ImagePreparation(worker: imageWorker ?? ImageWorker()),
       _readBytes = readBytes ?? readLocalImageBytes;

  final WorkspacePathResolver _pathResolver;
  final ImagePreparation _preparation;
  final ImageByteReader _readBytes;

  /// True for `show_image`: same resolution/permission/preparation as
  /// `view_image`, but no model vision is required and the text block is the
  /// short shown-to-user note (the image block stays for the Client/history
  /// projection lists and is stripped from the model request downstream).
  final bool _showToUser;

  String get _toolName => _showToUser ? 'show_image' : 'view_image';

  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> arguments, {
    required String? workspacePath,
    required List<String> admittedAttachmentPaths,
    required ExternalImagePathAuthorizer authorizeExternal,
    ToolContext? context,
  }) async {
    final invalidPath = validateSourcePicturePath(
      arguments['path'],
      _toolName,
    );
    if (invalidPath != null) {
      return _failure(invalidPath.code, invalidPath.message);
    }
    final detail = _showToUser
        ? ToolImageDetail.auto
        : _parseDetail(arguments['detail']);
    if (detail == null) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        'Image detail must be low, auto, high, or original.',
      );
    }

    final imageSupport = context?.imageSupport ?? RouteImageSupport.unknown;
    if (_showToUser) {
      // Showing a picture needs no vision: never fail closed on the route.
    } else if (imageSupport == RouteImageSupport.unsupported) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image inspection is not supported because the active model route does not support image input.',
      );
    } else if (imageSupport == RouteImageSupport.unknown) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.',
      );
    }

    final loaded = await loadAdmittedSourcePicture(
      inputPath: arguments['path'],
      toolName: _toolName,
      arguments: arguments,
      pathResolver: _pathResolver,
      workspacePath: workspacePath,
      admittedAttachmentPaths: admittedAttachmentPaths,
      authorizeExternal: authorizeExternal,
      preparation: _preparation,
      readBytes: _readBytes,
      detail: detail,
      context: context,
      // Positive evidence the call really began (its permission gate above
      // passed or was not needed), so the Client may draw the plain frame.
      onBeforeRead:
          _showToUser
              ? () => context?.onExecutionProgress?.call({
                'tool_name': _toolName,
                'execution_started': true,
              })
              : null,
    );
    if (loaded is SourcePictureFailure) {
      return _failure(loaded.code, loaded.message);
    }
    final prepared = (loaded as SourcePictureReady).image;
    return ToolExecutionResult(
      blocks: [
        ToolTextBlock(
          text: _showToUser
              ? 'The picture is shown to the user.'
              : 'Image loaded (${prepared.width}×${prepared.height}, ${prepared.mimeType}, ${detail.name}).',
        ),
        ToolImageBlock(
          clientOnly: _showToUser,
          dataBase64: prepared.base64,
          mimeType: prepared.mimeType,
          width: prepared.width!,
          height: prepared.height!,
          detail: detail,
        ),
      ],
    );
  }

  ToolImageDetail? _parseDetail(Object? value) {
    final wireValue = value?.toString() ?? ToolImageDetail.auto.name;
    for (final detail in ToolImageDetail.values) {
      if (detail.name == wireValue) {
        return detail;
      }
    }
    return null;
  }

  ToolExecutionResult _failure(ToolResultErrorCode code, String message) =>
      ToolExecutionResult.text(message, isError: true, errorCode: code);
}
