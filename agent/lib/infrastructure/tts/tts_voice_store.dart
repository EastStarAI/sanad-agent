/// Installs and removes the Egyptian voice package (`eghelper`).
///
/// One pinned archive per target is downloaded into a resumable partial,
/// checked against its SHA-256, unpacked into a private staging folder and
/// swapped into `models/tts/eghelper/<version>/<target>/`. Nothing is unpacked
/// before the digest matches, a cancel keeps the checked archive for the next
/// run, and the swap quiesces a running helper first while leaving the daemon's
/// worker usable.
///
/// The failure codes are the daemon's artifact codes (the shared transfer
/// throws them): `not_hosted`, `busy`, `cancelled`, `storage_full`,
/// `checksum_mismatch`, `download_failed`, and `extract_failed` for a layout,
/// size, member, mode or replace failure.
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

/// The catalog pin names the repository; only SanadAgent release URLs qualify.
String? _releaseRepository(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final path = uri.pathSegments;
  if (path.length != 6 ||
      path[0].toLowerCase() != 'sanadagent' ||
      path[2] != 'releases' ||
      path[3] != 'download' ||
      path.any(
        (part) =>
            part.isEmpty ||
            part == '.' ||
            part == '..' ||
            part.contains('/') ||
            part.contains('\\'),
      )) {
    return null;
  }
  return path[1].toLowerCase();
}

bool _isLoopback(Uri uri) =>
    (uri.scheme == 'http' || uri.scheme == 'https') &&
    (uri.host == 'localhost' ||
        (InternetAddress.tryParse(uri.host)?.isLoopback ?? false));

