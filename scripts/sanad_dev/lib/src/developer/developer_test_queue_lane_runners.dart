part of '../../sanad_dev_cli.dart';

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

/// Resolves dependencies and (for the client) generates localizations below
/// [root]; [root] is the candidate checkout for a serial lane or one shard's
/// disposable scratch for a parallel one.
Future<bool> _prepareShardedPackageWorkspace({
  required _ShardContext shard,
  required String root,
  required String packageRelativePath,
  required List<String> baseCommand,
  required bool genL10nFirst,
  required _LaneRecorder recorder,
}) async {
  final packageDir = p.join(root, packageRelativePath);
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
  return true;
}

/// Runs one file-shard plan in [packageDir] and logs its bounded budget.
Future<TestQueueShardRetryOutcome> _runShardPlan({
  required _ShardContext shard,
  required TestShardPlan plan,
  required String packageDir,
  required String packageRelativePath,
  required List<String> testCommand,
  required int concurrency,
}) {
  final execution = shard.execution;
  shard.log(
    '== ${plan.label}: ${plan.files.length} file(s), '
    'concurrency $concurrency'
    '${execution.useNice ? ' nice ${execution.nice}' : ''} ==',
  );
  return shard.runFiles(
    label: plan.label,
    files: plan.files,
    workingDirectory: packageDir,
    commandPrefix: testCommand,
    concurrency: concurrency,
    nice: execution.nice,
    displayFile: (file) => '$packageRelativePath/$file',
  );
}

/// Inputs a sharded package lane reads from the candidate checkout.
///
/// A scratch shard must carry the package, its path dependencies, the FVM pin
/// and every non-package path its tests read (the client brand assets live
/// under `docs/`). Untracked runtime state, secrets and stale builds stay out
/// through the tracked inventory.
/// Inputs from [testQueueShardScratchInputs] that exist in [root].
///
/// A fixture or a narrower checkout may lack a path dependency; the missing
/// input is then skipped instead of failing the copy before `pub get` can
/// report the real resolution error.
Future<List<String>> _existingShardScratchInputs(
  String root,
  String packageRelativePath,
) async {
  final inputs = <String>[];
  for (final input in testQueueShardScratchInputs(packageRelativePath)) {
    final type = await FileSystemEntity.type(
      p.join(root, input),
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound) inputs.add(input);
  }
  return inputs;
}

List<String> testQueueShardScratchInputs(String packageRelativePath) {
  switch (packageRelativePath) {
    case 'client':
      return const [
        '.fvmrc',
        'client',
        'docs',
        'release/contract',
        'shared/auth_lock',
        'shared/client_identity',
        'shared/public_service_endpoints',
      ];
    case 'agent':
      return const [
        '.fvmrc',
        'agent',
        'release/contract',
        'shared/auth_lock',
        'shared/client_identity',
        'shared/windows_path',
      ];
    case 'scripts/sanad_dev':
      return const [
        '.fvmrc',
        'scripts/sanad_dev',
        'shared/public_service_endpoints',
        'shared/windows_path',
      ];
    default:
      return ['.fvmrc', packageRelativePath];
  }
}

