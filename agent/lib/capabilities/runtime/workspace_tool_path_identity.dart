import 'dart:convert';

import 'workspace_path_resolver.dart';

/// The workspace-relative identity of a file tool's `path` argument.
///
/// The Agent is the only side that knows the file system, so it resolves the
/// tool's path against the workspace's canonical root once and stamps the
/// result on the tool row. The Client never guesses from path text; an older
/// Agent that sends no field keeps the Client's previous behaviour.
abstract final class WorkspaceToolPathIdentity {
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
}
