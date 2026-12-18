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

class TestQueueReporterReport {
  const TestQueueReporterReport({
    required this.complete,
    this.failures = const [],
  });

  /// True only when the reporter emitted a `done` event and every planned file
  /// appeared as a suite, so the run was not truncated or crashed mid-file.
  final bool complete;
  final List<String> failures;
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

String _normalizeTestQueueSuitePath(String path, String workingDirectory) {
  final normalized = p.normalize(path);
  if (p.isAbsolute(normalized)) {
    return p.normalize(p.relative(normalized, from: workingDirectory));
  }
  return normalized;
}

/// Parses a `dart test --file-reporter json:` stream for completeness and
/// failing suite files.
Future<TestQueueReporterReport> readTestQueueJsonReporterReport(
  String path, {
  required List<String> plannedFiles,
  required String workingDirectory,
}) async {
  final file = File(path);
  if (!await file.exists()) {
    return const TestQueueReporterReport(complete: false);
  }
  final suites = <int, String>{};
  final testSuites = <int, int>{};
  final failures = <String>{};
  final reportedSuites = <String>{};
  var doneSeen = false;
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
        if (suiteId != null && suitePath != null) {
          suites[suiteId] = suitePath;
          reportedSuites.add(
            _normalizeTestQueueSuitePath(suitePath, workingDirectory),
          );
        }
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
    } else if (type == 'done') {
      doneSeen = true;
    }
  }
  final planned = plannedFiles
      .map((file) => p.normalize(file))
      .toSet();
  final covered = planned.every(reportedSuites.contains);
  return TestQueueReporterReport(
    complete: doneSeen && covered,
    failures: failures.toList()..sort(),
  );
}

/// Runs one set of test files, retrying each failed file exactly once.
///
/// Selective retry requires a complete reporter run covering every planned
/// file. A truncated or crashed run is reported as `infra-failed` and never
/// retried.
Future<TestQueueShardRetryOutcome> runTestQueueShardWithRetry({
  required List<String> files,
  required Future<int> Function(List<String> files, String jsonPath) run,
  required String Function() nextJsonPath,
  required Future<TestQueueReporterReport> Function(
    String jsonPath,
    List<String> plannedFiles,
  )
  readReport,
  required void Function(String message) log,
  String Function(String file)? displayFile,
  String? label,
}) async {
  if (files.isEmpty) return const TestQueueShardRetryOutcome(passed: true);
  final display = displayFile ?? (file) => file;
  final step = label ?? 'test-shard';
  final firstJson = nextJsonPath();
  final exitCode = await run(files, firstJson);
  final report = await readReport(firstJson, files);
  if (!report.complete) {
    log('$step produced an incomplete test report; marking infra-failed.');
    return TestQueueShardRetryOutcome(
      passed: false,
      failingFiles: [step],
      summary: 'infra-failed',
    );
  }
  if (exitCode == 0 && report.failures.isEmpty) {
    return const TestQueueShardRetryOutcome(passed: true);
  }
  if (report.failures.isEmpty) {
    log('$step failed with exit $exitCode and no reportable file.');
    return TestQueueShardRetryOutcome(
      passed: false,
      failingFiles: [step],
      summary: 'tests-failed',
    );
  }
  log(
    '$step retrying ${report.failures.length} failed file(s): '
    '${report.failures.join(', ')}',
  );
  final flakes = <String>[];
  final stillFailing = <String>[];
  for (final file in report.failures) {
    final retryJson = nextJsonPath();
    final retryExit = await run([file], retryJson);
    final retryReport = await readReport(retryJson, [file]);
    if (retryExit == 0 && retryReport.complete && retryReport.failures.isEmpty) {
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

Future<List<String>?> _listTestQueueShardFiles({
  required String candidateRoot,
  required String packageDir,
  required List<String> args,
  required void Function(String message) log,
}) async {
  final script = p.join(
    candidateRoot,
    'scripts',
    'ci',
    'list_test_shard.sh',
  );
  final scriptArgs = [...args];
  log('\$ list_test_shard.sh ${scriptArgs.join(' ')}');
  ProcessResult result;
  try {
    result = await Process.run(
      'bash',
      [script, '.', ...scriptArgs],
      workingDirectory: packageDir,
    );
  } on ProcessException catch (error) {
    log('Failed to run list_test_shard.sh: ${error.message}');
    return null;
  }
  if (result.exitCode != 0) {
    log('list_test_shard.sh failed: ${result.stderr}');
    return null;
  }
  return result.stdout
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}

bool _commandAvailable(String name) {
  try {
    final which = Process.runSync(
      Platform.isWindows ? 'where' : 'which',
      [name],
    );
    return which.exitCode == 0;
  } on Object {
    return false;
  }
}

bool testQueueLocaleIsUtf8(String? value) {
  if (value == null) return false;
  final normalized = value.trim().toUpperCase();
  return normalized.contains('UTF-8') || normalized.contains('UTF8');
}

/// Builds the environment for one lane step, ensuring a UTF-8 locale.
///
/// An already-UTF-8 inherited `LANG` or `LC_ALL` is kept; otherwise it is set
/// to `en_US.UTF-8`. Explicit step overrides are preserved before the locale
/// default is applied.
Map<String, String> testQueueStepEnvironment({
  Map<String, String>? environment,
  Map<String, String>? inherited,
}) {
  final merged = <String, String>{
    ...(inherited ?? Platform.environment),
    ...?environment,
  };
  for (final key in const ['LANG', 'LC_ALL']) {
    if (!testQueueLocaleIsUtf8(merged[key])) {
      merged[key] = 'en_US.UTF-8';
    }
  }
  return merged;
}

/// Runs [command] inside the worker's process group.
///
/// The worker is the group leader and records that group before any suite
/// starts, so every descendant stays reachable by one group signal.
Future<int> runTestQueueProcess({
  required List<String> command,
  required String workingDirectory,
  int nice = 0,
  Map<String, String>? environment,
  void Function(String message)? onOutput,
  required void Function(String message) log,
}) async {
  if (command.isEmpty) return 1;
  final base = (nice > 0 && !Platform.isWindows)
      ? ['nice', '-n', '$nice', ...command]
      : command;
  log('\$ ${base.join(' ')}');
  void forward(String message) {
    log(message);
    onOutput?.call(message);
  }

  Process process;
  try {
    process = await Process.start(
      base.first,
      base.sublist(1),
      workingDirectory: workingDirectory,
      environment: testQueueStepEnvironment(environment: environment),
    );
  } on ProcessException catch (error) {
    log('Failed to start ${base.first}: ${error.message}');
    return 127;
  }
  final stdoutDone = process.stdout
      .transform(const SystemEncoding().decoder)
      .listen(forward)
      .asFuture<void>();
  final stderrDone = process.stderr
      .transform(const SystemEncoding().decoder)
      .listen(forward)
      .asFuture<void>();
  final exitCode = await process.exitCode;
  await Future.wait([stdoutDone, stderrDone]);
  if (exitCode != 0) log('(exit $exitCode)');
  return exitCode;
}
