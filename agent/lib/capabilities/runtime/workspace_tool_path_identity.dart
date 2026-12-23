import 'dart:convert';

import 'workspace_path_resolver.dart';

/// The workspace-relative identity of a file tool's `path` argument.
///
/// The Agent is the only side that knows the file system, so it resolves the
/// tool's path against the workspace's canonical root once and stamps the
/// result on the tool row. The Client never guesses from path text; an older
/// Agent that sends no field keeps the Client's previous behaviour.
abstract final class WorkspaceToolPathIdentity {
  /// Result-metadata keys that bind a resolved identity to its workspace.
  static const String workspaceIdKey = 'workspace_id';
  static const String workspaceRelativePathKey = 'workspace_relative_path';

  /// Tools whose row offers the path and can open it in the file viewer.
  static const Set<String> filePathTools = <String>{
    'file_read',
    'file_write',
    'file_edit',
  };

  /// Decodes a live tool input JSON string, or null when it is not a map.
  static Map<String, dynamic>? decodeArguments(String? input) {
    if (input == null) return null;
    try {
      final decoded = jsonDecode(input);
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } on FormatException {
      return null;
    }
  }

  /// The workspace-relative path for [toolName]'s [arguments], or null when the
  /// tool is not a file tool, the path is absent, or it is outside the
  /// workspace.
  ///
  /// Canonicalization belongs to [WorkspacePathResolver]; this owner only
  /// decides which tool arguments carry a file path.
  static String? resolve({
    required String? workspaceRoot,
    required String toolName,
    required Map<String, dynamic> arguments,
  }) {
    if (!filePathTools.contains(toolName)) return null;
    final root = workspaceRoot?.trim();
    if (root == null || root.isEmpty) return null;
    final path = arguments['path']?.toString().trim();
    if (path == null || path.isEmpty) return null;
    return const WorkspacePathResolver().workspaceRelativeToolPath(
      workspaceRoot: root,
      inputPath: path,
    );
  }

  /// The durable provenance of [toolName]'s path, bound to the workspace that
  /// was active when the tool ran.
  ///
  /// Empty when the tool is not a file tool, the workspace id is unknown, or
  /// the path has no workspace identity. History replays this map instead of
  /// consulting today's links, and rows without it keep the legacy path.
  static Map<String, String> provenance({
    required String? workspaceId,
    required String? workspaceRoot,
    required String toolName,
    required Map<String, dynamic> arguments,
  }) {
    final id = workspaceId?.trim();
    if (id == null || id.isEmpty) return const {};
    final relativePath = resolve(
      workspaceRoot: workspaceRoot,
      toolName: toolName,
      arguments: arguments,
    );
    if (relativePath == null) return const {};
    return {workspaceIdKey: id, workspaceRelativePathKey: relativePath};
  }

  /// The identity stored with a tool result, or null when its provenance is
  /// missing or belongs to another workspace.
  static String? replay({
    required Map<String, dynamic>? toolResultMetadata,
    required Map<String, dynamic>? sessionMetadata,
  }) {
    final storedPath = toolResultMetadata?[workspaceRelativePathKey]
        ?.toString()
        .trim();
    final storedWorkspaceId = toolResultMetadata?[workspaceIdKey]
        ?.toString()
        .trim();
    final currentWorkspaceId = sessionMetadata?[workspaceIdKey]
        ?.toString()
        .trim();
    if (storedPath == null || storedPath.isEmpty) return null;
    if (storedWorkspaceId == null || storedWorkspaceId.isEmpty) return null;
    if (currentWorkspaceId == null || currentWorkspaceId != storedWorkspaceId) {
      return null;
    }
    return storedPath;
  }
}
