/// Makes the native whisper.cpp runtime available for the current platform.
///
/// The binaries are deliberately **not** tracked in git: they are per-platform
/// build products and every rebuild would add a few megabytes to history
/// forever. This script is what a fresh clone runs before the daemon can
/// dictate, and what packaging runs before bundling:
///
///   1. If `agent/native/<tag>/` already holds the exact files for this OS and
///      CPU architecture (and their checksums match `agent/native/checksums.json`
///      when it pins them), do nothing.
///   2. Else, if a release base URL is known and the manifest pins the archive
///      hash, download the archive and verify it before extracting.
///   3. Else, build from a whisper.cpp source tree when cmake is available.
///   4. Else, fail with an actionable message (`engine_missing` at runtime).
///
/// `<tag>` is `<os>-<cpu>` (`macos-arm64`, `macos-x64`, `windows-x64`, …) and
/// comes from the shared mapping in
/// `lib/infrastructure/stt/stt_native_platform.dart`, so the daemon loader and
/// this tool can never disagree about where the runtime lives.
///
/// Usage:
///   fvm dart run tool/ensure_native_stt.dart [--force]
///       [--verify] [--stage <dir>] [--archive <dir>]
///       [--base-url https://…] [--whisper-src /path/to/whisper.cpp]
///
///   --verify            check the installed runtime and the manifest entry
///                       without building, downloading, or mutating anything
///   `--stage <dir>`     copy the verified runtime into `<dir>/native/<tag>/`
///                       (the packaged Agent layout) plus a stage manifest
///   `--archive <dir>`   write the reproducible archive
///                       `sanad-stt-<tag>-v<version>.tar.gz` into `<dir>` and
///                       record its real sha256
///
/// Environment fallbacks: `SANAD_STT_BASE_URL`, `WHISPER_CPP_SRC`,
/// `SOURCE_DATE_EPOCH` (archive timestamps; default `0`).
///
/// Every run ends with three machine keys, so a launcher, a CI log, or an issue
/// report can name what happened without reading prose:
///
///   `native_stt_stage=<inspect|download|build|verify|ready>`
///   `native_stt_result=<ready|failed|busy|stale_kept>`
///   `native_stt_failure=<typed cause>`   (only when it failed)
///
/// The causes are `unsupported_platform`, `target_mismatch`,
/// `prerequisite_missing`, `download_failed`, `checksum_mismatch`,
/// `extract_failed`, `build_failed`, `verification_failed`, `not_relocatable`,
/// `instruction_set_above_baseline`, `publish_failed`, `stage_failed`, and
/// `acquisition_failed` (the generic last resort). `busy` means another attempt
/// holds `native/.stt-preparing`; it exits 0 because nothing failed and starting
/// a second attempt would stage the same runtime directory twice. The claim is
/// atomic, an expired or dead-owner claim is taken over automatically, and
/// `--force` overrides a live one deliberately.
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart';
import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';

import 'stt_native_archive.dart';
import 'stt_native_runtime.dart';

const String _defaultWhisperCppVersion = '1.9.5';
const String _nativeRoot = 'native';

/// Declares that this process is a runtime proof lane, not a developer install.
///
/// CI sets it on every `native-stt` job so a missing runtime, a foreign
/// architecture, or an unavailable disassembler fails the job instead of
/// skipping a gate. The smoke test reads the same variable, so one switch means
/// "this host must prove the payload" everywhere.
const String _requireNativeVariable = 'SANAD_STT_REQUIRE_NATIVE';

Future<void> main(List<String> args) async {
  final options = _Options.parse(args);
  if (options.error != null) {
    stderr.writeln(options.error);
    exit(2);
  }
  final nativeRoot = Directory(_nativeRoot);
  final report = _PreparationReport();
  // One acquisition at a time. The development launcher, `sanad-dev setup`, and
  // the daemon's Client-triggered retry all run this tool, and two of them
  // staging into `native/<tag>.tmp` at once leaves a half-built runtime behind.
  // The claim is one atomic exclusive create on the shared preparing marker, so
  // a second attempt loses the race and reports `busy` instead of staging the
  // same directory. An expired claim, or one whose owner is provably gone, is
  // taken over; `--force` is the deliberate override for a stuck live attempt.
  if (!options.inspectsOnly &&
      !sttClaimPreparation(nativeRoot, pid: pid, force: options.force)) {
    stdout.writeln('native_stt_result=busy');
    stdout.writeln('native_stt_stage=inspect');
    stdout.writeln(
      'another native dictation preparation is already running '
      '(native/$sttPreparingMarkerName); it releases the marker when it '
      'finishes, and a killed attempt stops holding it as soon as its process '
      'is gone',
    );
    return;
  }
  var code = 0;
  try {
    code = await _run(options, nativeRoot, report);
  } finally {
    if (!options.inspectsOnly) sttClearPreparationMarker(nativeRoot);
  }
  report.printOutcome(succeeded: code == 0);
  if (code != 0) exit(code);
}

