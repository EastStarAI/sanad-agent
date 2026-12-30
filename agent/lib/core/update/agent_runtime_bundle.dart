/// Packaging-side install of the `agent-runtime` bundle for a released Agent.
///
/// The bundle is the release contract's `agent-runtime` archive: a gzip tar whose
/// members are exactly `native/<platform>-<architecture>/<library>` for the same
/// release, platform, and architecture as the Agent executable. The tag is
/// derived from the selected artifact's own metadata, so no second OS/ABI
/// catalog exists here.
library;

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sanad_release_contract/release_contract.dart';

/// Outcome of refreshing the packaged runtime.
enum AgentRuntimeBundleStatus {
  /// The release declares no runtime for this target: the Agent keeps whatever
  /// runtime is already on disk.
  notPublished,
  installed,

  /// Windows: the new runtime is verified and staged, and the restart-time
  /// replacement moves it while no library is loaded.
  stagedForRestart,
  downloadFailed,
  checksumFailed,
  trustFailed,
  layoutRejected,
  extractFailed,
  replaceFailed;

  /// True when this status is a dictation-only problem the readiness surface has
  /// to report, never an install or update failure.
  bool get isFailure => switch (this) {
    notPublished || installed || stagedForRestart => false,
    downloadFailed ||
    checksumFailed ||
    trustFailed ||
    layoutRejected ||
    extractFailed ||
    replaceFailed => true,
  };

  /// The machine-readable cause recorded beside the runtime, or null when this
  /// status is not a failure.
  String? get failureCause => switch (this) {
    downloadFailed => NativeRuntimeInstall.downloadFailed,
    checksumFailed => NativeRuntimeInstall.checksumFailed,
    trustFailed => NativeRuntimeInstall.trustFailed,
    layoutRejected => NativeRuntimeInstall.layoutRejected,
    extractFailed => NativeRuntimeInstall.extractFailed,
    replaceFailed => NativeRuntimeInstall.replaceFailed,
    notPublished || installed || stagedForRestart => null,
  };
}

class AgentRuntimeBundleResult {
  const AgentRuntimeBundleResult(this.status, {this.message, this.stagedPath});

  final AgentRuntimeBundleStatus status;
  final String? message;

  /// Absolute directory the replacement will move, for the restart path.
  final String? stagedPath;
}

class AgentRuntimeBundle {
  AgentRuntimeBundle({
    http.Client? client,
    Uri? artifactMirrorUri,
    PlatformArtifactVerifier? platformVerifier,
    PlatformArtifactDetailedVerifier? detailedPlatformVerifier,
    String? operatingSystem,
    String? architecture,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
        processRunner,
    Future<void> Function(Directory from, Directory to)? directoryRenamer,
  }) : _client = client ?? http.Client(),
       _artifactMirrorUri = artifactMirrorUri,
       _platformVerifier = platformVerifier,
       _detailedPlatformVerifier = detailedPlatformVerifier,
       _processRunner = processRunner,
       _directoryRenamer = directoryRenamer ?? _defaultDirectoryRename,
       operatingSystem = operatingSystem ?? Platform.operatingSystem,
       architecture = architecture ?? _detectArchitecture();

  final http.Client _client;
  final Uri? _artifactMirrorUri;
  final PlatformArtifactVerifier? _platformVerifier;
  final PlatformArtifactDetailedVerifier? _detailedPlatformVerifier;
  final Future<ProcessResult> Function(String executable, List<String> arguments)?
      _processRunner;
  final Future<void> Function(Directory from, Directory to) _directoryRenamer;
  final String operatingSystem;
  final String architecture;

  static const int maxMembers = 512;

  /// Upper bound on the staged-runtime verification record read at start.
  static const int maxStagedVerificationBytes = 256 * 1024;

  static final RegExp _sha256Digest = RegExp(r'^[0-9a-f]{64}$');

  /// Normalizes a path reported by the host filesystem to the archive's POSIX
  /// member form.
  ///
  /// On Windows `Directory.list` joins child names with `\`, while archive
  /// member names always use `/`. [_memberRejection] refuses any member that
  /// contains `\`, so this only translates host separators and cannot admit a
  /// traversal path.
  static String normalizeExtractedRelativePath(String relative) =>
      relative.replaceAll('\\', '/');

