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

class ViewImageHandler {
  ViewImageHandler(
    this._pathResolver, {
    ImageWorker? imageWorker,
    ImageByteReader? readBytes,
    bool showToUser = false,
  }) : _showToUser = showToUser,
       _preparation = ImagePreparation(worker: imageWorker ?? ImageWorker()),
       _readBytes = readBytes ?? _readFileBytes;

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
    final inputPath = arguments['path'];
    if (inputPath is! String || inputPath.trim().isEmpty) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        '$_toolName requires one local file path.',
      );
    }
    final trimmedPath = plainToolPath(inputPath);
    if (trimmedPath == null || trimmedPath.isEmpty) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        '$_toolName accepts local file paths only.',
      );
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

    final attachmentMatch = matchAdmittedAttachment(
      trimmedPath,
      workspacePath,
      admittedAttachmentPaths,
    );
    if (attachmentMatch.matched && attachmentMatch.availablePath == null) {
      return _failure(
        ToolResultErrorCode.notFound,
        attachmentNotAvailableMessage,
      );
    }
    WorkspacePathResolution resolution;
    try {
      resolution = _resolveTarget(
        trimmedPath,
        workspacePath: workspacePath,
        admittedAttachmentPaths: admittedAttachmentPaths,
      );
    } on FileSystemException {
      return _failure(
        ToolResultErrorCode.notFound,
        'Image file was not found.',
      );
    } on FormatException {
      return _failure(
        ToolResultErrorCode.invalidInput,
        '$_toolName requires one local file path.',
      );
    }

    final grantedByAttachment = attachmentMatch.availablePath != null;
    if (!grantedByAttachment &&
        (workspacePath == null || workspacePath.trim().isEmpty)) {
      return _failure(
        ToolResultErrorCode.permissionDenied,
        'Image path is outside the admitted attachment scope.',
      );
    }
    if (!grantedByAttachment && resolution.isExternal) {
      try {
        await authorizeExternal(resolution.resolvedPath, arguments, context);
      } catch (_) {
        return _failure(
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
        return _failure(
          ToolResultErrorCode.notFound,
          'Image file was not found.',
        );
      }
      if (type != FileSystemEntityType.file) {
        return _failure(
          ToolResultErrorCode.invalidInput,
          '$_toolName accepts one file, not a directory.',
        );
      }
      final stat = await File(resolution.resolvedPath).stat();
      if (!ImagePolicy.isInputWithinLimit(stat.size)) {
        return _failure(
          ToolResultErrorCode.tooLarge,
          'Image exceeds the 20 MiB input limit.',
        );
      }
      // Positive evidence the call really began (its permission gate above
      // passed or was not needed), so the Client may draw the plain frame.
      if (_showToUser) {
        context?.onExecutionProgress?.call({
          'tool_name': _toolName,
          'execution_started': true,
        });
      }
      final bytes = await _readBytes(resolution.resolvedPath);
      final processed = await prepareToolImageBytes(
        preparation: _preparation,
        bytes: Uint8List.fromList(bytes),
        detail: detail,
        context: context,
      );
      if (processed is ImagePreparationFailure) {
        return _failure(processed.code, processed.message);
      }
      final prepared = (processed as ImagePreparationSuccess).image;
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
    } on FileSystemException {
      return _failure(
        ToolResultErrorCode.notFound,
        'Image file was not found.',
      );
    } on ImageProcessingCancelled {
      rethrow;
    } catch (_) {
      return _failure(
        ToolResultErrorCode.processingFailed,
        'Image processing failed.',
      );
    }
  }

  WorkspacePathResolution _resolveTarget(
    String inputPath, {
    required String? workspacePath,
    required List<String> admittedAttachmentPaths,
  }) {
    if (workspacePath != null && workspacePath.trim().isNotEmpty) {
      return _pathResolver.classifyExistingPath(
        workspaceRoot: workspacePath,
        inputPath: inputPath,
      );
    }
    if (!p.isAbsolute(inputPath) || admittedAttachmentPaths.isEmpty) {
      throw const FormatException('Attachment-only paths must be absolute.');
    }
    return _pathResolver.classifyExistingPath(
      workspaceRoot: p.dirname(admittedAttachmentPaths.first),
      inputPath: inputPath,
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

  static Future<List<int>> _readFileBytes(String path) =>
      File(path).readAsBytes();

  ToolExecutionResult _failure(ToolResultErrorCode code, String message) =>
      ToolExecutionResult.text(message, isError: true, errorCode: code);
}
