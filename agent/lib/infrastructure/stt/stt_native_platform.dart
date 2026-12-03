/// Platform, architecture, and on-disk layout of the native dictation runtime.
///
/// The whisper.cpp shim (`libsanad_whisper`) and its ggml siblings are build
/// products of one OS **and** one CPU architecture. Everything that names them
/// therefore lives here, so the daemon loader, `tool/ensure_native_stt.dart`,
/// and the packaging steps cannot disagree:
///
///   * the platform tag (`macos-arm64`, `macos-x64`, `windows-x64`, …) is the
///     same string used as `agent/native/<tag>/`, as the `checksums.json`
///     artifact key, and as the staged runtime directory name;
///   * the architecture comes from [Abi.current], never from a substring of
///     `Platform.version`, because a version string is not an architecture;
///   * macOS Intel is a first-class target: it uses the same dylib family as
///     Apple Silicon but ships the CPU baseline (no Metal library);
///   * the pre-qualification `agent/native/macos/` directory remains readable
///     only for Apple Silicon, where it was the only directory that could ever
///     hold those artifacts.
///
/// This library is deliberately pure Dart with no Flutter import: the agent
/// daemon, the release tools, and the tests all consume it.
library;

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

/// Operating system a native dictation runtime is built for.
enum SttNativeOs { macos, windows, linux }

/// CPU architecture a native dictation runtime is built for.
enum SttNativeCpu { x64, arm64 }

/// One OS + architecture pair the local dictation runtime can be built for.
class SttNativeTarget {
  const SttNativeTarget._(this.os, this.cpu);

  final SttNativeOs os;
  final SttNativeCpu cpu;

  static const SttNativeTarget macosArm64 = SttNativeTarget._(
    SttNativeOs.macos,
    SttNativeCpu.arm64,
  );
  static const SttNativeTarget macosX64 = SttNativeTarget._(
    SttNativeOs.macos,
    SttNativeCpu.x64,
  );
  static const SttNativeTarget windowsX64 = SttNativeTarget._(
    SttNativeOs.windows,
    SttNativeCpu.x64,
  );
  static const SttNativeTarget windowsArm64 = SttNativeTarget._(
    SttNativeOs.windows,
    SttNativeCpu.arm64,
  );
  static const SttNativeTarget linuxX64 = SttNativeTarget._(
    SttNativeOs.linux,
    SttNativeCpu.x64,
  );
  static const SttNativeTarget linuxArm64 = SttNativeTarget._(
    SttNativeOs.linux,
    SttNativeCpu.arm64,
  );

  /// Every target the runtime is buildable for.
  static const List<SttNativeTarget> values = [
    macosArm64,
    macosX64,
    windowsX64,
    windowsArm64,
    linuxX64,
    linuxArm64,
  ];

  /// The target for [abi], or null when the runtime does not exist for it.
  static SttNativeTarget? tryFromAbi(Abi abi) {
    // Identity comparison is the documented way to read `Abi.current()`.
    if (abi == Abi.macosArm64) return macosArm64;
    if (abi == Abi.macosX64) return macosX64;
    if (abi == Abi.windowsX64) return windowsX64;
    if (abi == Abi.windowsArm64) return windowsArm64;
    if (abi == Abi.linuxX64) return linuxX64;
    if (abi == Abi.linuxArm64) return linuxArm64;
    return null;
  }

  /// [tryFromAbi] for the running process, or null when it is unsupported.
  ///
  /// A build that reports an ABI this class cannot map (an exotic target, or a
  /// stubbed `dart:ffi` in a test harness) yields null instead of throwing, so
  /// readiness can report "unsupported" rather than fail the daemon.
  static SttNativeTarget? tryCurrent() {
    try {
      return tryFromAbi(Abi.current());
    } on Object {
      return null;
    }
  }

  /// [tryFromAbi] for the running process, throwing when unsupported.
  static SttNativeTarget fromAbi(Abi abi) {
    final target = tryFromAbi(abi);
    if (target == null) {
      throw UnsupportedError(
        'no native dictation runtime target for $abi',
      );
    }
    return target;
  }

  String get osName => switch (os) {
    SttNativeOs.macos => 'macos',
    SttNativeOs.windows => 'windows',
    SttNativeOs.linux => 'linux',
  };

  String get cpuName => switch (cpu) {
    SttNativeCpu.x64 => 'x64',
    SttNativeCpu.arm64 => 'arm64',
  };

  /// Canonical tag: `macos-x64`, `macos-arm64`, `windows-x64`, …
  ///
  /// One string names the platform everywhere: the native directory, the
  /// `checksums.json` artifact key, and the staged release directory.
  String get tag => '$osName-$cpuName';

  /// Directory name under `agent/native/` that holds this target's runtime.
  String get nativeDirectory => tag;

