import 'dart:io';
import '../../../core/models/tool_execution_result.dart';
import '../workspace_path_resolver.dart';
import 'local_file_link.dart';
import 'workspace_tools_utils.dart';

class SearchGlobHandler {
  static const int _maxSearchResults = 500;
  final WorkspacePathResolver _pathResolver;

  const SearchGlobHandler(this._pathResolver);

  Future<String> execute(
    Map<String, dynamic> arguments,
    String workspacePath, {
    String? authorizedExternalRoot,
    bool exactFile = false,
  }) async {
    final result = await executeResult(
      arguments,
      workspacePath,
      authorizedExternalRoot: authorizedExternalRoot,
      exactFile: exactFile,
    );
    return result.displayText;
  }

  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> arguments,
    String workspacePath, {
    String? authorizedExternalRoot,
    bool exactFile = false,
  }) async {
    final pattern = arguments['pattern']?.toString() ?? '';
    if (pattern.trim().isEmpty) {
      throw const FormatException('pattern is required.');
    }

    final workspaceRoot = _pathResolver.normalizeWorkspaceRoot(workspacePath);
    final searchRoot = _resolveSearchRoot(
      workspaceRoot: workspaceRoot,
      pathArgument: arguments['path']?.toString(),
      authorizedExternalRoot: authorizedExternalRoot,
    );
    final filenames = <String>[];
    var truncated = false;
    final stopwatch = Stopwatch()..start();

    // The single-file answer is only for an exact admitted attachment,
    // which the builder authorizes by the file itself; an ordinary project
    // file path keeps the directory-listing behaviour (an empty result).
    final Stream<File> candidates =
        exactFile &&
            FileSystemEntity.typeSync(searchRoot) == FileSystemEntityType.file
        ? Stream.value(File(searchRoot))
        : WorkspaceToolsUtils.listWorkspaceFiles(searchRoot);
    await for (final entity in candidates) {
      final relative = _pathResolver.relativeToWorkspace(
        workspaceRoot: workspaceRoot,
        resolvedPath: entity.path,
      );
      final normalizedRelative = relative.replaceAll('\\', '/');

      final patterns = WorkspaceToolsUtils.expandBraces(pattern);
      var matched = false;
      for (final expanded in patterns) {
        if (WorkspaceToolsUtils.globToRegExp(
          expanded,
        ).hasMatch(normalizedRelative)) {
          matched = true;
          break;
        }
      }

      if (matched) {
        filenames.add(normalizedRelative);
      }
    }

    final fileStats = <String, DateTime>{};
    for (final relative in filenames) {
      final absolute = _pathResolver.resolveExistingPath(
        workspaceRoot: workspaceRoot,
        inputPath: relative,
        authorizedExternalRoot: authorizedExternalRoot,
      );
      fileStats[relative] = File(absolute).statSync().modified;
    }
    filenames.sort((a, b) => fileStats[b]!.compareTo(fileStats[a]!));

    if (filenames.length > _maxSearchResults) {
      filenames.removeRange(_maxSearchResults, filenames.length);
      truncated = true;
    }

    stopwatch.stop();
    return ToolExecutionResult.text(
      WorkspaceToolsUtils.encode({
        'durationMs': stopwatch.elapsedMilliseconds,
        'numFiles': filenames.length,
        'filenames': filenames,
        'truncated': truncated,
      }),
    );
  }

  String _resolveSearchRoot({
    required String workspaceRoot,
    required String? pathArgument,
    required String? authorizedExternalRoot,
  }) {
    if (pathArgument == null ||
        pathArgument.trim().isEmpty ||
        pathArgument.trim() == '.') {
      return workspaceRoot;
    }
    final plainPath = plainToolPath(pathArgument);
    if (plainPath == null) {
      throw const FormatException('search_glob accepts local file paths only.');
    }
    return _pathResolver.resolveExistingPath(
      workspaceRoot: workspaceRoot,
      inputPath: plainPath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
  }
}
