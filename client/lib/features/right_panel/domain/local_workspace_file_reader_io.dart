import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/same_machine_agent.dart';
import 'package:sanad_client/features/right_panel/domain/local_workspace_file_policy.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_sensitivity.dart';
import 'package:sanad_client/utils/app_platform.dart';

const int _chunkBytes = 64 * 1024;

/// Native (`dart:io`) branch of [readLocalWorkspaceFile].
///
/// Every refusal and failure returns null so the one source falls back to the
/// Agent reply without surfacing an error; only a proven same-file read
/// returns content, a binary state, an image or a size refusal.
Future<WorkspaceFileContent?> readLocalWorkspaceFile({
  required DeviceConfig? device,
  required String? workspaceRootPath,
  required String relativePath,
  int offset = 0,
  int? limit,
  String? expectedRevision,
}) async {
  if (!AppPlatform.isDesktop || AppPlatform.isWeb || AppPlatform.isMobile) return null;
  if (!isSameMachineAgent(device)) return null;
  if (offset < 0 || (limit != null && limit < 1)) return null;
  final rootInput = workspaceRootPath?.trim() ?? '';
  if (rootInput.isEmpty) return null;
  try {
    if (FileSystemEntity.typeSync(rootInput) != FileSystemEntityType.directory) return null;
    final root = Directory(rootInput).resolveSymbolicLinksSync();
    final segments = _relativeSegments(relativePath);
    if (segments == null) return null;
    final normalizedRelative = segments.join('/');
    if (isSensitiveWorkspacePath(normalizedRelative)) return null;
    final target = _confinedTarget(root, segments);
    if (target == null) return null;
    if (_isProtectedPath(root, target)) return null;

    final file = File(target);
    final statBefore = await file.stat();
    if (statBefore.type != FileSystemEntityType.file) return null;
    final size = statBefore.size;
    final image = isLocalImagePath(normalizedRelative);
    final ceiling = image ? kLocalImagePreviewCeilingBytes : kLocalTextReadCeilingBytes;
    if (size > ceiling) {
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.tooLarge,
        path: normalizedRelative,
        size: size,
        modifiedAt: statBefore.modified,
      );
    }
    final revision = localFileRevision(
      normalizedRelative,
      size: size,
      modified: statBefore.modified,
      changed: statBefore.changed,
    );
    if (expectedRevision != null && expectedRevision != revision) return null;

    final bytes = await _admittedBytes(file, statBefore, target);
    if (bytes == null) return null;
    final text = admittedLocalText(bytes);
    if (text != null && containsPrivateKeyMarker(text)) return null;
    if (image) {
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.image,
        path: normalizedRelative,
        size: size,
        modifiedAt: statBefore.modified,
        revision: revision,
        imageBytes: bytes,
      );
    }
    if (text == null) {
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.binary,
        path: normalizedRelative,
        size: size,
        modifiedAt: statBefore.modified,
        revision: revision,
      );
    }
    final page = extractLocalPage(text, offset, limit);
    return WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: normalizedRelative,
      content: page.lines.join('\n'),
      size: size,
      modifiedAt: statBefore.modified,
      truncated: page.truncated,
      nextOffset: page.truncated ? page.nextOffset : null,
      revision: revision,
    );
  } on FileSystemException {
    return null;
  } catch (_) {
    return null;
  }
}

/// Splits a workspace-relative name into safe segments, or null when the name
/// is rooted, drive-relative, contains NUL, escapes with `..` or is empty.
List<String>? _relativeSegments(String raw) {
  final value = raw.trim();
  if (value.isEmpty || value.contains('\u0000')) return null;
  if (value.startsWith('/') || value.startsWith('\\')) return null;
  if (_hasDrivePrefix(value)) return null;
  final segments = <String>[];
  for (final part in value.split(RegExp(r'[\\/]+'))) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') return null;
    segments.add(part);
  }
  if (segments.isEmpty) return null;
  return segments;
}

bool _hasDrivePrefix(String value) {
  if (value.length < 2) return false;
  final unit = value.codeUnitAt(0);
  final letter = (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);
  return letter && value.codeUnitAt(1) == 0x3A;
}