  /// Read-only compatibility directory used before directories were
  /// architecture-qualified.
  ///
  /// Only Apple Silicon may use it: `agent/native/macos/` was populated by
  /// arm64 builds exclusively, so accepting it cannot select a foreign slice.
  /// Linux and Windows had no such guarantee, and their unqualified directory
  /// could hold either architecture.
  String? get legacyNativeDirectory {
    if (os == SttNativeOs.macos && cpu == SttNativeCpu.arm64) return 'macos';
    return null;
  }

  /// Probe order for this target: canonical directory first, then the bounded
  /// legacy alias.
  List<String> get nativeDirectoryNames => [
    nativeDirectory,
    ?legacyNativeDirectory,
  ];

  /// File name of the shim the daemon opens through `dart:ffi`.
  String get shimFileName => switch (os) {
    SttNativeOs.macos => 'libsanad_whisper.dylib',
    SttNativeOs.windows => 'sanad_whisper.dll',
    SttNativeOs.linux => 'libsanad_whisper.so',
  };

  /// True when the runtime exists for this target at all.
  ///
  /// The local engine is CPU-baseline everywhere; Apple Silicon additionally
  /// builds the Metal backend. Intel macOS is therefore supported, but without
  /// a GPU backend.
  bool get dictationSupported => true;

  /// Metal is an Apple Silicon build product; every other target is CPU-only.
  bool get usesMetal => os == SttNativeOs.macos && cpu == SttNativeCpu.arm64;

  /// Libraries the daemon needs beside the shim, in manifest order.
  List<String> get requiredLibraries => switch (os) {
    SttNativeOs.macos => usesMetal
        ? _macosMetalLibraries
        : _macosLibraries,
    SttNativeOs.windows => _windowsLibraries,
    SttNativeOs.linux => _linuxLibraries,
  };

  /// Directory name under `native/<tag>/` that holds the sherpa-onnx runtime.
  ///
  /// It is a separate subdirectory because `package:sherpa_onnx` is given a
  /// directory and appends its own per-platform relative path to it (see
  /// [sherpaLibraries]); keeping the whisper shim flat beside it means the
  /// whisper loader is untouched.
  String get sherpaNativeSubdirectory => 'sherpa';

  /// Files `package:sherpa_onnx` opens inside [sherpaNativeSubdirectory],
  /// relative to that directory, in the order the loader probes them.
  ///
  /// These are the exact strings `loadDylib()` in sherpa_onnx 2.0.1 appends to
  /// the directory it is handed, so the packaged layout and the loader cannot
  /// disagree. The macOS entry is the xcframework path the library hard-codes.
  List<String> get sherpaLibraries => switch (os) {
    SttNativeOs.macos => const [
      'sherpa_onnx_macos/sherpa-onnx.xcframework/macos-arm64_x86_64/'
          'libsherpa-onnx-c-api.dylib',
    ],
    SttNativeOs.windows => const [
      'sherpa-onnx-c-api.dll',
      'onnxruntime.dll',
    ],
    SttNativeOs.linux => const [
      'libsherpa-onnx-c-api.so',
      'libonnxruntime.so',
    ],
  };

  /// CMake architecture for a macOS build, or null when the platform does not
  /// take one (Linux and Windows build for the host toolchain).
  String? get cmakeArchitecture => os == SttNativeOs.macos
      ? (cpu == SttNativeCpu.x64 ? 'x86_64' : 'arm64')
      : null;

  /// Minimum macOS version the runtime is built for.
  ///
  /// Matches the shipped Client's own floor (`client/macos/Podfile`), so the
  /// dylibs load on every macOS the Intel and Apple Silicon Client can run on
  /// instead of inheriting the newer build runner's SDK default.
  String? get macosDeploymentTarget =>
      os == SttNativeOs.macos ? macosMinimumDeploymentTarget : null;

  /// Version recorded by [macosDeploymentTarget]; also the value the build
  /// scripts receive when they are invoked from the tool.
  static const String macosMinimumDeploymentTarget = '12.0';

  @override
  String toString() => 'SttNativeTarget($tag)';
}

/// Apple Silicon dylibs: Metal backend included, unchanged from the original
/// Apple Silicon delivery.
const List<String> _macosLibraries = [
  'libsanad_whisper.dylib',
  'libwhisper.1.dylib',
  'libggml.0.dylib',
  'libggml-base.0.dylib',
  'libggml-cpu.0.dylib',
  'libggml-blas.0.dylib',
];

/// Apple Silicon with the Metal backend library.
const List<String> _macosMetalLibraries = [
  ..._macosLibraries,
  'libggml-metal.0.dylib',
];

const List<String> _windowsLibraries = [
  'sanad_whisper.dll',
  'whisper.dll',
  'ggml.dll',
  'ggml-base.dll',
  'ggml-cpu.dll',
];

