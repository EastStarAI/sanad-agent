/// Installs and removes the Egyptian voice package (`eghelper`).
///
/// One pinned archive per target is downloaded into a resumable partial,
/// checked against its SHA-256, unpacked with bounded member checks into a
/// staging folder and swapped into `models/tts/eghelper/<version>/<target>/`.
/// Nothing is unpacked or started before the digest matches, a cancel keeps
/// the partial for the next run, and the swap closes a running helper first.
///
/// The failure codes are the daemon's artifact codes (the shared transfer
/// throws them): `not_hosted`, `cancelled`, `storage_full`,
/// `checksum_mismatch`, `download_failed`, and `extract_failed` for a layout,
/// member, mode or replace failure.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../stt/artifact_transfer.dart';
import '../stt/stt_digest.dart';
import '../stt/stt_download_pipeline.dart';
import '../stt/stt_free_space.dart';
import '../stt/stt_types.dart';
import 'egyptian_tts_worker.dart';
import 'tts_voice_catalog.dart';

/// Stage of one voice package install.
enum TtsVoiceInstallPhase { downloading, verifying, extracting, activating }

/// Progress callback: package id, bytes received, total bytes.
typedef TtsVoiceProgress = void Function(String id, int received, int total);

class TtsVoiceStore {
  TtsVoiceStore({
    required this.sanadHome,
    HttpClient Function()? httpClient,
    SttFreeSpaceProbe freeSpaceProbe = defaultSttFreeSpace,
    SttWritePipelineFactory createPipeline = IsolateWritePipeline.open,
    SttDigestFactory createDigest = createSttDigest,
  }) : _transfer = ArtifactTransfer(
         httpClient: httpClient ?? HttpClient.new,
         freeSpaceProbe: freeSpaceProbe,
         createPipeline: createPipeline,
         createDigest: createDigest,
       );

  final String sanadHome;

  /// Resumable transfer, digest and free-space work shared with dictation.
  final ArtifactTransfer _transfer;

  /// Package root: `<sanadHome>/models/tts/eghelper`.
  String get root => '$sanadHome/models/tts/eghelper';

  /// Folder an installed package lives in.
  String installDir(TtsVoicePackage package) =>
      ttsVoiceHelperDir(sanadHome, package);

  /// The resumable archive a paused or cancelled install leaves behind.
  String partialPath(TtsVoicePackage package) =>
      '$root/.partial/${package.archiveName}';

  /// True when the package's helper executable is on disk.
  bool isInstalled(TtsVoicePackage package) =>
      File(p.join(installDir(package), package.executables.first)).existsSync();

  /// Largest member count an archive may carry; the built package has 427.
  static const int maxMembers = 4096;

  /// Downloads, verifies, unpacks and activates [package].
  Future<void> install(
    TtsVoicePackage package, {
    TtsVoiceProgress? onProgress,
    void Function(TtsVoiceInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
  }) async {
    if (!package.hosted) {
      throw SttException(
        'not_hosted',
        'voice package "${TtsVoicePackage.id}" for ${package.target} has no '
            'pinned address and digest yet',
      );
    }
    _requirePinnedAddress(package);
    const id = TtsVoicePackage.id;
    final partial = File(partialPath(package));
    await partial.parent.create(recursive: true);
    await _transfer.guardFreeSpace(
      root,
      package.packedBytes + package.unpackedBytes,
      id: id,
    );
    await _transfer.download(
      ArtifactPin(
        name: package.archiveName,
        url: package.url,
        sizeBytes: package.packedBytes,
        sha256: package.sha256,
      ),
      partial,
      id: id,
      onProgress: onProgress,
      onPhase: (phase) => onPhase?.call(
        phase == SttInstallPhase.verifying
            ? TtsVoiceInstallPhase.verifying
            : TtsVoiceInstallPhase.downloading,
      ),
      isCancelled: isCancelled,
    );
    onPhase?.call(TtsVoiceInstallPhase.extracting);
    final staging = Directory('$root/.staging');
    if (await staging.exists()) await staging.delete(recursive: true);
    try {
      await _extract(package, partial, staging);
    } on Object {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    }
    onPhase?.call(TtsVoiceInstallPhase.activating);
    await _activate(staging, Directory(installDir(package)));
    await deleteQuietly(partial);
    _transfer.logger.info(
      'voice package installed: ${package.target} ${package.version}',
    );
  }

  /// Removes the installed package from disk, closing a running helper first.
  Future<void> delete(TtsVoicePackage package) async {
    await EgyptianTtsWorker.closeStarted();
    final directory = Directory(installDir(package));
    if (await directory.exists()) await directory.delete(recursive: true);
    _transfer.logger.info(
      'voice package files removed: ${package.target} ${package.version}',
    );
  }

  /// Refuses any address but the pinned one over https; plain http is allowed
  /// only to loopback, where the tests serve their archive.
  void _requirePinnedAddress(TtsVoicePackage package) {
    final uri = Uri.tryParse(package.url);
    final loopback =
        uri != null &&
        (uri.host == 'localhost' ||
            (InternetAddress.tryParse(uri.host)?.isLoopback ?? false));
    final allowed =
        uri != null &&
        uri.hasAuthority &&
        (uri.scheme == 'https' || (uri.scheme == 'http' && loopback));
    if (!allowed) {
      throw SttException(
        'download_failed',
        'voice package "${TtsVoicePackage.id}" must be fetched over https from '
            'its pinned address',
      );
    }
  }

  /// Unpacks [archive] into [into] after checking every member name, then
  /// checks the extracted tree for links that leave it and for executable bits.
  Future<void> _extract(
    TtsVoicePackage package,
    File archive,
    Directory into,
  ) async {
    final listing = await _tar(['-tzf', archive.path]);
    if (listing == null) {
      throw const SttException(
        'extract_failed',
        'could not list the voice package archive',
      );
    }
    final members = listing
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.endsWith('/'))
        .toList(growable: false);
    final rejection = _memberRejection(members);
    if (rejection != null) throw SttException('extract_failed', rejection);
    await into.create(recursive: true);
    if (await _tar(['-xzf', archive.path, '-C', into.path]) == null) {
      throw const SttException(
        'extract_failed',
        'could not extract the voice package archive',
      );
    }
    await _verifyExtracted(package, into, members.toSet());
  }

