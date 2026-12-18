import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

void main() {
  test('integration checkout parser finds checked-out worktrees', () {
    final paths = parseTestQueueIntegrationCheckouts('''
worktree /repo/main
HEAD abc
branch refs/heads/local/integration

worktree /repo/other
HEAD def
branch refs/heads/topic

worktree /repo/linked
HEAD 123
branch refs/heads/local/integration
''');
    expect(paths, [p.normalize('/repo/main'), p.normalize('/repo/linked')]);
    expect(
      testQueueIntegrationCheckoutWarning(paths),
      contains('local/integration is checked out in'),
    );
    expect(
      testQueueIntegrationCheckoutFailure([paths.last]),
      'update-error: integration branch checked out in ${paths.last}',
    );
  });

  test('advance refuses when integration is checked out in a worktree', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final linked = p.join(repo.path, 'linked-integration');
    final added = await queueTestGit(repo.path, [
      'worktree',
      'add',
      linked,
      'local/integration',
    ]);
    expect(added.exitCode, 0, reason: added.stderr.toString());
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final checkedOut = await testQueueIntegrationCheckoutPaths(context);
    expect(checkedOut, isNotEmpty);
    final base = await mainIntegrationSha(repo);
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

    final expected = testQueueIntegrationCheckoutFailure(checkedOut);
    expect(job!.verdict, 'failed');
    expect(job.reason, expected);
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    final log = await File(context.logPathFor(job.id)).readAsString();
    expect(log, contains('Warning: local/integration is checked out in'));
    expect(log, contains('Refusing advance: $expected'));
  });

  test('enqueue CLI warns when integration is checked out', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final checkedOut = await testQueueIntegrationCheckoutPaths(context);
    expect(checkedOut, isNotEmpty);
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
        ],
        workingDirectory: repo.path,
        environment: {'SANAD_DEV_CALLER_DIR': repo.path},
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString(), contains('queued 1 feat'));
      expect(
        result.stderr.toString(),
        contains('Warning: local/integration is checked out in'),
      );
      expect(result.stderr.toString(), contains(checkedOut.first));
    } finally {
      await runLock.release();
    }
    final jobs = await readTestQueueJobs(context);
    expect(jobs, hasLength(1));
    expect(jobs.single.status, 'queued');
  });
}
