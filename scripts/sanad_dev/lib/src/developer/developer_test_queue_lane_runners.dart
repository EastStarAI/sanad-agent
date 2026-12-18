part of '../../sanad_dev_cli.dart';

class _LaneRecorder {
  final List<TestQueueFlake> flakes = [];
  final List<String> failingFiles = [];
  final List<String> unverified = [];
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

  Future<void> setProcessGroup(int? pgid) async {
    job.activePgid = pgid;
    await writeTestQueueJob(context, job);
  }

  Future<int> runProcess({
    required List<String> command,
    required String workingDirectory,
    int nice = 0,
    Map<String, String>? environment,
  }) {
    return runTestQueueProcess(
      command: command,
      workingDirectory: workingDirectory,
      nice: nice,
      log: log,
      onProcessGroup: setProcessGroup,
      environment: environment,
    );
  }

  Future<TestQueueShardRetryOutcome> runFiles({
    required String label,
    required List<String> files,
    required String workingDirectory,
    required List<String> commandPrefix,
    required int concurrency,
    int nice = 0,
    Map<String, String>? environment,
    String Function(String file)? displayFile,
  }) async {
    await Directory(context.tempDir).create(recursive: true);
    return runTestQueueShardWithRetry(
      files: files,
      label: label,
      displayFile: displayFile,
      nextJsonPath: nextJsonPath,
      readReport: (jsonPath, planned) => readTestQueueJsonReporterReport(
        jsonPath,
        plannedFiles: planned,
        workingDirectory: workingDirectory,
      ),
      log: log,
      run: (subset, jsonPath) {
        final command = <String>[
          ...commandPrefix,
          ...subset,
          if (concurrency > 0) ...['--concurrency', '$concurrency'],
          '--file-reporter',
          'json:$jsonPath',
        ];
        return runProcess(
          command: command,
          workingDirectory: workingDirectory,
          nice: nice,
          environment: environment,
        );
      },
    );
  }
}

Future<bool> _ensureTestQueueDeps({
  required _ShardContext shard,
  required String workingDirectory,
  required List<String> baseCommand,
}) async {
  final code = await shard.runProcess(
    command: [...baseCommand, 'pub', 'get'],
    workingDirectory: workingDirectory,
  );
  return code == 0;
}

TestQueueShardExecution _currentTestQueueShardExecution() {
  final capacity = readTestQueueSystemCapacity();
  return chooseTestQueueShardExecution(
    cpuCores: capacity.cpuCores,
    loadAverage: capacity.loadAverage,
    freeMemoryBytes: capacity.freeMemoryBytes,
    totalMemoryBytes: capacity.totalMemoryBytes,
  );
}

