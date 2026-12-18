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

/// Parses `git worktree list --porcelain` for worktrees where
/// `local/integration` is checked out as a branch.
List<String> parseTestQueueIntegrationCheckouts(String porcelain) {
  final paths = <String>[];
  String? current;
  for (final line in porcelain.split('\n')) {
    if (line.startsWith('worktree ')) {
      current = p.normalize(line.substring('worktree '.length).trim());
    } else if (line.trim() == 'branch refs/heads/local/integration' &&
        current != null) {
      paths.add(current);
    }
  }
  return paths;
}

Future<List<String>> testQueueIntegrationCheckoutPaths(
  TestQueueContext context,
) async {
  final result = await runTestQueueGit(context.workspaceRoot, [
    'worktree',
    'list',
    '--porcelain',
  ]);
  if (result.exitCode != 0) return const [];
  return parseTestQueueIntegrationCheckouts(result.stdout.toString());
}

String testQueueIntegrationCheckoutWarning(List<String> paths) {
  final where = paths.join(', ');
  return 'Warning: local/integration is checked out in $where; '
      'advancing it will leave that worktree stale.';
}

String testQueueIntegrationCheckoutFailure(List<String> paths) =>
    'update-error: integration branch checked out in ${paths.join(', ')}';

Future<_CandidatePreparation> _prepareTestQueueCandidate({
  required TestQueueContext context,
  required String baseSha,
  required String branch,
  required int jobId,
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
  final mergeMessage =
      'Merge $branch into local/integration (test-queue job $jobId)';
  final merge = await runTestQueueGit(worktreePath, [
    'merge',
    '--no-ff',
    '-m',
    mergeMessage,
    branchSha,
  ]);
  final mergeOutput = '${merge.stdout}${merge.stderr}';
  log('\$ git merge --no-ff -m "$mergeMessage" $branchSha');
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
  DateTime Function()? now,
}) async {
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
  DateTime Function()? now,
  TestQueueChangedFilesResolver? changedFilesResolver,
  TestQueueFreeSpaceReader? freeSpaceReader,
  int? minFreeDiskBytes,
  String? systemTempPath,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final clock = now ?? DateTime.now;
  final logFile = File(context.logPathFor(job.id));
  await logFile.parent.create(recursive: true);
  final sink = logFile.openWrite(mode: FileMode.append);
  void fileLog(String message) => sink.writeln(message);
  var finished = false;
  var candidateValid = false;
  String? jobTmpRoot;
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
    final String tmpRoot;
    try {
      tmpRoot = await readTestQueueTmpRoot(context);
    } on TestQueueException catch (error) {
      fileLog(error.message);
      return await fail('failed', 'invalid-tmp-root');
    }
    jobTmpRoot = tmpRoot;
    final diskFloor =
        minFreeDiskBytes ?? await readTestQueueMinFreeDiskBytes(context);
    final diskReading = await probeTestQueueDiskSpace(
      statePath: context.stateDir,
      tmpRootPath: tmpRoot,
      systemTempPath: systemTempPath ?? Directory.systemTemp.path,
      reader: freeSpaceReader ?? defaultTestQueueFreeSpace,
    );
    if (testQueueDiskSpaceIsLow(diskReading, diskFloor)) {
      fileLog(formatTestQueueLowDiskMessage(diskReading, diskFloor));
      return await fail('blocked', 'low-disk');
    }
    await prepareTestQueueJobTempDir(tmpRoot, job.id, reset: true);
    final baseSha = await resolveTestQueueRef(
      context,
      'refs/heads/local/integration',
    );
    if (baseSha == null) {
      fileLog('local/integration does not exist.');
      return await fail('failed', 'missing-integration');
    }
    job.base = baseSha;
    final initialCheckouts = await testQueueIntegrationCheckoutPaths(context);
    if (initialCheckouts.isNotEmpty) {
      fileLog(testQueueIntegrationCheckoutWarning(initialCheckouts));
    }
    final preparation = await _prepareTestQueueCandidate(
      context: context,
      baseSha: baseSha,
      branch: job.branch,
      jobId: job.id,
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

    final advanceCheckouts = await testQueueIntegrationCheckoutPaths(context);
    if (advanceCheckouts.isNotEmpty) {
      final reason = testQueueIntegrationCheckoutFailure(advanceCheckouts);
      fileLog(testQueueIntegrationCheckoutWarning(advanceCheckouts));
      fileLog('Refusing advance: $reason');
      return await fail('failed', reason);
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
      await _backupTestQueueIntegration(context, job, fileLog);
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
      await _backupTestQueueIntegration(context, job, fileLog);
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
    if (jobTmpRoot != null) {
      await removeTestQueueJobTempDir(jobTmpRoot, job.id);
    }
    await finish();
  }
}

/// Non-interactive environment for the best-effort backup push.
Map<String, String> testQueueBackupPushEnvironment([
  Map<String, String>? base,
]) {
  final environment = base ?? Platform.environment;
  return {
    ...environment,
    'GIT_TERMINAL_PROMPT': '0',
    'GIT_ASKPASS': 'true',
    'SSH_ASKPASS': 'true',
    'SSH_ASKPASS_REQUIRE': 'never',
    'GCM_INTERACTIVE': 'never',
  };
}

/// Pushes `local/integration` best-effort with no prompts and a bounded wait.
///
/// Returns null on success, or a warning message on any failure or timeout.
Future<String?> pushTestQueueBackup({
  required String root,
  required String remote,
  Duration timeout = const Duration(seconds: 30),
}) async {
  try {
    final process = await Process.start(
      'git',
      ['-C', root, 'push', remote, 'local/integration'],
      environment: testQueueBackupPushEnvironment(),
    );
    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    final outSub = process.stdout
        .transform(const SystemEncoding().decoder)
        .listen(stdoutBuffer.write);
    final errSub = process.stderr
        .transform(const SystemEncoding().decoder)
        .listen(stderrBuffer.write);
    var timedOut = false;
    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        process.kill(ProcessSignal.sigkill);
        return process.exitCode;
      },
    );
    await outSub.cancel();
    await errSub.cancel();
    if (timedOut) {
      return 'Backup push to $remote timed out after '
          '${timeout.inMilliseconds}ms';
    }
    if (exitCode == 0) return null;
    final output = '${stderrBuffer.toString()}${stdoutBuffer.toString()}'.trim();
    return output.isEmpty
        ? 'git push to $remote failed (exit $exitCode)'
        : output;
  } on Object catch (error) {
    return 'Backup push to $remote failed: $error';
  }
}

/// Best-effort backup push after a green advance; failure is a warning only.
Future<void> _backupTestQueueIntegration(
  TestQueueContext context,
  TestQueueJob job,
  void Function(String message) log,
) async {
  final remote = await readTestQueueBackupRemote(context);
  if (remote == null) return;
  job.backupRemote = remote;
  final warning = await pushTestQueueBackup(
    root: context.primaryRoot,
    remote: remote,
  );
  if (warning == null) {
    log('Backed up local/integration to $remote.');
    return;
  }
  job.backupWarning = warning;
  log('Backup push warning: $warning');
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