  /// Refreshes the runtime beside [executablePath] from [manifest].
  ///
  /// Verification (size, SHA-256, declared platform trust) happens before any
  /// byte is extracted. On POSIX the directory is swapped with a `.rollback`
  /// sibling; on Windows the verified directory is left staged because a loaded
  /// DLL cannot be replaced in-process, and the restart script moves it.
  ///
  /// A failure is reported, never thrown into the caller's install or update:
  /// the outcome is written beside the runtime so dictation readiness can name
  /// it, and any successful install clears that record.
  Future<AgentRuntimeBundleResult> refresh({
    required ReleaseManifest manifest,
    required String executablePath,
  }) async {
    final platform = operatingSystem == 'macos' ? 'macos' : operatingSystem;
    final nativeRoot = Directory('${File(executablePath).parent.path}/native');
    final result = await _refresh(
      manifest: manifest,
      platform: platform,
      nativeRoot: nativeRoot,
    );
    await _recordOutcome(nativeRoot, result);
    return result;
  }

  /// Keeps the readiness reason truthful for the *next* daemon read.
  static Future<void> _recordOutcome(
    Directory nativeRoot,
    AgentRuntimeBundleResult result,
  ) async {
    final cause = result.status.failureCause;
    if (cause != null) {
      await NativeRuntimeInstall.record(nativeRoot, cause, detail: result.message);
      return;
    }
    if (result.status == AgentRuntimeBundleStatus.stagedForRestart) {
      // The staged directory is not live yet: only the restart-time replacement
      // script commits it and clears the failure record with it.
      return;
    }
    await NativeRuntimeInstall.clear(nativeRoot);
  }

  Future<AgentRuntimeBundleResult> _refresh({
    required ReleaseManifest manifest,
    required String platform,
    required Directory nativeRoot,
  }) async {
    final artifact = manifest.findArtifact(
      component: 'agent-runtime',
      platform: platform,
      architecture: architecture,
      format: 'tar.gz',
      publicOnly: true,
    );
    if (artifact == null) {
      return const AgentRuntimeBundleResult(AgentRuntimeBundleStatus.notPublished);
    }

    final tag = '${artifact.platform}-${artifact.architecture}';
    final stagedArchive = File('${nativeRoot.path}/.$tag.${manifest.version}.tar.gz');
    final stagedDir = Directory('${nativeRoot.path}/.$tag.staged');
    try {
      await nativeRoot.create(recursive: true);
      if (stagedArchive.existsSync()) await stagedArchive.delete();
      if (stagedDir.existsSync()) await stagedDir.delete(recursive: true);

      final downloadUri =
          _artifactMirrorUri?.resolve(artifact.filename) ?? artifact.url;
      final response = await _client.send(http.Request('GET', downloadUri));
      if (response.statusCode != HttpStatus.ok) {
        return AgentRuntimeBundleResult(
          AgentRuntimeBundleStatus.downloadFailed,
          message: 'Runtime download failed with HTTP ${response.statusCode}.',
        );
      }
      final sink = stagedArchive.openWrite();
      var received = 0;
      await for (final chunk in response.stream) {
        received += chunk.length;
        sink.add(chunk);
      }
      await sink.close();
      if (received != artifact.size ||
          await sha256OfFile(stagedArchive) != artifact.sha256) {
        return const AgentRuntimeBundleResult(
          AgentRuntimeBundleStatus.checksumFailed,
          message: 'Downloaded runtime failed size or SHA-256 verification.',
        );
      }
      final trust = await verifyReleaseArtifactTrustDetailed(
        stagedArchive,
        artifact: artifact,
        detailedVerifier: _detailedPlatformVerifier,
        platformVerifier: _platformVerifier,
      );
      if (!trust.isTrusted) {
        return AgentRuntimeBundleResult(
          AgentRuntimeBundleStatus.trustFailed,
          message:
              'Downloaded runtime failed the declared platform trust policy '
              '(${trust.summary}).',
        );
      }

      final rejection = await _extract(stagedArchive, stagedDir, tag);
      if (rejection != null) {
        return AgentRuntimeBundleResult(
          rejection.$1,
          message: rejection.$2,
        );
      }

      final extracted = Directory('${stagedDir.path}/native/$tag');
      if (operatingSystem == 'windows') {
        // A loaded DLL cannot be replaced or deleted while this process runs, so
        // the swap is the restart script's job, not a destructive directory
        // overwrite here. The published staging name is `<tag>.staged` beside the
        // live directory, which is what the replacement script moves.
        final published = Directory('${nativeRoot.path}/$tag.staged');
        if (published.existsSync()) await published.delete(recursive: true);
        await _deleteStagedVerification(nativeRoot, tag);
        await extracted.rename(published.path);
        try {
          await _writeStagedVerification(
            nativeRoot,
            tag,
            manifest.version.toString(),
            published,
            artifact.sha256,
          );
        } on Object {
          // A staged tree without a proof record is never swapped at start; the
          // restart-time replacement script still owns this staging.
        }
        return AgentRuntimeBundleResult(
          AgentRuntimeBundleStatus.stagedForRestart,
          stagedPath: published.path,
          message: 'Verified runtime staged for replacement during restart.',
        );
      }

      final target = Directory('${nativeRoot.path}/$tag');
      final rollback = Directory('${nativeRoot.path}/$tag.rollback');
      final error = await _swapDirectories(
        staged: extracted,
        target: target,
        rollback: rollback,
        rename: _defaultDirectoryRename,
      );
      if (error != null) {
        return AgentRuntimeBundleResult(
          AgentRuntimeBundleStatus.replaceFailed,
          message: 'Could not install the verified runtime: $error',
        );
      }
      return const AgentRuntimeBundleResult(AgentRuntimeBundleStatus.installed);
    } on Object catch (error) {
      return AgentRuntimeBundleResult(
        AgentRuntimeBundleStatus.downloadFailed,
        message: 'Runtime refresh failed: $error',
      );
    } finally {
      if (stagedArchive.existsSync()) await stagedArchive.delete();
      if (stagedDir.existsSync()) await stagedDir.delete(recursive: true);
    }
  }

