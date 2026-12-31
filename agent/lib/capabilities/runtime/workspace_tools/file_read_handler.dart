import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as p;
import '../../../core/models/tool_execution_result.dart';
import '../workspace_path_resolver.dart';
import 'workspace_tools_utils.dart';
import 'local_file_link.dart';
import 'project_env_redactor.dart';
import 'workspace_file_content_policy.dart';

class FileReadHandler {
  final WorkspacePathResolver _pathResolver;

  const FileReadHandler(this._pathResolver);

  Future<String> execute(
    Map<String, dynamic> arguments,
    String workspacePath, {
    String? authorizedExternalRoot,
  }) async {
    final result = await executeResult(
      arguments,
      workspacePath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
    return result.displayText;
  }

  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> arguments,
    String workspacePath, {
    String? authorizedExternalRoot,
  }) async {
    final path = plainToolPath(arguments['path']?.toString() ?? '');
    if (path == null) {
      throw const FormatException('file_read accepts local file paths only.');
    }
    final offset =
        WorkspaceToolsUtils.asNonNegativeInt(arguments['offset']) ?? 0;
    final limit = WorkspaceToolsUtils.asPositiveInt(arguments['limit']);

    final workspaceRoot = await _pathResolver.normalizeWorkspaceRootAsync(
      workspacePath,
    );
    final resolvedPath = await _pathResolver.resolveExistingPathAsync(
      workspaceRoot: workspaceRoot,
      inputPath: path,
      authorizedExternalRoot: authorizedExternalRoot,
    );

    if (await FileSystemEntity.isDirectory(resolvedPath)) {
      return _handleDirectory(resolvedPath, workspaceRoot, offset, limit);
    }

    return _handleFile(resolvedPath, workspaceRoot, offset, limit);
  }

  Future<ToolExecutionResult> _handleDirectory(
    String resolvedPath,
    String workspaceRoot,
    int offset,
    int? limit,
  ) async {
    final dir = Directory(resolvedPath);
    final list = <String>[];
    await for (final entity in dir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (const {
        '.git',
        'node_modules',
        '.dart_tool',
        '.fvm',
        'build',
      }.contains(name)) {
        continue;
      }
      if (entity is Directory) {
        list.add('$name/');
      } else if (entity is Link) {
        try {
          final targetType = await FileSystemEntity.type(
            entity.path,
            followLinks: true,
          );
          if (targetType == FileSystemEntityType.directory) {
            list.add('$name/');
          } else {
            list.add(name);
          }
        } catch (_) {
          list.add(name);
        }
      } else {
        list.add(name);
      }
    }
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final start = offset.clamp(0, list.length);
    final maxLimit = (limit ?? WorkspaceFileContentPolicy.maxLines).clamp(
      1,
      WorkspaceFileContentPolicy.maxLines,
    );
    final end = (start + maxLimit).clamp(0, list.length);
    final sliced = list.sublist(start, end);
    final truncated = start + sliced.length < list.length;

    final relativePath = _pathResolver.relativeToWorkspace(
      workspaceRoot: workspaceRoot,
      resolvedPath: resolvedPath,
    );

    final buffer = StringBuffer();
    buffer.writeln('<path>$relativePath</path>');
    buffer.writeln('<type>directory</type>');
    buffer.writeln('<entries>');
    buffer.write(sliced.join('\n'));
    if (truncated) {
      buffer.write(
        '\n(Showing ${sliced.length} of ${list.length} entries. Use \'offset\' parameter to read beyond entry ${offset + sliced.length})',
      );
    } else {
      buffer.write('\n(${list.length} entries)');
    }
    buffer.writeln('\n</entries>');

    return ToolExecutionResult.text(
      WorkspaceToolsUtils.encode({
        'type': 'directory',
        'file': {
          'filePath': relativePath,
          'content': buffer.toString(),
          'numEntries': sliced.length,
          'totalEntries': list.length,
        },
      }),
    );
  }

  Future<ToolExecutionResult> _handleFile(
    String resolvedPath,
    String workspaceRoot,
    int offset,
    int? limit,
  ) async {
    final file = File(resolvedPath);
    final metadata = await file.stat();
    if (metadata.size > WorkspaceFileContentPolicy.maxReadBytes) {
      throw FileSystemException(
        'File is too large to read safely (${metadata.size} bytes).',
        resolvedPath,
      );
    }

    if (await WorkspaceToolsUtils.looksBinary(file)) {
      throw FileSystemException('File appears to be binary.', resolvedPath);
    }

    final rawContent = await file.readAsString();
    final content = ProjectEnvRedactor.isProjectEnvFile(resolvedPath)
        ? ProjectEnvRedactor.redact(rawContent)
        : rawContent;
    final result = content.length > 65536
        ? await Isolate.run(
            () =>
                WorkspaceFileContentPolicy.extractLines(content, offset, limit),
          )
        : WorkspaceFileContentPolicy.extractLines(content, offset, limit);

    return ToolExecutionResult.text(
      WorkspaceToolsUtils.encode({
        'type': 'text',
        'file': {
          'filePath': _pathResolver.relativeToWorkspace(
            workspaceRoot: workspaceRoot,
            resolvedPath: resolvedPath,
          ),
          'content': result.lines.join('\n'),
          'numLines': result.lines.length,
          'startLine': result.startIndex + 1,
          'totalLines': result.totalLines,
          'truncated': result.truncated,
          if (result.truncated) 'nextOffset': result.nextOffset,
        },
      }),
    );
  }
}
