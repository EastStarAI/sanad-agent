part of '../../sanad_dev_cli.dart';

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

class _LaneRecorder {
  final List<TestQueueFlake> flakes = [];
  final List<String> failingFiles = [];
  String? summary;
}

class _ShardContext {
  _ShardContext({
    required this.context,
    required this.job,
    required this.lane,
    required this.log,
  });

  final TestQueueContext context;
  final TestQueueJob job;
  final String lane;
  final void Function(String) log;
  int _jsonCounter = 0;

  String nextJsonPath() {
    _jsonCounter++;
    return p.join(
      context.tempDir,
      '${job.id}-$lane-${DateTime.now().microsecondsSinceEpoch}-'
      '$_jsonCounter.json',
    );
  }

  Future<TestQueueShardRetryOutcome> runFiles({
    required String label,
    required List<String> files,
    required String workingDirectory,
    required List<String> commandPrefix,
    required int concurrency,
    int nice = 0,
    bool jsonReporter = true,
    bool retryAllOnUnknownFailure = false,
    String Function(String file)? displayFile,
  }) async {
    await Directory(context.tempDir).create(recursive: true);
    return runTestQueueShardWithRetry(
      files: files,
      label: label,
      displayFile: displayFile,
      retryAllOnUnknownFailure: retryAllOnUnknownFailure,
      nextJsonPath: nextJsonPath,
      readFailures: readTestQueueJsonReporterFailures,
      log: log,
      run: (subset, jsonPath) {
        final command = <String>[
          ...commandPrefix,
          ...subset,
          if (concurrency > 0) ...['--concurrency', '$concurrency'],
          if (jsonReporter) ...['--file-reporter', 'json:$jsonPath'],
        ];
        return runTestQueueProcess(
          command: command,
          workingDirectory: workingDirectory,
          nice: nice,
          log: log,
        );
      },
    );
  }
}

Future<bool> _ensureTestQueueDeps({
  required String workingDirectory,
  required List<String> baseCommand,
  required void Function(String message) log,
}) async {
  final code = await runTestQueueProcess(
    command: [...baseCommand, 'pub', 'get'],
    workingDirectory: workingDirectory,
    log: log,
  );
  return code == 0;
}

String _stripPrefixPath(String file, String prefix) =>
    file.startsWith(prefix) ? file.substring(prefix.length) : file;