  String get _runtimeTag =>
      '${operatingSystem == 'macos' ? 'macos' : operatingSystem}-$architecture';

  /// Swaps the verified staged Windows runtime into place at once.
  ///
  /// The dictation retry path calls this after [refresh] staged a verified
  /// directory. On any failure the previous runtime is restored, the staged
  /// directory stays for the next start, and the recorded cause is this
  /// attempt's replacement failure instead of a stale prior cause.
  Future<AgentRuntimeBundleResult> applyStagedRuntime({
    required String executablePath,
  }) {
    if (operatingSystem != 'windows') {
      return Future<AgentRuntimeBundleResult>.value(
        const AgentRuntimeBundleResult(AgentRuntimeBundleStatus.notPublished),
      );
    }
    return _applyStagedRuntimeAt(
      nativeRoot: Directory('${File(executablePath).parent.path}/native'),
      tag: _runtimeTag,
      rename: _directoryRenamer,
    );
  }

  /// Swaps a proven staged Windows runtime left with a failure marker at start.
  ///
  /// Runs before any native library is loaded. The staged directory is swapped
  /// only when the verification record written during a verified archive
  /// extraction still matches its exact layout and bytes; otherwise it is left
  /// untouched for the retry or restart path.
  static Future<bool> recoverStagedRuntime({
    required String executablePath,
    required String version,
    String? operatingSystem,
    String? architecture,
  }) async {
    final platform = operatingSystem ?? Platform.operatingSystem;
    if (platform != 'windows') return false;
    final nativeRoot = Directory('${File(executablePath).parent.path}/native');
    final tag = '$platform-${architecture ?? _detectArchitecture()}';
    final restored = await _restoreRollbackIfMissing(nativeRoot, tag);
    if (NativeRuntimeInstall.read(nativeRoot) == null) return restored;
    final stagedVersion = await _provenStagedVersion(nativeRoot, tag);
    if (stagedVersion == null) return restored;
    if (stagedVersion != version) {
      await _deleteStaleStagedRuntime(nativeRoot, tag);
      return restored;
    }
    final result = await _applyStagedRuntimeAt(
      nativeRoot: nativeRoot,
      tag: tag,
      rename: _defaultDirectoryRename,
    );
    return result.status == AgentRuntimeBundleStatus.installed || restored;
  }

