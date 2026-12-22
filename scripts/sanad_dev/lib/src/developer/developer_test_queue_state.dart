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

  /// Current protocol namespace; legacy workers scan only [legacyJobsDir].
  String get jobsDir => p.join(stateDir, 'v2', 'jobs');

  /// Pre-v2 job directory written by legacy workers.
  String get legacyJobsDir => p.join(stateDir, 'jobs');
  String get logsDir => p.join(stateDir, 'logs');
  String get tempDir => p.join(stateDir, 'tmp');
  String get runLockFile => p.join(stateDir, 'run.lock');
  String get queueLockFile => p.join(stateDir, 'queue.lock');
  String get workerFile => p.join(stateDir, 'worker.json');
  String get configFile => p.join(stateDir, 'config.json');
  String get nextIdFile => p.join(stateDir, 'next_id');

  /// Process-group record for an in-flight post-landing graph refresh.
  String get graphRebuildPgidFile => p.join(stateDir, 'graph-rebuild.pgid');

  /// Isolated writable Home/cache root used only by the graph refresh child.
  String get graphRebuildRunDir => p.join(stateDir, 'graph-run');

  /// Dedicated candidate merge worktree shared by every queue job.
  String get candidateWorktreePath =>
      p.join(primaryRoot, '.agent', 'worktrees', 'test-queue');

  String logPathFor(int id) => p.join(logsDir, '$id.log');
  String jobPathFor(int id) => p.join(jobsDir, '$id.json');
  String legacyJobPathFor(int id) => p.join(legacyJobsDir, '$id.json');

  /// Shortest user-facing form of [path] (relative when under the checkout).
  String shortPath(String path) {
    final relative = p.relative(path, from: primaryRoot);
    if (relative.startsWith('..')) return path;
    return relative;
  }
}

/// Serializes short queue state mutations through an OS-backed lock.
Future<T> withTestQueueQueueLock<T>(
  TestQueueContext context,
  Future<T> Function() action, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  TestQueueOsLock lock;
  try {
    lock = await TestQueueOsLock.acquire(
      File(context.queueLockFile),
      timeout: timeout,
    );
  } on TimeoutException {
    throw const TestQueueException(
      'Timed out waiting for the test queue state lock.',
    );
  }
  try {
    return await action();
  } finally {
    await lock.release();
  }
}