const List<String> _linuxLibraries = [
  'libsanad_whisper.so',
  'libwhisper.so.1',
  'libggml.so.0',
  'libggml-base.so.0',
  'libggml-cpu.so.0',
];

/// Name of the marker `tool/ensure_native_stt.dart` writes while it builds or
/// downloads, so readiness can report "preparing" instead of "missing".
const String sttPreparingMarkerName = '.stt-preparing';

/// How long one preparing marker is trusted as evidence of a running attempt.
///
/// The marker is removed when the tool finishes, so its age is only used to
/// expire the marker a killed attempt left behind. Every consumer — readiness,
/// the tool's own single-flight guard, and the development launcher — reads this
/// one value, so an attempt can never be "running" for one of them and "stale"
/// for another.
const Duration sttPreparingMarkerMaxAge = Duration(minutes: 30);

/// Upper bound of the durable preparation log.
///
/// The log keeps the attempt that produced the current state. When a previous
/// attempt pushed it past this bound, the next writer resets it to
/// [sttPreparationLogResetHeader] instead of appending to an unbounded file.
const int sttPreparationLogLimitBytes = 1024 * 1024;

/// Durable attempt log inside the native root.
///
/// Every writer — the acquisition tool, the development launcher, the platform
/// wrappers, and this package — appends to this one file, and none of them may
/// discard it: it is the only record a failed or interrupted attempt leaves.
const String sttPreparationLogFileName = '.stt-prepare.log';

/// First line of a preparation log that was reset for exceeding its bound.
const String sttPreparationLogResetHeader =
    '# native dictation preparation log reset: the previous attempt exceeded ';

/// Readiness reason for an attempt that ran and failed.
///
/// It is deliberately distinct from the two neighbouring facts: a runtime that
/// was never installed needs an acquisition, a packaged install that failed needs
/// a verified re-download, and this one needs the attempt's own diagnosis. The
/// precise cause stays in the durable log; the code is what the Client
/// localizes.
const String sttPreparationFailedReason = 'native_runtime_prepare_failed';

/// Terminal keys the acquisition tool prints as its verdict.
///
/// `tool/ensure_native_stt.dart` is the only writer of these keys and
/// `scripts/sanad-dev` already reads them; the daemon reads the same three from
/// the durable log so a preparation a user started can never end unobserved.
const String sttPreparationStageKey = 'native_stt_stage';
const String sttPreparationResultKey = 'native_stt_result';
const String sttPreparationFailureKey = 'native_stt_failure';

/// Result value of an attempt that ended without a usable runtime.
const String sttPreparationFailedResult = 'failed';

/// How much of the durable log one projection reads.
///
/// The verdict is the last thing an attempt writes, so its tail is enough. The
/// whole file is bounded at [sttPreparationLogLimitBytes]; reading a fixed tail
/// keeps a `status` request independent of that bound.
const int sttPreparationOutcomeTailBytes = 4096;

/// The terminal verdict of the most recent acquisition attempt.
///
/// Every field is the raw value the tool printed, never a sentence: readiness
/// reports [sttPreparationFailedReason] and the log keeps the detail.
class SttPreparationOutcome {
  const SttPreparationOutcome({this.stage, this.result, this.failure});

  /// The stage that produced the verdict, when the attempt printed one.
  final String? stage;

  /// `ready`, `failed`, or `busy`.
  final String? result;

  /// The typed cause, only when [result] is `failed`.
  final String? failure;

  bool get failed => result == sttPreparationFailedResult;

  @override
  String toString() =>
      'SttPreparationOutcome(stage=$stage, result=$result, failure=$failure)';
}

/// Root directories that may hold the durable preparation log, in probe order.
///
/// The tool writes its log in the native root of the checkout or install it runs
/// in, which is not always the directory this process picks for its own runtime:
/// a source run executes a Dart VM from the SDK, so `native/` beside the Agent's
/// working directory is where the attempt lands while `<exe dir>/native/` is
/// where a released Agent keeps its runtime. Readiness probes the same roots the
/// preparing marker already uses, so an attempt can never be visible to one and
/// invisible to the other.
List<Directory> sttPreparationLogRoots({
  String? executableDirectory,
  String? workingDirectory,
}) {
  final executable =
      executableDirectory ?? File(Platform.resolvedExecutable).parent.path;
  final working = workingDirectory ?? Directory.current.path;
  return [
    for (final path in <String>{
      '$executable/native',
      '$executable/../native',
      '$working/native',
      '$working/agent/native',
    })
      Directory(path),
  ];
}