  static Future<bool> _restoreRollbackIfMissing(
    Directory nativeRoot,
    String tag,
  ) async {
    final target = Directory('${nativeRoot.path}/$tag');
    final rollback = Directory('${nativeRoot.path}/$tag.rollback');
    if (target.existsSync() || !rollback.existsSync()) return false;
    try {
      await rollback.rename(target.path);
      return true;
    } on Object {
      return false;
    }
  }

  /// One shared swap/rollback path for the retry and start-recovery entries.
  static Future<AgentRuntimeBundleResult> _applyStagedRuntimeAt({
    required Directory nativeRoot,
    required String tag,
    required Future<void> Function(Directory, Directory) rename,
  }) async {
    Object? error;
    try {
      error = await _swapDirectories(
        staged: Directory('${nativeRoot.path}/$tag.staged'),
        target: Directory('${nativeRoot.path}/$tag'),
        rollback: Directory('${nativeRoot.path}/$tag.rollback'),
        rename: rename,
      );
    } on Object catch (caught) {
      error = caught;
    }
    if (error != null) {
      final message = 'Could not install the verified runtime: $error';
      await NativeRuntimeInstall.record(
        nativeRoot,
        NativeRuntimeInstall.replaceFailed,
        detail: message,
      );
      return AgentRuntimeBundleResult(
        AgentRuntimeBundleStatus.replaceFailed,
        message: message,
      );
    }
    await _deleteStagedVerification(nativeRoot, tag);
    await NativeRuntimeInstall.clear(nativeRoot);
    return const AgentRuntimeBundleResult(AgentRuntimeBundleStatus.installed);
  }

  static Future<Object?> _swapDirectories({
    required Directory staged,
    required Directory target,
    required Directory rollback,
    required Future<void> Function(Directory, Directory) rename,
  }) async {
    // A crash between the two renames leaves the previous runtime in rollback;
    // restore it before touching anything, never delete the only copy.
    if (!target.existsSync() && rollback.existsSync()) {
      await rename(rollback, target);
    }
    final hadPrevious = target.existsSync();
    if (hadPrevious) {
      if (rollback.existsSync()) await rollback.delete(recursive: true);
      await rename(target, rollback);
    }
    try {
      await rename(staged, target);
    } on Object catch (error) {
      if (target.existsSync()) await target.delete(recursive: true);
      if (rollback.existsSync()) {
        await rename(rollback, target);
      }
      return error;
    }
    if (rollback.existsSync()) await rollback.delete(recursive: true);
    return null;
  }

  static Future<void> _defaultDirectoryRename(
    Directory from,
    Directory to,
  ) async {
    await from.rename(to.path);
  }

  static File _stagedVerificationFile(Directory nativeRoot, String tag) =>
      File('${nativeRoot.path}/.$tag.staged.verified');

  static Future<void> _deleteStagedVerification(
    Directory nativeRoot,
    String tag,
  ) async {
    try {
      final file = _stagedVerificationFile(nativeRoot, tag);
      if (file.existsSync()) await file.delete();
    } on Object {
      // Cleanup only.
    }
  }

  static Future<void> _writeStagedVerification(
    Directory nativeRoot,
    String tag,
    String version,
    Directory staged,
    String archiveSha256,
  ) async {
    final files = <String, String>{};
    await for (final entity in staged.list(
      recursive: true,
      followLinks: false,
    )) {
      final relative = normalizeExtractedRelativePath(
        entity.path.substring(staged.path.length + 1),
      );
      if (entity is Directory) continue;
      if (entity is! File ||
          !_isStagedRuntimeMember(relative) ||
          files.length >= maxMembers) {
        throw const FileSystemException('Unexpected runtime member.');
      }
      files[relative] = await sha256OfFile(entity);
    }
    if (files.isEmpty) {
      throw const FileSystemException('The staged runtime is empty.');
    }
    await _stagedVerificationFile(nativeRoot, tag).writeAsString(
      jsonEncode({
        'tag': tag,
        'version': version,
        'archive_sha256': archiveSha256,
        'files': files,
      }),
      flush: true,
    );
  }

