import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

/// Runs `test-queue status` from [directory] through the package CLI.
Future<ProcessResult> runTestQueueStatus(String directory) {
  final cli = p.join(Directory.current.path, 'lib', 'sanad_dev_cli.dart');
  return Process.run(
    Platform.resolvedExecutable,
    [cli, 'test-queue', 'status'],
    workingDirectory: directory,
    environment: {'SANAD_DEV_CALLER_DIR': directory},
  );
}

void main() {
  test('target checkout parser finds checked-out worktrees for the target', () {
    final paths = parseTestQueueTargetCheckouts('''
worktree /repo/main
HEAD abc
branch refs/heads/main

worktree /repo/other
HEAD def
branch refs/heads/topic

worktree /repo/linked
HEAD 123
branch refs/heads/main
''', 'main');
    expect(paths, [p.normalize('/repo/main'), p.normalize('/repo/linked')]);
    expect(
      parseTestQueueTargetCheckouts('''
worktree /repo/main
HEAD abc
branch refs/heads/main
''', 'release'),
      isEmpty,
    );
    expect(
      testQueueTargetCheckoutWarning(paths, 'main'),
      contains('target branch main is checked out in'),
    );
    expect(
      testQueueTargetDirtyFailure([paths.last]),
      'update-error: target checked out with local changes in ${paths.last}',
    );
  });

  test('clean checked-out target advances and fast-forwards its worktree', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    final linked = p.join(repo.path, 'linked-target');
    final added = await queueTestGit(repo.path, [
      'worktree',
      'add',
      linked,
      'main',
    ]);
    expect(added.exitCode, 0, reason: added.stderr.toString());
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );

    final job = await runNextTestQueueJob(
      context,
      laneExecutor: ({
        required context,
        required job,
        required candidateWorktree,
        required baseSha,
        required candidateSha,
        required lanes,
        required log,
      }) async => const TestQueueLaneOutcome(passed: true),
    );

    expect(job!.verdict, 'green');
    expect(job.advanced, isTrue);
    expect(job.targetBranch, 'main');
    expect(p.equals(job.targetFastForwardWorktree!, p.normalize(linked)), isTrue);
    expect(job.targetFastForwarded, isTrue);
    expect(await mainIntegrationSha(repo), job.candidate);
    expect(
      await queueTestGitOut(linked, ['rev-parse', 'HEAD']),
      job.candidate,
    );
    expect(await queueTestGitOut(linked, ['rev-parse', '--abbrev-ref', 'HEAD']), 'main');
    expect(
      await queueTestGitOut(linked, ['show', '-s', '--format=%s', 'HEAD']),
      'Merge feat into main (test-queue job 1)',
    );
    expect(File(p.join(linked, 'docs', 'feat.md')).existsSync(), isTrue);
    expect(
      await queueTestGitOut(linked, ['status', '--porcelain']),
      isEmpty,
    );
  });

  test('dirty checked-out target refuses before advancing and stays untouched', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await queueTestGit(repo.path, ['checkout', '--detach', 'main']);
    final linked = p.join(repo.path, 'linked-target');
    final added = await queueTestGit(repo.path, [
      'worktree',
      'add',
      linked,
      'main',
    ]);
    expect(added.exitCode, 0, reason: added.stderr.toString());
    await File(p.join(linked, 'shared.txt')).writeAsString('dirty tracked\n');
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );

    final job = await runNextTestQueueJob(
      context,
      laneExecutor: ({
        required context,
        required job,
        required candidateWorktree,
        required baseSha,
        required candidateSha,
        required lanes,
        required log,
      }) async => const TestQueueLaneOutcome(passed: true),
    );

    expect(job!.verdict, 'failed');
    expect(job.advanced, isNot(true));
    expect(
      job.reason,
      testQueueTargetDirtyFailure([p.normalize(linked)]),
    );
    expect(await mainIntegrationSha(repo), base);
    expect(await queueTestGitOut(linked, ['rev-parse', 'HEAD']), base);
    expect(await File(p.join(linked, 'shared.txt')).readAsString(), 'dirty tracked\n');
  });

  test('green no-advance job records timings without moving target or pushing backup', () async {
    final repo = await createTestQueueRepo();
    final bare = await Directory.systemTemp.createTemp('sanad-queue-bare-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await bare.delete(recursive: true);
    });
    await queueTestGit(bare.path, ['init', '--bare']);
    await queueTestGit(repo.path, ['remote', 'add', 'backup', bare.path]);
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'backup');
    final queued = await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
      noAdvance: true,
    );
    expect(queued.targetBranch, 'main');
    expect(queued.noAdvance, isTrue);

    final job = await runNextTestQueueJob(
      context,
      laneExecutor: ({
        required context,
        required job,
        required candidateWorktree,
        required baseSha,
        required candidateSha,
        required lanes,
        required log,
      }) async => const TestQueueLaneOutcome(passed: true),
    );

    expect(job!.verdict, 'green');
    expect(job.advanced, isFalse);
    expect(job.durationMs, isNotNull);
    expect(job.backupRemote, isNull);
    expect(await mainIntegrationSha(repo), base);
    final remote = await queueTestGit(bare.path, [
      'rev-parse',
      '--verify',
      '--quiet',
      'refs/heads/main',
    ]);
    expect(remote.exitCode, isNot(0));
    final log = await File(context.logPathFor(job.id)).readAsString();
    expect(log, contains('Diagnostic no-advance job: target main unchanged'));
  });

  test('CLI parses target branch and diagnostic flags', () {
    final enqueue = parseTestQueueCliArguments('enqueue', [
      '--branch',
      'feat',
      '--target-branch',
      'release',
      '--no-advance',
    ]);
    expect(enqueue.targetBranch, 'release');
    expect(enqueue.noAdvance, isTrue);
    final run = parseTestQueueCliArguments('run', [
      '--target-branch=next',
    ]);
    expect(run.targetBranch, 'next');
    final defaults = parseTestQueueCliArguments('enqueue', ['--branch', 'feat']);
    expect(defaults.targetBranch, isNull);
    expect(defaults.noAdvance, isFalse);
  });

  test('CLI run rejects --target-branch instead of draining other targets', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    final cli = p.join(Directory.current.path, 'lib', 'sanad_dev_cli.dart');
    final result = await Process.run(
      Platform.resolvedExecutable,
      [cli, 'test-queue', 'run', '--target-branch', 'release'],
      workingDirectory: repo.path,
      environment: {'SANAD_DEV_CALLER_DIR': repo.path},
    );
    expect(result.exitCode, 64);
    expect(
      result.stderr.toString(),
      contains('--target-branch is only valid with enqueue'),
    );
    final jobs = await readTestQueueJobs(context);
    expect(jobs, hasLength(1));
    expect(jobs.single.status, 'queued');
    expect(jobs.single.targetBranch, 'main');
  });

  test('CLI enqueue warns when target is checked out and persists target', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await queueTestGit(repo.path, ['checkout', 'main']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final runLock = await TestQueueOsLock.acquire(
      File(context.runLockFile),
      timeout: const Duration(seconds: 2),
    );
    try {
      final cli = p.join(
        Directory.current.path,
        'lib',
        'sanad_dev_cli.dart',
      );
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          cli,
          'test-queue',
          'enqueue',
          '--branch',
          'feat',
          '--lanes',
          'docs',
          '--target-branch',
          'main',
          '--no-advance',
        ],
        workingDirectory: repo.path,
        environment: {'SANAD_DEV_CALLER_DIR': repo.path},
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString(), contains('target=main'));
      expect(result.stdout.toString(), contains('no-advance=true'));
      expect(
        result.stderr.toString(),
        contains('Warning: target branch main is checked out in'),
      );
    } finally {
      await runLock.release();
    }
    final jobs = await readTestQueueJobs(context);
    expect(jobs, hasLength(1));
    expect(jobs.single.targetBranch, 'main');
    expect(jobs.single.noAdvance, isTrue);
    expect(jobs.single.status, 'queued');
  });

  test('legacy job JSON without protocol markers is unsupported', () {
    final job = TestQueueJob.fromJson({
      'id': 3,
      'branch': 'feat',
      'status': 'done',
      'verdict': 'green',
      'enqueued_at': '2026-01-01T00:00:00Z',
    });
    expect(job.targetBranch, 'main');
    expect(job.noAdvance, isFalse);
    expect(job.unsupportedReason, 'unsupported-job: advance_mode missing');
    final encoded = jsonDecode(jsonEncode(job.toJson())) as Map;
    expect(encoded.containsKey('target_branch'), isFalse);
    expect(encoded.containsKey('advance_mode'), isFalse);
    expect(encoded.containsKey('job_version'), isFalse);
    expect(encoded['status'], 'done');
  });

  test('current job JSON writer rounds trip protocol markers', () {
    final source = TestQueueJob(
      id: 4,
      branch: 'feat',
      requestedLanes: const ['docs'],
      status: 'queued',
      enqueuedAt: '2026-01-01T00:00:00Z',
      targetBranch: 'release',
      noAdvance: true,
    );
    final encoded = jsonDecode(jsonEncode(source.toJson())) as Map;
    expect(encoded['target_branch'], 'release');
    expect(encoded['advance_mode'], 'no-advance');
    expect(encoded['no_advance'], isTrue);
    expect(encoded['job_version'], testQueueJobSchemaVersion);
    final decoded = TestQueueJob.fromJson(
      Map<String, dynamic>.from(encoded),
    );
    expect(decoded.unsupportedReason, isNull);
    expect(decoded.targetBranch, 'release');
    expect(decoded.noAdvance, isTrue);
  });

  test('CLI status from a subfolder reports the same jobs as from the root', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await Directory(context.jobsDir).create(recursive: true);
    await writeAtomicFile(
      File(context.jobPathFor(1)),
      jsonEncode(
        TestQueueJob(
          id: 1,
          branch: 'feat/206-queue-root',
          requestedLanes: const ['docs'],
          status: 'queued',
          enqueuedAt: '2026-01-01T00:00:00Z',
        ).toJson(),
      ),
    );
    final subfolder = p.join(repo.path, 'scripts', 'sanad_dev');
    await Directory(subfolder).create(recursive: true);

    final fromRoot = await runTestQueueStatus(repo.path);
    final fromSubfolder = await runTestQueueStatus(subfolder);

    expect(fromRoot.exitCode, 0, reason: fromRoot.stderr.toString());
    expect(
      fromSubfolder.exitCode,
      0,
      reason: fromSubfolder.stderr.toString(),
    );
    expect(fromRoot.stdout.toString(), contains('feat/206-queue-root'));
    expect(fromSubfolder.stdout, fromRoot.stdout);
  });

  test('CLI status outside a repository fails with a clear message', () async {
    final outside = await Directory.systemTemp.createTemp('sanad-queue-outside-');
    addTearDown(() => outside.delete(recursive: true));

    final result = await runTestQueueStatus(outside.path);

    expect(result.exitCode, isNot(0));
    expect(
      result.stderr.toString(),
      contains('sanad-dev test-queue must run inside a Git repository.'),
    );
    expect(result.stdout.toString(), isNot(contains('test-queue is empty')));
  });

  test('job records advance mode and unknown records refuse to run', () async {
    expect(
      testQueueUnsupportedJobReason({
        'job_version': testQueueJobSchemaVersion + 1,
        'advance_mode': 'advance',
      }),
      'unsupported-job: schema ${testQueueJobSchemaVersion + 1}',
    );
    expect(
      testQueueUnsupportedJobReason({'advance_mode': 'future-mode'}),
      'unsupported-job: advance_mode future-mode',
    );
    expect(
      testQueueUnsupportedJobReason({
        'advance_mode': 'advance',
        'no_advance': true,
      }),
      'unsupported-job: inconsistent advance_mode advance',
    );

    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final queued = await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
      noAdvance: true,
    );
    final raw = jsonDecode(
      await File(context.jobPathFor(queued.id)).readAsString(),
    ) as Map<String, dynamic>;
    expect(raw['job_version'], testQueueJobSchemaVersion);
    expect(raw['advance_mode'], 'no-advance');
    expect(raw['no_advance'], isTrue);
    raw['advance_mode'] = 'future-mode';
    await File(context.jobPathFor(queued.id)).writeAsString(jsonEncode(raw));

    final job = await runNextTestQueueJob(
      context,
      laneExecutor: ({
        required context,
        required job,
        required candidateWorktree,
        required baseSha,
        required candidateSha,
        required lanes,
        required log,
      }) async => throw StateError('lane must not run'),
    );

    expect(job!.verdict, 'failed');
    expect(job.reason, 'unsupported-job: advance_mode future-mode');
    expect(job.advanced, isNot(true));
    expect(job.candidate, isNull);
    expect(await mainIntegrationSha(repo), base);
  });
}
