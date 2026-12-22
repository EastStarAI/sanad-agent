import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

const _idleCapacity = TestQueueSystemCapacity(
  cpuCores: 10,
  loadAverage: 0.1,
  freeMemoryBytes: 12 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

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
    final run = parseTestQueueCliArguments('run', ['--backup-remote=backup']);
    expect(run.backupRemote, 'backup');
    final status = parseTestQueueCliArguments('status', ['--brief']);
    expect(status.brief, isTrue);
    expect(status.json, isFalse);
  });

  test('green advance pushes main to configured backup remote', () async {
    final repo = await createTestQueueRepo();
    final bare = await Directory.systemTemp.createTemp('sanad-queue-bare-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await bare.delete(recursive: true);
    });
    await queueTestGit(bare.path, ['init', '--bare']);
    await queueTestGit(repo.path, ['remote', 'add', 'backup', bare.path]);
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      repo,
      'docs/feat.md',
      '# feat\n',
      'docs change',
    );
    await detachTestQueueIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'backup');
    await enqueueTestQueueJob(context, branch: 'feat', requestedLanes: null);
    final job = await runNextTestQueueJob(
      context,
      laneExecutor:
          ({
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
      await queueTestGitOut(bare.path, ['rev-parse', 'refs/heads/main']),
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
    await commitTestQueueChange(
      repo,
      'docs/feat.md',
      '# feat\n',
      'docs change',
    );
    await detachTestQueueIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'missing');
    await enqueueTestQueueJob(context, branch: 'feat', requestedLanes: null);
    final job = await runNextTestQueueJob(
      context,
      laneExecutor:
          ({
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

  test('non-default target advances and pushes only its exact ref', () async {
    final repo = await createTestQueueRepo();
    final bare = await Directory.systemTemp.createTemp('sanad-queue-bare-');
    addTearDown(() async {
      await repo.delete(recursive: true);
      await bare.delete(recursive: true);
    });
    await queueTestGit(bare.path, ['init', '--bare']);
    await queueTestGit(repo.path, ['remote', 'add', 'gitlab', bare.path]);
    await queueTestGit(repo.path, ['branch', 'release']);
    await queueTestGit(repo.path, ['checkout', '-b', 'feat', 'release']);
    await commitTestQueueChange(
      repo,
      'docs/feat.md',
      '# feat\n',
      'docs change',
    );
    final featSha = await queueTestGitOut(repo.path, ['rev-parse', 'feat']);
    await queueTestGit(repo.path, ['checkout', '--detach', 'release']);
    final releaseBase = await queueTestGitOut(repo.path, [
      'rev-parse',
      'refs/heads/release',
    ]);
    final mainSha = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await setTestQueueBackupRemote(context, 'gitlab');
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
      targetBranch: 'release',
    );
    final job = await runNextTestQueueJob(
      context,
      laneExecutor:
          ({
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
    expect(job.targetBranch, 'release');
    expect(job.advanced, isTrue);
    final candidate = job.candidate!;
    final parents = (await queueTestGitOut(repo.path, [
      'rev-list',
      '--parents',
      '-n',
      '1',
      candidate,
    ])).split(' ');
    expect(parents, hasLength(3));
    expect(parents, contains(releaseBase));
    expect(parents, contains(featSha));
    expect(
      await queueTestGitOut(repo.path, [
        'show',
        '-s',
        '--format=%s',
        candidate,
      ]),
      'Merge feat into release (test-queue job 1)',
    );
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'refs/heads/release']),
      candidate,
    );
    expect(await mainIntegrationSha(repo), mainSha);
    expect(
      await queueTestGitOut(bare.path, ['rev-parse', 'refs/heads/release']),
      candidate,
    );
    final mainRemote = await queueTestGit(bare.path, [
      'rev-parse',
      '--verify',
      '--quiet',
      'refs/heads/main',
    ]);
    expect(mainRemote.exitCode, isNot(0));
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'refs/heads/release']),
      isNot(mainSha),
    );
  });

  test(
    'no backup remote is a no-op and native lane fails closed without manifest',
    () async {
      final repo = await createTestQueueRepo();
      final candidate = await Directory.systemTemp.createTemp(
        'sanad-queue-cand-',
      );
      final admissionRoot = await Directory.systemTemp.createTemp(
        'sanad-admission-',
      );
      addTearDown(() async {
        await repo.delete(recursive: true);
        await candidate.delete(recursive: true);
        await admissionRoot.delete(recursive: true);
      });
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(
        repo,
        'docs/feat.md',
        '# feat\n',
        'docs change',
      );
      await detachTestQueueIntegration(repo);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(context, branch: 'feat', requestedLanes: null);
      final job = await runNextTestQueueJob(
        context,
        laneExecutor:
            ({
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
      await Directory(
        missingContext.candidateWorktreePath,
      ).create(recursive: true);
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
        admissionLedger: TestAdmissionLedger(
          root: TestAdmissionLedgerRoot(admissionRoot.path),
          readCapacity: () => _idleCapacity,
          retry: const TestAdmissionRetry(attempts: 1),
          sleep: (_) async {},
        ),
      );
      expect(testQueueNativeTestEntries(null), isNotEmpty);
      expect(outcome.passed, isTrue);
      expect(outcome.unverified, contains('native-stt-runtime'));
      expect(logs.join('\n'), contains('prerequisite is missing'));
    },
  );
}