  static Future<void> _deleteStaleStagedRuntime(
    Directory nativeRoot,
    String tag,
  ) async {
    await _deleteStagedVerification(nativeRoot, tag);
    try {
      final staged = Directory('${nativeRoot.path}/$tag.staged');
      if (staged.existsSync()) await staged.delete(recursive: true);
    } on Object {
      // Proof deletion already prevents a later start from swapping these.
    }
  }

  static bool _isStagedRuntimeMember(String name) {
    if (name.isEmpty || name.contains('\\') || name.contains(':')) return false;
    if (name == '.' || name == '..' || name.startsWith('.')) return false;
    final relative = _runtimeRelativePath(name);
    if (relative == null) return false;
    return _isLibraryName(relative.split('/').last);
  }

  static Future<String?> _provenStagedVersion(
    Directory nativeRoot,
    String tag,
  ) async {
    final staged = Directory('${nativeRoot.path}/$tag.staged');
    final witness = _stagedVerificationFile(nativeRoot, tag);
    if (!staged.existsSync() || !witness.existsSync()) return null;
    try {
      if (witness.lengthSync() > maxStagedVerificationBytes) return null;
      final decoded = jsonDecode(await witness.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['tag'] != tag) return null;
      final version = decoded['version'];
      if (version is! String || version.isEmpty || version.length > 64) {
        return null;
      }
      final archiveSha = decoded['archive_sha256'];
      if (archiveSha is! String || !_sha256Digest.hasMatch(archiveSha)) {
        return null;
      }
      final rawFiles = decoded['files'];
      if (rawFiles is! Map<String, dynamic>) return null;
      if (rawFiles.isEmpty || rawFiles.length > maxMembers) return null;
      final expected = <String, String>{};
      for (final entry in rawFiles.entries) {
        final value = entry.value;
        if (!_isStagedRuntimeMember(entry.key) ||
            value is! String ||
            !_sha256Digest.hasMatch(value)) {
          return null;
        }
        expected[entry.key] = value;
      }
      final seen = <String>{};
      final directories = <String>{};
      await for (final entity in staged.list(
        recursive: true,
        followLinks: false,
      )) {
        final relative = normalizeExtractedRelativePath(
          entity.path.substring(staged.path.length + 1),
        );
        if (entity is Directory) {
          directories.add(relative);
          continue;
        }
        if (entity is! File) return null;
        final digest = expected[relative];
        if (digest == null || !seen.add(relative)) return null;
        if (await sha256OfFile(entity) != digest) return null;
      }
      if (seen.length != expected.length) return null;
      for (final directory in directories) {
        if (!expected.keys.any((file) => file.startsWith('$directory/'))) {
          return null;
        }
      }
      return version;
    } on Object {
      return null;
    }
  }