Future<bool> _runShardedPackageLane({
  required _ShardContext shard,
  required String packageRelativePath,
  required List<String> baseCommand,
  required bool genL10nFirst,
  required _LaneRecorder recorder,
  int totalShards = 4,
}) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final packageDir = p.join(candidateRoot, packageRelativePath);
  shard.log('== $packageRelativePath: dependency resolution ==');
  if (!await _ensureTestQueueDeps(
    workingDirectory: packageDir,
    baseCommand: baseCommand,
    log: shard.log,
  )) {
    recorder.failingFiles.add('$packageRelativePath/pub-get');
    recorder.summary = 'test-setup-failed';
    return false;
  }
  if (genL10nFirst) {
    shard.log('== $packageRelativePath: generate localizations ==');
    final gen = await runTestQueueProcess(
      command: [...baseCommand, 'gen-l10n'],
      workingDirectory: packageDir,
      log: shard.log,
    );
    if (gen != 0) {
      recorder.failingFiles.add('$packageRelativePath/gen-l10n');
      recorder.summary = 'test-setup-failed';
      return false;
    }
  }
  final testCommand = [...baseCommand, 'test'];
  for (var index = 0; index < totalShards; index++) {
    final files = await _listTestQueueShardFiles(
      candidateRoot: candidateRoot,
      packageDir: packageDir,
      args: ['$index', '$totalShards'],
      log: shard.log,
    );
    if (files == null) {
      recorder.failingFiles.add('$packageRelativePath/shard-${index + 1}');
      recorder.summary = 'shard-listing-failed';
      return false;
    }
    if (files.isEmpty) continue;
    final capacity = readTestQueueSystemCapacity();
    final execution = chooseTestQueueShardExecution(
      cpuCores: capacity.cpuCores,
      loadAverage: capacity.loadAverage,
      freeMemoryBytes: capacity.freeMemoryBytes,
      totalMemoryBytes: capacity.totalMemoryBytes,
    );
    shard.log(
      '== $packageRelativePath shard ${index + 1}/$totalShards: '
      '${files.length} file(s), concurrency ${execution.concurrency}'
      '${execution.useNice ? ' nice ${execution.nice}' : ''} ==',
    );
    final outcome = await shard.runFiles(
      label: '$packageRelativePath shard ${index + 1}/$totalShards',
      files: files,
      workingDirectory: packageDir,
      commandPrefix: testCommand,
      concurrency: execution.concurrency,
      nice: execution.nice,
      displayFile: (file) => '$packageRelativePath/$file',
    );
    recorder.flakes.addAll(
      outcome.flakes.map(
        (file) => TestQueueFlake(lane: shard.lane, file: file),
      ),
    );
    if (!outcome.passed) {
      recorder.failingFiles.addAll(outcome.failingFiles);
      recorder.summary = outcome.summary ?? 'tests-failed';
      return false;
    }
  }
  final isolated = await _listTestQueueShardFiles(
    candidateRoot: candidateRoot,
    packageDir: packageDir,
    args: ['--isolated'],
    log: shard.log,
  );
  if (isolated == null) {
    recorder.failingFiles.add('$packageRelativePath/isolated-listing');
    recorder.summary = 'shard-listing-failed';
    return false;
  }
  if (isolated.isNotEmpty) {
    shard.log(
      '== $packageRelativePath isolated: ${isolated.length} file(s), '
      'concurrency 1 ==',
    );
    final outcome = await shard.runFiles(
      label: '$packageRelativePath isolated',
      files: isolated,
      workingDirectory: packageDir,
      commandPrefix: testCommand,
      concurrency: 1,
      displayFile: (file) => '$packageRelativePath/$file',
    );
    recorder.flakes.addAll(
      outcome.flakes.map(
        (file) => TestQueueFlake(lane: shard.lane, file: file),
      ),
    );
    if (!outcome.passed) {
      recorder.failingFiles.addAll(outcome.failingFiles);
      recorder.summary = outcome.summary ?? 'tests-failed';
      return false;
    }
  }
  return true;
}

Future<bool> _runSupervisorLane(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  final skillDir = p.join(
    shard.context.candidateWorktreePath,
    '.agents',
    'skills',
    'delegate-task-supervisor',
  );
  final testDir = Directory(p.join(skillDir, 'test'));
  if (!await testDir.exists()) {
    shard.log('Supervisor test directory is missing.');
    recorder.failingFiles.add('supervisor/test');
    recorder.summary = 'tests-failed';
    return false;
  }
  final files = <String>[];
  await for (final entity in testDir.list()) {
    if (entity is File && entity.path.endsWith('_test.mjs')) {
      files.add('test/${p.basename(entity.path)}');
    }
  }
  files.sort();
  if (files.isEmpty) return true;
  shard.log('== supervisor: ${files.length} file(s) ==');
  final outcome = await shard.runFiles(
    label: 'supervisor',
    files: files,
    workingDirectory: skillDir,
    commandPrefix: const ['node', '--test'],
    concurrency: 0,
    jsonReporter: false,
    retryAllOnUnknownFailure: true,
    displayFile: (file) => 'supervisor/$file',
  );
  recorder.flakes.addAll(
    outcome.flakes.map((file) => TestQueueFlake(lane: shard.lane, file: file)),
  );
  if (!outcome.passed) {
    recorder.failingFiles.addAll(outcome.failingFiles);
    recorder.summary = outcome.summary ?? 'tests-failed';
    return false;
  }
  return true;
}

