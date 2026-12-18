part of '../../sanad_dev_cli.dart';

class TestQueueContext {
  const TestQueueContext({
    required this.workspaceRoot,
    required this.primaryRoot,
    required this.commonDir,
  });

  /// Root of the worktree the command was invoked from.
  final String workspaceRoot;

  /// Root of the primary checkout that owns the shared `.git` directory.
  final String primaryRoot;

  /// Absolute path of `git rev-parse --git-common-dir`.
  final String commonDir;

  String get stateDir => p.join(commonDir, 'sanad-test-queue');
  String get jobsDir => p.join(stateDir, 'jobs');
  String get logsDir => p.join(stateDir, 'logs');
  String get tempDir => p.join(stateDir, 'tmp');
  String get runLockFile => p.join(stateDir, 'run.lock');
  String get mutateLockFile => p.join(stateDir, 'queue.lock');
  String get workerFile => p.join(stateDir, 'worker.json');
  String get nextIdFile => p.join(stateDir, 'next_id');

  /// Dedicated candidate merge worktree shared by every queue job.
  String get candidateWorktreePath =>
      p.join(primaryRoot, '.agent', 'worktrees', 'test-queue');

  String logPathFor(int id) => p.join(logsDir, '$id.log');
  String jobPathFor(int id) => p.join(jobsDir, '$id.json');

  /// Shortest user-facing form of [path] (relative when under the checkout).
  String shortPath(String path) {
    final relative = p.relative(path, from: primaryRoot);
    if (relative.startsWith('..')) return path;
    return relative;
  }
}

class TestQueueLockHandle {
  const TestQueueLockHandle({
    required this.file,
    required this.pid,
    required this.startedAt,
  });

  final File file;
  final int pid;
  final DateTime startedAt;

  Future<void> release() async {
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['pid'] == pid) {
        await file.delete();
      }
    } on FileSystemException {
      // Already released or removed.
    } on FormatException {
      // A corrupt leftover lock is reclaimed by the next holder.
    }
  }
}

class TestQueueLockAttempt {
  const TestQueueLockAttempt({
    required this.handle,
    required this.holderPid,
    required this.reclaimedStale,
  });

  final TestQueueLockHandle? handle;
  final int? holderPid;
  final bool reclaimedStale;

  bool get acquired => handle != null;
}

Future<Map<String, dynamic>?> _readLockRecord(File file) async {
  try {
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    return Map<String, dynamic>.from(decoded);
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

Future<void> _deleteIfExists(File file) async {
  try {
    await file.delete();
  } on FileSystemException {
    // Another reclaimer already removed it.
  }
}

/// Attempts one non-blocking acquisition of an atomic PID-stamped lock.
///
/// A lock whose recorded PID is no longer alive is stale and reclaimed. An
/// unparsable but recently written lock is treated as held so a concurrent
/// create-then-write window is never stolen.
Future<TestQueueLockAttempt> tryAcquireTestQueueLock(
  File lockFile, {
  required int pid,
  required DateTime startedAt,
  required Future<bool> Function(int pid) isAlive,
  DateTime Function()? now,
  String? owner,
}) async {
  await lockFile.parent.create(recursive: true);
  var reclaimed = false;
  final clock = now ?? DateTime.now;
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      await lockFile.create(exclusive: true);
      final payload = <String, dynamic>{
        'pid': pid,
        'started_at': startedAt.toUtc().toIso8601String(),
        if (owner != null) 'owner': owner,
      };
      await lockFile.writeAsString(jsonEncode(payload));
      return TestQueueLockAttempt(
        handle: TestQueueLockHandle(
          file: lockFile,
          pid: pid,
          startedAt: startedAt,
        ),
        holderPid: pid,
        reclaimedStale: reclaimed,
      );
    } on FileSystemException {
      String? rawBefore;
      try {
        rawBefore = await lockFile.readAsString();
      } on FileSystemException {
        continue;
      }
      final record = await _readLockRecord(lockFile);
      if (record == null) {
        try {
          final stat = await lockFile.stat();
          final age = clock().difference(stat.modified);
          if (age.inSeconds < 5) {
            return TestQueueLockAttempt(
              handle: null,
              holderPid: null,
              reclaimedStale: reclaimed,
            );
          }
        } on FileSystemException {
          continue;
        }
        await _deleteIfExists(lockFile);
        reclaimed = true;
        continue;
      }
      final holderPid = (record['pid'] as num?)?.toInt();
      if (holderPid != null && holderPid > 0 && await isAlive(holderPid)) {
        return TestQueueLockAttempt(
          handle: null,
          holderPid: holderPid,
          reclaimedStale: reclaimed,
        );
      }
      final rawNow = await lockFile.readAsString().catchError((_) => '');
      if (rawNow != rawBefore) continue;
      await _deleteIfExists(lockFile);
      reclaimed = true;
    }
  }
  return TestQueueLockAttempt(
    handle: null,
    holderPid: null,
    reclaimedStale: reclaimed,
  );
}