Future<bool> _runShardedPackageLane({
  required _ShardContext shard,
  required String packageRelativePath,
  required List<String> baseCommand,
  required bool genL10nFirst,
  required _LaneRecorder recorder,
  required int totalShards,
  required int maxConcurrentShards,
  required bool isolateShards,
  bool noPubOnShards = false,
  Set<String> excludeFiles = const {},
  Set<String>? includeFiles,
}) async {
  final candidateRoot = shard.context.candidateWorktreePath;
  final packageDir = p.join(candidateRoot, packageRelativePath);
  final shardProcesses = maxConcurrentShards < 1 ? 1 : maxConcurrentShards;
  // Parallel shards are legal only because each one runs in its own
  // disposable scratch copy; without that isolation the lane stays serial.
  final parallelShards = isolateShards && shardProcesses > 1;
  final perShardConcurrency = parallelShards
      ? max(1, shard.execution.concurrency ~/ shardProcesses)
      : shard.execution.concurrency;
  // The candidate checkout is always prepared: the isolated serial pass runs
  // there after the shards. A parallel shard prepares its own scratch on top.
  if (!await _prepareShardedPackageWorkspace(
    shard: shard,
    root: candidateRoot,
    packageRelativePath: packageRelativePath,
    baseCommand: baseCommand,
    genL10nFirst: genL10nFirst,
    recorder: recorder,
  )) {
    return false;
  }
  final testCommand = [...baseCommand, 'test', if (noPubOnShards) '--no-pub'];
  final partitions = <List<String>>[];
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
    partitions.add(
      listed
          .where(
            (file) =>
                !excludeFiles.contains(file) &&
                (includeFiles == null || includeFiles.contains(file)),
          )
          .toList(),
    );
  }
  final plans = buildTestShardPlans(
    partitions: partitions,
    labelPrefix: packageRelativePath,
  );
  final scratchBase = parallelShards
      ? p.join(testQueueJobTempDir(shard.tmpRoot, shard.job.id), 'shards')
      : null;
  final executor = TestShardExecutor(
    maxConcurrency: shardProcesses,
    // Keep the pre-existing serial short circuit: a terminal shard failure
    // starts no further shard, and started shards still drain.
    stopStartingAfterFailure: true,
    runShard: (plan) async {
      if (!parallelShards) {
        return _runShardPlan(
          shard: shard,
          plan: plan,
          packageDir: packageDir,
          packageRelativePath: packageRelativePath,
          testCommand: testCommand,
          concurrency: perShardConcurrency,
        );
      }
      final TestShardScratch scratch;
      try {
        scratch = await TestShardScratch.prepare(
          sourceRoot: candidateRoot,
          scratchBase: scratchBase!,
          label:
              '${packageRelativePath.replaceAll('/', '-')}-'
              'shard-${plan.index + 1}',
          relativeInputs: await _existingShardScratchInputs(
            candidateRoot,
            packageRelativePath,
          ),
        );
      } on Object catch (error) {
        shard.log('Shard isolation failed for ${plan.label}: $error');
        return TestQueueShardRetryOutcome(
          passed: false,
          failingFiles: [plan.label],
          summary: 'shard-isolation-failed',
        );
      }
      try {
        final scratchRecorder = _LaneRecorder();
        if (!await _prepareShardedPackageWorkspace(
          shard: shard,
          root: scratch.root,
          packageRelativePath: packageRelativePath,
          baseCommand: baseCommand,
          genL10nFirst: genL10nFirst,
          recorder: scratchRecorder,
        )) {
          return TestQueueShardRetryOutcome(
            passed: false,
            failingFiles: [...scratchRecorder.failingFiles],
            summary: scratchRecorder.summary,
          );
        }
        return await _runShardPlan(
          shard: shard,
          plan: plan,
          packageDir: p.join(scratch.root, packageRelativePath),
          packageRelativePath: packageRelativePath,
          testCommand: testCommand,
          concurrency: perShardConcurrency,
        );
      } finally {
        // The shard owns this root; dispose only after its run drained.
        await scratch.dispose();
      }
    },
  );
  final shardOutcomes = await executor.run(plans);
  final aggregate = aggregateTestShardOutcomes(shardOutcomes);
  recorder.flakes.addAll(
    aggregate.flakes.map(
      (file) => TestQueueFlake(lane: shard.lane, file: file),
    ),
  );
  if (!aggregate.passed) {
    recorder.failingFiles.addAll(aggregate.failingFiles);
    recorder.summary = aggregate.summary ?? 'tests-failed';
    return false;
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
      .where(
        (f) =>
            !excludeFiles.contains(f) &&
            (includeFiles == null || includeFiles.contains(f)),
      )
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
  if (files.isEmpty) return true;
  final execution = shard.execution;
  shard.log(
    '== supervisor: ${files.length} file(s), '
    'concurrency ${execution.concurrency} ==',
  );
  final output = <String>[];
  final exitCode = await shard.runProcess(
    command: testQueueSupervisorCommand(
      files,
      concurrency: execution.concurrency,
    ),
    workingDirectory: skillDir,
    nice: execution.nice,
    onOutput: output.add,
  );
  if (exitCode == 0) return true;
  final failedFiles = parseTestQueueNodeTestFailures(output, files: files);
  if (failedFiles.isEmpty) {
    shard.log('Supervisor tests failed without a reportable file.');
    recorder.failingFiles.add('supervisor/test');
    recorder.summary = 'tests-failed';
    return false;
  }
  for (final file in failedFiles) {
    final retryCode = await shard.runProcess(
      command: ['node', '--test', file],
      workingDirectory: skillDir,
      nice: execution.nice,
    );
    if (retryCode == 0) {
      recorder.flakes.add(
        TestQueueFlake(lane: shard.lane, file: 'supervisor/$file'),
      );
      shard.log('Flake: supervisor/$file passed on retry.');
      continue;
    }
    recorder.failingFiles.add('supervisor/$file');
    recorder.summary = 'tests-failed';
  }
  return recorder.failingFiles.isEmpty;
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
    maxConcurrentShards: 1,
    isolateShards: false,
  )) {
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
  final changed = await _sanadDevChangedTestFiles(shard);
  final included = <String>{...entries, ...?changed};
  if (included.isEmpty) return true;
  shard.log('== scripts/sanad_dev: ${included.length} file(s) ==');
  return _runShardedPackageLane(
    shard: shard,
    packageRelativePath: 'scripts/sanad_dev',
    baseCommand: const ['fvm', 'dart'],
    genL10nFirst: false,
    recorder: recorder,
    totalShards: 1,
    maxConcurrentShards: 1,
    isolateShards: false,
    includeFiles: included,
  );
}

