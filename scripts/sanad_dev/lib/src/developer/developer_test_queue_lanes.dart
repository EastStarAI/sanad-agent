part of '../../sanad_dev_cli.dart';

class TestQueueShardRetryOutcome {
  const TestQueueShardRetryOutcome({
    required this.passed,
    this.flakes = const [],
    this.failingFiles = const [],
    this.summary,
  });

  final bool passed;
  final List<String> flakes;
  final List<String> failingFiles;
  final String? summary;
}

class TestQueueSystemCapacity {
  const TestQueueSystemCapacity({
    required this.cpuCores,
    required this.loadAverage,
    required this.freeMemoryBytes,
    required this.totalMemoryBytes,
  });

  final int cpuCores;
  final double loadAverage;
  final int freeMemoryBytes;
  final int totalMemoryBytes;
}

Future<List<String>> readTestQueueJsonReporterFailures(String path) async {
  final file = File(path);
  if (!await file.exists()) return const [];
  final suites = <int, String>{};
  final testSuites = <int, int>{};
  final failures = <String>{};
  for (final line in await file.readAsLines()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      continue;
    }
    if (decoded is! Map) continue;
    final type = decoded['type']?.toString();
    if (type == 'suite') {
      final suite = decoded['suite'];
      if (suite is Map) {
        final suiteId = (suite['id'] as num?)?.toInt();
        final suitePath = suite['path']?.toString();
        if (suiteId != null && suitePath != null) suites[suiteId] = suitePath;
      }
    } else if (type == 'testStart') {
      final test = decoded['test'];
      if (test is Map) {
        final testId = (test['id'] as num?)?.toInt();
        final suiteId = (test['suiteID'] as num?)?.toInt();
        if (testId != null && suiteId != null) testSuites[testId] = suiteId;
      }
    } else if (type == 'testDone') {
      final result = decoded['result']?.toString();
      if (result != 'failure' && result != 'error') continue;
      final testId = (decoded['testID'] as num?)?.toInt();
      final suiteId = testId == null ? null : testSuites[testId];
      final suitePath = suiteId == null ? null : suites[suiteId];
      if (suitePath != null) failures.add(suitePath);
    } else if (type == 'error') {
      final suiteId = (decoded['suiteID'] as num?)?.toInt();
      final suitePath = suiteId == null ? null : suites[suiteId];
      if (suitePath != null) failures.add(suitePath);
    }
  }
  return failures.toList()..sort();
}

/// Runs one set of test files, retrying each failed file exactly once.
Future<TestQueueShardRetryOutcome> runTestQueueShardWithRetry({
  required List<String> files,
  required Future<int> Function(List<String> files, String jsonPath) run,
  required String Function() nextJsonPath,
  required Future<List<String>> Function(String jsonPath) readFailures,
  required void Function(String message) log,
  bool retryAllOnUnknownFailure = false,
  String Function(String file)? displayFile,
  String? label,
}) async {
  if (files.isEmpty) return const TestQueueShardRetryOutcome(passed: true);
  final display = displayFile ?? (file) => file;
  final firstJson = nextJsonPath();
  final exitCode = await run(files, firstJson);
  if (exitCode == 0) return const TestQueueShardRetryOutcome(passed: true);
  var failed = await readFailures(firstJson);
  if (failed.isEmpty && retryAllOnUnknownFailure) {
    failed = [...files];
  }
  if (failed.isEmpty) {
    final step = label ?? 'test-shard';
    log('$step failed with exit $exitCode and no reportable file.');
    return TestQueueShardRetryOutcome(
      passed: false,
      failingFiles: [step],
      summary: 'test-shard-failed',
    );
  }
  log(
    '${label ?? 'shard'} retrying ${failed.length} failed file(s): '
    '${failed.join(', ')}',
  );
  final flakes = <String>[];
  final stillFailing = <String>[];
  for (final file in failed) {
    final retryJson = nextJsonPath();
    final retryExit = await run([file], retryJson);
    if (retryExit == 0) {
      flakes.add(display(file));
      log('Flake: ${display(file)} passed on retry.');
    } else {
      stillFailing.add(display(file));
      log('Failed on retry: ${display(file)}');
    }
  }
  return TestQueueShardRetryOutcome(
    passed: stillFailing.isEmpty,
    flakes: flakes,
    failingFiles: stillFailing,
    summary: stillFailing.isEmpty ? null : 'tests-failed',
  );
}

