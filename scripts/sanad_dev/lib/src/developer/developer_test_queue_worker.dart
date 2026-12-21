part of '../../sanad_dev_cli.dart';

bool _defaultTestQueueGroupAlive(int pgid) {
  if (pgid <= 0) return false;
  try {
    final result = Process.runSync('kill', ['-0', '-$pgid']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

Future<void> _defaultTerminateTestQueueGroup(int pgid) async {
  if (pgid <= 0) return;
  await Process.run('kill', ['-TERM', '-$pgid']);
  await Future<void>.delayed(const Duration(milliseconds: 200));
  await Process.run('kill', ['-KILL', '-$pgid']);
}

/// Recovers jobs left `running` by a dead worker after terminating and proving
/// gone the worker's recorded process group. Returns false when the recorded
/// group is missing or survives, so a replacement worker never runs
/// concurrently with an old process tree.
Future<bool> recoverInterruptedTestQueueJobs(
  TestQueueContext context, {
  DateTime Function()? now,
  Future<bool> Function(int pgid)? groupAlive,
  Future<void> Function(int pgid)? terminateGroup,
  Duration waitTimeout = const Duration(seconds: 10),
  Duration poll = const Duration(milliseconds: 100),
  int? recordedGroupId,
  bool useRecordedGroupSnapshot = false,
}) async {
  ensureTestQueuePosixPlatform();
  final clock = now ?? DateTime.now;
  final jobs = await readTestQueueJobs(context);
  final running = jobs.where((job) => job.status == 'running').toList();
  if (running.isEmpty) return true;
  final int? pgid;
  if (useRecordedGroupSnapshot) {
    // The replacement worker already overwrote worker.json; never read it.
    pgid = recordedGroupId;
  } else {
    final record = await readTestQueueWorkerRecord(context);
    pgid = record?.processGroupId;
  }
  if (pgid == null || pgid <= 0) return false;
  final aliveCheck =
      groupAlive ?? (group) async => _defaultTestQueueGroupAlive(group);
  final terminator = terminateGroup ?? _defaultTerminateTestQueueGroup;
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
  for (final job in running) {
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
  DateTime Function()? now,
  TestQueueChangedFilesResolver? changedFilesResolver,
  void Function(String message) log = _noopTestQueueLog,
}) async {
  final job = await claimNextQueuedTestQueueJob(context, now: now);
  if (job == null) return null;
  return executeTestQueueJob(
    context,
    job,
    laneExecutor: laneExecutor,
    now: now,
    changedFilesResolver: changedFilesResolver,
    log: log,
  );
}

Future<TestQueueJob?> runNextTestQueueJob(
  TestQueueContext context, {
  required TestQueueLaneExecutor laneExecutor,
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
  int? processId,
  DateTime Function()? now,
  Duration poll = const Duration(milliseconds: 100),
  TestQueueChangedFilesResolver? changedFilesResolver,
  void Function(String message) log = _noopTestQueueLog,
  void Function(String message) logError = _noopTestQueueLog,
  int Function()? makeGroupLeader,
  Future<bool> Function(int pgid)? groupAlive,
  Future<void> Function(int pgid)? terminateGroup,
  Duration waitTimeout = const Duration(seconds: 10),
}) async {
  ensureTestQueuePosixPlatform();
  final clock = now ?? DateTime.now;
  final workerPid = processId ?? pid;
  final runLock = await TestQueueOsLock.tryAcquire(File(context.runLockFile));
  if (runLock == null) {
    log('Another test-queue worker already owns the queue.');
    return 0;
  }
  var runLockReleased = false;
  try {
    final previousWorker = await readTestQueueWorkerRecord(context);
    final workerPgid = (makeGroupLeader ?? ensureTestQueueProcessGroupLeader)();
    await withTestQueueQueueLock(context, () async {
      await writeTestQueueWorkerRecord(
        context,
        processId: workerPid,
        processGroupId: workerPgid,
        startedAt: clock(),
      );
    });
    if (!await recoverInterruptedTestQueueJobs(
      context,
      now: clock,
      groupAlive: groupAlive,
      terminateGroup: terminateGroup,
      waitTimeout: waitTimeout,
      recordedGroupId: previousWorker?.processGroupId,
      useRecordedGroupSnapshot: true,
    )) {
      await withTestQueueQueueLock(context, () async {
        final file = File(context.workerFile);
        if (previousWorker == null) {
          if (await file.exists()) await file.delete();
        } else {
          await writeTestQueueWorkerRecord(
            context,
            processId: previousWorker.processId,
            processGroupId: previousWorker.processGroupId,
            startedAt:
                DateTime.tryParse(previousWorker.startedAt) ?? clock(),
          );
        }
      });
      logError(
        'An interrupted job process group is still alive; refusing to run.',
      );
      return 1;
    }
    await cleanupAbandonedTestQueueGraphGroup(context);
    await removeDeadTestQueueJobTempDirs(context);
    while (true) {
      final job = await processNextTestQueueJob(
        context,
        laneExecutor: laneExecutor,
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