/// `scripts/sanad_dev/test` files the candidate branch changed or added,
/// relative to the package, or null when the job carries no candidate
/// identity or its diff cannot be read.
///
/// The lane declares a few entry files, so a branch that edits another test
/// would otherwise land without running it. A deleted file is absent from the
/// candidate listing and therefore never passed to the test binary.
Future<Set<String>?> _sanadDevChangedTestFiles(_ShardContext shard) async {
  final base = shard.job.base;
  final candidate = shard.job.candidate;
  if (base == null || base.isEmpty || candidate == null || candidate.isEmpty) {
    return null;
  }
  final changed = await _defaultCandidateChangedFiles(
    shard.context,
    base,
    candidate,
  );
  if (changed == null) {
    shard.log('Changed files unavailable; running only the declared entries.');
    return null;
  }
  const packagePrefix = 'scripts/sanad_dev/';
  const testPrefix = '${packagePrefix}test/';
  return {
    for (final path in changed)
      if (path.startsWith(testPrefix) && path.endsWith('_test.dart'))
        path.substring(packagePrefix.length),
  };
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
  final laneInputsText = await laneFile.exists()
      ? await laneFile.readAsString()
      : null;
  final entries = testQueueNativeTestEntries(laneInputsText);
  if (entries.isEmpty) return true;
  final prerequisites = discoverTestQueueNativePrerequisites(
    candidateRoot,
    shard.context.primaryRoot,
  );
  if (!prerequisites.complete) {
    shard.log(
      'Native dictation runtime prerequisite is missing '
      '(whisper=${prerequisites.whisperLibraryPath != null}, '
      'sherpa=${prerequisites.sherpaDirectory != null}); lane unverified.',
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
  final execution = shard.execution;
  final outcome = await shard.runFiles(
    label: 'native-stt',
    files: entries,
    workingDirectory: packageDir,
    commandPrefix: const ['fvm', 'dart', 'test'],
    concurrency: execution.concurrency,
    nice: execution.nice,
    environment: {
      'SANAD_WHISPER_LIB': prerequisites.whisperLibraryPath!,
      'SANAD_STT_RUNTIME_DIR': prerequisites.sherpaDirectory!,
      'SANAD_STT_REQUIRE_NATIVE': '1',
      'SANAD_SHERPA_REQUIRE_NATIVE': '1',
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

Future<bool> _runDocsLane(_ShardContext shard, _LaneRecorder recorder) async {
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
    p.join(context.candidateWorktreePath, 'scripts', 'ci', 'lane_inputs.txt'),
  );
  if (!await file.exists()) return null;
  return file.readAsString();
}

class _LaneRunResult {
  _LaneRunResult({
    required this.lane,
    required this.passed,
    required this.recorder,
    required this.durationMs,
  });

  final String lane;
  final bool passed;
  final _LaneRecorder recorder;
  final int durationMs;
}

Future<_LaneRunResult> _runTestQueueLane({
  required TestQueueContext context,
  required TestQueueJob job,
  required String lane,
  required TestQueueShardExecution execution,
  required Set<String> excludeFromAgent,
  required void Function(String message) log,
  required bool isolateShards,
}) async {
  final recorder = _LaneRecorder();
  final laneStarted = DateTime.now();
  log('==== lane $lane ====');
  final tmpRoot = await readTestQueueTmpRoot(context);
  final laneShard = _ShardContext(
    context: context,
    job: job,
    lane: lane,
    execution: execution,
    tmpRoot: tmpRoot,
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
        totalShards: 4,
        maxConcurrentShards: laneShard.execution.shardConcurrency,
        isolateShards: isolateShards,
        excludeFiles: excludeFromAgent,
      );
    case 'client':
      passed = await _runShardedPackageLane(
        shard: laneShard,
        packageRelativePath: 'client',
        baseCommand: const ['fvm', 'flutter'],
        genL10nFirst: true,
        recorder: recorder,
        totalShards: 4,
        maxConcurrentShards: laneShard.execution.shardConcurrency,
        isolateShards: isolateShards,
        noPubOnShards: true,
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
  final durationMs = DateTime.now().difference(laneStarted).inMilliseconds;
  log('== lane $lane elapsed ${(durationMs / 1000).toStringAsFixed(1)}s ==');
  return _LaneRunResult(
    lane: lane,
    passed: passed,
    recorder: recorder,
    durationMs: durationMs < 0 ? 0 : durationMs,
  );
}

Future<List<_LaneRunResult>> _runTestQueueLaneGroup({
  required List<String> group,
  required TestQueueContext context,
  required TestQueueJob job,
  required TestQueueShardExecution execution,
  required Set<String> excludeFromAgent,
  required void Function(String message) log,
  required bool isolateShards,
}) async {
  final results = <_LaneRunResult>[];
  for (final lane in group) {
    final result = await _runTestQueueLane(
      context: context,
      job: job,
      lane: lane,
      execution: execution,
      excludeFromAgent: excludeFromAgent,
      log: log,
      isolateShards: isolateShards,
    );
    results.add(result);
    if (!result.passed) break;
  }
  return results;
}

Future<TestQueueLaneOutcome> executeTestQueueLanes({
  required TestQueueContext context,
  required TestQueueJob job,
  required String candidateWorktree,
  required String baseSha,
  required String candidateSha,
  required List<String> lanes,
  required void Function(String message) log,
  TestQueueSystemCapacity Function()? capacityReader,
  TestAdmissionWaitPolicy admissionWait = const TestAdmissionWaitPolicy(),
  TestAdmissionLedger? admissionLedger,
  DateTime Function()? now,
  bool isolateShards = false,
}) async {
  final laneInputsText = await _candidateLaneInputsText(context);
  final nativeTestFiles = testQueueNativeTestEntries(laneInputsText).toSet();
  final excludeFromAgent = lanes.contains('native-stt')
      ? nativeTestFiles
      : const <String>{};
  final capacity = capacityReader ?? readTestQueueSystemCapacity;
  // One owner-only ledger for this OS user, shared by the queue and the shared
  // runner. Tests inject a throwaway root; production resolves the real home.
  final ledger =
      admissionLedger ??
      TestAdmissionLedger(
        root: resolveTestAdmissionLedgerRoot(Platform.environment),
        readCapacity: capacity,
        costTable: testAdmissionQueueCostTable,
        // One transaction per outer sample: the outer wait owns the backoff.
        retry: const TestAdmissionRetry(attempts: 1),
        sleep: admissionWait.sleep,
        now: now,
        log: log,
      );
  final kind = lanes.contains('client') ? 'client' : 'agent';
  final runId =
      '$testAdmissionLandingRunIdPrefix${job.id}-$pid-'
      '${(now ?? DateTime.now)().microsecondsSinceEpoch}';
  // Pressure, load and outstanding reservations are transient: keep the
  // request's place and wait with a periodic notice up to the documented
  // maximum instead of failing the job after a few samples.
  final lease = await waitForTestQueueAdmission<TestAdmissionLedgerLease>(
    attempt: () async {
      final outcome = await ledger.admit(
        runId: runId,
        kind: kind,
        proposals: [TestAdmissionProposal(kind: kind)],
        // Keep the pending ticket across samples so the common pending order
        // gives this request its turn instead of letting small grants jump it.
        retainPending: true,
      );
      return (value: outcome.lease, waitReason: outcome.waitReason);
    },
    log: log,
    policy: admissionWait,
  );
  if (lease == null) {
    try {
      await ledger.releasePending(runId);
    } on Object {
      // The pending TTL reclaims an abandoned place anyway.
    }
    log(
      'Test admission stayed denied up to the documented maximum; '
      'blocking the job instead of failing it.',
    );
    return TestQueueLaneOutcome(
      passed: false,
      blocked: true,
      flakes: const [],
      failingFiles: const [],
      unverified: const [],
      laneDurationsMs: const {},
      summary: 'capacity-unavailable',
    );
  }
  final outcome = await _runAdmittedTestQueueLanes(
    context: context,
    job: job,
    lanes: lanes,
    execution: testQueueShardExecutionFromAdmission(lease.grant),
    excludeFromAgent: excludeFromAgent,
    log: log,
    isolateShards: isolateShards,
  );
  // The lane executor drained every owned child before returning, so the
  // durable charge is released only on that verified completion. A thrown or
  // killed job keeps its reservation for owner-gone reclaim or the stale TTL.
  await lease.release();
  return outcome;
}

Future<TestQueueLaneOutcome> _runAdmittedTestQueueLanes({
  required TestQueueContext context,
  required TestQueueJob job,
  required List<String> lanes,
  required TestQueueShardExecution execution,
  required Set<String> excludeFromAgent,
  required void Function(String message) log,
  required bool isolateShards,
}) async {
  final results = <String, _LaneRunResult>{};
  if (testQueueLanesRunConcurrently(execution)) {
    final groups = testQueueLaneConcurrencyGroups(lanes);
    final budgets = testQueueLaneGroupExecutions(groups, execution);
    final groupResults = await Future.wait([
      for (var index = 0; index < groups.length; index++)
        _runTestQueueLaneGroup(
          group: groups[index],
          context: context,
          job: job,
          execution: budgets[index],
          excludeFromAgent: excludeFromAgent,
          log: log,
          isolateShards: isolateShards,
        ),
    ]);
    for (final group in groupResults) {
      for (final result in group) {
        results[result.lane] = result;
      }
    }
  } else {
    for (final lane in lanes) {
      final result = await _runTestQueueLane(
        context: context,
        job: job,
        lane: lane,
        execution: execution,
        excludeFromAgent: excludeFromAgent,
        log: log,
        isolateShards: isolateShards,
      );
      results[lane] = result;
      if (!result.passed) break;
    }
  }
  final recorder = _LaneRecorder();
  final laneDurationsMs = <String, int>{};
  for (final lane in lanes) {
    final result = results[lane];
    if (result == null) continue;
    laneDurationsMs[lane] = result.durationMs;
    recorder.flakes.addAll(result.recorder.flakes);
    recorder.unverified.addAll(result.recorder.unverified);
    if (!result.passed) {
      recorder.failingFiles.addAll(result.recorder.failingFiles);
      recorder.summary = result.recorder.summary ?? 'tests-failed';
      return TestQueueLaneOutcome(
        passed: false,
        flakes: recorder.flakes,
        failingFiles: recorder.failingFiles,
        unverified: recorder.unverified,
        laneDurationsMs: laneDurationsMs,
        summary: recorder.summary,
      );
    }
  }
  return TestQueueLaneOutcome(
    passed: true,
    flakes: recorder.flakes,
    unverified: recorder.unverified,
    laneDurationsMs: laneDurationsMs,
  );
}