Future<bool> _runSanadDevLane(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  if (!await _runShardedPackageLane(
    shard: shard,
    packageRelativePath: 'shared/auth_lock',
    baseCommand: const ['fvm', 'dart'],
    genL10nFirst: false,
    recorder: recorder,
    totalShards: 1,
  )) {
    return false;
  }
  final packageDir = p.join(candidateRoot, 'scripts', 'sanad_dev');
  shard.log('== scripts/sanad_dev: dependency resolution ==');
  if (!await _ensureTestQueueDeps(
    workingDirectory: packageDir,
    baseCommand: const ['fvm', 'dart'],
    log: shard.log,
  )) {
    recorder.failingFiles.add('scripts/sanad_dev/pub-get');
    recorder.summary = 'test-setup-failed';
    return false;
  }
  final laneFile = File(
    p.join(candidateRoot, 'scripts', 'ci', 'lane_inputs.txt'),
  );
  final inputs = parseTestQueueLaneInputs(
    await laneFile.exists() ? await laneFile.readAsString() : '',
  );
  final entries = (inputs.entries['sanad-dev'] ?? const <String>[])
      .where((entry) => entry.startsWith('scripts/sanad_dev/'))
      .map((entry) => _stripPrefixPath(entry, 'scripts/sanad_dev/'))
      .toList();
  if (entries.isEmpty) return true;
  shard.log('== scripts/sanad_dev: ${entries.length} file(s) ==');
  final capacity = readTestQueueSystemCapacity();
  final execution = chooseTestQueueShardExecution(
    cpuCores: capacity.cpuCores,
    loadAverage: capacity.loadAverage,
    freeMemoryBytes: capacity.freeMemoryBytes,
    totalMemoryBytes: capacity.totalMemoryBytes,
  );
  final outcome = await shard.runFiles(
    label: 'scripts/sanad_dev',
    files: entries,
    workingDirectory: packageDir,
    commandPrefix: const ['fvm', 'dart', 'test'],
    concurrency: execution.concurrency,
    nice: execution.nice,
    displayFile: (file) => 'scripts/sanad_dev/$file',
  );
  recorder.flakes.addAll(
    outcome.flakes.map((file) => TestQueueFlake(lane: shard.lane, file: file)),
  );
  if (!outcome.passed) {
    recorder.failingFiles.addAll(outcome.failingFiles);
    recorder.summary = outcome.summary ?? 'tests-failed';
    return false;
  }
  return true;
}

Future<bool> _runNativeSttLane(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final packageDir = p.join(candidateRoot, 'agent');
  shard.log('== agent: dependency resolution ==');
  if (!await _ensureTestQueueDeps(
    workingDirectory: packageDir,
    baseCommand: const ['fvm', 'dart'],
    log: shard.log,
  )) {
    recorder.failingFiles.add('agent/pub-get');
    recorder.summary = 'test-setup-failed';
    return false;
  }
  final laneFile = File(
    p.join(candidateRoot, 'scripts', 'ci', 'lane_inputs.txt'),
  );
  final inputs = parseTestQueueLaneInputs(
    await laneFile.exists() ? await laneFile.readAsString() : '',
  );
  final entries = (inputs.entries['native-stt'] ?? const <String>[])
      .where((entry) => entry.startsWith('agent/'))
      .map((entry) => _stripPrefixPath(entry, 'agent/'))
      .toList();
  if (entries.isEmpty) return true;
  shard.log('== native-stt: ${entries.length} file(s) ==');
  final capacity = readTestQueueSystemCapacity();
  final execution = chooseTestQueueShardExecution(
    cpuCores: capacity.cpuCores,
    loadAverage: capacity.loadAverage,
    freeMemoryBytes: capacity.freeMemoryBytes,
    totalMemoryBytes: capacity.totalMemoryBytes,
  );
  final outcome = await shard.runFiles(
    label: 'native-stt',
    files: entries,
    workingDirectory: packageDir,
    commandPrefix: const ['fvm', 'dart', 'test'],
    concurrency: execution.concurrency,
    nice: execution.nice,
    displayFile: (file) => 'agent/$file',
  );
  recorder.flakes.addAll(
    outcome.flakes.map((file) => TestQueueFlake(lane: shard.lane, file: file)),
  );
  if (!outcome.passed) {
    recorder.failingFiles.addAll(outcome.failingFiles);
    recorder.summary = outcome.summary ?? 'tests-failed';
    return false;
  }
  return true;
}

