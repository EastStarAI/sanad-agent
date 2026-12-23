part of '../../sanad_dev_cli.dart';

const int kTestQueueDefaultMinFreeDiskBytes = 10 * 1024 * 1024 * 1024;
const String kTestQueueMinFreeDiskBytesEnv =
    'SANAD_DEV_TEST_QUEUE_MIN_FREE_DISK_BYTES';

/// Reads available bytes for the volume holding [path], or null when unknown.
typedef TestQueueFreeSpaceReader = Future<int?> Function(String path);

class TestQueueDiskSpaceReading {
  const TestQueueDiskSpaceReading({
    required this.stateFreeBytes,
    required this.tmpRootFreeBytes,
    required this.systemTempFreeBytes,
  });

  final int? stateFreeBytes;
  final int? tmpRootFreeBytes;
  final int? systemTempFreeBytes;
}

/// Parses one POSIX `df -Pk` result into available bytes.
int? parseTestQueueFreeSpace(String output) {
  final lines = output
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.length < 2) return null;
  final columns = lines.last.split(RegExp(r'\s+'));
  if (columns.length < 4) return null;
  final availableKib = int.tryParse(columns[3]);
  if (availableKib == null || availableKib < 0) return null;
  return availableKib * 1024;
}

Future<String> _existingTestQueueAncestor(String path) async {
  var current = p.normalize(p.absolute(path));
  while (!await FileSystemEntity.isDirectory(current) &&
      !await FileSystemEntity.isFile(current)) {
    final parent = p.dirname(current);
    if (parent == current) break;
    current = parent;
  }
  return current;
}

/// Performs one read-only `df` probe for the volume holding [path].
Future<int?> defaultTestQueueFreeSpace(String path) async {
  if (Platform.isWindows) return null;
  try {
    final probePath = await _existingTestQueueAncestor(path);
    final result = await Process.run(
      'df',
      ['-Pk', probePath],
      stdoutEncoding: const Utf8Codec(),
    ).timeout(const Duration(seconds: 5));
    if (result.exitCode != 0) return null;
    return parseTestQueueFreeSpace('${result.stdout}');
  } on Object {
    return null;
  }
}

/// Probes the queue state, job temp-root, and system temp volumes once each.
Future<TestQueueDiskSpaceReading> probeTestQueueDiskSpace({
  required String statePath,
  required String tmpRootPath,
  required String systemTempPath,
  required TestQueueFreeSpaceReader reader,
}) async {
  final stateFree = await reader(statePath);
  final tmpRootFree = await reader(tmpRootPath);
  final systemTempFree = await reader(systemTempPath);
  return TestQueueDiskSpaceReading(
    stateFreeBytes: stateFree,
    tmpRootFreeBytes: tmpRootFree,
    systemTempFreeBytes: systemTempFree,
  );
}

bool testQueueDiskSpaceIsLow(
  TestQueueDiskSpaceReading reading,
  int minFreeBytes,
) {
  bool low(int? free) => free != null && free < minFreeBytes;
  return low(reading.stateFreeBytes) ||
      low(reading.tmpRootFreeBytes) ||
      low(reading.systemTempFreeBytes);
}

String formatTestQueueLowDiskMessage(
  TestQueueDiskSpaceReading reading,
  int minFreeBytes,
) {
  String bytes(int? value) => value == null ? 'unknown' : '$value bytes';
  return 'Blocked: low disk (queue state free=${bytes(reading.stateFreeBytes)}, '
      'job temp root free=${bytes(reading.tmpRootFreeBytes)}, '
      'system temp free=${bytes(reading.systemTempFreeBytes)}, '
      'minimum=$minFreeBytes bytes)';
}

/// Reads the configured disk floor; config file wins over environment.
Future<int> readTestQueueMinFreeDiskBytes(
  TestQueueContext context, {
  int fallback = kTestQueueDefaultMinFreeDiskBytes,
}) async {
  var value = fallback;
  final envValue = int.tryParse(
    Platform.environment[kTestQueueMinFreeDiskBytesEnv]?.trim() ?? '',
  );
  if (envValue != null && envValue > 0) value = envValue;
  final file = File(context.configFile);
  if (!await file.exists()) return value;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return value;
    final bytes = decoded['min_free_disk_bytes'];
    if (bytes is num && bytes > 0) return bytes.toInt();
    final gigabytes = decoded['min_free_disk_gb'];
    if (gigabytes is num && gigabytes > 0) {
      return (gigabytes * 1024 * 1024 * 1024).round();
    }
  } on FileSystemException {
    return value;
  } on FormatException {
    return value;
  }
  return value;
}

Future<String> _canonicalTestQueuePath(String path) async {
  var current = p.normalize(p.absolute(path));
  final suffix = <String>[];
  while (!await FileSystemEntity.isDirectory(current) &&
      !await FileSystemEntity.isFile(current)) {
    final parent = p.dirname(current);
    if (parent == current) break;
    suffix.insert(0, p.basename(current));
    current = parent;
  }
  try {
    current = await Directory(current).resolveSymbolicLinks();
  } on FileSystemException {
    try {
      current = await File(current).resolveSymbolicLinks();
    } on FileSystemException {
      // Keep the normalized ancestor when resolution is unavailable.
    }
  }
  return p.normalize(p.joinAll([current, ...suffix]));
}