/// Waits until the lock is acquired, polling at [poll].
Future<TestQueueLockHandle> acquireTestQueueLock(
  File lockFile, {
  required int pid,
  required Future<bool> Function(int pid) isAlive,
  DateTime Function()? now,
  Duration poll = const Duration(milliseconds: 200),
  Duration? timeout,
  String? owner,
  void Function(int? holderPid)? onBusy,
}) async {
  final clock = now ?? DateTime.now;
  final deadline = timeout == null ? null : clock().add(timeout);
  while (true) {
    final attempt = await tryAcquireTestQueueLock(
      lockFile,
      pid: pid,
      startedAt: clock(),
      isAlive: isAlive,
      now: clock,
      owner: owner,
    );
    if (attempt.acquired) return attempt.handle!;
    onBusy?.call(attempt.holderPid);
    if (deadline != null && !clock().isBefore(deadline)) {
      throw TestQueueException(
        'Timed out waiting for the test queue lock '
        '(holder pid ${attempt.holderPid ?? 'unknown'}).',
      );
    }
    await Future<void>.delayed(poll);
  }
}

Future<T> withTestQueueMutateLock<T>(
  TestQueueContext context,
  Future<T> Function() action, {
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final handle = await acquireTestQueueLock(
    File(context.mutateLockFile),
    pid: processId ?? pid,
    isAlive: isAlive,
    now: now,
    timeout: timeout,
    owner: 'mutate',
  );
  try {
    return await action();
  } finally {
    await handle.release();
  }
}

Future<TestQueueContext> resolveTestQueueContext({
  required String callerDirectory,
}) async {
  Future<ProcessResult> git(List<String> arguments) async {
    try {
      return await Process.run('git', ['-C', callerDirectory, ...arguments]);
    } on ProcessException {
      throw const TestQueueException(
        'Git is not installed or could not be found in your PATH.',
      );
    }
  }

  final toplevel = await git(['rev-parse', '--show-toplevel']);
  if (toplevel.exitCode != 0) {
    throw const TestQueueException(
      'sanad-dev test-queue must run inside a Git repository.',
    );
  }
  final workspaceRoot = toplevel.stdout.toString().trim();
  final commonResult = await git(['rev-parse', '--git-common-dir']);
  if (commonResult.exitCode != 0) {
    throw const TestQueueException(
      'Could not resolve the shared Git common directory.',
    );
  }
  final commonRaw = commonResult.stdout.toString().trim();
  final commonDir = p.isAbsolute(commonRaw)
      ? p.normalize(commonRaw)
      : p.normalize(p.join(workspaceRoot, commonRaw));

  var primaryRoot = p.dirname(commonDir);
  final worktreeList = await git(['worktree', 'list', '--porcelain']);
  if (worktreeList.exitCode == 0) {
    for (final line in worktreeList.stdout.toString().split('\n')) {
      if (line.startsWith('worktree ')) {
        primaryRoot = p.normalize(line.substring('worktree '.length).trim());
        break;
      }
    }
  }
  return TestQueueContext(
    workspaceRoot: workspaceRoot,
    primaryRoot: primaryRoot,
    commonDir: commonDir,
  );
}

Future<void> writeAtomicFile(File file, String content) async {
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.tmp-$pid');
  await temp.writeAsString(content);
  await temp.rename(file.path);
}

Future<TestQueueJob> enqueueTestQueueJob(
  TestQueueContext context, {
  required String branch,
  required List<String>? requestedLanes,
  required Future<bool> Function(int pid) isAlive,
  int? processId,
  DateTime Function()? now,
}) async {
  final clock = now ?? DateTime.now;
  await Directory(context.jobsDir).create(recursive: true);
  await Directory(context.logsDir).create(recursive: true);
  return withTestQueueMutateLock(
    context,
    () async {
      var nextId = 1;
      final nextIdFile = File(context.nextIdFile);
      if (await nextIdFile.exists()) {
        nextId = int.tryParse((await nextIdFile.readAsString()).trim()) ?? 1;
      }
      for (final entity in Directory(context.jobsDir).listSync()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        final id = int.tryParse(p.basenameWithoutExtension(entity.path));
        if (id != null && id >= nextId) nextId = id + 1;
      }
      final job = TestQueueJob(
        id: nextId,
        branch: branch,
        requestedLanes: requestedLanes,
        status: 'queued',
        enqueuedAt: clock().toUtc().toIso8601String(),
      );
      await writeAtomicFile(
        File(context.jobPathFor(job.id)),
        const JsonEncoder.withIndent('  ').convert(job.toJson()),
      );
      await writeAtomicFile(nextIdFile, '${nextId + 1}\n');
      return job;
    },
    isAlive: isAlive,
    processId: processId,
    now: clock,
  );
}

Future<void> writeTestQueueJob(
  TestQueueContext context,
  TestQueueJob job,
) async {
  await Directory(context.jobsDir).create(recursive: true);
  await writeAtomicFile(
    File(context.jobPathFor(job.id)),
    const JsonEncoder.withIndent('  ').convert(job.toJson()),
  );
}

Future<List<TestQueueJob>> readTestQueueJobs(TestQueueContext context) async {
  final directory = Directory(context.jobsDir);
  if (!await directory.exists()) return const [];
  final jobs = <TestQueueJob>[];
  await for (final entity in directory.list()) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    try {
      final decoded = jsonDecode(await entity.readAsString());
      if (decoded is Map) {
        jobs.add(TestQueueJob.fromJson(Map<String, dynamic>.from(decoded)));
      }
    } on FormatException {
      // Ignore a torn job file; a complete file is written atomically.
    }
  }
  jobs.sort((a, b) => a.id.compareTo(b.id));
  return jobs;
}

