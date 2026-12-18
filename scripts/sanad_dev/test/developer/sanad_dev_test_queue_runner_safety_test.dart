import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

void main() {
  late Directory repo;

  setUp(() async {
    repo = await createTestQueueRepo();
  });

  tearDown(() async {
    await repo.delete(recursive: true);
  });

  test('explicit lanes missing affected lanes are diagnostic only', () async {
    final partialRepo = await createTestQueueRepo(
      laneInputs: 'glob client client/*\nglob agent agent/*\n',
    );
    addTearDown(() => partialRepo.delete(recursive: true));
    await queueTestGit(partialRepo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      partialRepo,
      'client/lib/a.dart',
      '// a\n',
      'client change',
    );
    await commitTestQueueChange(
      partialRepo,
      'agent/lib/b.dart',
      '// b\n',
      'agent change',
    );
    await queueTestGit(partialRepo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(partialRepo);
    final context = await resolveTestQueueContext(
      callerDirectory: partialRepo.path,
    );
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['client'],
    );
    var laneCalls = 0;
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
      }) async {
        laneCalls++;
        return const TestQueueLaneOutcome(passed: true);
      },
    );
    expect(laneCalls, 1);
    expect(job!.verdict, 'diagnostic');
    expect(job.reason, 'partial-lanes');
    expect(job.advanced, isNot(true));
    expect(job.affectedLanes, containsAll(['agent', 'client', 'supervisor']));
    expect(await mainIntegrationSha(partialRepo), base);
  });

  test('CAS failure without a mover is failed update-error', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(repo);
    final lockFile = File(
      p.join(repo.path, '.git', 'refs', 'heads', 'local', 'integration.lock'),
    );
    await lockFile.parent.create(recursive: true);
    await lockFile.writeAsString('held\n');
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
    expect(job.reason, 'update-error');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(await readTestQueueJobs(context), hasLength(1));
  });

  test('attached candidate worktree is rejected without reset', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    await queueTestGit(repo.path, ['checkout', '-b', 'other']);
    final otherSha = await commitTestQueueChange(repo, 'other.txt', 'other\n', 'other');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await Directory(p.dirname(context.candidateWorktreePath)).create(
      recursive: true,
    );
    final added = await queueTestGit(repo.path, [
      'worktree',
      'add',
      context.candidateWorktreePath,
      'other',
    ]);
    expect(added.exitCode, 0, reason: added.stderr.toString());
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    var laneCalls = 0;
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
      }) async {
        laneCalls++;
        return const TestQueueLaneOutcome(passed: true);
      },
    );
    expect(laneCalls, 0);
    expect(job!.status, 'done');
    expect(job.verdict, 'failed');
    expect(job.reason, 'invalid-worktree');
    expect(await mainIntegrationSha(repo), base);
    expect(await queueTestGitOut(repo.path, ['rev-parse', 'refs/heads/other']), otherSha);
  });

  test('candidate cleanup runs at job exit and removes untracked files', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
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
      }) async {
        await File(p.join(candidateWorktree, 'generated.tmp')).writeAsString(
          'noise\n',
        );
        return const TestQueueLaneOutcome(
          passed: false,
          failingFiles: ['docs/step-1'],
          summary: 'tests-failed',
        );
      },
    );
    expect(job!.verdict, 'failed');
    expect(
      File(p.join(context.candidateWorktreePath, 'generated.tmp')).existsSync(),
      isFalse,
    );
  });

  test('missing lane manifest fails closed to every lane', () async {
    final noManifest = await createTestQueueRepo(includeLaneInputs: false);
    addTearDown(() => noManifest.delete(recursive: true));
    await queueTestGit(noManifest.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      noManifest,
      'docs/readme.md',
      '# docs\n',
      'docs change',
    );
    await queueTestGit(noManifest.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(
      callerDirectory: noManifest.path,
    );
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
    );
    List<String>? seenLanes;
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
      }) async {
        seenLanes = lanes;
        return const TestQueueLaneOutcome(passed: true);
      },
    );
    expect(seenLanes, testQueueLaneOrder);
    expect(job!.affectedLanes, testQueueLaneOrder);
    expect(job.lanes, testQueueLaneOrder);
    expect(job.verdict, 'green');
    expect(job.advanced, isTrue);
  });

  test('changed-file failure blocks promotion with diff-failed', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    var laneCalls = 0;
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
      }) async {
        laneCalls++;
        return const TestQueueLaneOutcome(passed: true);
      },
      changedFilesResolver: (context, baseSha, candidateSha) async => null,
    );
    expect(laneCalls, 0);
    expect(job!.verdict, 'failed');
    expect(job.reason, 'diff-failed');
    expect(await mainIntegrationSha(repo), base);
  });

  test('unverified chrome withholds promotion for client web changes', () async {
    final webRepo = await createTestQueueRepo(laneInputs: 'glob client client/*\n');
    addTearDown(() => webRepo.delete(recursive: true));
    await queueTestGit(webRepo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      webRepo,
      'client/web/index.dart',
      '// web\n',
      'web change',
    );
    await queueTestGit(webRepo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(webRepo);
    final context = await resolveTestQueueContext(
      callerDirectory: webRepo.path,
    );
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
      }) async => const TestQueueLaneOutcome(
        passed: true,
        unverified: ['client-web-chrome'],
      ),
    );
    expect(job!.verdict, 'unverified');
    expect(job.reason, 'client-web-chrome');
    expect(job.advanced, isNot(true));
    expect(job.unverified, ['client-web-chrome']);
    expect(await mainIntegrationSha(webRepo), base);
  });

  test('unverified chrome withholds any client change', () async {
    final clientRepo = await createTestQueueRepo(
      laneInputs: 'glob client client/*\n',
    );
    addTearDown(() => clientRepo.delete(recursive: true));
    await queueTestGit(clientRepo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      clientRepo,
      'client/lib/core/theme.dart',
      '// theme\n',
      'client change',
    );
    await queueTestGit(clientRepo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(clientRepo);
    final context = await resolveTestQueueContext(
      callerDirectory: clientRepo.path,
    );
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
      }) async => const TestQueueLaneOutcome(
        passed: true,
        unverified: ['client-web-chrome'],
      ),
    );
    expect(job!.verdict, 'unverified');
    expect(job.reason, 'client-web-chrome');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(clientRepo), base);
  });

  test('unverified chrome does not withhold non-client changes', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      repo,
      'docs/feat.md',
      '# docs\n',
      'docs change',
    );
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
      }) async => const TestQueueLaneOutcome(
        passed: true,
        unverified: ['client-web-chrome'],
      ),
    );
    expect(job!.verdict, 'green');
    expect(job.advanced, isTrue);
  });

  test('unverified native runtime withholds when native inputs change', () async {
    final nativeRepo = await createTestQueueRepo(
      laneInputs: 'glob native-stt agent/lib/infrastructure/stt/*\n',
    );
    addTearDown(() => nativeRepo.delete(recursive: true));
    await queueTestGit(nativeRepo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      nativeRepo,
      'agent/lib/infrastructure/stt/engine.dart',
      '// stt\n',
      'stt change',
    );
    await queueTestGit(nativeRepo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(nativeRepo);
    final context = await resolveTestQueueContext(
      callerDirectory: nativeRepo.path,
    );
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
    );
    List<String>? seenLanes;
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
      }) async {
        seenLanes = lanes;
        return const TestQueueLaneOutcome(
          passed: true,
          unverified: ['native-stt-runtime'],
        );
      },
    );
    expect(seenLanes, contains('native-stt'));
    expect(job!.verdict, 'unverified');
    expect(job.reason, 'native-stt-runtime');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(nativeRepo), base);
  });

  test('interrupted job is recovered only after its recorded group is gone', () async {
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    final claimed = await claimNextQueuedTestQueueJob(context);
    await writeTestQueueWorkerRecord(
      context,
      processId: 900,
      processGroupId: 4242,
      startedAt: DateTime.utc(2026, 1, 1),
    );
    var alive = true;
    var terminated = 0;
    final recovered = await recoverInterruptedTestQueueJobs(
      context,
      groupAlive: (pgid) async {
        expect(pgid, 4242);
        return alive;
      },
      terminateGroup: (pgid) async {
        expect(pgid, 4242);
        terminated++;
        alive = false;
      },
      waitTimeout: Duration.zero,
    );
    expect(recovered, isTrue);
    expect(terminated, 1);
    final done = await readTestQueueJob(context, claimed!.id);
    expect(done!.status, 'done');
    expect(done.verdict, 'interrupted');
    expect(done.reason, 'worker-died');
    expect(done.activePgid, isNull);

    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    final second = await claimNextQueuedTestQueueJob(context);
    await writeTestQueueWorkerRecord(
      context,
      processId: 901,
      processGroupId: 4343,
      startedAt: DateTime.utc(2026, 1, 1),
    );
    final blocked = await recoverInterruptedTestQueueJobs(
      context,
      groupAlive: (pgid) async => true,
      terminateGroup: (pgid) async {},
      waitTimeout: Duration.zero,
    );
    expect(blocked, isFalse);
    final stillRunning = await readTestQueueJob(context, second!.id);
    expect(stillRunning!.status, 'running');

    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );
    final third = await claimNextQueuedTestQueueJob(context);
    File(context.workerFile).deleteSync();
    final missing = await recoverInterruptedTestQueueJobs(
      context,
      groupAlive: (pgid) async => false,
      terminateGroup: (pgid) async {},
      waitTimeout: Duration.zero,
    );
    expect(missing, isFalse);
    expect((await readTestQueueJob(context, third!.id))!.status, 'running');
  });
}
