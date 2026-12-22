part of '../../sanad_dev_cli.dart';

/// Dispatches the local test-queue commands before Home inference.
Future<bool> dispatchSanadDevTestQueueCommand(
  SanadDevCliInvocation parsed,
  List<String> args,
) async {
  if (parsed.command != 'test-queue') return false;
  await handleSanadDevTestQueueCommand(
    args.length > 1 ? args.sublist(1) : const [],
  );
  return true;
}

Future<void> handleSanadDevTestQueueCommand(List<String> args) async {
  if (args.isEmpty) {
    stderr.write(printTestQueueUsage());
    exitCode = 64;
    return;
  }
  final subcommand = args.first.toLowerCase();
  if (subcommand == '-h' || subcommand == '--help') {
    stdout.write(printTestQueueUsage());
    return;
  }
  if (!const ['enqueue', 'status', 'run', 'log'].contains(subcommand)) {
    stderr.writeln('Unknown test-queue command: $subcommand');
    stderr.write(printTestQueueUsage());
    exitCode = 64;
    return;
  }
  try {
    final parsed = parseTestQueueCliArguments(subcommand, args.sublist(1));
    if (parsed.help) {
      stdout.write(printTestQueueUsage());
      return;
    }
    ensureTestQueuePosixPlatform();
    final context = await resolveTestQueueContext(
      callerDirectory: _callerDirectory,
    );
    switch (subcommand) {
      case 'enqueue':
        await _handleTestQueueEnqueue(context, parsed);
      case 'status':
        await _handleTestQueueStatus(context, parsed);
      case 'run':
        await _handleTestQueueRun(context, parsed);
      case 'log':
        await _handleTestQueueLog(context, parsed);
    }
  } on TestQueueException catch (error) {
    stderr.writeln(error.message);
    exitCode = error.exitStatus;
  }
}

Future<void> _handleTestQueueEnqueue(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  final branch = parsed.branch?.trim();
  if (branch == null || branch.isEmpty) {
    throw const TestQueueException(
      'enqueue requires --branch <ref>.',
      exitStatus: 64,
    );
  }
  final requestedLanes = parseTestQueueRequestedLanes(parsed.lanes);
  final resolved = await resolveTestQueueRef(context, '$branch^{commit}');
  if (resolved == null) {
    throw TestQueueException(
      'Branch "$branch" could not be resolved.',
      exitStatus: 64,
    );
  }
  final target = parsed.targetBranch?.trim();
  final targetBranch = target == null || target.isEmpty
      ? testQueueDefaultTargetBranch
      : target;
  final resolvedTarget = await resolveTestQueueRef(
    context,
    'refs/heads/$targetBranch',
  );
  if (resolvedTarget == null) {
    throw TestQueueException(
      'Target branch "$targetBranch" could not be resolved.',
      exitStatus: 64,
    );
  }
  final targetCheckouts = await testQueueTargetCheckoutPaths(
    context,
    targetBranch,
  );
  if (targetCheckouts.isNotEmpty) {
    stderr.writeln(
      testQueueTargetCheckoutWarning(targetCheckouts, targetBranch),
    );
  }
  if (parsed.backupRemote != null) {
    await setTestQueueBackupRemote(context, parsed.backupRemote!);
  }
  if (parsed.tmpRoot != null) {
    await setTestQueueTmpRoot(context, parsed.tmpRoot!);
  } else {
    await readTestQueueTmpRoot(context);
  }
  final job = await enqueueTestQueueJob(
    context,
    branch: branch,
    requestedLanes: requestedLanes,
    targetBranch: targetBranch,
    noAdvance: parsed.noAdvance,
    startWorker: true,
  );
  final logPath = context.shortPath(context.logPathFor(job.id));
  print(
    'queued ${job.id} ${job.branch} target=${job.targetBranch} '
    'lanes=${job.lanes.isNotEmpty ? job.lanes.join(',') : job.requestedLanesText} '
    '${job.noAdvance ? 'no-advance=true ' : ''}log=$logPath',
  );
}

Future<void> _handleTestQueueStatus(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  if (parsed.brief) {
    print(formatTestQueueBriefLine(await readTestQueueJobs(context)));
    return;
  }
  if (parsed.json) {
    print(await testQueueStatusJson(context));
    return;
  }
  final jobs = await readTestQueueJobs(context);
  if (jobs.isEmpty) {
    print('test-queue is empty.');
    return;
  }
  for (final job in jobs) {
    print(
      formatTestQueueResultLine(
        job,
        logPath: context.shortPath(context.logPathFor(job.id)),
      ),
    );
  }
}

Future<void> _handleTestQueueRun(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  if (parsed.noAdvance) {
    throw const TestQueueException(
      '--no-advance is only valid with enqueue.',
      exitStatus: 64,
    );
  }
  if (parsed.targetBranch != null && parsed.targetBranch!.trim().isNotEmpty) {
    throw const TestQueueException(
      '--target-branch is only valid with enqueue; run drains persisted '
      'per-job targets.',
      exitStatus: 64,
    );
  }
  if (parsed.backupRemote != null) {
    await setTestQueueBackupRemote(context, parsed.backupRemote!);
  }
  if (parsed.tmpRoot != null) {
    await setTestQueueTmpRoot(context, parsed.tmpRoot!);
  }
  await readTestQueueTmpRoot(context);
  final status = await runTestQueueWorker(
    context,
    // The queue owns a disposable candidate checkout, so file shards may run
    // in parallel behind per-shard scratch isolation.
    laneExecutor:
        ({
          required context,
          required job,
          required candidateWorktree,
          required baseSha,
          required candidateSha,
          required lanes,
          required log,
        }) => executeTestQueueLanes(
          context: context,
          job: job,
          candidateWorktree: candidateWorktree,
          baseSha: baseSha,
          candidateSha: candidateSha,
          lanes: lanes,
          log: log,
          isolateShards: true,
        ),
    log: print,
    logError: stderr.writeln,
  );
  if (status != 0) exitCode = status;
}

Future<void> _handleTestQueueLog(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  final jobId = parsed.id;
  if (jobId == null) {
    throw const TestQueueException(
      'log requires a numeric job id.',
      exitStatus: 64,
    );
  }
  final file = File(context.logPathFor(jobId));
  if (!await file.exists()) {
    throw TestQueueException('No log found for job $jobId.', exitStatus: 1);
  }
  stdout.write(await file.readAsString());
}