  /// Lists, validates, and extracts [archive] into [into].
  ///
  /// Names are validated **before** extraction and the extracted tree is checked
  /// to be regular files only, so a traversal path, a dot entry, a symbolic link,
  /// a model payload, or a duplicate cannot land in the installed layout.
  Future<(AgentRuntimeBundleStatus, String)?> _extract(
    File archive,
    Directory into,
    String tag,
  ) async {
    final listing = await _tar(['-tzf', archive.path]);
    if (listing == null) {
      return (
        AgentRuntimeBundleStatus.extractFailed,
        'Could not list the runtime archive (no usable tar on this host).',
      );
    }
    final names = listing
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        // Tar writers record the `native/` and `native/<tag>/` directory entries;
        // they hold no bytes and are the only accepted non-library names.
        .where((line) => line != 'native/' && line != 'native/$tag/')
        // A nested directory entry (`…/sherpa/`) is the same thing one level
        // down: tar records it, it carries no bytes, and the extraction check
        // below still refuses any file the archive did not declare.
        .where((line) => !line.endsWith('/'))
        .toList(growable: false);
    final rejection = _memberRejection(names, tag);
    if (rejection != null) {
      return (AgentRuntimeBundleStatus.layoutRejected, rejection);
    }

    await into.create(recursive: true);
    final extracted = await _tar(['-xzf', archive.path, '-C', into.path]);
    if (extracted == null) {
      return (
        AgentRuntimeBundleStatus.extractFailed,
        'Could not extract the runtime archive.',
      );
    }
    final root = Directory('${into.path}/native/$tag');
    if (!root.existsSync()) {
      return (
        AgentRuntimeBundleStatus.extractFailed,
        'The runtime archive produced no native/$tag directory.',
      );
    }
    final expected = names
        .map((name) => name.substring('native/$tag/'.length))
        .toSet();
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      final relative = normalizeExtractedRelativePath(
        entity.path.substring(root.path.length + 1),
      );
      if (entity is Directory) continue;
      if (entity is! File || !expected.contains(relative)) {
        return (
          AgentRuntimeBundleStatus.layoutRejected,
          'The runtime archive contained an unexpected member.',
        );
      }
    }
    return null;
  }

  String? _memberRejection(List<String> names, String tag) {
    if (names.isEmpty) return 'The runtime archive is empty.';
    if (names.length > maxMembers) return 'The runtime archive has too many members.';
    final prefix = 'native/$tag/';
    final seen = <String>{};
    for (final name in names) {
      if (!name.startsWith(prefix)) {
        return 'The runtime archive contains a member outside native/$tag/.';
      }
      final base = name.substring(prefix.length);
      if (base.isEmpty || base.contains('\\')) {
        return 'The runtime archive nests or escapes its layout.';
      }
      if (base == '.' || base == '..' || base.startsWith('.')) {
        return 'The runtime archive contains a hidden member.';
      }
      if (base.contains(':')) return 'The runtime archive contains a drive path.';
      final relative = _runtimeRelativePath(base);
      if (relative == null) {
        return 'The runtime archive nests or escapes its layout.';
      }
      if (!_isLibraryName(relative.split('/').last)) {
        return 'The runtime archive contains a non-library member.';
      }
      if (!seen.add(base)) return 'The runtime archive repeats a member.';
    }
    return null;
  }

  /// Accepts a flat library member or one under the engine's `sherpa/` subtree.
  ///
  /// The whisper libraries sit directly in `native/<tag>/`; the sherpa-onnx
  /// libraries keep the loader-relative paths `package:sherpa_onnx` appends to
  /// the directory it is given, which for macOS is four directories deep. The
  /// depth is bounded and every segment is validated, so this cannot be used to
  /// smuggle a tree into the installed runtime.
  static String? _runtimeRelativePath(String base) {
    if (!base.contains('/')) return base;
    final segments = base.split('/');
    if (segments.length < 2 || segments.length > 6) return null;
    if (segments.first != 'sherpa') return null;
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') return null;
      if (segment.startsWith('.')) return null;
      if (segment.contains(':')) return null;
    }
    return segments.skip(1).join('/');
  }

  static bool _isLibraryName(String name) {
    final lower = name.toLowerCase();
    for (final extension in const [
      '.bin',
      '.gguf',
      '.ggml',
      '.onnx',
      '.pt',
      '.safetensors',
      '.zip',
      '.tar',
      '.gz',
    ]) {
      if (lower.endsWith(extension)) return false;
    }
    if (lower.endsWith('.dylib') || lower.endsWith('.dll')) return true;
    if (lower.endsWith('.so')) return true;
    return RegExp(r'\.so\.\d+$').hasMatch(lower);
  }

  /// Runs the host `tar`, returning stdout, or null when it is unavailable.
  Future<String?> _tar(List<String> args) async {
    try {
      final result = await (_processRunner ?? Process.run)('tar', args);
      if (result.exitCode != 0) return null;
      return result.stdout?.toString() ?? '';
    } on Object {
      return null;
    }
  }

  static String _detectArchitecture() {
    final value = Abi.current().toString().toLowerCase();
    if (value.contains('arm64')) return 'arm64';
    return 'x64';
  }
}
