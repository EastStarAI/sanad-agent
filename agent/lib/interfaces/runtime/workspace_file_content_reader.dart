import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/project_env_redactor.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/workspace_tools_utils.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/evolution/models/session_workspace_scope.dart';

/// The authenticated caller of one workspace file read.
///
/// The gateway builds it from the transport identity - the stamped command
/// authority, the device bound to the connection and the session named by the
/// envelope - never from model output or turn metadata.
class WorkspaceFileReadCaller {
  const WorkspaceFileReadCaller({
    required this.authority,
    this.deviceId,
    this.sessionId,
  });

  final CommandAuthority authority;
  final String? deviceId;
  final String? sessionId;
}

/// Why a workspace file read was refused.
///
/// [wireValue] is the stable code a gateway reply carries; the Client maps it
/// to one state. No code carries content or file metadata.
enum WorkspaceFileReadErrorCode {
  callerNotAuthorized('caller_not_authorized'),
  wrongDevice('wrong_device'),
  wrongSession('wrong_session'),
  ambiguousCaller('ambiguous_caller'),
  workspaceUnavailable('workspace_unavailable'),
  invalidPath('invalid_path'),
  outsideWorkspace('outside_workspace'),
  symlinkRefused('symlink_refused'),
  notARegularFile('not_a_regular_file'),
  protectedPath('protected_path'),
  credentialFile('credential_file'),
  notFound('not_found'),
  tooLarge('too_large'),
  staleRevision('stale_revision'),
  fileChanged('file_changed'),
  timeout('timeout');

  const WorkspaceFileReadErrorCode(this.wireValue);

  final String wireValue;
}

/// A typed refusal of a workspace file read.
class WorkspaceFileReadException implements Exception {
  const WorkspaceFileReadException(this.code, [this.message = '']);

  final WorkspaceFileReadErrorCode code;
  final String message;

  @override
  String toString() => message.isEmpty
      ? 'WorkspaceFileReadException(${code.wireValue})'
      : 'WorkspaceFileReadException(${code.wireValue}): $message';
}

/// One read of a workspace file, or its binary state.
class WorkspaceFileContent {
  const WorkspaceFileContent({
    required this.path,
    required this.content,
    required this.size,
    required this.modifiedAt,
    required this.binary,
    required this.redacted,
    required this.truncated,
    required this.nextOffset,
    required this.revision,
    this.clippedLines = 0,
  });

  /// Workspace-relative path, as requested.
  final String path;
  final String content;
  final int size;
  final DateTime modifiedAt;

  /// True when the file is not text: [content] is empty and no secret is
  /// paged.
  final bool binary;

  /// True when a project environment file was redacted.
  final bool redacted;

  /// True when more lines exist after this page.
  final bool truncated;
  final int? nextOffset;

  /// Opaque token of the file state this page was read from.
  final String revision;

  /// Lines shortened to the per-line character cap.
  final int clippedLines;
}

/// The daemon-owned facts one workspace file read is authorized against.
typedef WorkspaceRecordLookup = Map<String, dynamic>? Function(String id);
typedef WorkspaceRootLookup = Future<String?> Function(String id);
typedef SessionWorkspaceLookup = String? Function(String sessionId);
typedef AcceptedDeviceIds = Set<String> Function();

/// The one owner of a Client-addressable workspace file read.
///
/// It authorizes the caller - never the model: the transport authority, the
/// device bound to the caller and the session's registered, trusted workspace
/// are the only inputs. It never consults a model permission mode, raises an
/// approval, mutates session state, or inherits an external-root grant or a
/// full-access mode.
///
/// The path is workspace-relative and opened root-bound: every component is
/// checked without following links, the resolved path must stay inside the
/// canonical workspace root, and it is resolved again immediately before and
/// after the read. Content is bounded by [WorkspaceFileContentPolicy], `.env`
/// values are redacted, and known credential files are refused.
///
/// Remaining risk (no FFI, no package): Dart has no no-follow open
/// (`O_NOFOLLOW`/`openat`) on macOS, Linux or Windows, so a writer that can
/// change the workspace can swap a path between the last check and the read.
/// The before/after root compares and the size/mtime/ctime identity narrow
/// that window but cannot prove it empty; a hard link inside the workspace to
/// content outside it is served because its path is inside; an in-place
/// overwrite that keeps size and timestamps can slip past the growth check.
class WorkspaceFileContentReader {
  WorkspaceFileContentReader({
    required this.getWorkspaceById,
    required this.resolveWorkspacePath,
    required this.sessionWorkspaceId,
    required this.acceptedDeviceIds,
    Iterable<String> Function()? protectedRoots,
    Future<RandomAccessFile> Function(String path)? openFile,
  }) : _protectedRoots =
           protectedRoots ?? (() => <String>[getSanadStateHome()]),
       _openFile = openFile ?? _openPath;