Future<TestQueueJob?> readTestQueueJob(TestQueueContext context, int id) async {
  final file = File(context.jobPathFor(id));
  if (!await file.exists()) return null;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return null;
    return TestQueueJob.fromJson(Map<String, dynamic>.from(decoded));
  } on FormatException {
    return null;
  }
}

Future<void> writeTestQueueWorkerRecord(
  TestQueueContext context, {
  required int processId,
  required DateTime startedAt,
}) async {
  await writeAtomicFile(
    File(context.workerFile),
    jsonEncode({
      'pid': processId,
      'started_at': startedAt.toUtc().toIso8601String(),
    }),
  );
}

Future<int?> readLiveTestQueueWorkerPid(
  TestQueueContext context, {
  required Future<bool> Function(int pid) isAlive,
}) async {
  final file = File(context.workerFile);
  if (!await file.exists()) return null;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return null;
    final workerPid = (decoded['pid'] as num?)?.toInt();
    if (workerPid == null || workerPid <= 0) return null;
    return await isAlive(workerPid) ? workerPid : null;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

Future<void> clearTestQueueWorkerRecord(
  TestQueueContext context, {
  required int processId,
}) async {
  final file = File(context.workerFile);
  try {
    if (!await file.exists()) return;
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is Map && decoded['pid'] == processId) {
      await file.delete();
    }
  } on FileSystemException {
    // Best-effort cleanup.
  } on FormatException {
    // Leave a corrupt record for stale detection.
  }
}

Future<String> testQueueStatusJson(
  TestQueueContext context, {
  required Future<bool> Function(int pid) isAlive,
  DateTime Function()? now,
}) async {
  final jobs = await readTestQueueJobs(context);
  final workerPid = await readLiveTestQueueWorkerPid(
    context,
    isAlive: isAlive,
  );
  return const JsonEncoder.withIndent('  ').convert({
    'schema': 1,
    'state_dir': context.stateDir,
    'worker_pid': workerPid,
    'generated_at': (now ?? DateTime.now)().toUtc().toIso8601String(),
    'jobs': [
      for (final job in jobs)
        {
          ...job.toJson(),
          'log_path': context.shortPath(context.logPathFor(job.id)),
        },
    ],
  });
}
