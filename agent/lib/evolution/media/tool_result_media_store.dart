import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../core/models/persisted_tool_media.dart';
import '../../core/models/tool_execution_result.dart';
import '../db/agent_state_database.dart';

/// Agent-owned durable bytes for tool-result conversation media.
///
/// The canonical tool message keeps binary-free [PersistedToolImageMedia]
/// references; these files are the conversation copy that survives history
/// pruning, compaction, restart, and reopen. Nothing here is public: a caller
/// must already have resolved the exact owning session and message reference,
/// and every read is jail-checked and digest-verified against that reference.
///
/// Layout: `<SANAD_STATE_HOME>/tool-media/<session_id>/<media_id>` with private
/// `0700`/`0600` permissions on Unix-like hosts.
///
/// Not `final`: tests inject a subclass that rejects a child copy while the real
/// read path stays authoritative.
class ToolResultMediaStore {
  ToolResultMediaStore({
    AgentStateDatabase? state,
    String? stateHome,
    bool enforcePermissions = true,
  }) : _state = state,
       _root = Directory(
         p.join(stateHome ?? getSanadStateHome(), storageDirectoryName),
       ),
       _enforcePermissions = enforcePermissions;

  static const String storageDirectoryName = 'tool-media';
  static const String _partialDirectoryName = '.partial';

  /// Media identities are published digests; session ids are opaque runtime
  /// identities. Neither may carry a path segment separator.
  static final RegExp _sessionIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
  static final RegExp _mediaIdPattern = RegExp(r'^[a-f0-9]{64}$');

  /// Only generated pictures carry an extension, so the name alone says which
  /// stored files this conversation may read by link.
  static const Map<String, String> _extensions = {
    'image/png': '.png',
    'image/jpeg': '.jpg',
    'image/webp': '.webp',
  };
  static final RegExp _generatedNamePattern = RegExp(
    r'^[a-f0-9]{64}\.(png|jpg|webp)$',
  );

  final AgentStateDatabase? _state;
  final Directory _root;
  final bool _enforcePermissions;
  bool _orphanSweepAttempted = false;

  Directory get _partialRoot =>
      Directory(p.join(_root.path, _partialDirectoryName));

