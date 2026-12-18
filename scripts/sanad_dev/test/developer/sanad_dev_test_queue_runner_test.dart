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

  test('conflicting branch is rejected with reason conflict', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'conflict']);
    await commitTestQueueChange(repo, 'shared.txt', 'conflict\n', 'conflict change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    // A conflicting base change on local/integration.
    await commitTestQueueChange(repo, 'shared.txt', 'integration\n', 'integration');
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'conflict',
      requestedLanes: ['docs'],
      isAlive: (_) async => true,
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
      isAlive: (_) async => true,
    );
    expect(job, isNotNull);
    expect(job!.status, 'done');
    expect(job.verdict, 'rejected');
    expect(job.reason, 'conflict');
    expect(laneCalls, 0);
    expect(await mainIntegrationSha(repo), base);
    expect(File(context.logPathFor(job.id)).existsSync(), isTrue);
  });

  test('green result advances local/integration to the merge candidate', () async {
    // Branch off local/integration, then advance local/integration separately so
    // the candidate is a real merge commit.
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final base = await commitTestQueueChange(
      repo,
      'docs/base2.md',
      '# base2\n',
      'base advance',
    );
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
      isAlive: (_) async => true,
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
        expect(baseSha, base);
        expect(Directory(candidateWorktree).existsSync(), isTrue);
        expect(File(p.join(candidateWorktree, 'docs/feat.md')).existsSync(), isTrue);
        expect(
          File(p.join(candidateWorktree, 'docs/base2.md')).existsSync(),
          isTrue,
        );
        return const TestQueueLaneOutcome(
          passed: true,
          flakes: [
            TestQueueFlake(lane: 'agent', file: 'agent/test/a_test.dart'),
          ],
        );
      },
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'green');
    expect(job.advanced, isTrue);
    expect(job.flakes, hasLength(1));
    expect(job.candidate, isNotNull);
    expect(job.candidate, isNot(base));
    expect(await mainIntegrationSha(repo), job.candidate);
    final parents = (await queueTestGitOut(repo.path, [
      'rev-list',
      '--parents',
      '-n',
      '1',
      job.candidate!,
    ])).split(' ');
    expect(parents, hasLength(3));
    expect(File(context.logPathFor(job.id)).existsSync(), isTrue);
    final resultLine = formatTestQueueResultLine(
      job,
      logPath: context.shortPath(context.logPathFor(job.id)),
    );
    expect(resultLine, contains('verdict=green'));
    expect(resultLine, contains('flakes=agent:agent/test/a_test.dart'));
  });

  test('moved integration re-queues the branch instead of advancing', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    await queueTestGit(repo.path, ['checkout', '-b', 'mover']);
    final moverSha = await commitTestQueueChange(
      repo,
      'docs/mover.md',
      '# mover\n',
      'mover change',
    );
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
      isAlive: (_) async => true,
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
        final moved = await queueTestGit(repo.path, [
          'update-ref',
          'refs/heads/local/integration',
          moverSha,
        ]);
        expect(moved.exitCode, 0);
        return const TestQueueLaneOutcome(passed: true);
      },
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'requeued');
    expect(job.reason, 'integration-moved');
    expect(job.advanced, isFalse);
    expect(job.requeuedId, 2);
    expect(await mainIntegrationSha(repo), moverSha);
    final jobs = await readTestQueueJobs(context);
    expect(jobs, hasLength(2));
    final requeued = jobs.last;
    expect(requeued.id, 2);
    expect(requeued.branch, 'feat');
    expect(requeued.requestedLanes, ['docs']);
    expect(requeued.status, 'queued');
  });

  test('failed result records failing files and keeps integration', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'local/integration']);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
      isAlive: (_) async => true,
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
        passed: false,
        failingFiles: ['agent/test/failing_test.dart'],
        summary: 'tests-failed',
      ),
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'failed');
    expect(job.failingFiles, ['agent/test/failing_test.dart']);
    expect(await mainIntegrationSha(repo), base);
  });

  test('auto lanes are classified from the candidate changed files', () async {
    final autoRepo = await createTestQueueRepo(
      laneInputs: 'glob client client/*\n',
    );
    addTearDown(() => autoRepo.delete(recursive: true));
    await queueTestGit(autoRepo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(
      autoRepo,
      'client/lib/a.dart',
      '// a\n',
      'client change',
    );
    await queueTestGit(autoRepo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(
      callerDirectory: autoRepo.path,
    );
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
      isAlive: (_) async => true,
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
      isAlive: (_) async => true,
    );
    expect(seenLanes, ['client']);
    expect(job!.lanes, ['client']);
    expect(job.verdict, 'green');
  });

}