bool _isAssetHost(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    uri.host.endsWith('.githubusercontent.com');

/// Decides one redirect hop of a voice package download.
///
/// Only the pinned repository path on `github.com` and the GitHub asset hosts
/// (`*.githubusercontent.com`) are accepted, over https; a loopback fixture may
/// redirect only to loopback. Anything else — another host, another repository,
/// a host suffix that only looks like GitHub, or a downgrade to http — returns
/// null and the transfer refuses the hop.
Uri? ttsVoiceRedirect(Uri from, Uri to) {
  if (_isLoopback(from)) return _isLoopback(to) ? to : null;
  final repository = _releaseRepository(from);
  if (repository == null && !_isAssetHost(from)) return null;
  if (_isAssetHost(to)) return to;
  return repository != null && repository == _releaseRepository(to) ? to : null;
}

class TtsVoiceStore {
  TtsVoiceStore({
    required this.sanadHome,
    HttpClient Function()? httpClient,
    SttFreeSpaceProbe freeSpaceProbe = defaultSttFreeSpace,
    SttWritePipelineFactory createPipeline = IsolateWritePipeline.open,
    SttDigestFactory createDigest = createSttDigest,
  }) : _allowLoopback = httpClient != null,
       _transfer = ArtifactTransfer(
         httpClient: httpClient ?? HttpClient.new,
         freeSpaceProbe: freeSpaceProbe,
         createPipeline: createPipeline,
         createDigest: createDigest,
       );

  final String sanadHome;
  final bool _allowLoopback;

  /// Resumable transfer, digest and free-space work shared with dictation.
  final ArtifactTransfer _transfer;

  /// Target of the running change (`''` for a delete), or null when idle.
  String? _active;
  Future<void>? _activeOperation;

  /// Package root: `<sanadHome>/models/tts/eghelper`.
  String get root => '$sanadHome/models/tts/eghelper';

  /// Folder an installed package lives in.
  String installDir(TtsVoicePackage package) =>
      ttsVoiceHelperDir(sanadHome, package);

  /// The resumable archive a paused or cancelled install leaves behind.
  String partialPath(TtsVoicePackage package) =>
      '$root/.partial/${package.archiveName}';

  /// Private unpack folder of one target; never inside an installed folder.
  String stagingDir(TtsVoicePackage package) =>
      '$root/.staging/${package.target}';

  /// Where the previous install is parked during the swap.
  String rollbackDir(TtsVoicePackage package) =>
      '$root/.rollback/${package.target}';

  /// True when the package's helper executable is on disk.
  bool isInstalled(TtsVoicePackage package) =>
      File(p.join(installDir(package), package.executables.first)).existsSync();

  /// Downloads, verifies, unpacks and activates [package].
  ///
  /// One change runs at a time: a second install of the same target joins the
  /// running one, and any other install or a delete is refused with `busy`.
  Future<void> install(
    TtsVoicePackage package, {
    TtsVoiceProgress? onProgress,
    void Function(TtsVoiceInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
  }) {
    final running = _activeOperation;
    if (running != null) {
      if (_active == package.target) return running;
      return Future<void>.error(
        const SttException('busy', 'another voice package change is running'),
      );
    }
    final operation =
        _install(
          package,
          onProgress: onProgress,
          onPhase: onPhase,
          isCancelled: isCancelled,
        ).whenComplete(() {
          _active = null;
          _activeOperation = null;
        });
    _active = package.target;
    _activeOperation = operation;
    return operation;
  }

  Future<void> _install(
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
    final uri = Uri.tryParse(package.url);
    final pinned =
        uri != null &&
        ((_allowLoopback && _isLoopback(uri)) ||
            _releaseRepository(uri) != null);
    if (!pinned) {
      throw SttException(
        'download_failed',
        'voice package "${TtsVoicePackage.id}" must be fetched over https '
            'from its pinned address',
      );
    }
    const id = TtsVoicePackage.id;
    final target = Directory(installDir(package));
    final rollback = Directory(rollbackDir(package));
    // A swap interrupted after the old package was parked aside is restored
    // before anything else touches the folders.
    if (await rollback.exists() && !await target.exists()) {
      await target.parent.create(recursive: true);
      await rollback.rename(target.path);
    }
    final partial = File(partialPath(package));
    await partial.parent.create(recursive: true);
    await _transfer.guardFreeSpace(
      root,
      package.packedBytes + package.unpackedBytes,
      id: id,
    );
    if (!await _archiveVerified(package, partial)) {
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
        redirects: ttsVoiceRedirect,
      );
    }
    _checkCancelled(isCancelled);
    onPhase?.call(TtsVoiceInstallPhase.extracting);
    final stageRoot = Directory(stagingDir(package));
    if (await stageRoot.exists()) await stageRoot.delete(recursive: true);
    await stageRoot.create(recursive: true);
    try {
      final staging = await stageRoot.createTemp('unpack-');
      final unpacked = await _extract(package, partial, staging);
      _checkCancelled(isCancelled);
      onPhase?.call(TtsVoiceInstallPhase.activating);
      await _activate(unpacked, target, rollback, isCancelled);
    } finally {
      await stageRoot.delete(recursive: true);
    }
    await deleteQuietly(partial);
    _transfer.logger.info(
      'voice package installed: ${package.target} ${package.version}',
    );
  }

  void _checkCancelled(bool Function()? isCancelled) {
    if (isCancelled?.call() ?? false) {
      throw const SttException('cancelled', 'install cancelled');
    }
  }

  /// Removes the installed package from disk, quiescing a running helper first.
  ///
  /// Refused with `busy` while an install runs.
  Future<void> delete(TtsVoicePackage package) {
    if (_activeOperation != null) {
      return Future<void>.error(
        const SttException('busy', 'another voice package change is running'),
      );
    }
    final operation = _delete(package).whenComplete(() {
      _active = null;
      _activeOperation = null;
    });
    _active = '';
    _activeOperation = operation;
    return operation;
  }

  Future<void> _delete(TtsVoicePackage package) async {
    final directory = Directory(installDir(package));
    await EgyptianTtsWorker.withPackageStopped(directory.path, () async {
      if (await directory.exists()) await directory.delete(recursive: true);
      final rollback = Directory(rollbackDir(package));
      if (await rollback.exists()) await rollback.delete(recursive: true);
    });
    _transfer.logger.info(
      'voice package files removed: ${package.target} ${package.version}',
    );
  }

  /// True when [partial] already holds the whole archive with the pinned
  /// SHA-256, so a retry after a cancel or a failed unpack needs no download.
  Future<bool> _archiveVerified(TtsVoicePackage package, File partial) async {
    if (!partial.existsSync() || partial.lengthSync() != package.packedBytes) {
      return false;
    }
    final digest = _transfer.createDigest();
    try {
      await for (final chunk in partial.openRead()) {
        digest.add(chunk);
      }
      return digest.finish() == package.sha256;
    } on Object {
      digest.close();
      return false;
    }
  }

  /// Unpacks [archive] into the private [into] folder and verifies the result.
  ///
  /// Returns the folder that holds the package: the release archive wraps its
  /// members in one `eghelper/` folder (the build writes `tar -czf ... -C dist
  /// eghelper`), so unwrap only a sole, real `eghelper/` directory.
  Future<Directory> _extract(
    TtsVoicePackage package,
    File archive,
    Directory into,
  ) async {
    await into.create(recursive: true);
    try {
      final result = await Process.run('tar', [
        '-xzf',
        archive.path,
        '-C',
        into.path,
      ]);
      if (result.exitCode != 0) {
        throw const SttException(
          'extract_failed',
          'could not extract the voice package archive',
        );
      }
    } on SttException {
      rethrow;
    } on Object {
      throw const SttException(
        'extract_failed',
        'could not extract the voice package archive',
      );
    }
    final members = await into.list(followLinks: false).take(2).toList();
    final root =
        members.length == 1 &&
            members.single is Directory &&
            p.basename(members.single.path) == TtsVoicePackage.id
        ? members.single as Directory
        : into;
    await _verifyExtracted(package, root);
    return root;
  }

  /// Checks the unpacked tree: only files and folders, no link leaving the
  /// folder, no more bytes than declared plus 5 %, and the required
  /// executables present (and executable on POSIX).
  Future<void> _verifyExtracted(TtsVoicePackage package, Directory into) async {
    final rootPath = into.path;
    final realRoot = into.resolveSymbolicLinksSync();
    final limit = package.unpackedBytes + package.unpackedBytes ~/ 20;
    var total = 0;
    await for (final entity in into.list(recursive: true, followLinks: false)) {
      if (entity is Directory) continue;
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
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file) {
        throw const SttException(
          'extract_failed',
          'the voice package contains a member that is not a file, a folder '
              'or a link',
        );
      }
      total += stat.size;
      if (total > limit) {
        throw const SttException(
          'extract_failed',
          'the voice package is larger than its declared unpacked size',
        );
      }
    }
    for (final executable in package.executables) {
      final file = File(p.join(rootPath, executable));
      if (!file.existsSync()) {
        throw SttException(
          'extract_failed',
          'the voice package is missing $executable',
        );
      }
      if (!Platform.isWindows && file.statSync().mode & 0x49 == 0) {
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
  /// one swap: a running helper is quiesced first (the worker stays usable),
  /// the previous folder is parked aside, and is restored when the new one
  /// cannot take its place.
  Future<void> _activate(
    Directory staging,
    Directory target,
    Directory rollback,
    bool Function()? isCancelled,
  ) => EgyptianTtsWorker.withPackageStopped(target.path, () async {
    await target.parent.create(recursive: true);
    if (await rollback.exists()) await rollback.delete(recursive: true);
    final hadPrevious = await target.exists();
    if (hadPrevious) await rollback.parent.create(recursive: true);
    _checkCancelled(isCancelled);
    if (hadPrevious) await target.rename(rollback.path);
    try {
      await staging.rename(target.path);
    } on Object {
      if (await target.exists()) await target.delete(recursive: true);
      if (hadPrevious && await rollback.exists()) {
        await rollback.rename(target.path);
      }
      // The raw error can carry a local path; only the code may travel.
      throw const SttException(
        'extract_failed',
        'could not install the voice package',
      );
    }
    if (await rollback.exists()) await rollback.delete(recursive: true);
  });
}