/// The newest terminal verdict recorded in [nativeRoot]'s durable log, or null.
///
/// A projection, not a state file: the log every writer already appends to *is*
/// the record, so reading it adds no second source of truth and no watcher. Only
/// the newest verdict is returned, because it is the only one that describes what
/// the last attempt did; a `ready` verdict means the disk fact decides again.
SttPreparationOutcome? sttPreparationOutcome(
  Directory nativeRoot, {
  int tailBytes = sttPreparationOutcomeTailBytes,
}) {
  final file = File('${nativeRoot.path}/$sttPreparationLogFileName');
  RandomAccessFile? handle;
  try {
    if (!file.existsSync()) return null;
    final length = file.lengthSync();
    if (length == 0) return null;
    final window = tailBytes < length ? tailBytes : length;
    handle = file.openSync();
    handle.setPositionSync(length - window);
    final text = utf8.decode(
      handle.readSync(window),
      allowMalformed: true,
    );
    final lines = text.split('\n');
    // A window that starts mid-file starts mid-line, and a fragment can never be
    // read as a key: dropping it is what keeps a truncated read honest.
    if (window < length) lines.removeAt(0);
    return _parsePreparationOutcome(lines);
  } on FileSystemException {
    return null;
  } finally {
    handle?.closeSync();
  }
}

/// Parses the newest verdict out of [lines], tolerating both key orders.
///
/// `busy` is written result-first while a terminal attempt is written
/// stage-first, so the stage is searched on both sides of the result instead of
/// assuming one layout.
SttPreparationOutcome? _parsePreparationOutcome(List<String> lines) {
  String? result;
  int? index;
  for (var i = lines.length - 1; i >= 0; i--) {
    final value = _preparationValue(lines[i], sttPreparationResultKey);
    if (value != null) {
      result = value;
      index = i;
      break;
    }
  }
  if (index == null || result == null) return null;
  String? stage;
  for (var i = index - 1; i >= 0 && i >= index - 4; i--) {
    stage = _preparationValue(lines[i], sttPreparationStageKey);
    if (stage != null) break;
  }
  for (var i = index + 1; stage == null && i < lines.length && i <= index + 4; i++) {
    stage = _preparationValue(lines[i], sttPreparationStageKey);
  }
  String? failure;
  for (var i = index + 1; i < lines.length && i <= index + 4; i++) {
    failure = _preparationValue(lines[i], sttPreparationFailureKey);
    if (failure != null) break;
  }
  for (var i = index - 1; failure == null && i >= 0 && i >= index - 4; i--) {
    failure = _preparationValue(lines[i], sttPreparationFailureKey);
  }
  return SttPreparationOutcome(
    stage: stage,
    result: result,
    failure: failure,
  );
}

/// The value of one `key=value` line, or null when the line is not that key.
String? _preparationValue(String line, String key) {
  final trimmed = line.trim();
  if (!trimmed.startsWith('$key=')) return null;
  final value = trimmed.substring(key.length + 1).trim();
  return value.isEmpty ? null : value;
}

/// The libraries of [target]'s set that are absent beside [shimPath].
///
/// [SttNativeTarget.requiredLibraries] includes the shim itself, so an empty
/// result means the whole runtime is installed in one directory — which is the
/// only layout the loader can resolve, since every member carries its own
/// `$ORIGIN` search path.
List<String> missingLibrariesBeside(String shimPath, SttNativeTarget target) {
  final directory = File(shimPath).parent.path;
  return [
    for (final name in target.requiredLibraries)
      if (!File('$directory${Platform.pathSeparator}$name').existsSync()) name,
  ];
}

