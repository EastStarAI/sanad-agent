part of '../../sanad_dev_cli.dart';

/// Exit status for usage errors in the shared test runner.
const int sharedTestRunnerUsageExit = 64;

/// Exit status for an unsupported host, package, or FVM context.
const int sharedTestRunnerUnsupportedExit = 69;

/// Exit status for an unusable state root or lock file.
const int sharedTestRunnerStateErrorExit = 74;

/// Exit status for a settings change refused while a slot is held.
const int sharedTestRunnerBusyExit = 75;

/// Internal first argument that runs the detached slot-holder process.
const String sharedTestRunnerHolderArgument = '__test-runner-holder';

/// Default slot limit when settings do not carry an explicit `limit`.
const int sharedTestRunnerDefaultLimit = 1;

/// Bounded diagnostic log retention count.
const int sharedTestRunnerLogRetention = 20;

/// Bound on stored log bytes per run.
const int sharedTestRunnerLogByteLimit = 64 * 1024;

/// Bound on bytes read from a log when printing the tail.
const int sharedTestRunnerLogTailByteLimit = 16 * 1024;

/// Environment marker inherited by every descendant of one test workload.
const String sharedTestRunnerRunMarkerVariable = 'SANAD_DEV_TEST_RUNNER_RUN';

/// Bounded record history length.
const int sharedTestRunnerRecordRetention = 500;

/// Diagnostic capacity override for holder tests, as
/// `cores,load,freeBytes,totalBytes,pressureLevel`.
///
/// The holder and its tests run in separate processes, so a test cannot inject
/// a capacity reading the way an in-process admission test does. The override
/// is never set by the product; a malformed value is refused instead of
/// silently falling back to the real probe, and it can only over-admit a
/// machine that could already bypass admission with `--queue off`.
const String sharedTestRunnerCapacityOverrideVariable =
    'SANAD_DEV_TEST_RUNNER_CAPACITY';

const String _sharedTestRunnerName = 'test-runner';

class SharedTestRunnerException implements Exception {
  const SharedTestRunnerException(this.message, {required this.exitStatus});

  final String message;
  final int exitStatus;

  @override
  String toString() => message;
}

/// Machine-local shared test runner state under the real user home.
///
/// The switch and cap are per machine, across repositories, so the root is
/// `~/.sanad/dev/test-runner/` and never `SANAD_HOME` (worktree-scoped) or a
/// repository path.
class SharedTestRunnerRoot {
  const SharedTestRunnerRoot(this.directory);

  final String directory;

  String get settingsFile => p.join(directory, 'settings.json');
  String get coordinationLockFile => p.join(directory, 'admission.lock');
  String get slotsDirectory => p.join(directory, 'slots');
  String get pathsDirectory => p.join(directory, 'paths');
  String get logsDirectory => p.join(directory, 'logs');
  String get activeDirectory => p.join(directory, 'active');
  String get recordsFile => p.join(directory, 'runs.jsonl');
  String get recordsLockFile => p.join(directory, 'runs.lock');

  String slotLockFile(int slot) => p.join(slotsDirectory, '$slot.lock');

  /// Lock that serializes workloads sharing one canonical package root.
  String pathLockFile(String canonicalPackagePath) {
    final digest = sha256.convert(utf8.encode(canonicalPackagePath));
    final label = p
        .basename(canonicalPackagePath)
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    return p.join(
      pathsDirectory,
      '${label.isEmpty ? 'package' : label}-${digest.toString().substring(0, 16)}.lock',
    );
  }
  String logPathFor(String runId) => p.join(logsDirectory, '$runId.log');
  String requestPathFor(String runId) =>
      p.join(activeDirectory, '$runId.request.json');
  String statusPathFor(String runId) =>
      p.join(activeDirectory, '$runId.status.json');
}

class SharedTestRunnerSettings {
  const SharedTestRunnerSettings({required this.queueOn, required this.limit});