TestQueueSystemCapacity readTestQueueSystemCapacity() {
  var cores = Platform.numberOfProcessors;
  if (cores < 1) cores = 1;
  var load = 0.0;
  var freeMemory = 0;
  var totalMemory = 0;
  try {
    if (Platform.isLinux) {
      final loadFile = File('/proc/loadavg');
      if (loadFile.existsSync()) {
        final first = loadFile.readAsStringSync().trim().split(RegExp(r'\s+'));
        if (first.isNotEmpty) load = double.tryParse(first.first) ?? 0.0;
      }
      final memFile = File('/proc/meminfo');
      if (memFile.existsSync()) {
        for (final line in memFile.readAsLinesSync()) {
          if (line.startsWith('MemTotal:')) {
            totalMemory = _parseKbLine(line);
          } else if (line.startsWith('MemAvailable:')) {
            freeMemory = _parseKbLine(line);
          }
        }
      }
    } else if (Platform.isMacOS) {
      final loadResult = Process.runSync('sysctl', ['-n', 'vm.loadavg']);
      if (loadResult.exitCode == 0) {
        final match = RegExp(
          r'\d+(?:\.\d+)?',
        ).firstMatch(loadResult.stdout.toString());
        load = double.tryParse(match?.group(0) ?? '') ?? 0.0;
      }
      final totalResult = Process.runSync('sysctl', ['-n', 'hw.memsize']);
      if (totalResult.exitCode == 0) {
        totalMemory = int.tryParse(totalResult.stdout.toString().trim()) ?? 0;
      }
      final vmStat = Process.runSync('vm_stat', const []);
      if (vmStat.exitCode == 0) {
        final text = vmStat.stdout.toString();
        final pageSizeMatch = RegExp(
          r'page size of (\d+) bytes',
        ).firstMatch(text);
        final pageSize = int.tryParse(pageSizeMatch?.group(1) ?? '') ?? 4096;
        int pages(String label) {
          final match = RegExp('$label:\\s+(\\d+)').firstMatch(text);
          return int.tryParse(match?.group(1) ?? '') ?? 0;
        }

        freeMemory =
            (pages('Pages free') +
                    pages('Pages inactive') +
                    pages('Pages speculative') +
                    pages('Pages purgeable')) *
                pageSize;
      }
    }
  } on Object {
    // Capacity probing is best-effort; unknown values keep full concurrency.
  }
  return TestQueueSystemCapacity(
    cpuCores: cores,
    loadAverage: load,
    freeMemoryBytes: freeMemory,
    totalMemoryBytes: totalMemory,
  );
}

int _parseKbLine(String line) {
  final match = RegExp(r'(\d+)').firstMatch(line);
  final kb = int.tryParse(match?.group(1) ?? '') ?? 0;
  return kb * 1024;
}

Future<int> runTestQueueProcess({
  required List<String> command,
  required String workingDirectory,
  int nice = 0,
  required void Function(String message) log,
}) async {
  if (command.isEmpty) return 1;
  final actual = (nice > 0 && !Platform.isWindows)
      ? ['nice', '-n', '$nice', ...command]
      : command;
  log('\$ ${actual.join(' ')}');
  Process process;
  try {
    process = await Process.start(
      actual.first,
      actual.sublist(1),
      workingDirectory: workingDirectory,
      runInShell: Platform.isWindows,
    );
  } on ProcessException catch (error) {
    log('Failed to start ${actual.first}: ${error.message}');
    return 127;
  }
  final stdoutDone = process.stdout
      .transform(const SystemEncoding().decoder)
      .listen(log)
      .asFuture<void>();
  final stderrDone = process.stderr
      .transform(const SystemEncoding().decoder)
      .listen(log)
      .asFuture<void>();
  final exitCode = await process.exitCode;
  await Future.wait([stdoutDone, stderrDone]);
  if (exitCode != 0) log('(exit $exitCode)');
  return exitCode;
}