/// Walks every segment below the canonical [root] without following a link
/// and returns the canonical target only when it is the same regular file
/// inside [root].
String? _confinedTarget(String root, List<String> segments) {
  var cursor = root;
  for (var index = 0; index < segments.length; index++) {
    cursor = p.join(cursor, segments[index]);
    final FileSystemEntityType type;
    try {
      type = FileSystemEntity.typeSync(cursor, followLinks: false);
    } on FileSystemException {
      return null;
    }
    if (type == FileSystemEntityType.link || type == FileSystemEntityType.notFound) return null;
    final last = index == segments.length - 1;
    if (last) {
      if (type != FileSystemEntityType.file) return null;
    } else if (type != FileSystemEntityType.directory) {
      return null;
    }
  }
  final String resolved;
  try {
    resolved = File(cursor).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
  if (resolved.toLowerCase() != cursor.toLowerCase()) return null;
  if (!_withinRoot(root, resolved)) return null;
  return resolved;
}

/// Containment by resolved real paths, folded so a case-insensitive volume
/// never rejects or accepts by case alone.
bool _withinRoot(String root, String target) {
  final foldedRoot = root.toLowerCase();
  final foldedTarget = target.toLowerCase();
  final relation = p.relative(foldedTarget, from: foldedRoot);
  if (relation.isEmpty || relation == '.') return false;
  if (p.isAbsolute(relation)) return false;
  if (relation == '..') return false;
  if (relation.startsWith('..${p.separator}') || relation.startsWith('../') || relation.startsWith('..\\')) {
    return false;
  }
  return true;
}

/// The Agent refuses the workspace `.sanad` folder and the Sanad state home;
/// a direct read keeps that refusal so those files stay on the Agent path.
bool _isProtectedPath(String root, String target) {
  final folded = target.toLowerCase();
  if (_containsFolded(p.join(root, '.sanad'), folded)) return true;
  for (final candidate in _localSanadHomes()) {
    if (_containsFolded(candidate, folded)) return true;
  }
  return false;
}

bool _containsFolded(String root, String foldedTarget) {
  final foldedRoot = root.toLowerCase();
  if (foldedTarget == foldedRoot) return true;
  return foldedTarget.startsWith('$foldedRoot${p.separator}') || foldedTarget.startsWith('$foldedRoot/');
}

Iterable<String> _localSanadHomes() sync* {
  final environment = Platform.environment;
  String? nonEmpty(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  final stateHome = nonEmpty(environment['SANAD_STATE_HOME']);
  if (stateHome != null) yield _canonicalOrAbsolute(stateHome);
  final home = nonEmpty(environment['SANAD_HOME']);
  if (home != null) yield _canonicalOrAbsolute(home);
  final userHome =
      nonEmpty(Platform.isWindows ? environment['USERPROFILE'] : environment['HOME']) ??
      nonEmpty(environment['USERPROFILE']) ??
      nonEmpty(environment['HOME']);
  if (userHome != null) yield _canonicalOrAbsolute(p.join(userHome, '.sanad'));
}

String _canonicalOrAbsolute(String path) {
  try {
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) {
      return Directory(path).resolveSymbolicLinksSync();
    }
  } catch (_) {
    // Fall through to the absolute form.
  }
  return p.absolute(path);
}

/// Opens [file], admits exactly its statted size, reads it and proves the path
/// and stat are unchanged before returning the bytes, so the check and the
/// read concern the same file.
Future<Uint8List?> _admittedBytes(File file, FileStat statBefore, String target) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    if (await handle.length() != statBefore.size) return null;
    final builder = BytesBuilder(copy: false);
    while (builder.length < statBefore.size) {
      final remaining = statBefore.size - builder.length;
      final chunk = await handle.read(remaining < _chunkBytes ? remaining : _chunkBytes);
      if (chunk.isEmpty) return null;
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    final resolvedAfter = await file.resolveSymbolicLinks();
    if (resolvedAfter.toLowerCase() != target.toLowerCase()) return null;
    final statAfter = await file.stat();
    if (statAfter.type != FileSystemEntityType.file ||
        statAfter.size != statBefore.size ||
        statAfter.modified != statBefore.modified ||
        statAfter.changed != statBefore.changed) {
      return null;
    }
    return bytes;
  } on FileSystemException {
    return null;
  } finally {
    if (handle != null) {
      try {
        await handle.close();
      } on FileSystemException {
        // The outcome is already decided; a close failure cannot change it.
      }
    }
  }
}