  /// Provisional default until the one-day trial: queue off.
  static const SharedTestRunnerSettings defaultOff = SharedTestRunnerSettings(
    queueOn: false,
    limit: sharedTestRunnerDefaultLimit,
  );

  final bool queueOn;
  final int limit;

  SharedTestRunnerSettings copyWith({bool? queueOn, int? limit}) =>
      SharedTestRunnerSettings(
        queueOn: queueOn ?? this.queueOn,
        limit: limit ?? this.limit,
      );

  Map<String, Object> toJson() => {
    'queue': queueOn ? 'on' : 'off',
    'limit': limit,
  };
}

SharedTestRunnerRoot resolveSharedTestRunnerRoot(
  Map<String, String> environment,
) {
  final userHome = resolveUserHomeDirectory(environment);
  return SharedTestRunnerRoot(
    p.join(userHome, '.sanad', 'dev', _sharedTestRunnerName),
  );
}

/// Canonical identity of a package directory for path serialization.
///
/// A symlinked alias and its target resolve to the same lock, so two
/// invocations that share one writable build root can never overlap.
Future<String> sharedTestRunnerCanonicalPackagePath(String packageDirectory) async {
  final absolute = p.normalize(p.absolute(packageDirectory));
  try {
    return await Directory(absolute).resolveSymbolicLinks();
  } on FileSystemException {
    return absolute;
  }
}

/// Cost-table kind charged for one runner workload.
///
/// Flutter tests are charged the measured client cost; every Dart package uses
/// the conservative Agent lower bound.
String sharedTestRunnerAdmissionKind(String packageKind) =>
    packageKind == 'flutter' ? 'client' : 'agent';