  final WorkspaceRecordLookup getWorkspaceById;
  final WorkspaceRootLookup resolveWorkspacePath;
  final SessionWorkspaceLookup sessionWorkspaceId;
  final AcceptedDeviceIds acceptedDeviceIds;
  final Iterable<String> Function() _protectedRoots;
  final Future<RandomAccessFile> Function(String path) _openFile;

  static Future<RandomAccessFile> _openPath(String path) => File(path).open();

  /// Reads [path] inside the [workspaceId] workspace on behalf of [caller].
  ///
  /// Throws [WorkspaceFileReadException] for every refusal; a binary file is a
  /// result with [WorkspaceFileContent.binary] set and no content.
  Future<WorkspaceFileContent> read({
    required String workspaceId,
    required String path,
    required WorkspaceFileReadCaller caller,
  }) async {
    final workspace = await _authorize(
      workspaceId: workspaceId,
      caller: caller,
    );
    final relativePath = _normalizeRelativePath(path);
    if (_isWorkspaceAgentState(relativePath)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.protectedPath,
      );
    }
    if (WorkspaceFileContentPolicy.isCredentialFile(relativePath)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.credentialFile,
      );
    }

    final opened = await _openBound(
      workspace: workspace,
      relativePath: relativePath,
    );
    try {
      final statBefore = opened.stat;
      if (statBefore.size > WorkspaceFileContentPolicy.maxReadBytes) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.tooLarge,
        );
      }
      final bytes = await opened.handle.read(statBefore.size);
      await _recheckUnchanged(
        path: opened.path,
        resolvedBefore: opened.resolvedPath,
        statBefore: statBefore,
        workspaceRoot: workspace.root,
      );

      final head = bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes;
      if (WorkspaceToolsUtils.looksBinaryBytes(head)) {
        return WorkspaceFileContent(
          path: relativePath,
          content: '',
          size: statBefore.size,
          modifiedAt: statBefore.modified,
          binary: true,
          redacted: false,
          truncated: false,
          nextOffset: null,
          revision: _revision(relativePath, statBefore),
        );
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      if (WorkspaceFileContentPolicy.containsPrivateKey(text)) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.credentialFile,
        );
      }
      final redacted = ProjectEnvRedactor.isProjectEnvFile(relativePath);
      return WorkspaceFileContent(
        path: relativePath,
        content: redacted ? ProjectEnvRedactor.redact(text) : text,
        size: statBefore.size,
        modifiedAt: statBefore.modified,
        binary: false,
        redacted: redacted,
        truncated: false,
        nextOffset: null,
        revision: _revision(relativePath, statBefore),
      );
    } finally {
      await opened.handle.close();
    }
  }

  Future<_AuthorizedWorkspace> _authorize({
    required String workspaceId,
    required WorkspaceFileReadCaller caller,
  }) async {
    if (!caller.authority.isOwner) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.callerNotAuthorized,
        'The authenticated caller is not allowed to use this device.',
      );
    }
    final deviceId = caller.deviceId?.trim() ?? '';
    final accepted = acceptedDeviceIds()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
    if (deviceId.isEmpty || accepted.isEmpty) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.callerNotAuthorized,
        'The caller device is absent.',
      );
    }
    if (!accepted.contains(deviceId)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.wrongDevice,
      );
    }

    final sessionId = caller.sessionId?.trim() ?? '';
    if (sessionId.isEmpty) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.callerNotAuthorized,
        'The caller session is absent.',
      );
    }
    final boundWorkspace = sessionWorkspaceId(sessionId)?.trim() ?? '';
    if (boundWorkspace.isEmpty) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.wrongSession,
      );
    }
    if (isExecRootWorkspaceId(boundWorkspace)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.ambiguousCaller,
        'The session is bound to an execution root, not a registered workspace.',
      );
    }
    final id = workspaceId.trim();
    if (id.isEmpty || boundWorkspace != id) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.wrongSession,
      );
    }
    if (getWorkspaceById(id) == null) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.workspaceUnavailable,
      );
    }
    final root = await resolveWorkspacePath(id);
    if (root == null || root.trim().isEmpty) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.workspaceUnavailable,
      );
    }
    final canonicalRoot = await Directory(root).resolveSymbolicLinks();
    return _AuthorizedWorkspace(root: canonicalRoot);
  }

  String _normalizeRelativePath(String raw) {
    final value = raw.trim();
    if (value.isEmpty || value.contains('\u0000')) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
      );
    }
    if (p.isAbsolute(value)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.outsideWorkspace,
      );
    }
    final segments = p.split(value);
    if (segments.contains('..')) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.outsideWorkspace,
      );
    }
    final normalized = p.normalize(value);
    if (normalized == '.' || normalized == '..' || normalized.startsWith('..')) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
      );
    }
    return normalized;
  }

  bool _isWorkspaceAgentState(String relativePath) =>
      p.split(relativePath).first == '.sanad';

  Future<_OpenedFile> _openBound({
    required _AuthorizedWorkspace workspace,
    required String relativePath,
  }) async {
    final segments = p.split(relativePath);
    var cursor = workspace.root;
    for (var index = 0; index < segments.length; index++) {
      cursor = p.join(cursor, segments[index]);
      final type = await FileSystemEntity.type(cursor, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.symlinkRefused,
        );
      }
      if (type == FileSystemEntityType.notFound) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.notFound,
        );
      }
      final last = index == segments.length - 1;
      final expected = last
          ? FileSystemEntityType.file
          : FileSystemEntityType.directory;
      if (type != expected) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.notARegularFile,
        );
      }
    }

    _refuseProtected(cursor);
    if (!_isWithin(workspace.root, cursor)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.outsideWorkspace,
      );
    }
    final resolvedBefore = await File(cursor).resolveSymbolicLinks();
    if (resolvedBefore != cursor ||
        !_isWithin(workspace.root, resolvedBefore)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.symlinkRefused,
      );
    }
    final statBefore = await File(cursor).stat();
    if (statBefore.type != FileSystemEntityType.file) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.notARegularFile,
      );
    }

    final handle = await _openFile(cursor);
    final resolvedAfterOpen = await File(cursor).resolveSymbolicLinks();
    final statAfterOpen = await File(cursor).stat();
    if (resolvedAfterOpen != resolvedBefore) {
      await handle.close();
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.symlinkRefused,
      );
    }
    if (statAfterOpen.size != statBefore.size ||
        statAfterOpen.modified != statBefore.modified ||
        statAfterOpen.changed != statBefore.changed) {
      await handle.close();
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.fileChanged,
      );
    }
    return _OpenedFile(
      handle: handle,
      path: cursor,
      resolvedPath: resolvedBefore,
      stat: statBefore,
    );
  }

  void _refuseProtected(String path) {
    for (final root in _protectedRoots()) {
      final trimmed = root.trim();
      if (trimmed.isEmpty) continue;
      final canonical = _canonicalRoot(trimmed);
      if (_isWithin(canonical, path)) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.protectedPath,
        );
      }
    }
  }

  Future<void> _recheckUnchanged({
    required String path,
    required String resolvedBefore,
    required FileStat statBefore,
    required String workspaceRoot,
  }) async {
    final resolvedAfter = await File(path).resolveSymbolicLinks();
    if (resolvedAfter != resolvedBefore ||
        !_isWithin(workspaceRoot, resolvedAfter)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.symlinkRefused,
      );
    }
    final statAfter = await File(path).stat();
    if (statAfter.size != statBefore.size ||
        statAfter.modified != statBefore.modified ||
        statAfter.changed != statBefore.changed) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.fileChanged,
      );
    }
  }

  static String _revision(String relativePath, FileStat stat) =>
      '$relativePath|${stat.size}|${stat.modified.millisecondsSinceEpoch}|'
      '${stat.changed.millisecondsSinceEpoch}';

  static String _canonicalRoot(String path) {
    try {
      final directory = Directory(path);
      if (directory.existsSync()) return directory.resolveSymbolicLinksSync();
    } on FileSystemException {
      // Fall through to the lexical form.
    }
    return p.normalize(p.absolute(path));
  }

  static bool _isWithin(String root, String target) =>
      p.equals(root, target) || p.isWithin(root, target);
}

class _AuthorizedWorkspace {
  const _AuthorizedWorkspace({required this.root});

  final String root;
}

class _OpenedFile {
  const _OpenedFile({
    required this.handle,
    required this.path,
    required this.resolvedPath,
    required this.stat,
  });

  final RandomAccessFile handle;
  final String path;
  final String resolvedPath;
  final FileStat stat;
}
