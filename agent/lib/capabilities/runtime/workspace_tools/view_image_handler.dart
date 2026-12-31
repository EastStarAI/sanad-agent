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
  }) : _preparation = ImagePreparation(worker: imageWorker ?? ImageWorker()),
       _readBytes = readBytes ?? _readFileBytes;

  final WorkspacePathResolver _pathResolver;
  final ImagePreparation _preparation;
  final ImageByteReader _readBytes;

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
        'view_image requires one local file path.',
      );
    }
    final trimmedInput = inputPath.trim();
    final trimmedPath = _isFileLink(trimmedInput)
        ? localPathFromFileLink(trimmedInput)
        : trimmedInput;
    if (trimmedPath == null || _isRemoteOrDataSource(trimmedPath)) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        'view_image accepts local file paths only.',
      );
    }
    final detail = _parseDetail(arguments['detail']);
    if (detail == null) {
      return _failure(
        ToolResultErrorCode.invalidInput,
        'Image detail must be low, auto, high, or original.',
      );
    }

    final imageSupport = context?.imageSupport ?? RouteImageSupport.unknown;
    if (imageSupport == RouteImageSupport.unsupported) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image inspection is not supported because the active model route does not support image input.',
      );
    }
    if (imageSupport == RouteImageSupport.unknown) {
      return _failure(
        ToolResultErrorCode.executionFailed,
        'Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.',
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
        'view_image requires one local file path.',
      );
    }

    final canonicalAttachments = _canonicalAttachmentPaths(
      admittedAttachmentPaths,
    );
    final grantedByAttachment = canonicalAttachments.contains(
      resolution.resolvedPath,
    );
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
          'view_image accepts one file, not a directory.',
        );
      }
      final stat = await File(resolution.resolvedPath).stat();
      if (!ImagePolicy.isInputWithinLimit(stat.size)) {
        return _failure(
          ToolResultErrorCode.tooLarge,
          'Image exceeds the 20 MiB input limit.',
        );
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
            text:
                'Image loaded (${prepared.width}×${prepared.height}, ${prepared.mimeType}, ${detail.name}).',
          ),
          ToolImageBlock(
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

  Set<String> _canonicalAttachmentPaths(List<String> paths) {
    final canonical = <String>{};
    for (final path in paths) {
      if (path.trim().isEmpty || !p.isAbsolute(path)) {
        continue;
      }
      try {
        canonical.add(
          _pathResolver
              .classifyExistingPath(
                workspaceRoot: p.dirname(path),
                inputPath: path,
              )
              .resolvedPath,
        );
      } on FileSystemException {
        // Stale grants do not authorize any path.
      }
    }
    return canonical;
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

  bool _isRemoteOrDataSource(String path) {
    final lower = path.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('data:');
  }

  static const String _fileLinkPrefix = 'file://';
  static final RegExp _localFileLinkHost = RegExp(
    r'^localhost(?=/)',
    caseSensitive: false,
  );
  static final RegExp _percentEscapes = RegExp(r'(?:%[0-9a-fA-F]{2})+');

  static bool _isFileLink(String path) =>
      path.toLowerCase().startsWith(_fileLinkPrefix);

  /// Converts a local `file://` link to the plain path it names, or null when
  /// the link names another host or no usable path.
  ///
  /// Works on the text as written, never on [Uri]: Uri removes `..` segments
  /// before an encoded separator is decoded and so names another file. Escapes
  /// are decoded exactly once, and the result carries no authority: it goes
  /// through the same resolver and scope check as a path the model typed.
  static String? localPathFromFileLink(String link, {bool? windows}) {
    final encoded = link
        .substring(_fileLinkPrefix.length)
        .replaceFirst(_localFileLinkHost, '');
    if (!encoded.startsWith('/') || encoded.contains(RegExp('[?#]'))) {
      return null;
    }
    final String path;
    try {
      // Only whole escapes are decoded: raw non-ASCII letters and a lone `%`
      // are already literal.
      path = encoded.replaceAllMapped(
        _percentEscapes,
        (match) => Uri.decodeComponent(match[0]!),
      );
    } on FormatException {
      return null;
    }
    if (path.contains('\x00')) return null;
    if (!(windows ?? Platform.isWindows)) return path;
    // `//server/share` is a network host written without an authority.
    if (RegExp(r'^[/\\]{2}').hasMatch(path)) return null;
    return RegExp(r'^/[A-Za-z]:').hasMatch(path) ? path.substring(1) : path;
  }

  static Future<List<int>> _readFileBytes(String path) =>
      File(path).readAsBytes();

  ToolExecutionResult _failure(ToolResultErrorCode code, String message) =>
      ToolExecutionResult.text(message, isError: true, errorCode: code);
}