  /// Refuses a member that leaves the folder, hides, nests a drive letter, or
  /// repeats another member.
  String? _memberRejection(List<String> members) {
    if (members.isEmpty) return 'the voice package archive is empty';
    if (members.length > maxMembers) {
      return 'the voice package archive has too many members';
    }
    final seen = <String>{};
    for (final member in members) {
      if (member.startsWith('/') ||
          member.contains('\\') ||
          member.contains(':')) {
        return 'the voice package archive contains an absolute or drive path';
      }
      for (final segment in member.split('/')) {
        if (segment.isEmpty ||
            segment == '.' ||
            segment == '..' ||
            segment.startsWith('.')) {
          return 'the voice package archive nests or escapes its layout';
        }
      }
      if (!seen.add(member)) {
        return 'the voice package archive repeats a member';
      }
    }
    return null;
  }

  /// Checks the extracted tree against the listed members, refuses any link
  /// that points or resolves outside the folder, and requires the executable
  /// bits the package declares.
  Future<void> _verifyExtracted(
    TtsVoicePackage package,
    Directory into,
    Set<String> expected,
  ) async {
    final rootPath = into.path;
    final realRoot = into.resolveSymbolicLinksSync();
    await for (final entity in into.list(recursive: true, followLinks: false)) {
      if (entity is Directory) continue;
      final relative = p.posix.joinAll(
        p.split(entity.path.substring(rootPath.length + 1)),
      );
      if (entity is Link) {
        // The package keeps its framework links, but none may leave the folder.
        if (_escapesLink(entity, rootPath, realRoot)) {
          throw const SttException(
            'extract_failed',
            'the voice package contains a link that leaves its folder',
          );
        }
        continue;
      }
      if (entity is! File || !expected.contains(relative)) {
        throw const SttException(
          'extract_failed',
          'the voice package contains an unexpected member',
        );
      }
    }
    if (Platform.isWindows) return;
    for (final executable in package.executables) {
      final file = File(p.join(rootPath, executable));
      final mode = file.existsSync() ? file.statSync().mode : 0;
      if (mode & 0x49 == 0) {
        throw SttException(
          'extract_failed',
          'the voice package member $executable is not executable',
        );
      }
    }
  }

  /// True when [link]'s target is absolute, leaves the folder as written, or
  /// resolves outside it once the chain is followed.
  bool _escapesLink(Link link, String rootPath, String realRoot) {
    final target = link.targetSync();
    if (p.isAbsolute(target)) return true;
    final resolved = p.normalize(p.join(p.dirname(link.path), target));
    if (!p.isWithin(rootPath, resolved)) return true;
    try {
      return !p.isWithin(realRoot, link.resolveSymbolicLinksSync());
    } on FileSystemException {
      // A dangling link proves nothing about staying inside: refuse it.
      return true;
    }
  }

  /// Moves the verified staging folder into place, replacing an older copy in
  /// one swap: a running helper is closed first, the previous folder is renamed
  /// aside, and is restored when the new one cannot take its place.
  Future<void> _activate(Directory staging, Directory target) async {
    await EgyptianTtsWorker.closeStarted();
    final rollback = Directory('${target.path}.rollback');
    await target.parent.create(recursive: true);
    if (await rollback.exists()) await rollback.delete(recursive: true);
    final hadPrevious = await target.exists();
    if (hadPrevious) await target.rename(rollback.path);
    try {
      await staging.rename(target.path);
    } on Object catch (error) {
      if (await target.exists()) await target.delete(recursive: true);
      if (hadPrevious && await rollback.exists()) {
        await rollback.rename(target.path);
      }
      throw SttException(
        'extract_failed',
        'could not install the voice package: $error',
      );
    }
    if (await rollback.exists()) await rollback.delete(recursive: true);
  }

  Future<String?> _tar(List<String> args) async {
    try {
      final result = await Process.run('tar', args);
      if (result.exitCode != 0) return null;
      return '${result.stdout}';
    } on Object {
      return null;
    }
  }
}
