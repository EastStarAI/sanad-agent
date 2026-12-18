part of '../../sanad_dev_cli.dart';

class TestQueueLaneOutcome {
  const TestQueueLaneOutcome({
    required this.passed,
    this.flakes = const [],
    this.failingFiles = const [],
    this.summary,
  });

  final bool passed;
  final List<TestQueueFlake> flakes;
  final List<String> failingFiles;
  final String? summary;
}

typedef TestQueueLaneExecutor = Future<TestQueueLaneOutcome> Function({
  required TestQueueContext context,
  required TestQueueJob job,
  required String candidateWorktree,
  required String baseSha,
  required String candidateSha,
  required List<String> lanes,
  required void Function(String message) log,
});

typedef TestQueueWorkerStarter =
    Future<int> Function({
      required String executable,
      required List<String> arguments,
      required String workingDirectory,
      required String callerDirectory,
    });

Future<ProcessResult> runTestQueueGit(String workingDirectory, List<String> args) async {
  try {
    return await Process.run('git', ['-C', workingDirectory, ...args]);
  } on ProcessException {
    throw const TestQueueException(
      'Git is not installed or could not be found in your PATH.',
    );
  }
}

Future<String?> resolveTestQueueRef(
  TestQueueContext context,
  String ref,
) async {
  final result = await runTestQueueGit(context.workspaceRoot, [
    'rev-parse',
    '--verify',
    '--quiet',
    ref,
  ]);
  if (result.exitCode != 0) return null;
  final sha = result.stdout.toString().trim();
  return sha.isEmpty ? null : sha;
}

Future<bool> _testQueueWorktreeRegistered(
  TestQueueContext context,
  String path,
) async {
  final result = await runTestQueueGit(context.workspaceRoot, [
    'worktree',
    'list',
    '--porcelain',
  ]);
  if (result.exitCode != 0) return false;
  for (final line in result.stdout.toString().split('\n')) {
    if (!line.startsWith('worktree ')) continue;
    final listed = p.normalize(line.substring('worktree '.length).trim());
    if (p.equals(listed, p.normalize(path))) return true;
  }
  return false;
}

class _CandidatePreparation {
  const _CandidatePreparation({this.candidateSha, this.rejection});

  final String? candidateSha;
  final String? rejection;
}

Future<_CandidatePreparation> _prepareTestQueueCandidate({
  required TestQueueContext context,
  required String baseSha,
  required String branch,
  required void Function(String message) log,
}) async {
  final branchSha = await resolveTestQueueRef(context, '$branch^{commit}');
  if (branchSha == null) {
    log('Branch "$branch" could not be resolved.');
    return const _CandidatePreparation(rejection: 'missing-branch');
  }
  final worktreePath = context.candidateWorktreePath;
  if (!await _testQueueWorktreeRegistered(context, worktreePath)) {
    if (await Directory(worktreePath).exists()) {
      await runTestQueueGit(context.workspaceRoot, ['worktree', 'prune']);
    }
    await Directory(p.dirname(worktreePath)).create(recursive: true);
    log('Adding candidate worktree at ${context.shortPath(worktreePath)}.');
    final add = await runTestQueueGit(context.primaryRoot, [
      'worktree',
      'add',
      '--detach',
      worktreePath,
      baseSha,
    ]);
    if (add.exitCode != 0) {
      log('Failed to add candidate worktree: ${add.stderr}');
      return const _CandidatePreparation(rejection: 'worktree-error');
    }
  }
  final reset = await runTestQueueGit(worktreePath, ['reset', '--hard', baseSha]);
  if (reset.exitCode != 0) {
    log('Failed to reset candidate worktree: ${reset.stderr}');
    return const _CandidatePreparation(rejection: 'worktree-error');
  }
  await runTestQueueGit(worktreePath, ['clean', '-fdx']);
  final merge = await runTestQueueGit(worktreePath, [
    'merge',
    '--no-ff',
    '--no-edit',
    branchSha,
  ]);
  final mergeOutput = '${merge.stdout}${merge.stderr}';
  log('\$ git merge --no-ff --no-edit $branchSha');
  if (mergeOutput.trim().isNotEmpty) log(mergeOutput.trim());
  if (merge.exitCode != 0) {
    final unmerged = await runTestQueueGit(worktreePath, [
      'diff',
      '--name-only',
      '--diff-filter=U',
    ]);
    final conflicts = unmerged.stdout
        .toString()
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    await runTestQueueGit(worktreePath, ['merge', '--abort']);
    if (conflicts.isNotEmpty ||
        mergeOutput.contains('CONFLICT') ||
        mergeOutput.contains('Automatic merge failed')) {
      if (conflicts.isNotEmpty) {
        log('Conflicted paths: ${conflicts.join(', ')}');
      }
      return const _CandidatePreparation(rejection: 'conflict');
    }
    return const _CandidatePreparation(rejection: 'merge-failed');
  }
  final head = await runTestQueueGit(worktreePath, ['rev-parse', 'HEAD']);
  final candidateSha = head.stdout.toString().trim();
  if (head.exitCode != 0 || candidateSha.isEmpty) {
    log('Could not read candidate HEAD after merge.');
    return const _CandidatePreparation(rejection: 'merge-failed');
  }
  return _CandidatePreparation(candidateSha: candidateSha);
}

