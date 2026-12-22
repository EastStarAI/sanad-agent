import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  ioError('io_error'),
  busy('busy'),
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

/// One bounded page of a workspace file, or its binary state.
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

  /// True when a project environment file was redacted before paging.
  final bool redacted;

  /// True when more lines exist after this page.
  final bool truncated;
  final int? nextOffset;

  /// Opaque token of the file state this page was read from. Send it back to
  /// refuse a page from a different revision.
  final String revision;

  /// Lines shortened to the per-line character cap.
  final int clippedLines;
}

/// Resolves the root of a registered, trusted workspace, or null when the
/// daemon holds no trusted registration for [workspaceId].
///
/// Production backs this with `WorkspacePolicyStore.resolveBinding`
/// (`agent/lib/capabilities/permissions/workspace_policy_store.dart`), which
/// returns null for an unknown or unregistered record and resolves only the
/// registered path. The reader adds no trust flag, and never falls back to a
/// workspace record's path when this returns null.
typedef TrustedWorkspaceRoot = Future<String?> Function(String workspaceId);

typedef SessionWorkspaceLookup = String? Function(String sessionId);
typedef AcceptedDeviceIds = Set<String> Function();

/// The one owner of a Client-addressable workspace file read.
///
/// It authorizes the caller - never the model: the transport authority, the
/// device bound to the caller, the session named by the envelope and the
/// session's registered, trusted workspace are the only inputs. It never
/// consults a model permission mode, raises an approval, mutates session
/// state, or inherits an external-root grant or a full-access mode.
///
/// Protection is static confinement plus one best-effort change check: the
/// path is workspace-relative, every component is checked without following
/// links, special files and protected Agent roots are refused, the canonical
/// path must stay inside the canonical workspace root, and a final path/stat
/// recheck refuses visible changes. Content is bounded by
/// [WorkspaceFileContentPolicy], `.env` values are redacted before paging, and
/// known credential files or private-key markers are refused - a rule for this
/// viewer only, not an assurance that arbitrary text carries no secret.
///
/// There is no operating-system-bound open and no snapshot guarantee: the
/// reader serves the owner on his own Agent, so a program running with the
/// owner's rights can swap a path between the check and the read, and a hard
/// link inside the workspace to outside content is served. Those are written
/// limits, revisited if less-trusted local writers become in scope.
///
/// One admitted job owns one handle from open through close, at most
/// [maxConcurrentReads] jobs run at once, and a job that outlives [deadline]
/// replies with a timeout while its slot stays held until it settles.
class WorkspaceFileContentReader {
  WorkspaceFileContentReader({
    required this.resolveTrustedRoot,
    required this.sessionWorkspaceId,
    required this.acceptedDeviceIds,
    Iterable<String> Function()? protectedRoots,
    Future<RandomAccessFile> Function(String path)? openFile,
    this.maxConcurrentReads = 4,
    this.deadline = const Duration(seconds: 10),
  }) : _protectedRoots =
           protectedRoots ?? (() => <String>[getSanadStateHome()]),
       _openFile = openFile ?? _openPath;

  final TrustedWorkspaceRoot resolveTrustedRoot;
  final SessionWorkspaceLookup sessionWorkspaceId;
  final AcceptedDeviceIds acceptedDeviceIds;
  final Iterable<String> Function() _protectedRoots;
  final Future<RandomAccessFile> Function(String path) _openFile;
  final int maxConcurrentReads;
  final Duration deadline;

  static const _chunkBytes = 64 * 1024;
  static const _sniffBytes = 4096;

  int _activeReads = 0;

  static Future<RandomAccessFile> _openPath(String path) => File(path).open();