Future<bool> _runShardedPackageLane({
  required _ShardContext shard,
  required String packageRelativePath,
  required List<String> baseCommand,
  required bool genL10nFirst,
  required _LaneRecorder recorder,
  int totalShards = 4,
  Set<String> excludeFiles = const {},
}) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final packageDir = p.join(candidateRoot, packageRelativePath);
  shard.log('== $packageRelativePath: dependency resolution ==');
  if (!await _ensureTestQueueDeps(
    shard: shard,
    workingDirectory: packageDir,
    baseCommand: baseCommand,
  )) {
    recorder.failingFiles.add('$packageRelativePath/pub-get');
    recorder.summary = 'test-setup-failed';
    return false;
  }
  if (genL10nFirst) {
    shard.log('== $packageRelativePath: generate localizations ==');
    final gen = await shard.runProcess(
      command: [...baseCommand, 'gen-l10n'],
      workingDirectory: packageDir,
    );
    if (gen != 0) {
      recorder.failingFiles.add('$packageRelativePath/gen-l10n');
      recorder.summary = 'test-setup-failed';
      return false;
    }
  }
  final testCommand = [...baseCommand, 'test'];
  for (var index = 0; index < totalShards; index++) {
    final listed = await _listTestQueueShardFiles(
      candidateRoot: candidateRoot,
      packageDir: packageDir,
      args: ['$index', '$totalShards'],
      log: shard.log,
    );
    if (listed == null) {
      recorder.failingFiles.add('$packageRelativePath/shard-${index + 1}');
      recorder.summary = 'shard-listing-failed';
      return false;
    }
    final files = listed.where((f) => !excludeFiles.contains(f)).toList();
    if (files.isEmpty) continue;
    final execution = _currentTestQueueShardExecution();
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
  final isolatedList = await _listTestQueueShardFiles(
    candidateRoot: candidateRoot,
    packageDir: packageDir,
    args: ['--isolated'],
    log: shard.log,
  );
  if (isolatedList == null) {
    recorder.failingFiles.add('$packageRelativePath/isolated-listing');
    recorder.summary = 'shard-listing-failed';
    return false;
  }
  final isolated = isolatedList
      .where((f) => !excludeFiles.contains(f))
      .toList();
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
  for (final file in files) {
    shard.log('== supervisor: $file ==');
    var exitCode = await shard.runProcess(
      command: ['node', '--test', file],
      workingDirectory: skillDir,
    );
    if (exitCode == 0) continue;
    exitCode = await shard.runProcess(
      command: ['node', '--test', file],
      workingDirectory: skillDir,
    );
    if (exitCode == 0) {
      recorder.flakes.add(
        TestQueueFlake(lane: shard.lane, file: 'supervisor/$file'),
      );
      shard.log('Flake: supervisor/$file passed on retry.');
      continue;
    }
    recorder.failingFiles.add('supervisor/$file');
    recorder.summary = 'tests-failed';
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
    shard: shard,
    workingDirectory: packageDir,
    baseCommand: const ['fvm', 'dart'],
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
  final entries = testQueueLaneTestEntries(
    inputs,
    'sanad-dev',
    'scripts/sanad_dev/',
  );
  if (entries.isEmpty) return true;
  shard.log('== scripts/sanad_dev: ${entries.length} file(s) ==');
  final execution = _currentTestQueueShardExecution();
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

String? _testQueueNativeLibraryPath(String candidateRoot, String primaryRoot) {
  final override = Platform.environment['SANAD_WHISPER_LIB'];
  if (override != null && override.isNotEmpty && File(override).existsSync()) {
    return override;
  }
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isLinux
      ? 'linux'
      : Platform.isWindows
      ? 'windows'
      : null;
  if (os == null) return null;
  final abi = Abi.current().toString().toLowerCase();
  final cpu = abi.contains('arm64')
      ? 'arm64'
      : abi.contains('x64')
      ? 'x64'
      : null;
  if (cpu == null) return null;
  final tag = '$os-$cpu';
  final shim = os == 'macos'
      ? 'libsanad_whisper.dylib'
      : os == 'linux'
      ? 'libsanad_whisper.so'
      : 'sanad_whisper.dll';
  final directories = [tag, if (os == 'macos' && cpu == 'arm64') 'macos'];
  for (final root in [candidateRoot, primaryRoot]) {
    for (final directory in directories) {
      final path = p.join(root, 'agent', 'native', directory, shim);
      if (File(path).existsSync()) return path;
    }
  }
  return null;
}

Future<bool> _runNativeSttLane(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final packageDir = p.join(candidateRoot, 'agent');
  final laneFile = File(
    p.join(candidateRoot, 'scripts', 'ci', 'lane_inputs.txt'),
  );
  final inputs = parseTestQueueLaneInputs(
    await laneFile.exists() ? await laneFile.readAsString() : '',
  );
  final entries = testQueueLaneTestEntries(inputs, 'native-stt', 'agent/');
  if (entries.isEmpty) return true;
  final libraryPath = _testQueueNativeLibraryPath(
    candidateRoot,
    shard.context.primaryRoot,
  );
  if (libraryPath == null) {
    shard.log(
      'Native dictation runtime prerequisite is missing; lane unverified.',
    );
    recorder.unverified.add('native-stt-runtime');
    return true;
  }
  shard.log('== agent: dependency resolution ==');
  if (!await _ensureTestQueueDeps(
    shard: shard,
    workingDirectory: packageDir,
    baseCommand: const ['fvm', 'dart'],
  )) {
    recorder.failingFiles.add('agent/pub-get');
    recorder.summary = 'test-setup-failed';
    return false;
  }
  shard.log('== native-stt: ${entries.length} file(s) ==');
  final execution = _currentTestQueueShardExecution();
  final outcome = await shard.runFiles(
    label: 'native-stt',
    files: entries,
    workingDirectory: packageDir,
    commandPrefix: const ['fvm', 'dart', 'test'],
    concurrency: execution.concurrency,
    nice: execution.nice,
    environment: {
      'SANAD_WHISPER_LIB': libraryPath,
      'SANAD_STT_REQUIRE_NATIVE': '1',
    },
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

bool testQueueChromeAvailable() {
  final override = Platform.environment['CHROME_EXECUTABLE'];
  if (override != null && override.isNotEmpty && File(override).existsSync()) {
    return true;
  }
  if (Platform.isMacOS &&
      File(
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      ).existsSync()) {
    return true;
  }
  for (final name in [
    'google-chrome',
    'google-chrome-stable',
    'chromium',
    'chromium-browser',
  ]) {
    if (_commandAvailable(name)) return true;
  }
  return false;
}

Future<bool> _runClientChromeCheck(
  _ShardContext shard,
  _LaneRecorder recorder,
) async {
  const guardFile = 'test/web/web_startup_platform_guard_test.dart';
  final clientDir = p.join(shard.context.candidateWorktreePath, 'client');
  if (!File(p.join(clientDir, guardFile)).existsSync()) {
    shard.log('Client web guard test file is missing; marking unverified.');
    recorder.unverified.add('client-web-chrome');
    return true;
  }
  if (!testQueueChromeAvailable()) {
    shard.log('Chrome is unavailable; client web test unverified.');
    recorder.unverified.add('client-web-chrome');
    return true;
  }
  shard.log('== client: chrome web startup guard ==');
  var exitCode = await shard.runProcess(
    command: ['fvm', 'flutter', 'test', '--platform', 'chrome', guardFile],
    workingDirectory: clientDir,
  );
  if (exitCode == 0) return true;
  exitCode = await shard.runProcess(
    command: ['fvm', 'flutter', 'test', '--platform', 'chrome', guardFile],
    workingDirectory: clientDir,
  );
  if (exitCode == 0) {
    recorder.flakes.add(
      TestQueueFlake(lane: shard.lane, file: 'client/$guardFile'),
    );
    shard.log('Flake: client/$guardFile passed on retry.');
    return true;
  }
  recorder.failingFiles.add('client/$guardFile');
  recorder.summary = 'tests-failed';
  return false;
}

List<List<String>> testQueueDocsGovernanceCommands() => [
  ['ruby', 'scripts/community/validate_governance.rb'],
  ['ruby', 'scripts/ci/check_plan_numbers.rb'],
  ['bash', 'scripts/ci/test_plan_numbers.sh'],
  ['ruby', 'scripts/ci/check_workflow_fork_guards.rb'],
  ['bash', 'scripts/ci/test_workflow_fork_guards.sh'],
  [
    'bash',
    '-c',
    r"""! grep -R "[p]ull_request_target" .github/workflows""",
  ],
  [
    'bash',
    '-c',
    r"""! grep -R -E '[f]irebase|[g]oogle-services|[G]oogleService-Info' .github/workflows""",
  ],
  [
    'bash',
    '-c',
    r"""! git ls-files | grep -E '\.(p12|p8|jks|keystore|mobileprovision|provisionprofile)$'""",
  ],
  [
    'bash',
    '-c',
    r"""! git ls-files | grep -E '(^|/)dsa_priv\.pem$|(^|/)appcast(-rc)?\.xml$'""",
  ],
  [
    'bash',
    '-c',
    r"""! grep -E 'WINDOWS_SIGNING_PFX|Prepared Authenticode|Authenticode verification' .github/workflows/release.yml scripts/install.ps1 client/release/windows/release.ps1""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'environment: release-publication' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'validation_only:' .github/workflows/release.yml""",
  ],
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
    shard.log(
      '== docs governance step ${index + 1}/${steps.length}: '
      '${command.join(' ')} ==',
    );
    var exitCode = await shard.runProcess(
      command: command,
      workingDirectory: candidateRoot,
    );
    if (exitCode != 0) {
      shard.log('Step failed (exit $exitCode); retrying once.');
      exitCode = await shard.runProcess(
        command: command,
        workingDirectory: candidateRoot,
      );
      if (exitCode == 0) {
        recorder.flakes.add(TestQueueFlake(lane: shard.lane, file: label));
        shard.log('Flake: docs step $index passed on retry.');
        continue;
      }
      recorder.failingFiles.add('docs/step-${index + 1}');
      recorder.summary = 'tests-failed';
      shard.log('Failed docs governance step: ${command.join(' ')} ($label)');
      return false;
    }
  }
  return true;
}

Future<String?> _candidateLaneInputsText(TestQueueContext context) async {
  final file = File(
    p.join(
      context.candidateWorktreePath,
      'scripts',
      'ci',
      'lane_inputs.txt',
    ),
  );
  if (!await file.exists()) return null;
  return file.readAsString();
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
  final laneInputsText = await _candidateLaneInputsText(context);
  final laneInputs = parseTestQueueLaneInputs(laneInputsText ?? '');
  final nativeTestFiles = testQueueLaneTestEntries(
    laneInputs,
    'native-stt',
    'agent/',
  ).toSet();
  final excludeFromAgent =
      lanes.contains('native-stt') ? nativeTestFiles : const <String>{};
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
          excludeFiles: excludeFromAgent,
        );
      case 'client':
        passed = await _runShardedPackageLane(
          shard: laneShard,
          packageRelativePath: 'client',
          baseCommand: const ['fvm', 'flutter'],
          genL10nFirst: true,
          recorder: recorder,
        );
        if (passed) {
          passed = await _runClientChromeCheck(laneShard, recorder);
        }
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
        unverified: recorder.unverified,
        summary: recorder.summary ?? 'tests-failed',
      );
    }
  }
  return TestQueueLaneOutcome(
    passed: true,
    flakes: recorder.flakes,
    unverified: recorder.unverified,
  );
}