Future<List<String>> _candidateChangedFiles({
  required TestQueueContext context,
  required String baseSha,
  required String candidateSha,
}) async {
  final result = await runTestQueueGit(context.candidateWorktreePath, [
    'diff',
    '--name-only',
    baseSha,
    candidateSha,
  ]);
  if (result.exitCode != 0) return const [];
  return result.stdout
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}

Future<String> _candidateLaneInputs(TestQueueContext context) async {
  final file = File(
    p.join(
      context.candidateWorktreePath,
      'scripts',
      'ci',
      'lane_inputs.txt',
    ),
  );
  if (!await file.exists()) return '';
  return file.readAsString();
}

Future<TestQueueJob?> claimNextQueuedTestQueueJob(
  TestQueueContext context, {
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
}) {
  final clock = now ?? DateTime.now;
  return withTestQueueMutateLock(
    context,
    () async {
      final jobs = await readTestQueueJobs(context);
      TestQueueJob? next;
      for (final job in jobs) {
        if (job.status == 'queued') {
          next = job;
          break;
        }
      }
      if (next == null) return null;
      next.status = 'running';
      next.startedAt = clock().toUtc().toIso8601String();
      await writeTestQueueJob(context, next);
      return next;
    },
    isAlive: isAlive,
    processId: processId,
    now: clock,
  );
}

Future<TestQueueJob> executeTestQueueJob(
  TestQueueContext context,
  TestQueueJob job, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final logFile = File(context.logPathFor(job.id));
  await logFile.parent.create(recursive: true);
  final sink = logFile.openWrite(mode: FileMode.append);
  void fileLog(String message) => sink.writeln(message);
  var finished = false;
  Future<void> finish() async {
    if (finished) return;
    finished = true;
    await sink.flush();
    await sink.close();
  }

  try {
    final started = DateTime.tryParse(job.startedAt ?? '') ?? clock();
    fileLog('== job ${job.id} branch=${job.branch} lanes=${job.requestedLanesText} ==');
    final baseSha = await resolveTestQueueRef(
      context,
      'refs/heads/local/integration',
    );
    if (baseSha == null) {
      job
        ..status = 'done'
        ..verdict = 'failed'
        ..reason = 'missing-integration';
      fileLog('local/integration does not exist.');
      return await _finalizeJob(context, job, started, clock, log);
    }
    job.base = baseSha;
    final preparation = await _prepareTestQueueCandidate(
      context: context,
      baseSha: baseSha,
      branch: job.branch,
      log: fileLog,
    );
    if (preparation.rejection != null) {
      final rejection = preparation.rejection!;
      job
        ..status = 'done'
        ..verdict = rejection == 'conflict' ? 'rejected' : 'failed'
        ..reason = rejection;
      return await _finalizeJob(context, job, started, clock, log);
    }
    final candidateSha = preparation.candidateSha!;
    job.candidate = candidateSha;

    List<String> lanes;
    if (job.requestedLanes != null) {
      lanes = [...job.requestedLanes!];
    } else {
      final changed = await _candidateChangedFiles(
        context: context,
        baseSha: baseSha,
        candidateSha: candidateSha,
      );
      final laneInputs = await _candidateLaneInputs(context);
      lanes = classifyTestQueueLanes(
        changedPaths: changed,
        laneInputs: laneInputs,
      ).lanes;
    }
    job.lanes = lanes;
    fileLog(
      lanes.isEmpty
          ? 'No test lanes selected.'
          : 'Lanes: ${lanes.join(', ')}',
    );

    TestQueueLaneOutcome outcome;
    if (lanes.isEmpty) {
      outcome = const TestQueueLaneOutcome(passed: true);
    } else {
      try {
        outcome = await laneExecutor(
          context: context,
          job: job,
          candidateWorktree: context.candidateWorktreePath,
          baseSha: baseSha,
          candidateSha: candidateSha,
          lanes: lanes,
          log: fileLog,
        );
      } on Object catch (error) {
        fileLog('Lane execution error: $error');
        outcome = TestQueueLaneOutcome(
          passed: false,
          failingFiles: [error.toString()],
          summary: 'lane-error',
        );
      }
    }
    job.flakes = [...outcome.flakes];

    if (!outcome.passed) {
      job
        ..status = 'done'
        ..verdict = 'failed'
        ..failingFiles = [...outcome.failingFiles]
        ..reason = outcome.summary;
      return await _finalizeJob(context, job, started, clock, log);
    }

    final advance = await runTestQueueGit(context.primaryRoot, [
      'update-ref',
      'refs/heads/local/integration',
      candidateSha,
      baseSha,
    ]);
    if (advance.exitCode == 0) {
      job
        ..status = 'done'
        ..verdict = 'green'
        ..advanced = true;
      fileLog('Advanced local/integration to $candidateSha.');
      return await _finalizeJob(context, job, started, clock, log);
    }
    fileLog('local/integration moved before advance; re-queueing ${job.branch}.');
    final requeued = await enqueueTestQueueJob(
      context,
      branch: job.branch,
      requestedLanes: job.requestedLanes,
      isAlive: isAlive,
      processId: processId,
      now: clock,
    );
    job
      ..status = 'done'
      ..verdict = 'requeued'
      ..reason = 'integration-moved'
      ..advanced = false
      ..requeuedId = requeued.id;
    return await _finalizeJob(context, job, started, clock, log);
  } finally {
    await finish();
  }
}