List<List<String>> testQueueDocsGovernanceCommands() => [
  ['ruby', 'scripts/community/validate_governance.rb'],
  ['ruby', 'scripts/ci/check_plan_numbers.rb'],
  ['bash', 'scripts/ci/test_plan_numbers.sh'],
  [
    'bash',
    '-c',
    r"""test "$(git ls-files '.vscode/*.json' | sort)" = $'.vscode/extensions.json\n.vscode/launch.json\n.vscode/tasks.json'""",
  ],
  [
    'ruby',
    '-rjson',
    '-e',
    'ARGV.each { |path| JSON.parse(File.read(path)) }',
    '.vscode/extensions.json',
    '.vscode/launch.json',
    '.vscode/tasks.json',
  ],
  [
    'bash',
    '-c',
    r"""! grep -R -E '/Users/|/Volumes/|[A-Za-z]:[/\\]' .vscode""",
  ],
  [
    'ruby',
    '-rjson',
    '-e',
    'values = JSON.parse(File.read(".vscode/tasks.json")).fetch("tasks")'
        '.flat_map { |task| [task["label"], task["command"], *Array(task["args"])] }.compact; '
        'abort("ownership-sensitive VS Code task") if values.any? { |value| '
        r'value.match?(/\b(?:switch|stop|restart|takeover)\b|cleanup-target-orphans/i) }',
    '.vscode/tasks.json',
  ],
  ['bash', 'scripts/community/test_sync_labels.sh'],
  ['ruby', 'scripts/community/simulate_workflows.rb'],
];

Future<bool> _runDocsLane(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final steps = testQueueDocsGovernanceCommands();
  for (var index = 0; index < steps.length; index++) {
    final command = steps[index];
    final label = 'docs:${command.length > 1 ? command[1] : index}';
    final display = label.replaceAll(':', ':/').replaceAll(' ', '-');
    shard.log('== docs governance step ${index + 1}/${steps.length}: ${command.join(' ')} ==');
    var exitCode = await runTestQueueProcess(
      command: command,
      workingDirectory: candidateRoot,
      log: shard.log,
    );
    if (exitCode != 0) {
      shard.log('Step failed (exit $exitCode); retrying once.');
      exitCode = await runTestQueueProcess(
        command: command,
        workingDirectory: candidateRoot,
        log: shard.log,
      );
      if (exitCode == 0) {
        recorder.flakes.add(
          TestQueueFlake(lane: shard.lane, file: 'docs:$index'),
        );
        shard.log('Flake: docs step $index passed on retry.');
        continue;
      }
      recorder.failingFiles.add('docs/step-${index + 1}');
      recorder.summary = 'tests-failed';
      shard.log('Failed docs governance step: ${command.join(' ')} ($display)');
      return false;
    }
  }
  return true;
}

Future<TestQueueLaneOutcome> executeTestQueueLanes({
  required TestQueueContext context,
  required TestQueueJob job,
  required String candidateWorktree,
  required String baseSha,
  required String candidateSha,
  required List<String> lanes,
  required void Function(String message) log,
}) async {
  final recorder = _LaneRecorder();
  for (final lane in lanes) {
    log('==== lane $lane ====');
    final laneShard = _ShardContext(
      context: context,
      job: job,
      lane: lane,
      log: log,
    );
    var passed = true;
    switch (lane) {
      case 'agent':
        passed = await _runShardedPackageLane(
          shard: laneShard,
          packageRelativePath: 'agent',
          baseCommand: const ['fvm', 'dart'],
          genL10nFirst: false,
          recorder: recorder,
        );
      case 'client':
        passed = await _runShardedPackageLane(
          shard: laneShard,
          packageRelativePath: 'client',
          baseCommand: const ['fvm', 'flutter'],
          genL10nFirst: true,
          recorder: recorder,
        );
      case 'supervisor':
        passed = await _runSupervisorLane(laneShard, recorder);
      case 'sanad-dev':
        passed = await _runSanadDevLane(laneShard, recorder);
      case 'native-stt':
        passed = await _runNativeSttLane(laneShard, recorder);
      case 'docs':
        passed = await _runDocsLane(laneShard, recorder);
      default:
        recorder.failingFiles.add('lane:$lane');
        recorder.summary = 'unknown-lane';
        passed = false;
    }
    if (!passed) {
      return TestQueueLaneOutcome(
        passed: false,
        flakes: recorder.flakes,
        failingFiles: recorder.failingFiles,
        summary: recorder.summary ?? 'tests-failed',
      );
    }
  }
  return TestQueueLaneOutcome(
    passed: true,
    flakes: recorder.flakes,
  );
}