  /// Reads one page of [path] inside the [workspaceId] workspace on behalf of
  /// [caller].
  ///
  /// Throws [WorkspaceFileReadException] for every refusal; a binary file is a
  /// result with [WorkspaceFileContent.binary] set and no text.
  Future<WorkspaceFileContent> read({
    required String workspaceId,
    required String path,
    required WorkspaceFileReadCaller caller,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) async {
    if (offset < 0) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
        'offset must not be negative.',
      );
    }
    if (limit != null && limit < 1) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
        'limit must be positive.',
      );
    }
    if (_activeReads >= maxConcurrentReads) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.busy,
        'Too many workspace file reads are in flight.',
      );
    }
    _activeReads++;
    final job = _readJob(
      workspaceId: workspaceId,
      path: path,
      caller: caller,
      offset: offset,
      limit: limit,
      expectedRevision: expectedRevision,
    );
    // The slot is held until the job settles and closes its handle, even when
    // the deadline below already produced the reply.
    unawaited(
      job.then<void>((_) {}, onError: (Object _) {}).whenComplete(_releaseRead),
    );
    return job.timeout(
      deadline,
      onTimeout: () => throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.timeout,
      ),
    );
  }

  void _releaseRead() {
    _activeReads--;
  }

  Future<WorkspaceFileContent> _readJob({
    required String workspaceId,
    required String path,
    required WorkspaceFileReadCaller caller,
    required int offset,
    required int? limit,
    required String? expectedRevision,
  }) async {
    RandomAccessFile? handle;
    try {
      final root = await _authorizedRoot(workspaceId, caller);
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
      final target = await _confine(root, relativePath);

      final statBefore = await File(target).stat();
      if (statBefore.type == FileSystemEntityType.notFound) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.notFound,
        );
      }
      if (statBefore.type != FileSystemEntityType.file) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.notARegularFile,
        );
      }
      if (statBefore.size > WorkspaceFileContentPolicy.maxReadBytes) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.tooLarge,
        );
      }
      final revision = _revision(relativePath, statBefore);
      if (expectedRevision != null && expectedRevision != revision) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.staleRevision,
        );
      }

      handle = await _openFile(target);
      final admitted = statBefore.size;
      if (await handle.length() != admitted) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.fileChanged,
        );
      }
      final bytes = await _readExactly(handle, admitted);
      await _recheck(target, statBefore);
      return _project(
        relativePath: relativePath,
        bytes: bytes,
        stat: statBefore,
        revision: revision,
        offset: offset,
        limit: limit,
      );
    } on WorkspaceFileReadException {
      rethrow;
    } on FileSystemException {
      // A filesystem failure is a typed refusal: its message may name a path
      // and is never forwarded.
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.ioError,
        'The workspace file could not be read.',
      );
    } finally {
      if (handle != null) {
        try {
          await handle.close();
        } on FileSystemException {
          // The job is already typed; a close failure cannot change the reply.
        }
      }
    }
  }

  Future<String> _authorizedRoot(
    String workspaceId,
    WorkspaceFileReadCaller caller,
  ) async {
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

    final registeredRoot = (await resolveTrustedRoot(id))?.trim() ?? '';
    if (registeredRoot.isEmpty) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.workspaceUnavailable,
      );
    }
    try {
      return await Directory(registeredRoot).resolveSymbolicLinks();
    } on FileSystemException {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.workspaceUnavailable,
      );
    }
  }

  String _normalizeRelativePath(String raw) {
    final value = raw.trim();
    if (value.isEmpty || value.contains('\u0000')) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
      );
    }
    if (_hasDrivePrefix(value) ||
        p.posix.isAbsolute(value) ||
        p.windows.isAbsolute(value) ||
        p.windows.rootPrefix(value).isNotEmpty) {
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
    if (normalized == '.' ||
        normalized == '..' ||
        normalized.startsWith('..${p.separator}')) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.invalidPath,
      );
    }
    return normalized;
  }

  bool _isWorkspaceAgentState(String relativePath) =>
      p.split(relativePath).first == '.sanad';

  /// A Windows drive prefix (`C:`) is rooted or drive-relative, never a
  /// workspace-relative name.
  static bool _hasDrivePrefix(String value) =>
      value.length >= 2 &&
      _isAsciiLetter(value.codeUnitAt(0)) &&
      value.codeUnitAt(1) == 0x3A;

  static bool _isAsciiLetter(int unit) =>
      (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

  /// Checks every component of [relativePath] under [root] without following a
  /// link, refuses protected roots and proves containment.
  ///
  /// [root] is already canonical and no component may be a link, so the
  /// returned path is canonical too.
  Future<String> _confine(String root, String relativePath) async {
    var cursor = root;
    final segments = p.split(relativePath);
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
    await _refuseProtected(cursor);
    if (!_isWithin(root, cursor)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.outsideWorkspace,
      );
    }
    return cursor;
  }

  Future<void> _refuseProtected(String path) async {
    for (final root in _protectedRoots()) {
      final trimmed = root.trim();
      if (trimmed.isEmpty) continue;
      if (_isWithin(await _canonicalRoot(trimmed), path)) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.protectedPath,
        );
      }
    }
  }

  /// The one best-effort recheck: visible path and stat changes are refused.
  ///
  /// It is not proof about the open handle - a swap that is reverted inside
  /// the window is invisible, and a hard link never changes the path.
  Future<void> _recheck(String target, FileStat statBefore) async {
    if (await File(target).resolveSymbolicLinks() != target) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.symlinkRefused,
      );
    }
    final statAfter = await File(target).stat();
    if (statAfter.type != FileSystemEntityType.file) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.notARegularFile,
      );
    }
    if (statAfter.size != statBefore.size ||
        statAfter.modified != statBefore.modified ||
        statAfter.changed != statBefore.changed) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.fileChanged,
      );
    }
  }

  /// Reads exactly [admitted] bytes from [handle].
  ///
  /// The request never exceeds the admitted size, so a growing file cannot make
  /// this read past the cap; a short read means the file shrank.
  Future<Uint8List> _readExactly(RandomAccessFile handle, int admitted) async {
    final builder = BytesBuilder(copy: false);
    while (builder.length < admitted) {
      final remaining = admitted - builder.length;
      final chunk = await handle.read(
        remaining < _chunkBytes ? remaining : _chunkBytes,
      );
      if (chunk.isEmpty) {
        throw const WorkspaceFileReadException(
          WorkspaceFileReadErrorCode.fileChanged,
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  WorkspaceFileContent _project({
    required String relativePath,
    required Uint8List bytes,
    required FileStat stat,
    required String revision,
    required int offset,
    required int? limit,
  }) {
    final text = _admittedText(bytes);
    if (text == null) {
      return WorkspaceFileContent(
        path: relativePath,
        content: '',
        size: stat.size,
        modifiedAt: stat.modified,
        binary: true,
        redacted: false,
        truncated: false,
        nextOffset: null,
        revision: revision,
      );
    }
    if (WorkspaceFileContentPolicy.containsPrivateKey(text)) {
      throw const WorkspaceFileReadException(
        WorkspaceFileReadErrorCode.credentialFile,
      );
    }
    final redacted = ProjectEnvRedactor.isProjectEnvFile(relativePath);
    final content = redacted ? ProjectEnvRedactor.redact(text) : text;
    final page = WorkspaceFileContentPolicy.extractPage(content, offset, limit);
    return WorkspaceFileContent(
      path: relativePath,
      content: page.lines.join('\n'),
      size: stat.size,
      modifiedAt: stat.modified,
      binary: false,
      redacted: redacted,
      truncated: page.truncated,
      nextOffset: page.truncated ? page.nextOffset : null,
      revision: revision,
      clippedLines: page.clippedLines,
    );
  }

  /// Strict UTF-8 text, or null when the bytes are binary.
  ///
  /// A NUL anywhere is decisive, the control-character share is judged on the
  /// leading sample, and malformed UTF-8 is binary rather than replacement
  /// text.
  static String? _admittedText(Uint8List bytes) {
    for (final byte in bytes) {
      if (byte == 0) return null;
    }
    final head = bytes.length > _sniffBytes
        ? Uint8List.sublistView(bytes, 0, _sniffBytes)
        : bytes;
    if (WorkspaceToolsUtils.looksBinaryBytes(head)) return null;
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }

  static String _revision(String relativePath, FileStat stat) =>
      '$relativePath|${stat.size}|${stat.modified.millisecondsSinceEpoch}|'
      '${stat.changed.millisecondsSinceEpoch}';

  static Future<String> _canonicalRoot(String path) async {
    try {
      return await Directory(path).resolveSymbolicLinks();
    } on FileSystemException {
      return p.normalize(p.absolute(path));
    }
  }

  static bool _isWithin(String root, String target) =>
      p.equals(root, target) || p.isWithin(root, target);
}