  /// Verifies [bytes] and durably stores them for [sessionId] under the exact
  /// [mediaId] identity the conversation already published.
  ///
  /// Returns the recorded reference, or null when the input is not a valid
  /// supported image, the identity is unusable, or the write failed. A null
  /// result is not an error for the caller: the inline bytes stay in canonical
  /// history until the ordinary prune decision and no reference is invented.
  PersistedToolImageMedia? persistVerifiedSync({
    required String sessionId,
    required String mediaId,
    required List<int> bytes,
    required String mimeType,
    required int width,
    required int height,
    required int blockIndex,
    bool generated = false,
  }) {
    if (!_sessionIdPattern.hasMatch(sessionId) ||
        !_mediaIdPattern.hasMatch(mediaId) ||
        blockIndex < 0 ||
        width <= 0 ||
        height <= 0 ||
        !ToolImageBlock.supportedMimeTypes.contains(mimeType) ||
        bytes.isEmpty ||
        bytes.length > PersistedToolImageMedia.maxStoredBytes) {
      return null;
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (_mimeForBytes(data) != mimeType) return null;
    final digest = sha256.convert(data).toString();
    final media = PersistedToolImageMedia(
      mediaId: mediaId,
      mimeType: mimeType,
      width: width,
      height: height,
      blockIndex: blockIndex,
      sha256: digest,
      sizeBytes: data.length,
    );
    try {
      _sweepOrphanedSessionsOnce();
      final target = generated
          ? File('${p.join(_root.path, sessionId, mediaId)}'
                '${_extensions[mimeType]}')
          : _fileFor(sessionId, mediaId);
      if (target.existsSync()) {
        // Idempotent re-save of the verified bytes for this identity.
        if (_matches(target, media)) return media;
      }
      _ensureDirectory(Directory(p.join(_root.path, sessionId)));
      final partial = File(
        p.join(_partialRoot.path, '${const Uuid().v4()}.part'),
      );
      if (!partial.parent.existsSync()) _ensureDirectory(partial.parent);
      partial.writeAsBytesSync(data, flush: true);
      _secureFile(partial);
      target.parent.createSync(recursive: true);
      if (Platform.isWindows && target.existsSync()) target.deleteSync();
      partial.renameSync(target.path);
      _secureFile(target);
      return _matches(target, media) ? media : null;
    } on Object {
      return null;
    }
  }

  /// Reads the stored bytes for an exact owning session and reference, verifying
  /// size, digest, and image signature before returning anything.
  Future<Uint8List?> readVerified({
    required String sessionId,
    required PersistedToolImageMedia media,
  }) async {
    if (!_sessionIdPattern.hasMatch(sessionId) ||
        !_mediaIdPattern.hasMatch(media.mediaId)) {
      return null;
    }
    final file = _fileFor(sessionId, media.mediaId);
    try {
      if (!file.existsSync()) return null;
      return _verifiedBytes(media, await file.readAsBytes());
    } on Object {
      return null;
    }
  }

  /// Synchronous verified read for callers that must decide inside a database
  /// transaction or inside the prune transform. Same jail, length, digest, and
  /// signature checks as [readVerified].
  Uint8List? readVerifiedSync({
    required String sessionId,
    required PersistedToolImageMedia media,
  }) {
    if (!_sessionIdPattern.hasMatch(sessionId) ||
        !_mediaIdPattern.hasMatch(media.mediaId)) {
      return null;
    }
    final file = _fileFor(sessionId, media.mediaId);
    try {
      if (!file.existsSync()) return null;
      return _verifiedBytes(media, file.readAsBytesSync());
    } on Object {
      return null;
    }
  }

  Uint8List? _verifiedBytes(PersistedToolImageMedia media, Uint8List bytes) {
    if (bytes.length != media.sizeBytes ||
        sha256.convert(bytes).toString() != media.sha256 ||
        _mimeForBytes(bytes) != media.mimeType) {
      return null;
    }
    return bytes;
  }

  /// Copies one referenced image into [targetSessionId] so a forked conversation
  /// owns its own bytes and survives deletion of the source conversation.
  bool copyForForkSync({
    required String sourceSessionId,
    required String targetSessionId,
    required PersistedToolImageMedia media,
  }) {
    if (!_sessionIdPattern.hasMatch(sourceSessionId) ||
        !_sessionIdPattern.hasMatch(targetSessionId) ||
        sourceSessionId == targetSessionId ||
        !_mediaIdPattern.hasMatch(media.mediaId)) {
      return false;
    }
    try {
      final source = _fileFor(sourceSessionId, media.mediaId);
      if (!source.existsSync()) return false;
      final bytes = source.readAsBytesSync();
      if (bytes.length != media.sizeBytes ||
          sha256.convert(bytes).toString() != media.sha256) {
        return false;
      }
      return persistVerifiedSync(
            sessionId: targetSessionId,
            mediaId: media.mediaId,
            bytes: bytes,
            mimeType: media.mimeType,
            width: media.width,
            height: media.height,
            blockIndex: media.blockIndex,
          ) !=
          null;
    } on Object {
      return false;
    }
  }

  /// Gives [targetSessionId] its own copy of every generated picture [text]
  /// links to and returns [text] pointing at those copies, or null when an
  /// intact picture could not be copied. A missing or replaced picture keeps
  /// the source link, which the child is refused.
  String? adoptGeneratedLinksSync({
    required String sourceSessionId,
    required String targetSessionId,
    required String text,
  }) {
    if (!_sessionIdPattern.hasMatch(targetSessionId)) return null;
    var adopted = text;
    try {
      for (final path in generatedPicturePaths(sourceSessionId)) {
        final link = Uri.file(path).toString();
        if (!adopted.contains(link) ||
            FileSystemEntity.typeSync(path, followLinks: false) !=
                FileSystemEntityType.file) {
          continue;
        }
        final directory = Directory(p.join(_root.path, targetSessionId));
        _ensureDirectory(directory);
        final copy = File(path).copySync(
          p.join(directory.path, p.basename(path)),
        );
        _secureFile(copy);
        adopted = adopted.replaceAll(link, Uri.file(copy.path).toString());
      }
      return adopted;
    } on Object {
      return null;
    }
  }

  /// Releases only the bytes this conversation owns. Idempotent.
  void deleteSessionSync(String sessionId) {
    if (!_sessionIdPattern.hasMatch(sessionId)) return;
    try {
      final directory = Directory(p.join(_root.path, sessionId));
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on Object {
      // A refused cleanup leaves owned bytes in place; nothing is exposed.
    }
  }

  /// Removes session directories with no owning session row and interrupted
  /// partial writes. Media that still belongs to a durable message is untouched.
  int cleanupOrphanedSessionsSync() {
    final state = _state;
    if (state == null) return 0;
    var removed = 0;
    try {
      if (_partialRoot.existsSync()) {
        _partialRoot.deleteSync(recursive: true);
      }
      if (!_root.existsSync()) return 0;
      final owned = {
        for (final row in state.db.select('SELECT session_id FROM sessions'))
          row['session_id'] as String,
      };
      for (final entity in _root.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (name == _partialDirectoryName) continue;
        if (!_sessionIdPattern.hasMatch(name) || !owned.contains(name)) {
          entity.deleteSync(recursive: true);
          removed++;
        }
      }
    } on Object {
      return removed;
    }
    return removed;
  }

  void _sweepOrphanedSessionsOnce() {
    if (_orphanSweepAttempted) return;
    _orphanSweepAttempted = true;
    cleanupOrphanedSessionsSync();
  }

  /// Where this conversation's [mediaId] lives: the extension-bearing name of a
  /// generated picture when present, otherwise the bare name.
  String filePath(String sessionId, String mediaId) =>
      _fileFor(sessionId, mediaId).path;

  /// Every generated picture entry of [sessionId], by name. A replaced entry is
  /// listed too, so the read scope can refuse it as unavailable.
  List<String> generatedPicturePaths(String sessionId) {
    if (!_sessionIdPattern.hasMatch(sessionId)) return const [];
    try {
      return [
        for (final entity in Directory(
          p.join(_root.path, sessionId),
        ).listSync(followLinks: false))
          if (_generatedNamePattern.hasMatch(p.basename(entity.path)))
            entity.path,
      ];
    } on FileSystemException {
      return const [];
    }
  }

  File _fileFor(String sessionId, String mediaId) {
    final bare = p.join(_root.path, sessionId, mediaId);
    for (final extension in _extensions.values) {
      final named = '$bare$extension';
      if (FileSystemEntity.typeSync(named, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return File(named);
      }
    }
    return File(bare);
  }

  bool _matches(File file, PersistedToolImageMedia media) {
    try {
      if (file.lengthSync() != media.sizeBytes) return false;
      return sha256.convert(file.readAsBytesSync()).toString() == media.sha256;
    } on Object {
      return false;
    }
  }

  void _ensureDirectory(Directory directory) {
    directory.createSync(recursive: true);
    if (!_enforcePermissions || Platform.isWindows) return;
    final result = Process.runSync('chmod', ['700', directory.path]);
    if (result.exitCode != 0) {
      throw const FileSystemException('Could not secure media directory.');
    }
  }

  void _secureFile(File file) {
    if (!_enforcePermissions || Platform.isWindows) return;
    final result = Process.runSync('chmod', ['600', file.path]);
    if (result.exitCode != 0) {
      throw const FileSystemException('Could not secure media file.');
    }
  }

  /// Magic-byte authority for the three MIME types a tool image block accepts;
  /// a declared MIME that disagrees with the bytes is never stored.
  static String? _mimeForBytes(List<int> bytes) {
    bool starts(List<int> magic) {
      if (bytes.length < magic.length) return false;
      for (var index = 0; index < magic.length; index++) {
        if (bytes[index] != magic[index]) return false;
      }
      return true;
    }

    if (starts([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
      return 'image/png';
    }
    if (starts([0xff, 0xd8, 0xff])) return 'image/jpeg';
    if (bytes.length >= 12 &&
        starts(ascii.encode('RIFF')) &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return 'image/webp';
    }
    return null;
  }
}
