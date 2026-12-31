import 'dart:io';

import 'package:path/path.dart' as p;

import '../workspace_path_resolver.dart';

/// The canonical paths of the admitted attachment files. A stale grant that
/// no longer resolves authorizes nothing. This is the one exact-file,
/// session-scoped authority shared by the read tools: it never opens a
/// folder or a neighbour, and a symlink resolves to its target before the
/// comparison, so a link on disk cannot smuggle another file in.
Set<String> canonicalAdmittedAttachmentPaths(
  WorkspacePathResolver resolver,
  List<String> paths,
) {
  final canonical = <String>{};
  for (final path in paths) {
    if (path.trim().isEmpty || !p.isAbsolute(path)) {
      continue;
    }
    try {
      canonical.add(
        resolver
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

/// The canonical path [plainPath] resolves to when it names exactly one
/// admitted attachment file, or null otherwise. [resolutionRoot] only
/// classifies a relative input; callers without a workspace must require an
/// absolute path before calling, as `view_image` does.
Future<String?> exactAdmittedAttachmentPath(
  WorkspacePathResolver resolver, {
  required String resolutionRoot,
  required String plainPath,
  required List<String> admittedAttachmentPaths,
}) async {
  if (admittedAttachmentPaths.isEmpty) return null;
  final String resolved;
  try {
    resolved = (await resolver.classifyExistingPathAsync(
      workspaceRoot: resolutionRoot,
      inputPath: plainPath,
    )).resolvedPath;
  } on FileSystemException {
    return null;
  }
  return canonicalAdmittedAttachmentPaths(
        resolver,
        admittedAttachmentPaths,
      ).contains(resolved)
      ? resolved
      : null;
}