/// True when [nativeRoot] holds a preparing marker young enough to mean that
/// an acquisition attempt is still running.
///
/// A future timestamp counts as fresh: a clock that moved backwards must never
/// turn a live attempt into a second concurrent one, and the bound expires it
/// like any other stale marker.
///
/// A marker that names a process which is provably gone expires immediately.
/// That is the safe repair for the attempt a killed launcher left behind: the
/// claim is never replaced while its owner could still be running, and a dead
/// claim can never block retries for the full window.
bool sttPreparationInFlight(Directory nativeRoot, {DateTime? now}) {
  final marker = File('${nativeRoot.path}/$sttPreparingMarkerName');
  if (!marker.existsSync()) return false;
  try {
    final age = (now ?? DateTime.now()).difference(marker.lastModifiedSync());
    if (age >= sttPreparingMarkerMaxAge) return false;
    final owner = sttPreparationMarkerOwner(nativeRoot);
    if (owner != null && !_processAlive(owner)) return false;
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Process id recorded in [nativeRoot]'s preparing marker, or null.
///
/// The marker body is the owner's pid. A marker written before that rule (an
/// ISO timestamp) yields null, which every caller reads as "unknown owner" and
/// therefore as live: an unreadable claim must never be cleared by guesswork.
int? sttPreparationMarkerOwner(Directory nativeRoot) {
  final marker = File('${nativeRoot.path}/$sttPreparingMarkerName');
  try {
    if (!marker.existsSync()) return null;
    final first = marker.readAsStringSync().trim().split(RegExp(r'\s+')).first;
    return int.tryParse(first);
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Claims [nativeRoot]'s preparing marker for [pid] without ever replacing a
/// live claim.
///
/// Returns false when another attempt still holds it. The claim is one atomic
/// exclusive create, so two attempts starting in the same instant cannot both
/// proceed and stage the same runtime directory; the loser reports `busy`. An
/// existing claim is only taken over when it is expired or its owner is gone
/// ([sttPreparationInFlight]), and [force] is the deliberate override for a
/// claim whose owner is alive but stuck.
bool sttClaimPreparation(
  Directory nativeRoot, {
  required int pid,
  bool force = false,
}) {
  final marker = File('${nativeRoot.path}/$sttPreparingMarkerName');
  try {
    marker.parent.createSync(recursive: true);
  } on FileSystemException {
    // A read-only checkout cannot mark, and readiness then reports "missing"
    // for the few minutes the attempt takes. Nothing to claim, nothing to lose.
    return true;
  }
  if (force) sttClearPreparationMarker(nativeRoot);
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      marker.createSync(exclusive: true);
      marker.writeAsStringSync('$pid', flush: true);
      return true;
    } on FileSystemException {
      if (sttPreparationInFlight(nativeRoot)) return false;
      sttClearPreparationMarker(nativeRoot);
    }
  }
  return false;
}

/// Removes [nativeRoot]'s preparing marker, if any.
void sttClearPreparationMarker(Directory nativeRoot) {
  try {
    final marker = File('${nativeRoot.path}/$sttPreparingMarkerName');
    if (marker.existsSync()) marker.deleteSync();
  } on FileSystemException {
    // A marker that survives expires by age, so this stays best-effort.
  }
}

/// Resets [nativeRoot]'s preparation log when it exceeds its bound.
///
/// Called before an attempt starts, so the log holds at most one attempt's
/// output plus the header. The write is done here rather than by the shell
/// redirect that follows, because that redirect has already opened the file. A
/// live attempt's log is never touched: its owner is still writing to it.
void resetBoundedSttPreparationLog(Directory nativeRoot) {
  final log = File('${nativeRoot.path}/$sttPreparationLogFileName');
  try {
    if (!log.existsSync() || log.lengthSync() <= sttPreparationLogLimitBytes) {
      return;
    }
    if (sttPreparationInFlight(nativeRoot)) return;
    log.writeAsStringSync(
      '$sttPreparationLogResetHeader$sttPreparationLogLimitBytes bytes\n',
      flush: true,
    );
  } on FileSystemException {
    // A log that cannot be bounded must not stop the attempt.
  }
}

/// True when [pid] is still running.
///
/// Unknown answers count as alive: clearing a claim whose owner might still be
/// staging a runtime is the one outcome that corrupts a build.
bool _processAlive(int pid) {
  if (pid <= 0) return false;
  try {
    if (Platform.isWindows) {
      final result = Process.runSync(
        'tasklist',
        ['/FI', 'PID eq $pid', '/NH', '/FO', 'CSV'],
        runInShell: true,
      );
      return '${result.stdout}'.contains('"$pid"');
    }
    final result = Process.runSync('/bin/sh', ['-c', 'kill -0 $pid']);
    return result.exitCode == 0;
  } on Object {
    return true;
  }
}

/// Absolute candidate paths for the shim, in probe order.
///
/// The packaged layout puts `native/<tag>/` beside the executable; a source
/// checkout keeps it under `agent/native/<tag>/`. For every location the
/// canonical architecture-qualified directory is probed before the bounded
/// Apple Silicon legacy alias.
List<String> nativeLibraryCandidates({
  required SttNativeTarget target,
  required String executableDirectory,
  required String workingDirectory,
  String? overridePath,
}) {
  final override = overridePath?.trim() ?? '';
  if (override.isNotEmpty) return [override];
  final locations = <String>{
    executableDirectory,
    '$executableDirectory/..',
    workingDirectory,
    '$workingDirectory/agent',
  };
  return [
    for (final location in locations)
      for (final directory in target.nativeDirectoryNames)
        '$location/native/$directory/${target.shimFileName}',
  ];
}

/// Candidate locations of the "preparing" marker, in probe order.
///
/// The marker lives in the native root (`native/.stt-preparing`) because the
/// tool writes it before the architecture directory exists. The per-directory
/// form stays in the list so a checkout that already has a marker there keeps
/// reporting "preparing".
List<String> preparingMarkerCandidates({
  required SttNativeTarget target,
  required String executableDirectory,
  required String workingDirectory,
}) {
  final roots = <String>{
    '$executableDirectory/native',
    '$executableDirectory/../native',
    '$workingDirectory/native',
    '$workingDirectory/agent/native',
  };
  return [
    for (final root in roots) '$root/$sttPreparingMarkerName',
    for (final root in roots)
      for (final directory in target.nativeDirectoryNames)
        '$root/$directory/$sttPreparingMarkerName',
  ];
}

/// Executable format of a native library.
enum SttNativeBinaryFormat { machO, elf, pe, unknown }

/// What a native library file says about itself.
class SttNativeBinaryInfo {
  const SttNativeBinaryInfo({
    required this.format,
    this.cpus = const {},
    this.minimumMacOsVersion,
  });

  final SttNativeBinaryFormat format;

  /// Architectures present in the file (both slices for a universal binary).
  final Set<SttNativeCpu> cpus;

  /// Minimum macOS version, when the file records one.
  final String? minimumMacOsVersion;

  bool supports(SttNativeCpu cpu) => cpus.contains(cpu);

  bool get isRecognized => format != SttNativeBinaryFormat.unknown;

  @override
  String toString() =>
      'SttNativeBinaryInfo(${format.name}, '
      '${cpus.map((cpu) => cpu.name).join('+')}, '
      'minMacOS=$minimumMacOsVersion)';
}

/// Reads up to [maxBytes] of [path] and reports its format and architectures.
///
/// A missing or unreadable file is reported as [SttNativeBinaryFormat.unknown]
/// rather than thrown, because readiness probes run on every status request.
SttNativeBinaryInfo inspectNativeLibraryFile(String path, {int maxBytes = 65536}) {
  final file = File(path);
  if (!file.existsSync()) {
    return const SttNativeBinaryInfo(format: SttNativeBinaryFormat.unknown);
  }
  final RandomAccessFile handle;
  try {
    handle = file.openSync();
  } on FileSystemException {
    return const SttNativeBinaryInfo(format: SttNativeBinaryFormat.unknown);
  }
  try {
    final length = handle.lengthSync();
    final read = length < maxBytes ? length : maxBytes;
    if (read <= 0) {
      return const SttNativeBinaryInfo(format: SttNativeBinaryFormat.unknown);
    }
    return inspectNativeBinary(handle.readSync(read));
  } on FileSystemException {
    return const SttNativeBinaryInfo(format: SttNativeBinaryFormat.unknown);
  } finally {
    handle.closeSync();
  }
}

/// True when [path] is a recognizable native library built for [target].
///
/// The default read window covers a Mach-O header plus its universal-slice
/// table, which is all the architecture question needs.
bool nativeLibraryMatchesTarget(
  String path,
  SttNativeTarget target, {
  int maxBytes = 4096,
}) {
  final info = inspectNativeLibraryFile(path, maxBytes: maxBytes);
  return info.isRecognized && info.supports(target.cpu);
}

/// Parses the header of a Mach-O, ELF, or PE library.
SttNativeBinaryInfo inspectNativeBinary(Uint8List bytes) {
  return _inspectMachO(bytes) ??
      _inspectElf(bytes) ??
      _inspectPe(bytes) ??
      const SttNativeBinaryInfo(format: SttNativeBinaryFormat.unknown);
}

/// Search path entry that makes a library find its siblings beside itself.
const String elfOriginRunPath = r'$ORIGIN';

/// `DT_RUNPATH`/`DT_RPATH` entries an ELF library records for its dependencies.
///
/// Returns null when [path] is not a readable ELF image, and an empty list when
/// it is one that records no search path at all. The distinction matters: a
/// library with no search path still loads when it is opened by absolute path
/// *and* its `DT_NEEDED` siblings happen to sit on the loader's own path, so
/// only "records `$ORIGIN`" is evidence that the folder is relocatable.
///
/// glibc resolves a library's `DT_NEEDED` through **that library's** RUNPATH; it
/// does not inherit the search path of the image that loaded it, the way dyld
/// walks the whole load chain for `@rpath`. A packaged Linux runtime therefore
/// needs `$ORIGIN` on every shipped library, not only on the shim.
List<String>? elfRunPathsOfFile(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  try {
    return elfRunPaths(file.readAsBytesSync());
  } on FileSystemException {
    return null;
  }
}

/// [elfRunPathsOfFile] for bytes that are already in memory.
///
/// The walk reads section headers rather than program headers, because
/// `.dynamic` names its own string table through `sh_link`; that keeps the
/// arithmetic to one level and needs no virtual-address mapping. A library whose
/// section headers were stripped away reports null instead of "no search path",
/// so an unreadable file can never be mistaken for a relocatable one.
List<String>? elfRunPaths(Uint8List bytes) {
  // 0x34 is the 32-bit header length; a 64-bit image needs 0x40 and is checked
  // once the class byte has been read.
  if (bytes.length < 0x34) return null;
  if (bytes[0] != 0x7F ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4C ||
      bytes[3] != 0x46) {
    return null;
  }
  final is64 = bytes[4] == 2;
  final littleEndian = bytes[5] != 2;
  if (!is64 && bytes[4] != 1) return null;
  int u16(int offset) =>
      littleEndian ? _readUint16Le(bytes, offset) : _readUint16Be(bytes, offset);
  int u32(int offset) =>
      littleEndian ? _readUint32Le(bytes, offset) : _readUint32Be(bytes, offset);
  int u64(int offset) =>
      littleEndian ? _readUint64Le(bytes, offset) : _readUint64Be(bytes, offset);

  final minimumSectionHeader = is64 ? 64 : 40;
  if (bytes.length < (is64 ? 0x40 : 0x34)) return null;
  final sectionOffset = is64 ? u64(0x28) : u32(0x20);
  final sectionEntrySize = u16(is64 ? 0x3A : 0x2E);
  final sectionCount = u16(is64 ? 0x3C : 0x30);
  if (sectionOffset == 0 || sectionCount == 0) return null;
  if (sectionEntrySize < minimumSectionHeader) return null;
  if (sectionOffset + sectionEntrySize * sectionCount > bytes.length) {
    return null;
  }

  int? dynamicOffset;
  int? dynamicSize;
  int? dynamicEntrySize;
  int? stringTableIndex;
  for (var index = 0; index < sectionCount; index++) {
    final header = sectionOffset + index * sectionEntrySize;
    if (u32(header + 4) != 6) continue; // SHT_DYNAMIC
    dynamicOffset = is64 ? u64(header + 0x18) : u32(header + 0x10);
    dynamicSize = is64 ? u64(header + 0x20) : u32(header + 0x14);
    stringTableIndex = u32(header + (is64 ? 0x28 : 0x18));
    dynamicEntrySize = is64 ? u64(header + 0x38) : u32(header + 0x24);
    break;
  }
  if (dynamicOffset == null || stringTableIndex == null) return null;
  if (stringTableIndex >= sectionCount) return null;

  final stringTableHeader =
      sectionOffset + stringTableIndex * sectionEntrySize;
  if (stringTableHeader + minimumSectionHeader > bytes.length) return null;
  final stringTableOffset =
      is64 ? u64(stringTableHeader + 0x18) : u32(stringTableHeader + 0x10);

  final entrySize = (dynamicEntrySize == null || dynamicEntrySize == 0)
      ? (is64 ? 16 : 8)
      : dynamicEntrySize;
  final end = dynamicOffset + (dynamicSize ?? 0);
  final paths = <String>[];
  for (var entry = dynamicOffset; entry + entrySize <= end; entry += entrySize) {
    if (entry + entrySize > bytes.length) break;
    final tag = is64 ? u64(entry) : u32(entry);
    if (tag == 0) break; // DT_NULL
    // DT_RPATH is the pre-RUNPATH spelling; a library that still uses it is as
    // relocatable as one that does not.
    if (tag != 15 && tag != 29) continue;
    final value = is64 ? u64(entry + 8) : u32(entry + 4);
    final raw = _elfString(bytes, stringTableOffset + value);
    if (raw == null) continue;
    for (final part in raw.split(':')) {
      if (part.isNotEmpty && !paths.contains(part)) paths.add(part);
    }
  }
  return paths;
}

/// NUL-terminated string at [offset], or null when it is out of bounds.
String? _elfString(Uint8List bytes, int offset) {
  if (offset < 0 || offset >= bytes.length) return null;
  var end = offset;
  while (end < bytes.length && bytes[end] != 0) {
    end++;
  }
  if (end >= bytes.length) return null;
  return String.fromCharCodes(bytes.sublist(offset, end));
}

const int _machOMagic32 = 0xFEEDFACE;
const int _machOMagic64 = 0xFEEDFACF;
const int _machoCpuTypeX86_64 = 0x01000007;
const int _machoCpuTypeArm64 = 0x0100000C;
const int _lcVersionMinMacOsX = 0x24;
const int _lcBuildVersion = 0x32;
const int _platformMacOs = 1;

SttNativeBinaryInfo? _inspectMachO(Uint8List bytes) {
  if (bytes.length < 8) return null;
  final magic = _readUint32Le(bytes, 0);
  if (magic == _machOMagic64 || magic == _machOMagic32) {
    final cpu = _machOCpu(_readUint32Le(bytes, 4));
    return SttNativeBinaryInfo(
      format: SttNativeBinaryFormat.machO,
      cpus: {?cpu},
      // Only a thin 64-bit image can be walked for a deployment target here;
      // universal binaries would need the slice table and are reported as
      // architectures only.
      minimumMacOsVersion: magic == _machOMagic64
          ? _thinMacOsMinimum(bytes)
          : null,
    );
  }
  // Universal (big-endian) header: 0xCAFEBABE, or 0xCAFEBABF for 64-bit
  // slice offsets. The slice table is enough to know the architectures.
  if (bytes[0] == 0xCA &&
      bytes[1] == 0xFE &&
      bytes[2] == 0xBA &&
      (bytes[3] == 0xBE || bytes[3] == 0xBF)) {
    final entrySize = bytes[3] == 0xBF ? 32 : 20;
    final count = _readUint32Be(bytes, 4);
    final cpus = <SttNativeCpu>{};
    for (var index = 0; index < count; index++) {
      final offset = 8 + index * entrySize;
      if (offset + 4 > bytes.length) break;
      final cpu = _machOCpu(_readUint32Be(bytes, offset));
      if (cpu != null) cpus.add(cpu);
    }
    return SttNativeBinaryInfo(
      format: SttNativeBinaryFormat.machO,
      cpus: cpus,
    );
  }
  return null;
}

SttNativeCpu? _machOCpu(int cpuType) {
  if (cpuType == _machoCpuTypeX86_64) return SttNativeCpu.x64;
  if (cpuType == _machoCpuTypeArm64) return SttNativeCpu.arm64;
  return null;
}

/// Walks the load commands of a thin 64-bit Mach-O for its macOS minimum.
///
/// Returns null when the window is too small to finish the walk, so a truncated
/// read is never mistaken for "no deployment target".
String? _thinMacOsMinimum(Uint8List bytes) {
  if (bytes.length < 32) return null;
  final commandCount = _readUint32Le(bytes, 16);
  var offset = 32;
  for (var index = 0; index < commandCount; index++) {
    if (offset + 8 > bytes.length) return null;
    final command = _readUint32Le(bytes, offset);
    final size = _readUint32Le(bytes, offset + 4);
    if (size < 8) return null;
    if (command == _lcBuildVersion && offset + 16 <= bytes.length) {
      if (_readUint32Le(bytes, offset + 8) == _platformMacOs) {
        return _formatPackedVersion(_readUint32Le(bytes, offset + 12));
      }
    }
    if (command == _lcVersionMinMacOsX && offset + 12 <= bytes.length) {
      return _formatPackedVersion(_readUint32Le(bytes, offset + 8));
    }
    offset += size;
  }
  return null;
}

SttNativeBinaryInfo? _inspectElf(Uint8List bytes) {
  if (bytes.length < 20) return null;
  if (bytes[0] != 0x7F ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4C ||
      bytes[3] != 0x46) {
    return null;
  }
  final littleEndian = bytes[5] != 2;
  final machine = littleEndian
      ? _readUint16Le(bytes, 18)
      : _readUint16Be(bytes, 18);
  final cpu = switch (machine) {
    0x3E => SttNativeCpu.x64,
    0xB7 => SttNativeCpu.arm64,
    _ => null,
  };
  return SttNativeBinaryInfo(
    format: SttNativeBinaryFormat.elf,
    cpus: {?cpu},
  );
}

SttNativeBinaryInfo? _inspectPe(Uint8List bytes) {
  if (bytes.length < 0x40) return null;
  if (bytes[0] != 0x4D || bytes[1] != 0x5A) return null;
  final headerOffset = _readUint32Le(bytes, 0x3C);
  if (headerOffset + 6 > bytes.length) return null;
  if (bytes[headerOffset] != 0x50 || bytes[headerOffset + 1] != 0x45) {
    return null;
  }
  final machine = _readUint16Le(bytes, headerOffset + 4);
  final cpu = switch (machine) {
    0x8664 => SttNativeCpu.x64,
    0xAA64 => SttNativeCpu.arm64,
    _ => null,
  };
  return SttNativeBinaryInfo(
    format: SttNativeBinaryFormat.pe,
    cpus: {?cpu},
  );
}

String _formatPackedVersion(int value) {
  final major = (value >> 16) & 0xFFFF;
  final minor = (value >> 8) & 0xFF;
  final patch = value & 0xFF;
  return patch == 0 ? '$major.$minor' : '$major.$minor.$patch';
}

int _readUint32Le(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

int _readUint64Le(Uint8List bytes, int offset) =>
    _readUint32Le(bytes, offset) | (_readUint32Le(bytes, offset + 4) << 32);

int _readUint64Be(Uint8List bytes, int offset) =>
    (_readUint32Be(bytes, offset) << 32) | _readUint32Be(bytes, offset + 4);

int _readUint32Be(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

int _readUint16Le(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _readUint16Be(Uint8List bytes, int offset) =>
    (bytes[offset] << 8) | bytes[offset + 1];
