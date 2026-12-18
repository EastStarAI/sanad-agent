part of '../../sanad_dev_cli.dart';

class TestQueueLaneOutcome {
  const TestQueueLaneOutcome({
    required this.passed,
    this.flakes = const [],
    this.failingFiles = const [],
    this.unverified = const [],
    this.summary,
  });

  final bool passed;
  final List<TestQueueFlake> flakes;
  final List<String> failingFiles;
  final List<String> unverified;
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

typedef TestQueueChangedFilesResolver =
    Future<List<String>?> Function(
      TestQueueContext context,
      String baseSha,
      String candidateSha,
    );

typedef TestQueueGroupAliveChecker = Future<bool> Function(int pgid);
typedef TestQueueGroupTerminator = Future<void> Function(int pgid);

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
  final worktreePath = p.normalize(context.candidateWorktreePath);
  final primaryRoot = p.normalize(context.primaryRoot);
  if (!p.isWithin(primaryRoot, worktreePath)) {
    log('Candidate worktree is outside the primary checkout.');
    return const _CandidatePreparation(rejection: 'invalid-worktree');
  }
  var registered = await _testQueueWorktreeRegistered(context, worktreePath);
  if (!registered && await Directory(worktreePath).exists()) {
    await runTestQueueGit(context.workspaceRoot, ['worktree', 'prune']);
    registered = await _testQueueWorktreeRegistered(context, worktreePath);
    if (!registered && await Directory(worktreePath).exists()) {
      log('Candidate path exists but is not a registered queue worktree.');
      return const _CandidatePreparation(rejection: 'invalid-worktree');
    }
  }
  if (!registered) {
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
  } else {
    final toplevel = await runTestQueueGit(worktreePath, [
      'rev-parse',
      '--show-toplevel',
    ]);
    final toplevelPath = toplevel.exitCode == 0
        ? p.normalize(toplevel.stdout.toString().trim())
        : null;
    if (toplevelPath == null || !p.equals(toplevelPath, worktreePath)) {
      log('Candidate worktree root does not match its expected path.');
      return const _CandidatePreparation(rejection: 'invalid-worktree');
    }
    final symbolic = await runTestQueueGit(worktreePath, [
      'symbolic-ref',
      '-q',
      'HEAD',
    ]);
    if (symbolic.exitCode == 0) {
      log('Candidate worktree is attached to a branch; refusing to reset it.');
      return const _CandidatePreparation(rejection: 'invalid-worktree');
    }
  }
  final reset = await runTestQueueGit(worktreePath, [
    'reset',
    '--hard',
    baseSha,
  ]);
  if (reset.exitCode != 0) {
    log('Failed to reset candidate worktree: ${reset.stderr}');
    return const _CandidatePreparation(rejection: 'worktree-error');
  }
  final clean = await runTestQueueGit(worktreePath, ['clean', '-fdx']);
  if (clean.exitCode != 0) {
    log('Candidate worktree cleanup failed: ${clean.stderr}');
    return const _CandidatePreparation(rejection: 'cleanup-failed');
  }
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

Future<bool> _cleanupTestQueueCandidate(TestQueueContext context) async {
  final worktreePath = p.normalize(context.candidateWorktreePath);
  if (!p.isWithin(p.normalize(context.primaryRoot), worktreePath)) return false;
  if (!await _testQueueWorktreeRegistered(context, worktreePath)) return true;
  final reset = await runTestQueueGit(worktreePath, ['reset', '--hard', 'HEAD']);
  final clean = await runTestQueueGit(worktreePath, ['clean', '-fdx']);
  return reset.exitCode == 0 && clean.exitCode == 0;
}

Future<List<String>?> _defaultCandidateChangedFiles(
  TestQueueContext context,
  String baseSha,
  String candidateSha,
) async {
  final result = await runTestQueueGit(context.candidateWorktreePath, [
    'diff',
    '--name-only',
    baseSha,
    candidateSha,
  ]);
  if (result.exitCode != 0) return null;
  return result.stdout
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}

/// Returns the candidate's `lane_inputs.txt` text, or null when it is missing.
Future<String?> _candidateLaneInputs(TestQueueContext context) async {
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

Future<TestQueueJob?> claimNextQueuedTestQueueJob(
  TestQueueContext context, {
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
}) {
  final clock = now ?? DateTime.now;
  return withTestQueueQueueLock(context, () async {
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
  });
}

Future<TestQueueJob> executeTestQueueJob(
  TestQueueContext context,
  TestQueueJob job, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  TestQueueChangedFilesResolver? changedFilesResolver,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final logFile = File(context.logPathFor(job.id));
  await logFile.parent.create(recursive: true);
  final sink = logFile.openWrite(mode: FileMode.append);
  void fileLog(String message) => sink.writeln(message);
  var finished = false;
  var candidateValid = false;
  Future<void> finish() async {
    if (finished) return;
    finished = true;
    await sink.flush();
    await sink.close();
  }

  Future<TestQueueJob> fail(String verdict, String reason) {
    job
      ..status = 'done'
      ..verdict = verdict
      ..reason = reason;
    return _finalizeJob(context, job, clock, log);
  }

  try {
    fileLog(
      '== job ${job.id} branch=${job.branch} lanes=${job.requestedLanesText} ==',
    );
    final baseSha = await resolveTestQueueRef(
      context,
      'refs/heads/local/integration',
    );
    if (baseSha == null) {
      fileLog('local/integration does not exist.');
      return await fail('failed', 'missing-integration');
    }
    job.base = baseSha;
    final preparation = await _prepareTestQueueCandidate(
      context: context,
      baseSha: baseSha,
      branch: job.branch,
      log: fileLog,
    );
    if (preparation.rejection != null) {
      return await fail(
        preparation.rejection == 'conflict' ? 'rejected' : 'failed',
        preparation.rejection!,
      );
    }
    candidateValid = true;
    final candidateSha = preparation.candidateSha!;
    job.candidate = candidateSha;

    final changed = await (changedFilesResolver ??
        _defaultCandidateChangedFiles)(context, baseSha, candidateSha);
    if (changed == null) {
      fileLog('Could not compute changed files for the candidate.');
      return await fail('failed', 'diff-failed');
    }
    final laneInputs = await _candidateLaneInputs(context);
    final affected = classifyTestQueueLanes(
      changedPaths: changed,
      laneInputs: laneInputs,
    ).lanes;
    job.affectedLanes = affected;
    final lanes = job.requestedLanes != null
        ? [...job.requestedLanes!]
        : [...affected];
    job.lanes = lanes;
    fileLog(
      'Affected lanes: ${affected.isEmpty ? '(none)' : affected.join(', ')}',
    );
    fileLog('Running lanes: ${lanes.isEmpty ? '(none)' : lanes.join(', ')}');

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
    job.unverified = [...outcome.unverified];

    if (!outcome.passed) {
      job.failingFiles = [...outcome.failingFiles];
      return await fail('failed', outcome.summary ?? 'tests-failed');
    }

    final covered = job.requestedLanes == null ||
        affected.every(lanes.contains);
    if (!covered) {
      fileLog('Explicit lanes do not cover affected lanes; diagnostic only.');
      return await fail('diagnostic', 'partial-lanes');
    }
    final unverified = outcome.unverified.toSet();
    if ((unverified.contains('client-web-chrome') &&
            testQueueTouchesClientWeb(changed)) ||
        (unverified.contains('native-stt-runtime') &&
            testQueueNativeInputsChanged(
              changedPaths: changed,
              laneInputs: laneInputs,
            ))) {
      final blocker = unverified.contains('client-web-chrome')
          ? 'client-web-chrome'
          : 'native-stt-runtime';
      fileLog('Promotion withheld: $blocker is unverified.');
      return await fail('unverified', blocker);
    }

    if (!await _cleanupTestQueueCandidate(context)) {
      fileLog('Candidate worktree cleanup failed before promotion.');
      return await fail('failed', 'cleanup-failed');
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
      return await _finalizeJob(context, job, clock, log);
    }
    final currentResult = await runTestQueueGit(context.primaryRoot, [
      'rev-parse',
      '--verify',
      '--quiet',
      'refs/heads/local/integration',
    ]);
    final current = currentResult.exitCode == 0
        ? currentResult.stdout.toString().trim()
        : null;
    if (current == candidateSha) {
      job
        ..status = 'done'
        ..verdict = 'green'
        ..advanced = true;
      fileLog('local/integration already points at $candidateSha.');
      return await _finalizeJob(context, job, clock, log);
    }
    if (current != null && current != baseSha) {
      fileLog(
        'local/integration moved before advance; re-queueing ${job.branch}.',
      );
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
      return await _finalizeJob(context, job, clock, log);
    }
    fileLog('Could not update local/integration: ${advance.stderr}');
    return await fail('failed', 'update-error');
  } finally {
    if (candidateValid) {
      final cleaned = await _cleanupTestQueueCandidate(context);
      if (!cleaned) fileLog('Candidate worktree cleanup failed at job exit.');
    }
    await finish();
  }
}

Future<TestQueueJob> _finalizeJob(
  TestQueueContext context,
  TestQueueJob job,
  DateTime Function() now,
  void Function(String message) log,
) async {
  final started = DateTime.tryParse(job.startedAt ?? '');
  final finished = now();
  job
    ..activePgid = null
    ..finishedAt = finished.toUtc().toIso8601String();
  job.durationMs = started == null
      ? 0
      : finished.difference(started).inMilliseconds;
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

bool _defaultTestQueueGroupAlive(int pgid) {
  if (pgid <= 0) return false;
  if (Platform.isWindows) return false;
  try {
    final result = Process.runSync('kill', ['-0', '-$pgid']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

Future<void> _defaultTerminateTestQueueGroup(int pgid) async {
  if (pgid <= 0) return;
  if (Platform.isWindows) {
    await Process.run('taskkill', ['/PID', '$pgid', '/T', '/F']);
    return;
  }
  await Process.run('kill', ['-TERM', '-$pgid']);
  await Future<void>.delayed(const Duration(milliseconds: 200));
  await Process.run('kill', ['-KILL', '-$pgid']);
}

/// Recovers jobs left `running` by a dead worker after proving their suite
/// process groups are gone. Returns false when a group could not be stopped
/// and the job must stay `running`.
Future<bool> recoverInterruptedTestQueueJobs(
  TestQueueContext context, {
  DateTime Function()? now,
  Future<bool> Function(int pgid)? groupAlive,
  Future<void> Function(int pgid)? terminateGroup,
  Duration waitTimeout = const Duration(seconds: 10),
  Duration poll = const Duration(milliseconds: 100),
}) async {
  final clock = now ?? DateTime.now;
  final aliveCheck = groupAlive ?? (pgid) async => _defaultTestQueueGroupAlive(pgid);
  final terminator = terminateGroup ?? _defaultTerminateTestQueueGroup;
  final jobs = await readTestQueueJobs(context);
  for (final job in jobs) {
    if (job.status != 'running') continue;
    final pgid = job.activePgid;
    if (pgid != null && pgid > 0) {
      if (await aliveCheck(pgid)) {
        await terminator(pgid);
        final deadline = clock().add(waitTimeout);
        var alive = await aliveCheck(pgid);
        while (alive && clock().isBefore(deadline)) {
          await Future<void>.delayed(poll);
          alive = await aliveCheck(pgid);
        }
        if (alive) return false;
      }
    }
    job
      ..status = 'done'
      ..verdict = 'interrupted'
      ..reason = 'worker-died'
      ..activePgid = null
      ..finishedAt = clock().toUtc().toIso8601String();
    final started = DateTime.tryParse(job.startedAt ?? '');
    job.durationMs = started == null
        ? 0
        : clock().difference(started).inMilliseconds;
    if (job.durationMs! < 0) job.durationMs = 0;
    await writeTestQueueJob(context, job);
  }
  return true;
}

void _noopTestQueueLog(String message) {}

Future<TestQueueJob?> processNextTestQueueJob(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  TestQueueChangedFilesResolver? changedFilesResolver,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final job = await claimNextQueuedTestQueueJob(
    context,
    isAlive: isAlive,
    processId: processId,
    now: now,
  );
  if (job == null) return null;
  return executeTestQueueJob(
    context,
    job,
    laneExecutor: laneExecutor,
    isAlive: isAlive,
    processId: processId,
    now: now,
    changedFilesResolver: changedFilesResolver,
    log: log,
  );
}

Future<TestQueueJob?> runNextTestQueueJob(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  TestQueueChangedFilesResolver? changedFilesResolver,
  Duration poll = const Duration(milliseconds: 200),
  Duration? lockTimeout,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final runLock = await TestQueueOsLock.acquire(
    File(context.runLockFile),
    poll: poll,
    timeout: lockTimeout,
  );
  try {
    return await processNextTestQueueJob(
      context,
      laneExecutor: laneExecutor,
      isAlive: isAlive,
      processId: processId,
      now: now,
      changedFilesResolver: changedFilesResolver,
      log: log,
    );
  } finally {
    await runLock.release();
  }
}

Future<int> runTestQueueWorker(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  Duration poll = const Duration(milliseconds: 100),
  TestQueueChangedFilesResolver? changedFilesResolver,
  void Function(String message) log = _noopTestQueueLog,
  void Function(String message) logError = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final workerPid = processId ?? pid;
  final runLock = await TestQueueOsLock.tryAcquire(File(context.runLockFile));
  if (runLock == null) {
    log('Another test-queue worker already owns the queue.');
    return 0;
  }
  var runLockReleased = false;
  try {
    await withTestQueueQueueLock(context, () async {
      await writeTestQueueWorkerRecord(
        context,
        processId: workerPid,
        startedAt: clock(),
      );
    });
    if (!await recoverInterruptedTestQueueJobs(context, now: clock)) {
      logError(
        'An interrupted job process group is still alive; refusing to run.',
      );
      return 1;
    }
    while (true) {
      final job = await processNextTestQueueJob(
        context,
        laneExecutor: laneExecutor,
        isAlive: isAlive,
        processId: workerPid,
        now: clock,
        changedFilesResolver: changedFilesResolver,
        log: log,
      );
      if (job != null) continue;
      final retired = await retireTestQueueWorkerIfEmpty(
        context,
        processId: workerPid,
        onRetiring: () async {
          await runLock.release();
          runLockReleased = true;
        },
      );
      if (retired) break;
    }
  } on Object catch (error) {
    logError(error.toString());
    return 1;
  } finally {
    if (!runLockReleased) await runLock.release();
  }
  return 0;
}
