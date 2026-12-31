import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../evolution/attachments/attachment_store.dart';
import '../workspace_path_resolver.dart';

/// The one refusal for an admitted entry that is no longer the regular
/// payload file it was admitted as.
const String attachmentNotAvailableMessage = 'Attachment is not available.';

/// Whether [path] is, at this moment and without following links, a regular
/// file at its own path inside the attachment store. A link or a folder
/// standing where the payload was, a path outside the store, and a missing
/// entry are all unavailable. No identity beyond the entry itself is
/// checked, and no race beyond this check is claimed.
bool isAvailableAdmittedEntry(String path) {
  final normalized = p.normalize(path.trim());
  if (!p.isAbsolute(normalized)) return false;
  if (!p.split(normalized).contains(AttachmentStore.storageDirectoryName)) {
    return false;
  }
  return FileSystemEntity.typeSync(normalized, followLinks: false) ==
      FileSystemEntityType.file;
}

/// Matches a canonical resolved path against the admitted entries.
///
/// Returns the canonical path only when the matching entry is available as
/// a regular store file right now; [matched] still reports that the path
/// named an admitted entry whose replacement (a link, a folder, a file
/// moved out of the store) must be refused as unavailable instead of
/// falling back to workspace authority. This is the one exact-file,
/// session-scoped authority shared by read, search, and image: one admitted
/// file never opens its folder or a neighbour.
({bool matched, String? availablePath}) matchAdmittedAttachment(
  WorkspacePathResolver resolver,
  String canonicalResolvedPath,
  List<String> admittedAttachmentPaths,
) {
  for (final path in admittedAttachmentPaths) {
    if (path.trim().isEmpty || !p.isAbsolute(path)) {
      continue;
    }
    final String canonical;
    try {
      canonical = resolver
          .classifyExistingPath(
            workspaceRoot: p.dirname(path),
            inputPath: path,
          )
          .resolvedPath;
    } on FileSystemException {
      // A stale grant names nothing.
      continue;
    }
    if (p.equals(canonical, canonicalResolvedPath)) {
      return (
        matched: true,
        availablePath: isAvailableAdmittedEntry(path)
            ? canonicalResolvedPath
            : null,
      );
    }
  }
  return (matched: false, availablePath: null);
}

/// The canonical path [plainPath] resolves to when it names exactly one
/// available admitted attachment file, or null otherwise. [resolutionRoot]
/// only classifies a relative input; callers without a workspace must
/// require an absolute path before calling, as `view_image` does.
Future<String?> exactAdmittedAttachmentPath(
  WorkspacePathResolver resolver, {
  required String resolutionRoot,
  required String plainPath,
  required List<String> admittedAttachmentPaths,
}) async {
  if (admittedAttachmentPaths.isEmpty) return null;
  final String resolved;
  try {
    resolved =
        (await resolver.classifyExistingPathAsync(
          workspaceRoot: resolutionRoot,
          inputPath: plainPath,
        )).resolvedPath;
  } on FileSystemException {
    return null;
  }
  return matchAdmittedAttachment(
    resolver,
    resolved,
    admittedAttachmentPaths,
  ).availablePath;
}

/// Whether [plainPath] names an admitted entry at all, available or
/// replaced, so the caller can refuse it as unavailable above.
Future<bool> namesAdmittedAttachment(
  WorkspacePathResolver resolver, {
  required String resolutionRoot,
  required String plainPath,
  required List<String> admittedAttachmentPaths,
}) async {
  if (admittedAttachmentPaths.isEmpty) return false;
  final String resolved;
  try {
    resolved =
        (await resolver.classifyExistingPathAsync(
          workspaceRoot: resolutionRoot,
          inputPath: plainPath,
        )).resolvedPath;
  } on FileSystemException {
    return false;
  }
  return matchAdmittedAttachment(
    resolver,
    resolved,
    admittedAttachmentPaths,
  ).matched;
}