Future<TestQueueJob> _finalizeJob(
  TestQueueContext context,
  TestQueueJob job,
  DateTime started,
  DateTime Function() now,
  void Function(String message) log,
) async {
  final finished = now();
  job.finishedAt = finished.toUtc().toIso8601String();
  job.durationMs = finished.difference(started).inMilliseconds;
  if (job.durationMs! < 0) job.durationMs = 0;
  await writeTestQueueJob(context, job);
  log(
    formatTestQueueResultLine(
      job,
      logPath: context.shortPath(context.logPathFor(job.id)),
    ),
  );
  return job;
}

void _noopTestQueueLog(String message) {}

Future<TestQueueJob?> runNextTestQueueJob(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  Duration poll = const Duration(milliseconds: 200),
  Duration? lockTimeout,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final handle = await acquireTestQueueLock(
    File(context.runLockFile),
    pid: processId ?? pid,
    isAlive: isAlive,
    now: clock,
    poll: poll,
    timeout: lockTimeout,
    owner: 'run',
  );
  try {
    final job = await claimNextQueuedTestQueueJob(
      context,
      isAlive: isAlive,
      processId: processId,
      now: clock,
    );
    if (job == null) return null;
    return await executeTestQueueJob(
      context,
      job,
      laneExecutor: laneExecutor,
      isAlive: isAlive,
      processId: processId,
      now: clock,
      log: log,
    );
  } finally {
    await handle.release();
  }
}

Future<int> runTestQueueWorker(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  Duration poll = const Duration(milliseconds: 200),
  void Function(String message) log = _noopTestQueueLog,
  void Function(String message) logError = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final workerPid = processId ?? pid;
  await writeTestQueueWorkerRecord(
    context,
    processId: workerPid,
    startedAt: clock(),
  );
  try {
    while (true) {
      final job = await runNextTestQueueJob(
        context,
        laneExecutor: laneExecutor,
        isAlive: isAlive,
        processId: workerPid,
        now: clock,
        poll: poll,
        log: log,
      );
      if (job == null) break;
    }
  } on Object catch (error) {
    logError(error.toString());
    return 1;
  } finally {
    await clearTestQueueWorkerRecord(context, processId: workerPid);
  }
  return 0;
}

Future<bool> ensureTestQueueWorker(
  TestQueueContext context, {
  required Future<bool> Function(int pid) isAlive,
  TestQueueWorkerStarter? startChild,
  int? processId,
}) async {
  final livePid = await readLiveTestQueueWorkerPid(
    context,
    isAlive: isAlive,
  );
  if (livePid != null) return false;
  final scriptPath = Platform.script.toFilePath();
  final nativeExecutable = sanadDevUsesNativeRuntimeExecutable(
    executablePath: Platform.resolvedExecutable,
    scriptPath: scriptPath,
  );
  final arguments = [
    if (!nativeExecutable) scriptPath,
    'test-queue',
    'run',
  ];
  final starter = startChild ?? startSanadDevBackgroundChild;
  await starter(
    executable: Platform.resolvedExecutable,
    arguments: arguments,
    workingDirectory: context.primaryRoot,
    callerDirectory: context.primaryRoot,
  );
  return true;
}

String printTestQueueUsage() => '''
Usage: sanad-dev test-queue <command> [options]

Commands:
  enqueue --branch <ref> [--lanes auto|<lane,...>]  Queue a branch for full-suite testing.
  status [--json]                                   Show queued and completed jobs.
  run                                               Drain the FIFO queue (worker).
  log <id>                                          Print a job log.

Lanes: ${testQueueLaneOrder.join(', ')}
State lives under <git-common-dir>/sanad-test-queue/.
''';