Future<int> _run(
  _Options options,
  Directory nativeRoot,
  _PreparationReport report,
) async {
  final target = SttNativeTarget.tryCurrent();
  if (target == null) {
    report.fail('unsupported_platform');
    stderr.writeln('''
This machine has no native dictation runtime target.

The local engine is built for macOS (arm64, x64), Windows (x64, arm64), and
Linux (x64, arm64). The agent keeps running without it; dictation reports
`unsupported_platform`.''');
    return 2;
  }

  final expectedTarget = options.expectTarget;
  if (expectedTarget != null && expectedTarget != target.tag) {
    // The release matrix labels a runner by the payload it must produce; a
    // silent mismatch would stage one architecture into another's payload.
    report.fail('target_mismatch');
    stderr.writeln(
      'native_stt_target_mismatch: expected $expectedTarget but this host is '
      '${target.tag}',
    );
    return 2;
  }

  final manifestFile = File(
    '${nativeRoot.path}/$sttRuntimeManifestFileName',
  );
  final manifest = SttRuntimeManifest.load(manifestFile);
  final version = manifest.whisperCppVersion.isEmpty
      ? _defaultWhisperCppVersion
      : manifest.whisperCppVersion;
  final directory = '${nativeRoot.path}/${target.nativeDirectory}';

  if (options.verify) {
    report.stage = 'verify';
    final verification = await verifySttRuntime(
      nativeRoot: nativeRoot,
      target: target,
      manifest: manifest,
    );
    _printVerification(verification, version);
    if (!verification.ok) {
      report.fail('verification_failed');
      return 1;
    }
    if (!await _printLoaderResolution(target, directory)) {
      report.fail('not_relocatable');
      return 1;
    }
    if (!await _printInstructionSets(target, directory)) {
      report.fail('instruction_set_above_baseline');
      return 1;
    }
    if (options.stageDirectory == null && options.archiveDirectory == null) {
      report.stage = 'ready';
      return 0;
    }
    // `--verify` composes with staging so one command both gates and packages
    // the same bytes; the verification is reused, never recomputed.
    final staged = await _stageAndArchive(
      options: options,
      target: target,
      manifest: manifest,
      nativeRoot: nativeRoot,
      version: version,
      verification: verification,
    );
    if (staged != 0) report.fail('stage_failed');
    return staged;
  }

  final state = await _localState(directory, target, manifest);
  final staleDigest = state.canKeepStale && !options.inspectsOnly
      ? sha256OfFileSync(File('$directory/${target.shimFileName}'))
      : null;
  final staleStamp = File('${nativeRoot.path}/.stt-stale-kept');
  if (options.background && !options.force && staleDigest != null &&
      _recentlyKept(staleStamp, staleDigest)) {
    report.keepStale();
    return 0;
  }
  if (!options.force && state.isReady) {
    report.stage = 'ready';
    if (state.checksumMismatches.isEmpty) {
      stdout.writeln(
        'native stt ready: $directory (whisper.cpp $version, ${target.tag})',
      );
    } else {
      // Pinned hashes describe a published artifact; a local rebuild is
      // expected to differ. Rebuilding on every invocation would be worse than
      // stating the difference, and `--verify` is the explicit gate.
      stdout.writeln(
        'native stt ready: $directory (whisper.cpp $version, ${target.tag}); '
        'pinned checksums differ for ${state.checksumMismatches.join(', ')} '
        '— run --verify to compare',
      );
    }
  } else {
    stdout.writeln(
      'native stt missing for ${target.tag} in $directory: ${state.describe()}',
    );
    var installed = false;
    try {
      installed = await _install(
        options: options,
        target: target,
        manifest: manifest,
        nativeRoot: nativeRoot,
        version: version,
        report: report,
      );
    } on ProcessException catch (error) {
      if (staleDigest == null) rethrow;
      stderr.writeln('native stt acquisition could not run: ${error.executable}');
    }
    if (!installed) {
      if (staleDigest != null) {
        try {
          // The file's mtime is the attempt time; a skipped run never updates it.
          staleStamp.writeAsStringSync(staleDigest);
        } on FileSystemException {
          // A missing retry hint must not prevent batch dictation.
        }
        report.keepStale();
        return 0;
      }
      report.fail('acquisition_failed');
      return 2;
    }
  }

  report.stage = 'verify';
  final prepared = await verifySttRuntime(
    nativeRoot: nativeRoot,
    target: target,
    manifest: manifest,
    requireManifestEntry: false,
  );
  if (!prepared.ok) {
    report.fail('verification_failed');
    stderr.writeln(
      'native stt runtime is not usable: ${prepared.problems.join(', ')}',
    );
    return 2;
  }
  report.stage = 'ready';

  if (options.stageDirectory == null && options.archiveDirectory == null) {
    return 0;
  }
  final staged = await _stageAndArchive(
    options: options,
    target: target,
    manifest: manifest,
    nativeRoot: nativeRoot,
    version: version,
  );
  if (staged != 0) report.fail('stage_failed');
  return staged;
}

