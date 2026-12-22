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