/// Capacity for one holder admission.
///
/// The real probe is used unless a test set
/// [sharedTestRunnerCapacityOverrideVariable]; a malformed override is refused
/// rather than silently replaced by the machine reading.
TestQueueSystemCapacity sharedTestRunnerCapacity(
  Map<String, String> environment,
) {
  final raw = environment[sharedTestRunnerCapacityOverrideVariable]?.trim();
  if (raw == null || raw.isEmpty) return readTestQueueSystemCapacity();
  final parts = raw.split(',');
  int? number(String field) => field.trim().isEmpty
      ? null
      : int.tryParse(field.trim());
  final load = parts.length == 5 ? double.tryParse(parts[1].trim()) : null;
  final cores = parts.length == 5 ? number(parts[0]) : null;
  final free = parts.length == 5 ? number(parts[2]) : null;
  final total = parts.length == 5 ? number(parts[3]) : null;
  final pressure = parts.length == 5 ? number(parts[4]) : null;
  if (cores == null ||
      cores < 1 ||
      load == null ||
      load < 0 ||
      free == null ||
      free < 0 ||
      total == null ||
      total < 1 ||
      pressure == null) {
    throw const SharedTestRunnerException(
      'SANAD_DEV_TEST_RUNNER_CAPACITY must be '
      '"cores,load,freeBytes,totalBytes,pressureLevel".',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  return TestQueueSystemCapacity(
    cpuCores: cores,
    loadAverage: load,
    freeMemoryBytes: free,
    totalMemoryBytes: total,
    memorySource: TestQueueMemorySource.unknown,
    memoryPressureLevel: pressure,
  );
}

/// Creates the owner-only runner state directories.
///
/// [coordinationOnly] prepares only the slots directory, which validates its
/// root on the way and is the one path the short coordination critical section
/// touches besides the lock and settings files in that root. Repeating the
/// other directories on every lock turn was idle work; callers that use them
/// prepare the full root once.
Future<void> prepareSharedTestRunnerRoot(
  SharedTestRunnerRoot root, {
  bool coordinationOnly = false,
}) async {
  try {
    for (final path in coordinationOnly
        ? [root.slotsDirectory]
        : [
            root.directory,
            root.slotsDirectory,
            root.pathsDirectory,
            root.logsDirectory,
            root.activeDirectory,
          ]) {
      await secureRuntimeDirectory(root.directory, path);
    }
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Shared test runner state root is unusable: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
}

/// Reads settings; unset settings resolve to queue off.
Future<SharedTestRunnerSettings> readSharedTestRunnerSettings(
  SharedTestRunnerRoot root,
) async {
  final type = await FileSystemEntity.type(
    root.settingsFile,
    followLinks: false,
  );
  if (type == FileSystemEntityType.notFound) {
    return SharedTestRunnerSettings.defaultOff;
  }
  if (type != FileSystemEntityType.file) {
    throw const SharedTestRunnerException(
      'Shared test runner settings path is not a regular file.',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  String raw;
  try {
    raw = await File(root.settingsFile).readAsString();
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Could not read shared test runner settings: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('not an object');
    final queue = decoded['queue'];
    final limit = decoded['limit'];
    if (queue is! String || (queue != 'on' && queue != 'off')) {
      throw const FormatException('queue must be "on" or "off"');
    }
    if (limit is! num || limit != limit.truncate() || limit < 1) {
      throw const FormatException('limit must be a positive integer');
    }
    return SharedTestRunnerSettings(
      queueOn: queue == 'on',
      limit: limit.toInt(),
    );
  } on FormatException catch (error) {
    throw SharedTestRunnerException(
      'Shared test runner settings are invalid: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
}

/// Atomically writes settings through the owner-only secure runtime boundary.
Future<void> writeSharedTestRunnerSettings(
  SharedTestRunnerRoot root,
  SharedTestRunnerSettings settings,
) async {
  await prepareSharedTestRunnerRoot(root);
  try {
    await secureRuntimeAtomicWrite(
      root.directory,
      root.settingsFile,
      '${jsonEncode(settings.toJson())}\n',
    );
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Could not write shared test runner settings: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Could not write shared test runner settings: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
}

/// Serializes the short settings read plus slot admission and every settings
/// mutation through the existing OS advisory lock primitive.
///
/// The coordination lock is never held for the test's lifetime: a holder
/// acquires its slot under this lock and then releases the coordination lock.
Future<T> withSharedTestRunnerCoordinationLock<T>(
  SharedTestRunnerRoot root,
  Future<T> Function() action, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  await prepareSharedTestRunnerRoot(root, coordinationOnly: true);
  TestQueueOsLock lock;
  try {
    lock = await TestQueueOsLock.acquire(
      File(root.coordinationLockFile),
      timeout: timeout,
    );
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Shared test runner coordination lock failed: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  } on TimeoutException {
    throw const SharedTestRunnerException(
      'Timed out waiting for the shared test runner coordination lock.',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  try {
    return await action();
  } finally {
    await lock.release();
  }
}

/// Slot indices that currently hold a lock, checked only while the caller
/// holds the coordination lock so the result is exact.
Future<List<int>> sharedTestRunnerHeldSlots(
  SharedTestRunnerRoot root,
  int limit,
) async {
  final indexes = <int>{for (var i = 0; i < limit; i++) i};
  final slotsDir = Directory(root.slotsDirectory);
  if (await slotsDir.exists()) {
    await for (final entity in slotsDir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (!name.endsWith('.lock')) continue;
      final index = int.tryParse(name.substring(0, name.length - 5));
      if (index != null && index >= 0) indexes.add(index);
    }
  }
  final held = <int>[];
  for (final index in indexes.toList()..sort()) {
    if (await isTestQueueOsLockHeld(File(root.slotLockFile(index)))) {
      held.add(index);
    }
  }
  return held;
}

/// Acquires the first free slot without waiting, or returns null.
Future<SharedTestRunnerSlot?> tryAcquireSharedTestRunnerSlot(
  SharedTestRunnerRoot root,
  int limit,
) async {
  for (var index = 0; index < limit; index++) {
    final lock = await TestQueueOsLock.tryAcquire(
      File(root.slotLockFile(index)),
    );
    if (lock == null) continue;
    return SharedTestRunnerSlot(lock, index);
  }
  return null;
}

class SharedTestRunnerSlot {
  const SharedTestRunnerSlot(this.lock, this.index);

  final TestQueueOsLock lock;
  final int index;

  Future<void> release() => lock.release();
}

/// Serializes record creation, append, and trim through the existing OS
/// advisory lock so concurrent completions cannot truncate or lose a row.
Future<T> withSharedTestRunnerRecordsLock<T>(
  SharedTestRunnerRoot root,
  Future<T> Function() action, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  await prepareSharedTestRunnerRoot(root);
  TestQueueOsLock lock;
  try {
    lock = await TestQueueOsLock.acquire(
      File(root.recordsLockFile),
      timeout: timeout,
    );
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Shared test runner records lock failed: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  } on TimeoutException {
    throw const SharedTestRunnerException(
      'Timed out waiting for the shared test runner records lock.',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  try {
    return await action();
  } finally {
    await lock.release();
  }
}

/// Appends one bounded JSON record line and trims the history under the records
/// lock; creation, append, and trim are one atomic replacement.
Future<void> appendSharedTestRunnerRecord(
  SharedTestRunnerRoot root,
  Map<String, Object?> record,
) async {
  try {
    await withSharedTestRunnerRecordsLock(root, () async {
      final file = File(root.recordsFile);
      final type = await FileSystemEntity.type(
        root.recordsFile,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const SecureRuntimeFileException('unsafe_file');
      }
      final lines = type == FileSystemEntityType.file
          ? (await file.readAsLines()).where((line) => line.isNotEmpty).toList()
          : <String>[];
      lines.add(jsonEncode(record));
      final kept = lines.length <= sharedTestRunnerRecordRetention
          ? lines
          : lines.sublist(lines.length - sharedTestRunnerRecordRetention);
      await secureRuntimeAtomicWrite(
        root.directory,
        root.recordsFile,
        '${kept.join('\n')}\n',
      );
    });
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Could not append a shared test runner record: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Could not append a shared test runner record: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
}

/// Log paths referenced by live or not-yet-cleaned run artifacts.
///
/// A request artifact always references an active workload. A status artifact
/// keeps its log active only until the holder records `done`.
Future<Set<String>> _sharedTestRunnerActiveLogPaths(
  SharedTestRunnerRoot root,
) async {
  final active = <String>{};
  final dir = Directory(root.activeDirectory);
  if (!await dir.exists()) return active;
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    try {
      final decoded = jsonDecode(await entity.readAsString());
      if (decoded is! Map) continue;
      final logPath = decoded['log_path'];
      if (logPath is! String || logPath.isEmpty) continue;
      final isStatus = decoded.containsKey('state');
      if (isStatus && decoded['state'] == 'done') continue;
      active.add(p.normalize(p.absolute(logPath)));
    } on Object {
      // An unreadable artifact contributes nothing; its log is not proven
      // active and is pruned only by age like any completed log.
    }
  }
  return active;
}

/// Deletes completed diagnostic logs beyond the fixed retention count.
///
/// A log referenced by an active request or status artifact is never pruned,
/// so a quiet running workload cannot lose its log to count-only pruning.
Future<void> pruneSharedTestRunnerLogs(SharedTestRunnerRoot root) async {
  final dir = Directory(root.logsDirectory);
  if (!await dir.exists()) return;
  final active = await _sharedTestRunnerActiveLogPaths(root);
  final logs = <File>[];
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    if (active.contains(p.normalize(p.absolute(entity.path)))) continue;
    logs.add(entity);
  }
  if (logs.length <= sharedTestRunnerLogRetention) return;
  final stats = <MapEntry<File, DateTime>>[];
  for (final log in logs) {
    final modified = await log.lastModified();
    stats.add(MapEntry(log, modified));
  }
  stats.sort((a, b) => b.value.compareTo(a.value));
  for (final entry in stats.skip(sharedTestRunnerLogRetention)) {
    try {
      await entry.key.delete();
    } on FileSystemException {
      // A concurrent reader is harmless; the next prune retries.
    }
  }
}

/// Removes stale request/status artifacts left by killed invocations.
Future<void> pruneSharedTestRunnerActiveFiles(SharedTestRunnerRoot root) async {
  final dir = Directory(root.activeDirectory);
  if (!await dir.exists()) return;
  final cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 24));
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    try {
      if ((await entity.lastModified()).toUtc().isBefore(cutoff)) {
        await entity.delete();
      }
    } on FileSystemException {
      // Another invocation may still own the artifact.
    }
  }
}

/// Memory headroom as a ratio, or null when the sample is unknown.
double? _sharedTestRunnerFreeMemoryRatio(TestQueueSystemCapacity capacity) {
  final total = capacity.totalMemoryBytes;
  final free = capacity.freeMemoryBytes;
  if (total == null || free == null || total <= 0) return null;
  final ratio = free / total;
  return ratio < 0 ? 0 : (ratio > 1 ? 1 : ratio);
}

Map<String, Object?> sharedTestRunnerCapacityRecord(
  TestQueueSystemCapacity capacity,
) {
  final load = capacity.loadAverage;
  final ratio = _sharedTestRunnerFreeMemoryRatio(capacity);
  return {
    'load': load == null ? null : double.parse(load.toStringAsFixed(2)),
    'free_mem_ratio': ratio == null
        ? null
        : double.parse(ratio.toStringAsFixed(3)),
  };
}

/// Resolves a unique unprepared `SANAD_HOME` path under `TMPDIR` (or temp).
String resolveSharedTestUnpreparedHomePath(
  Map<String, String> environment,
  String marker,
) {
  final raw = environment['TMPDIR']?.trim();
  final base = raw != null && raw.isNotEmpty ? raw : Directory.systemTemp.path;
  return p.join(p.normalize(p.absolute(base)), 'sanad-test-home-$marker');
}

/// Returns the unprepared `SANAD_HOME` under `TMPDIR`, or null when the caller set one.
String? selectUnpreparedTestSanadHome(
  Map<String, String> environment, {
  required String marker,
  String? unpreparedHomePath,
  Map<String, String>? inheritedEnvironment,
}) {
  final callerHome =
      (environment.containsKey('SANAD_HOME')
              ? environment['SANAD_HOME']
              : inheritedEnvironment?['SANAD_HOME'])
          ?.trim();
  if (callerHome != null && callerHome.isNotEmpty) return null;
  return unpreparedHomePath ??
      resolveSharedTestUnpreparedHomePath(environment, marker);
}

/// Injects an unprepared `SANAD_HOME` when the caller did not set one.
///
/// `SANAD_STATE_HOME` is intentionally not injected: Agent tests treat a
/// non-empty `SANAD_STATE_HOME` as explicit isolation, so leaving it unset
/// lets both `home_unprepared` and unisolated-state guards fail as on CI.
Map<String, String> withUnpreparedTestSanadHome(
  Map<String, String> environment, {
  required String unpreparedHomePath,
  Map<String, String>? inheritedEnvironment,
}) {
  final injected = selectUnpreparedTestSanadHome(
    environment,
    marker: '',
    unpreparedHomePath: unpreparedHomePath,
    inheritedEnvironment: inheritedEnvironment,
  );
  if (injected == null) return environment;
  return {...environment, 'SANAD_HOME': injected};
}

/// Best-effort cleanup of anything a test run left under its unprepared Home.
Future<void> removeUnpreparedTestSanadHome(String path) async {
  try {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else {
      await File(path).delete();
    }
  } on FileSystemException {
    // Cleanup must never mask the test's exit status.
  }
}