bool _recentlyKept(File stamp, String digest) {
  try {
    final stat = stamp.statSync();
    final age = DateTime.now().difference(stat.modified);
    return stat.type == FileSystemEntityType.file &&
        stat.size == digest.length &&
        !age.isNegative &&
        age < const Duration(hours: 24) &&
        stamp.readAsStringSync() == digest;
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}

/// Installs the runtime through the first available channel.
Future<bool> _install({
  required _Options options,
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  required Directory nativeRoot,
  required String version,
  required _PreparationReport report,
}) async {
  report.stage = 'acquire';
  final wantsDownload =
      (options.baseUrl?.isNotEmpty ?? false) ||
      (options.archiveUrl?.isNotEmpty ?? false);
  if (wantsDownload) {
    if (await _download(
      options: options,
      version: version,
      target: target,
      manifest: manifest,
      nativeRoot: nativeRoot,
      report: report,
    )) {
      return true;
    }
  }

  final requested = options.whisperSrc;
  if (requested != null && requested.isNotEmpty) {
    final built = await _build(
      requested,
      target: target,
      manifest: manifest,
      nativeRoot: nativeRoot,
      version: version,
      report: report,
    );
    if (built) return true;
  }

  // A dev checkout usually has the whisper.cpp tree next to the agent folder;
  // discovering it keeps `sanad-dev run` self-healing after a fresh clone or a
  // `git clean`, instead of leaving dictation dead until someone reads docs.
  final discovered = _discoverWhisperSource();
  if (discovered != null && discovered != requested) {
    final built = await _build(
      discovered,
      target: target,
      manifest: manifest,
      nativeRoot: nativeRoot,
      version: version,
      report: report,
    );
    if (built) return true;
  }

  report.fail('prerequisite_missing');
  stderr.writeln('''
Could not prepare the native dictation runtime for ${target.tag}.

Fix one of these and re-run:
  * download:  fvm dart run tool/ensure_native_stt.dart --archive-url <url of
               sanad-agent-runtime-<release>-${target.tag}.tar.gz from the release>
               (the manifest must already pin that archive as _archive; an
               unverified download is refused)
  * build:     fvm dart run tool/ensure_native_stt.dart --whisper-src <whisper.cpp>
  * or drop a whisper.cpp checkout at ../refrence_projects/whisper.cpp,
               .whisper.cpp or ~/whisper.cpp and re-run this script
  * or run the packaged binary, which ships the libraries beside the executable
               (native/${target.nativeDirectory}/) so nothing needs to be built.

Without it the agent still runs; dictation reports `native_runtime_missing`.''');
  return false;
}

/// Prints the verified runtime and optionally stages/archives it.
Future<int> _stageAndArchive({
  required _Options options,
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  required Directory nativeRoot,
  required String version,
  SttRuntimeVerification? verification,
}) async {
  final checked =
      verification ??
      await verifySttRuntime(
        nativeRoot: nativeRoot,
        target: target,
        manifest: manifest,
      );
  if (verification == null) {
    _printVerification(checked, version);
  }
  if (!checked.ok) return 1;
  // The `--stage` path can be reached without `--verify`, so the loader gate
  // runs here too; it is the same bytes either way.
  if (verification == null &&
      !await _printLoaderResolution(
        target,
        '${nativeRoot.path}/${target.nativeDirectory}',
      )) {
    return 1;
  }

  final stageRootPath = options.stageDirectory;
  final SttRuntimeStage? stage;
  if (stageRootPath == null) {
    stage = null;
  } else {
    try {
      stage = await stageSttRuntime(
        nativeRoot: nativeRoot,
        target: target,
        stageRoot: Directory(stageRootPath),
        manifest: manifest,
        verification: checked,
        sherpaSource: sherpaNativeSourceDirectory(),
      );
    } on SttRuntimeStageException catch (error) {
      stderr.writeln(error.message);
      return 1;
    }
    stdout.writeln('native_stt_stage=${stage.directory}');
  }

  final sourceDirectory = stage == null
      ? '${nativeRoot.path}/${target.nativeDirectory}'
      : stage.directory;
  Map<String, Object?>? archiveJson;
  final archiveDirectory = options.archiveDirectory;
  if (archiveDirectory != null) {
    final archiveName =
        options.archiveName ?? 'sanad-stt-${target.tag}-v$version.tar.gz';
    final archivePath =
        '${archiveDirectory.replaceAll(RegExp(r'/$'), '')}/$archiveName';
    final archive = await _writeArchive(
      archivePath: archivePath,
      sourceDirectory: sourceDirectory,
      target: target,
    );
    archiveJson = {
      // A relative name keeps the record portable; the workflow already knows
      // the directory it asked for.
      'file': File(archivePath).uri.pathSegments.last,
      'format': 'tar.gz',
      'sha256': archive.sha256,
      'size': archive.size,
    };
    stdout.writeln('native_stt_archive=$archivePath');
    stdout.writeln('native_stt_archive_sha256=${archive.sha256}');
    stdout.writeln('native_stt_archive_size=${archive.size}');
  }

  if (stage != null) {
    final stageManifest = buildStageManifest(
      stage: stage,
      verification: checked,
      archive: archiveJson,
    );
    final file = await writeStageManifest(
      stageRoot: Directory(stageRootPath!),
      target: target,
      manifest: stageManifest,
    );
    stdout.writeln('native_stt_manifest=${file.path}');
  }
  return 0;
}

/// Writes the reproducible archive of [sourceDirectory] to [archivePath].
Future<SttRuntimeArchive> _writeArchive({
  required String archivePath,
  required String sourceDirectory,
  required SttNativeTarget target,
}) async {
  final entries = <String, List<int>>{};
  for (final name in target.requiredLibraries) {
    entries['native/${target.nativeDirectory}/$name'] =
        await File('$sourceDirectory/$name').readAsBytes();
  }
  // The sherpa subtree is part of the payload for a build that links that
  // engine; its member names keep the loader-relative paths, which is why the
  // archive writer supports the ustar prefix field.
  if (sherpaEngineAvailable) {
    for (final relative in target.sherpaLibraries) {
      final path =
          '$sourceDirectory/${target.sherpaNativeSubdirectory}/$relative';
      final file = File(path);
      if (!file.existsSync()) continue;
      entries['native/${target.nativeDirectory}'
          '/${target.sherpaNativeSubdirectory}/$relative'] =
          await file.readAsBytes();
    }
  }
  final bytes = buildDeterministicTarGz(
    entries,
    epochSeconds: _sourceDateEpoch(),
  );
  final file = File(archivePath);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  // The recorded hash is derived from the bytes that were just written.
  return SttRuntimeArchive(
    path: file.path,
    sha256: sha256.convert(bytes).toString(),
    size: bytes.length,
    entries: entries.keys.toList()..sort(),
  );
}

int _sourceDateEpoch() {
  final raw = Platform.environment['SOURCE_DATE_EPOCH'];
  if (raw == null) return 0;
  final value = int.tryParse(raw);
  return value == null || value < 0 ? 0 : value;
}

void _printVerification(SttRuntimeVerification verification, String version) {
  final problems = verification.problems.isEmpty
      ? 'none'
      : verification.problems.join(',');
  stdout.writeln('native_stt_target=${verification.target.tag}');
  stdout.writeln('native_stt_dir=${verification.directory}');
  stdout.writeln('native_stt_pin_state=${verification.pinState.name}');
  stdout.writeln('native_stt_pinned=${verification.pinned}');
  stdout.writeln('native_stt_problems=$problems');
  if (verification.warnings.isNotEmpty) {
    stdout.writeln('native_stt_warnings=${verification.warnings.join(',')}');
  }
  // The relocatability evidence: a Linux library that does not record `$ORIGIN`
  // cannot find its siblings once the payload leaves the build tree, which no
  // hash and no architecture check can reveal.
  final names = verification.runPaths.keys.toList()..sort();
  for (final name in names) {
    final paths = verification.runPaths[name]!.isEmpty
        ? 'none'
        : verification.runPaths[name]!.join(':');
    stdout.writeln('native_stt_runpath_$name=$paths');
  }
  if (verification.ok) {
    final pin = verification.pinned ? 'pinned' : verification.pinState.name;
    stdout.writeln(
      'native stt verified: ${verification.directory} '
      '(whisper.cpp $version, ${verification.target.tag}, $pin)',
    );
  } else {
    stderr.writeln(
      'native stt verification failed for ${verification.target.tag}: '
      '${verification.problems.join(', ')}',
    );
  }
}

/// Prints the loader's answer for [directory] and reports whether it passed.
///
/// The check is skipped on hosts that cannot answer (not Linux, no `ldd`), and
/// it prints the skip so a log never looks like a pass it did not earn.
Future<bool> _printLoaderResolution(
  SttNativeTarget target,
  String directory,
) async {
  final check = await checkLoaderResolution(
    target: target,
    directory: directory,
  );
  if (check.skipped) {
    stdout.writeln('native_stt_ldd=skipped');
    return true;
  }
  for (final line in check.evidence) {
    stdout.writeln(line);
  }
  if (!check.ok) {
    stderr.writeln(
      'native stt runtime is not relocatable for ${check.target.tag}: '
      '${check.unresolved.join(', ')} did not resolve from outside $directory',
    );
  }
  return check.ok;
}

/// Prints the instructions the staged libraries actually require, and reports
/// whether the payload stays inside the baseline its target declares.
///
/// None of the other gates can answer this. A hash, a machine-architecture
/// header, and `ldd` all pass on a `-march=native` build, and that build then
/// dies with `SIGILL` on the first older CPU that runs it — v1.0.22 shipped
/// exactly that (`ggml_cpu_init+0x238`, `ILL_ILLOPC`, no `sve`/`i8mm` on the
/// host) and every gate stayed green. Only the disassembly names the
/// instructions, so the payload is disassembled instead of trusted.
///
/// The check is skipped — and says so — on hosts where it cannot apply. A lane
/// that declares itself the proof lane (`SANAD_STT_REQUIRE_NATIVE=1`, the CI
/// native-runtime jobs) turns a missing disassembler into a failure instead:
/// a guard that silently skips in CI is not a guard.
Future<bool> _printInstructionSets(
  SttNativeTarget target,
  String directory,
) async {
  final check = await checkInstructionSets(
    target: target,
    directory: directory,
    requireDisassembler: Platform.environment[_requireNativeVariable] == '1',
  );
  if (check.skipped) {
    stdout.writeln('native_stt_isa=skipped');
    return true;
  }
  for (final line in check.evidence) {
    stdout.writeln(line);
  }
  if (!check.ok) {
    if (check.forbidden.isNotEmpty) {
      final names = check.forbidden.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join(', ');
      stderr.writeln(
        'native stt runtime is not portable for ${check.target.tag}: '
        '$names is above the declared instruction-set baseline; rebuild with '
        'GGML_NATIVE=OFF so ggml uses its portable baseline',
      );
    }
    if (check.problems.isNotEmpty) {
      stderr.writeln(
        'native stt instruction-set guard could not run for '
        '${check.target.tag}: ${check.problems.join(', ')}',
      );
    }
  }
  return check.ok;
}

/// What the local architecture directory currently contains.
class _LocalState {
  const _LocalState({
    required this.missing,
    required this.foreignArchitecture,
    required this.checksumMismatches,
    required this.staleShimExports,
  });

  final List<String> missing;
  final List<String> foreignArchitecture;
  final List<String> checksumMismatches;

  /// Exports the bindings need that the installed shim does not carry.
  final List<String> staleShimExports;

  bool get isReady =>
      missing.isEmpty &&
      foreignArchitecture.isEmpty &&
      staleShimExports.isEmpty;

  /// Keep the old runtime only when all core binding names are present.
  bool get canKeepStale =>
      missing.isEmpty &&
      foreignArchitecture.isEmpty &&
      staleShimExports.isNotEmpty &&
      staleShimExports.every((name) => name.startsWith('sanad_whisper_vad_'));

  String describe() {
    if (!isReady) {
      if (missing.isNotEmpty) return missing.join(', ');
      if (foreignArchitecture.isNotEmpty) {
        return 'wrong architecture: ${foreignArchitecture.join(', ')}';
      }
      return 'stale shim: missing exports ${staleShimExports.join(', ')}';
    }
    return 'checksums only';
  }
}

Future<_LocalState> _localState(
  String directory,
  SttNativeTarget target,
  SttRuntimeManifest manifest,
) async {
  final missing = <String>[];
  final foreign = <String>[];
  final mismatches = <String>[];
  final staleShim = <String>[];
  final entry = manifest.entryFor(target);
  for (final name in target.requiredLibraries) {
    final path = '$directory/$name';
    final file = File(path);
    if (!file.existsSync()) {
      missing.add(name);
      continue;
    }
    // A leftover build for the other CPU architecture would be reported as
    // "ready" and then fail inside the daemon; treat it as absent.
    if (!nativeLibraryMatchesTarget(path, target)) {
      foreign.add(name);
      continue;
    }
    // A shim predating the current exports counts as missing, so the normal
    // rebuild/fetch path (atomic rename publish) replaces it.
    if (name == target.shimFileName) {
      staleShim.addAll(sttMissingShimExports(file.readAsBytesSync()));
    }
    final want = entry?[name];
    if (want is! String || want.length != 64) continue;
    if (await sha256OfFile(file) != want) mismatches.add(name);
  }
  return _LocalState(
    missing: missing,
    foreignArchitecture: foreign,
    checksumMismatches: mismatches,
    staleShimExports: staleShim,
  );
}

/// Downloads and extracts the pinned archive for [target].
///
/// Fails closed when the manifest does not pin the archive hash: an unverified
/// download would defeat the only check a binary-only install can offer.
Future<bool> _download({
  required _Options options,
  required String version,
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  required Directory nativeRoot,
  required _PreparationReport report,
}) async {
  report.stage = 'download';
  final request = sttArchiveRequest(
    target: target,
    manifest: manifest,
    whisperVersion: version,
    baseUrl: options.baseUrl,
    archiveName: options.archiveName,
    archiveUrl: options.archiveUrl,
  );
  if (request == null) {
    // One explicit message per precondition: a missing pin is a different
    // problem from an unusable URL, and both fail closed.
    report.fail('prerequisite_missing');
    if (manifest.archiveHashFor(target) == null) {
      stderr.writeln(
        'the manifest records no pinned archive hash for ${target.tag}; '
        'refusing to install an unverified download '
        '(record _archive in native/$sttRuntimeManifestFileName first)',
      );
    } else {
      stderr.writeln(
        'pass an HTTPS --archive-url with the published '
        'sanad-agent-runtime-*.tar.gz asset, or an HTTPS --base-url together '
        'with --archive-name; neither is inferred from the whisper.cpp version',
      );
    }
    return false;
  }
  final workspace = Directory.systemTemp.createTempSync('sanad-stt-download-');
  final tmp = File('${workspace.path}/${request.fileName}');
  try {
    stdout.writeln('downloading ${request.url}');
    final curl = Process.runSync('curl', ['-fL', request.url, '-o', tmp.path]);
    if (curl.exitCode != 0) {
      report.fail('download_failed');
      stderr.writeln('download failed: ${curl.stderr}');
      return false;
    }
    if (await sha256OfFile(tmp) != request.sha256) {
      report.fail('checksum_mismatch');
      stderr.writeln('archive checksum mismatch for ${request.fileName}');
      return false;
    }
    final staging = Directory('${nativeRoot.path}/${target.nativeDirectory}.tmp');
    if (staging.existsSync()) staging.deleteSync(recursive: true);
    staging.createSync(recursive: true);
    final tar = Process.runSync('tar', ['-xzf', tmp.path, '-C', staging.path]);
    if (tar.exitCode != 0) {
      report.fail('extract_failed');
      stderr.writeln('extract failed: ${tar.stderr}');
      staging.deleteSync(recursive: true);
      return false;
    }
    // Archives carry the `native/<tag>/` prefix; accept a flat layout too so an
    // older hand-made archive still installs into the right directory.
    final extracted = Directory('${staging.path}/native/${target.nativeDirectory}');
    final source = extracted.existsSync() ? extracted.path : staging.path;
    final checked = await verifySttRuntime(
      nativeRoot: nativeRoot,
      target: target,
      manifest: manifest,
      requireManifestEntry: false,
      requirePinnedHashes: true,
      directoryPath: source,
    );
    if (!checked.ok) {
      report.fail('verification_failed');
      stderr.writeln(
        'downloaded runtime failed verification: ${checked.problems.join(', ')}',
      );
      staging.deleteSync(recursive: true);
      return false;
    }
    if (!_publish(source, '${nativeRoot.path}/${target.nativeDirectory}')) {
      report.fail('publish_failed');
      staging.deleteSync(recursive: true);
      return false;
    }
    if (staging.existsSync()) staging.deleteSync(recursive: true);
    stdout.writeln('installed into ${nativeRoot.path}/${target.nativeDirectory}');
    return true;
  } finally {
    if (workspace.existsSync()) workspace.deleteSync(recursive: true);
  }
}

/// Swaps [staging] into [directory] with a recoverable two-rename exchange.
///
/// The old directory is renamed aside and the new one renamed in, so this is a
/// two-syscall swap rather than one atomic exchange: `native/<tag>` is briefly
/// absent between the renames, and a true windowless swap would need a
/// platform-specific primitive such as `renameatx_np(RENAME_SWAP)`. A failure
/// puts the previous directory back, so the daemon never keeps a half-published
/// runtime; every step that can throw is inside the handler, which is what
/// turns an unexpected filesystem error into a bounded failure instead of an
/// uncaught stack trace with a leftover `.tmp` directory.
bool _publish(String staging, String directory) {
  final target = Directory(directory);
  final previous = Directory('$directory.old');
  final hadPrevious = target.existsSync();
  try {
    if (previous.existsSync()) previous.deleteSync(recursive: true);
    if (hadPrevious) target.renameSync(previous.path);
    Directory(staging).renameSync(directory);
  } on FileSystemException catch (error) {
    var restored = true;
    if (hadPrevious && !target.existsSync() && previous.existsSync()) {
      try {
        previous.renameSync(directory);
      } on FileSystemException catch (restoreError) {
        restored = false;
        stderr.writeln('restoring $directory failed: ${restoreError.message}');
      }
    }
    stderr.writeln(
      'publishing $directory failed: ${error.message}'
      '${restored ? '' : '; the previous runtime is kept at ${previous.path}'}',
    );
    return false;
  }
  try {
    if (previous.existsSync()) previous.deleteSync(recursive: true);
  } on FileSystemException catch (error) {
    // The swap already committed; a stale `.old` directory is not a failure.
    stderr.writeln('removing ${previous.path} failed: ${error.message}');
  }
  return true;
}

/// First usable whisper.cpp checkout near the agent folder, if any.
///
/// Walks up from the agent folder because a dev checkout may live in the main
/// repository while the agent runs from a worktree.
String? _discoverWhisperSource() {
  const names = [
    'refrence_projects/whisper.cpp',
    'reference_projects/whisper.cpp',
    '.whisper.cpp',
    'whisper.cpp',
  ];
  var dir = Directory.current.absolute;
  for (var depth = 0; depth < 5; depth++) {
    for (final name in names) {
      final candidate = Directory('${dir.path}/$name');
      if (candidate.existsSync() &&
          File('${candidate.path}/CMakeLists.txt').existsSync()) {
        return candidate.path;
      }
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
  if (home.isNotEmpty) {
    final candidate = Directory('$home/whisper.cpp');
    if (candidate.existsSync() &&
        File('${candidate.path}/CMakeLists.txt').existsSync()) {
      return candidate.path;
    }
  }
  return null;
}

/// Builds whisper.cpp for [target] and publishes the result atomically.
Future<bool> _build(
  String whisperSrc, {
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  required Directory nativeRoot,
  required String version,
  required _PreparationReport report,
}) async {
  report.stage = 'build';
  if (!Directory(whisperSrc).existsSync()) {
    report.fail('prerequisite_missing');
    stderr.writeln('whisper source not found at $whisperSrc');
    return false;
  }
  var hasCmake = false;
  try {
    hasCmake = Process.runSync('cmake', ['--version']).exitCode == 0;
  } on ProcessException {
    // A host without CMake must reach the same fallback as a failed check.
  }
  if (!hasCmake) {
    report.fail('prerequisite_missing');
    stderr.writeln('cmake is not installed');
    return false;
  }
  stdout.writeln(
    'building whisper.cpp for ${target.tag} from $whisperSrc '
    '(this takes a few minutes)',
  );
  final staging = '${nativeRoot.path}/${target.nativeDirectory}.tmp';
  final stagingDir = Directory(staging);
  if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
  final ProcessResult result;
  if (Platform.isWindows) {
    result = Process.runSync(
      'powershell',
      sttWindowsBuilderArguments(
        target: target,
        whisperSource: whisperSrc,
        outputDirectory: staging,
      ),
    );
  } else {
    result = Process.runSync(
      'bash',
      sttPosixBuilderArguments(
        target: target,
        whisperSource: whisperSrc,
        outputDirectory: staging,
      ),
      environment: {'GGML_METAL': target.usesMetal ? 'ON' : 'OFF'},
    );
  }
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  if (result.exitCode != 0) {
    report.fail('build_failed');
    _discard(stagingDir);
    return false;
  }
  // The builder enforces this immediately, but the tool is the boundary that
  // stages and publishes: a cache that does not record the portable baseline
  // means the flag never reached ggml, so the produced libraries are compiled
  // for whatever CPU built them. Refuse them here rather than publish a runtime
  // that traps on the floor its directory name claims.
  final cacheFile = File('$whisperSrc/build/CMakeCache.txt');
  final cacheProblem = sttGgmlNativeCacheProblem(
    target: target,
    cache: cacheFile.existsSync() ? cacheFile.readAsStringSync() : '',
  );
  if (cacheProblem != null) {
    stderr.writeln(
      'refusing the ${target.tag} build: $cacheProblem '
      '(${cacheFile.path})',
    );
    _discard(stagingDir);
    return false;
  }
  // A partially built or cross-architecture folder would be published as
  // "ready" and then fail to load in the daemon, so refuse to swap it in.
  final built = await verifySttRuntime(
    nativeRoot: nativeRoot,
    target: target,
    manifest: manifest,
    requireManifestEntry: false,
    directoryPath: staging,
  );
  if (!built.ok) {
    report.fail('verification_failed');
    stderr.writeln(
      'build produced an unusable runtime for ${target.tag}: '
      '${built.problems.join(', ')}',
    );
    _discard(stagingDir);
    return false;
  }
  if (built.warnings.isNotEmpty) {
    stdout.writeln('build warnings: ${built.warnings.join(', ')}');
  }
  if (!_publish(staging, '${nativeRoot.path}/${target.nativeDirectory}')) {
    report.fail('publish_failed');
    _discard(stagingDir);
    return false;
  }
  stdout.writeln(
    'built: ${nativeRoot.path}/${target.nativeDirectory} '
    '(whisper.cpp $version, ${target.tag})',
  );
  return true;
}

void _discard(Directory staging) {
  if (staging.existsSync()) staging.deleteSync(recursive: true);
}

class _PreparationReport {
  /// The stage the attempt is in: `inspect`, `download`, `build`, `verify`,
  /// `ready`.
  String stage = 'inspect';

  /// The first blocking cause, if any.
  ///
  /// First wins on purpose: the earliest failure is the root cause, while every
  /// later one is a consequence of the channel it already lost.
  String? failure;

  void fail(String code) {
    failure ??= code;
  }

  /// Prints the terminal machine keys a launcher, CI log, or issue report reads.
  ///
  /// They are one line each and always printed, because the alternative is
  /// prose no caller can act on: `native_stt_stage` names the stage that
  /// stopped, `native_stt_failure` the typed cause, and `native_stt_result` the
  /// outcome. `sanad-dev` turns the same three values into its one diagnostic
  /// line.
  void printOutcome({required bool succeeded}) {
    final result = _staleKept ? 'stale_kept' : (succeeded ? 'ready' : 'failed');
    stdout.writeln('native_stt_stage=$stage');
    stdout.writeln('native_stt_result=$result');
    final cause = failure;
    if (!_staleKept && cause != null) stdout.writeln('native_stt_failure=$cause');
  }

  bool _staleKept = false;

  void keepStale() {
    _staleKept = true;
    stdout.writeln('Native dictation works, live text needs a rebuild.');
  }
}

class _Options {
  const _Options({
    required this.force,
    required this.background,
    required this.verify,
    required this.baseUrl,
    required this.whisperSrc,
    required this.stageDirectory,
    required this.archiveDirectory,
    required this.archiveName,
    required this.archiveUrl,
    required this.expectTarget,
    required this.error,
  });

  factory _Options.parse(List<String> args) {
    var force = false;
    var background = false;
    var verify = false;
    String? baseUrl;
    String? whisperSrc;
    String? stageDirectory;
    String? archiveDirectory;
    String? archiveName;
    String? archiveUrl;
    String? expectTarget;
    String? error;
    const valueFlags = {
      '--base-url',
      '--whisper-src',
      '--stage',
      '--archive',
      '--archive-name',
      '--archive-url',
      '--expect-target',
    };
    for (var index = 0; index < args.length; index++) {
      final argument = args[index];
      String? value;
      if (valueFlags.contains(argument)) {
        if (index + 1 >= args.length) {
          error = 'missing value for $argument\n$_usage';
          break;
        }
        value = args[++index];
      }
      switch (argument) {
        case '--force':
          force = true;
        case '--background':
          background = true;
        case '--verify':
          verify = true;
        case '--base-url':
          baseUrl = value;
        case '--whisper-src':
          whisperSrc = value;
        case '--stage':
          stageDirectory = value;
        case '--archive':
          archiveDirectory = value;
        case '--archive-name':
          if (value == null ||
              value.isEmpty ||
              value.contains('/') ||
              value.contains('\\')) {
            error = 'invalid value for --archive-name\n$_usage';
          } else {
            archiveName = value;
          }
        case '--archive-url':
          final parsed = value == null ? null : Uri.tryParse(value);
          if (value == null ||
              !value.endsWith('.tar.gz') ||
              parsed == null ||
              parsed.scheme != 'https' ||
              parsed.host.isEmpty) {
            error =
                'invalid value for --archive-url '
                '(an HTTPS *.tar.gz URL is required)\n$_usage';
          } else {
            archiveUrl = value;
          }
        case '--expect-target':
          expectTarget = value;
        default:
          error = 'unknown option: $argument\n$_usage';
      }
      if (error != null) break;
    }
    return _Options(
      force: force,
      background: background,
      verify: verify,
      baseUrl: baseUrl ?? Platform.environment['SANAD_STT_BASE_URL'],
      whisperSrc: whisperSrc ?? Platform.environment['WHISPER_CPP_SRC'],
      stageDirectory: stageDirectory,
      archiveDirectory: archiveDirectory,
      archiveName: archiveName,
      archiveUrl: archiveUrl,
      expectTarget: expectTarget,
      error: error,
    );
  }

  final bool force;
  final bool background;
  final bool verify;
  final String? baseUrl;
  final String? whisperSrc;
  final String? stageDirectory;
  final String? archiveDirectory;
  final String? archiveName;
  final String? archiveUrl;
  final String? expectTarget;
  final String? error;

  /// True when the run only inspects or packages an existing runtime.
  bool get inspectsOnly =>
      verify || stageDirectory != null || archiveDirectory != null;
}

const String _usage = 'usage: fvm dart run tool/ensure_native_stt.dart '
    '[--force] [--background] [--verify] [--expect-target <platform-arch>] [--stage <dir>] '
    '[--archive <dir>] [--archive-name <file.tar.gz>] [--base-url <url>] '
    '[--archive-url <url>] [--whisper-src <whisper.cpp>]';
