import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

void main() {
  test('CLI parses backup remote and brief status options', () {
    final enqueue = parseTestQueueCliArguments('enqueue', [
      '--branch',
      'feat',
      '--lanes',
      'auto',
      '--backup-remote',
      'gitlab',
    ]);
    expect(enqueue.branch, 'feat');
    expect(enqueue.lanes, 'auto');
    expect(enqueue.backupRemote, 'gitlab');
    final run = parseTestQueueCliArguments('run', [
      '--backup-remote=backup',
    ]);
    expect(run.backupRemote, 'backup');
    final status = parseTestQueueCliArguments('status', ['--brief']);
    expect(status.brief, isTrue);
    expect(status.json, isFalse);
  });

  test('green advance pushes local/integration to configured backup remote', () async {
    final repo = await createTestQueueRepo();
    final bare = await Directory.systemTemp.createTemp('sanad-queue-bare-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await bare.delete(recursive: true);
    });
    await queueTestGit(bare.path, ['init', '--bare']);
    await queueTestGit(repo.path, ['remote', 'add', 'backup', bare.path]);
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'backup');
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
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
    expect(job.backupRemote, 'backup');
    expect(job.backupWarning, isNull);
    expect(
      await queueTestGitOut(bare.path, [
        'rev-parse',
        'refs/heads/local/integration',
      ]),
      job.candidate,
    );
    final line = formatTestQueueResultLine(
      job,
      logPath: context.shortPath(context.logPathFor(job.id)),
    );
    expect(line, contains('backup=ok:backup'));
  });

  test('backup push failure is a warning and never fails the job', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'missing');
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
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
    expect(job.backupRemote, 'missing');
    expect(job.backupWarning, isNotNull);
    final line = formatTestQueueResultLine(
      job,
      logPath: context.shortPath(context.logPathFor(job.id)),
    );
    expect(line, contains('backup=failed:missing'));
  });

  test('backup push environment is non-interactive', () {
    final env = testQueueBackupPushEnvironment({
      'PATH': Platform.environment['PATH'] ?? '',
      'GIT_ASKPASS': 'user-askpass',
    });
    expect(env['GIT_TERMINAL_PROMPT'], '0');
    expect(env['GIT_ASKPASS'], 'true');
    expect(env['SSH_ASKPASS'], 'true');
    expect(env['SSH_ASKPASS_REQUIRE'], 'never');
    expect(env['GCM_INTERACTIVE'], 'never');
  });

  test('hung backup push is killed at timeout and returns a warning', () async {
    final repo = await createTestQueueRepo();
    final bare = await Directory.systemTemp.createTemp('sanad-queue-slow-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await bare.delete(recursive: true);
    });
    await queueTestGit(bare.path, ['init', '--bare']);
    await queueTestGit(repo.path, ['remote', 'add', 'slow', bare.path]);
    final hook = File(p.join(bare.path, 'hooks', 'pre-receive'));
    await hook.writeAsString('#!/bin/sh\nsleep 2\n');
    final chmod = await Process.run('chmod', ['+x', hook.path]);
    expect(chmod.exitCode, 0);
    final warning = await pushTestQueueBackup(
      root: repo.path,
      remote: 'slow',
      timeout: const Duration(milliseconds: 300),
    );
    expect(warning, isNotNull);
    expect(warning, contains('timed out'));
  });

  test('no backup remote is a no-op and native lane fails closed without manifest', () async {
    final repo = await createTestQueueRepo();
    final candidate = await Directory.systemTemp.createTemp('sanad-queue-cand-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await candidate.delete(recursive: true);
    });
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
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
    expect(job!.backupRemote, isNull);
    expect(job.backupWarning, isNull);

    final missingContext = TestQueueContext(
      workspaceRoot: candidate.path,
      primaryRoot: candidate.path,
      commonDir: p.join(candidate.path, '.git'),
    );
    await Directory(missingContext.candidateWorktreePath).create(
      recursive: true,
    );
    final logs = <String>[];
    final outcome = await executeTestQueueLanes(
      context: missingContext,
      job: TestQueueJob(
        id: 9,
        branch: 'feat',
        requestedLanes: const ['native-stt'],
        status: 'running',
        enqueuedAt: '',
      ),
      candidateWorktree: missingContext.candidateWorktreePath,
      baseSha: '',
      candidateSha: '',
      lanes: const ['native-stt'],
      log: logs.add,
    );
    expect(testQueueNativeTestEntries(null), isNotEmpty);
    expect(outcome.passed, isTrue);
    expect(outcome.unverified, contains('native-stt-runtime'));
    expect(logs.join('\n'), contains('prerequisite is missing'));
  });
}