String _defaultTestQueueTmpRoot(TestQueueContext context) => p.join(
  p.dirname(context.primaryRoot),
  '.sanad-test-queue-tmp',
  p.basename(context.primaryRoot),
);

String testQueueJobTempDir(String tmpRoot, int jobId) =>
    p.join(tmpRoot, 'job-$jobId');

/// Validates that [raw] is a temp root outside the repository and worktrees.
Future<String> validateTestQueueTmpRoot(
  TestQueueContext context,
  String raw,
) async {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const TestQueueException('--tmp-root requires a directory path.');
  }
  final candidate = p.isAbsolute(trimmed)
      ? trimmed
      : p.join(context.workspaceRoot, trimmed);
  final resolved = await _canonicalTestQueuePath(candidate);
  for (final root in [context.primaryRoot, context.workspaceRoot]) {
    final canonicalRoot = await _canonicalTestQueuePath(root);
    if (p.equals(resolved, canonicalRoot) ||
        p.isWithin(canonicalRoot, resolved)) {
      throw TestQueueException(
        'Refusing tmp root inside the repository: $trimmed',
        exitStatus: 64,
      );
    }
  }
  return resolved;
}

Future<String> readTestQueueTmpRoot(TestQueueContext context) async {
  String? configured;
  final file = File(context.configFile);
  if (await file.exists()) {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        final raw = decoded['tmp_root']?.toString().trim();
        if (raw != null && raw.isNotEmpty) configured = raw;
      }
    } on FileSystemException {
      configured = null;
    } on FormatException {
      configured = null;
    }
  }
  return validateTestQueueTmpRoot(
    context,
    configured ?? _defaultTestQueueTmpRoot(context),
  );
}

Future<void> setTestQueueTmpRoot(
  TestQueueContext context,
  String raw,
) async {
  final resolved = await validateTestQueueTmpRoot(context, raw);
  await withTestQueueQueueLock(context, () async {
    var settings = <String, dynamic>{};
    final file = File(context.configFile);
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) settings = Map<String, dynamic>.from(decoded);
      } on FormatException {
        settings = <String, dynamic>{};
      }
    }
    settings['tmp_root'] = resolved;
    await writeAtomicFile(
      file,
      const JsonEncoder.withIndent('  ').convert(settings),
    );
  });
}

Future<void> prepareTestQueueJobTempDir(
  String tmpRoot,
  int jobId, {
  bool reset = false,
}) async {
  final directory = Directory(testQueueJobTempDir(tmpRoot, jobId));
  if (reset && await directory.exists()) {
    await directory.delete(recursive: true);
  }
  await directory.create(recursive: true);
}

Future<void> removeTestQueueJobTempDir(String tmpRoot, int jobId) async {
  final directory = Directory(testQueueJobTempDir(tmpRoot, jobId));
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      return;
    } on FileSystemException {
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }
  // Best-effort cleanup; the next worker start prunes dead job dirs.
}

/// Removes job temp directories left by workers that are no longer live.
Future<void> removeDeadTestQueueJobTempDirs(TestQueueContext context) async {
  String tmpRoot;
  try {
    tmpRoot = await readTestQueueTmpRoot(context);
  } on TestQueueException {
    return;
  }
  final root = Directory(tmpRoot);
  if (!await root.exists()) return;
  final pattern = RegExp(r'^job-\d+$');
  try {
    await for (final entity in root.list()) {
      if (entity is Directory && pattern.hasMatch(p.basename(entity.path))) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          // A dead leftover that cannot be removed never blocks the worker.
        }
      }
    }
  } on FileSystemException {
    // The temp root is best-effort workspace state.
  }
}

/// Child-process environment for one job; every lane process inherits it.
Map<String, String> testQueueJobTempEnvironment(
  String tmpRoot,
  int jobId, [
  Map<String, String>? environment,
]) {
  final jobTmp = testQueueJobTempDir(tmpRoot, jobId);
  return withUnpreparedTestSanadHome(
    {
      ...?environment,
      'TMPDIR': jobTmp,
    },
    unpreparedHomePath: p.join(jobTmp, 'sanad-test-home'),
    inheritedEnvironment: Platform.environment,
  );
}

Future<int> runTestQueueJobProcess({
  required TestQueueContext context,
  required int jobId,
  required String tmpRoot,
  required List<String> command,
  required String workingDirectory,
  int nice = 0,
  Map<String, String>? environment,
  void Function(String message)? onOutput,
  required void Function(String message) log,
}) async {
  await prepareTestQueueJobTempDir(tmpRoot, jobId);
  return runTestQueueProcess(
    command: command,
    workingDirectory: workingDirectory,
    nice: nice,
    log: log,
    environment: testQueueJobTempEnvironment(tmpRoot, jobId, environment),
    onOutput: onOutput,
  );
}