Future<TestQueueContext> resolveTestQueueContext({
  required String callerDirectory,
}) async {
  Future<ProcessResult> git(List<String> arguments, {String? from}) async {
    try {
      return await Process.run('git', [
        '-C',
        from ?? callerDirectory,
        ...arguments,
      ]);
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
  // Relative `--git-common-dir` answers are relative to the directory Git
  // ran in, so ask from the toplevel and resolve against it everywhere.
  final commonResult = await git([
    'rev-parse',
    '--git-common-dir',
  ], from: workspaceRoot);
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

Future<bool> _startTestQueueWorkerLocked(
  TestQueueContext context, {
  required TestQueueWorkerStarter starter,
  required DateTime Function() clock,
  Future<bool> Function()? runLockHeld,
}) async {
  final held = await (runLockHeld ??
      () => isTestQueueOsLockHeld(File(context.runLockFile)))();
  if (held) return false;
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
  await starter(
    executable: Platform.resolvedExecutable,
    arguments: arguments,
    workingDirectory: context.primaryRoot,
    callerDirectory: context.primaryRoot,
  );
  return true;
}

Future<TestQueueJob> enqueueTestQueueJob(
  TestQueueContext context, {
  required String branch,
  required List<String>? requestedLanes,
  String targetBranch = testQueueDefaultTargetBranch,
  bool noAdvance = false,
  DateTime Function()? now,
  bool startWorker = false,
  TestQueueWorkerStarter? startChild,
  Future<bool> Function()? runLockHeld,
}) async {
  final clock = now ?? DateTime.now;
  await Directory(context.jobsDir).create(recursive: true);
  await Directory(context.logsDir).create(recursive: true);
  return withTestQueueQueueLock(
    context,
    () async {
      var nextId = 1;
      final nextIdFile = File(context.nextIdFile);
      if (await nextIdFile.exists()) {
        nextId = int.tryParse((await nextIdFile.readAsString()).trim()) ?? 1;
      }
      for (final directory in [context.jobsDir, context.legacyJobsDir]) {
        final dir = Directory(directory);
        if (!await dir.exists()) continue;
        for (final entity in dir.listSync()) {
          if (entity is! File || !entity.path.endsWith('.json')) continue;
          final id = int.tryParse(p.basenameWithoutExtension(entity.path));
          if (id != null && id >= nextId) nextId = id + 1;
        }
      }
      final target = targetBranch.trim();
      final job = TestQueueJob(
        id: nextId,
        branch: branch,
        targetBranch: target.isEmpty ? testQueueDefaultTargetBranch : target,
        noAdvance: noAdvance,
        requestedLanes: requestedLanes,
        status: 'queued',
        enqueuedAt: clock().toUtc().toIso8601String(),
      );
      await writeAtomicFile(
        File(context.jobPathFor(job.id)),
        const JsonEncoder.withIndent('  ').convert(job.toJson()),
      );
      await writeAtomicFile(nextIdFile, '${nextId + 1}\n');
      if (startWorker) {
        await _startTestQueueWorkerLocked(
          context,
          starter: startChild ?? startSanadDevBackgroundChild,
          clock: clock,
          runLockHeld: runLockHeld,
        );
      }
      return job;
    },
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

/// Blocks pending records from the pre-v2 namespace without retargeting them.
///
/// A legacy worker only claims `status == 'queued'` records under
/// [TestQueueContext.legacyJobsDir], so marking each pending record terminal
/// while preserving its original fields prevents both a legacy promotion and a
/// silent retarget by the new worker.
Future<int> rejectLegacyPendingTestQueueJobs(TestQueueContext context) async {
  final directory = Directory(context.legacyJobsDir);
  if (!await directory.exists()) return 0;
  var rejected = 0;
  await for (final entity in directory.list()) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    try {
      final decoded = jsonDecode(await entity.readAsString());
      if (decoded is! Map) continue;
      final raw = Map<String, dynamic>.from(decoded);
      if (raw['status'] != 'queued') continue;
      raw
        ..['status'] = 'done'
        ..['verdict'] = 'rejected'
        ..['reason'] = 'legacy-protocol';
      await writeAtomicFile(
        File(entity.path),
        const JsonEncoder.withIndent('  ').convert(raw),
      );
      rejected++;
    } on FormatException {
      // A torn legacy record is left for inspection; it is never claimable.
    }
  }
  return rejected;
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

class TestQueueWorkerRecord {
  const TestQueueWorkerRecord({
    required this.processId,
    required this.processGroupId,
    required this.startedAt,
  });

  final int processId;
  final int processGroupId;
  final String startedAt;

  static TestQueueWorkerRecord? fromJson(Object? decoded) {
    if (decoded is! Map) return null;
    final workerPid = (decoded['pid'] as num?)?.toInt();
    final pgid = (decoded['pgid'] as num?)?.toInt();
    if (workerPid == null ||
        workerPid <= 0 ||
        pgid == null ||
        pgid <= 0) {
      return null;
    }
    return TestQueueWorkerRecord(
      processId: workerPid,
      processGroupId: pgid,
      startedAt: decoded['started_at']?.toString() ?? '',
    );
  }
}

Future<void> writeTestQueueWorkerRecord(
  TestQueueContext context, {
  required int processId,
  required int processGroupId,
  required DateTime startedAt,
}) async {
  await writeAtomicFile(
    File(context.workerFile),
    jsonEncode({
      'pid': processId,
      'pgid': processGroupId,
      'started_at': startedAt.toUtc().toIso8601String(),
    }),
  );
}

Future<TestQueueWorkerRecord?> readTestQueueWorkerRecord(
  TestQueueContext context,
) async {
  final file = File(context.workerFile);
  if (!await file.exists()) return null;
  try {
    return TestQueueWorkerRecord.fromJson(
      jsonDecode(await file.readAsString()),
    );
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// A worker is live only while the OS run lock is held; the record is metadata.
Future<TestQueueWorkerRecord?> readLiveTestQueueWorkerRecord(
  TestQueueContext context, {
  Future<bool> Function()? runLockHeld,
}) async {
  final held = await (runLockHeld ??
      () => isTestQueueOsLockHeld(File(context.runLockFile)))();
  if (!held) return null;
  return readTestQueueWorkerRecord(context);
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

/// Clears the worker record only when the queue has no queued or running job.
///
/// Runs under the queue state lock, so a concurrent enqueue either lands before
/// this check (the worker keeps draining) or after retirement (the enqueue sees
/// no live worker and starts one).
Future<bool> retireTestQueueWorkerIfEmpty(
  TestQueueContext context, {
  required int processId,
  Future<void> Function()? onRetiring,
}) {
  return withTestQueueQueueLock(context, () async {
    final jobs = await readTestQueueJobs(context);
    final active = jobs.any(
      (job) => job.status == 'queued' || job.status == 'running',
    );
    if (active) return false;
    await onRetiring?.call();
    await clearTestQueueWorkerRecord(context, processId: processId);
    return true;
  });
}

Future<String?> readTestQueueBackupRemote(TestQueueContext context) async {
  final file = File(context.configFile);
  if (!await file.exists()) return null;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return null;
    final remote = decoded['backup_remote']?.toString().trim();
    return remote == null || remote.isEmpty ? null : remote;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

Future<void> setTestQueueBackupRemote(
  TestQueueContext context,
  String remote,
) async {
  final trimmed = remote.trim();
  if (trimmed.isEmpty) {
    throw const TestQueueException(
      '--backup-remote requires a git remote name.',
      exitStatus: 64,
    );
  }
  await withTestQueueQueueLock(context, () async {
    var settings = <String, dynamic>{};
    final file = File(context.configFile);
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) settings = Map<String, dynamic>.from(decoded);
      } on FormatException {
        settings = <String, dynamic>{};
      }
    }
    settings['backup_remote'] = trimmed;
    await writeAtomicFile(
      file,
      const JsonEncoder.withIndent('  ').convert(settings),
    );
  });
}

Future<String> testQueueStatusJson(
  TestQueueContext context, {
  Future<bool> Function()? runLockHeld,
  DateTime Function()? now,
}) async {
  final jobs = await readTestQueueJobs(context);
  final worker = await readLiveTestQueueWorkerRecord(
    context,
    runLockHeld: runLockHeld,
  );
  return const JsonEncoder.withIndent('  ').convert({
    'schema': 1,
    'state_dir': context.stateDir,
    'worker_pid': worker?.processId,
    'worker_pgid': worker?.processGroupId,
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
