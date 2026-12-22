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
    await queueTestGit(repo.path, ['checkout', 'main']);
    // A conflicting base change on main.
    await commitTestQueueChange(repo, 'shared.txt', 'integration\n', 'integration');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'conflict',
      requestedLanes: ['docs'],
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
    expect(job, isNotNull);
    expect(job!.status, 'done');
    expect(job.verdict, 'rejected');
    expect(job.reason, 'conflict');
    expect(laneCalls, 0);
    expect(await mainIntegrationSha(repo), base);
    expect(File(context.logPathFor(job.id)).existsSync(), isTrue);
  });

  test('green result advances main to the merge candidate', () async {
    // Branch off main, then advance main separately so
    // the candidate is a real merge commit.
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await queueTestGit(repo.path, ['checkout', 'main']);
    final base = await commitTestQueueChange(
      repo,
      'docs/base2.md',
      '# base2\n',
      'base advance',
    );
    await detachTestQueueIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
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
    expect(
      await queueTestGitOut(repo.path, [
        'show',
        '-s',
        '--format=%s',
        job.candidate!,
      ]),
      'Merge feat into main (test-queue job 1)',
    );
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
    await queueTestGit(repo.path, ['checkout', 'main']);
    await queueTestGit(repo.path, ['checkout', '-b', 'mover']);
    final moverSha = await commitTestQueueChange(
      repo,
      'docs/mover.md',
      '# mover\n',
      'mover change',
    );
    await detachTestQueueIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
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
          'refs/heads/main',
          moverSha,
        ]);
        expect(moved.exitCode, 0);
        return const TestQueueLaneOutcome(passed: true);
      },
    );
    expect(job!.verdict, 'requeued');
    expect(job.reason, 'target-moved');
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
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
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
    );
    expect(job!.verdict, 'failed');
    expect(job.failingFiles, ['agent/test/failing_test.dart']);
    expect(await mainIntegrationSha(repo), base);
  });

  test('a blocked admission records blocked, not failed, and keeps integration', () async {
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['docs'],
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
        blocked: true,
        summary: 'capacity-unavailable',
      ),
    );
    expect(job!.status, 'done');
    expect(job.verdict, 'blocked');
    expect(job.reason, 'capacity-unavailable');
    expect(job.failingFiles, isEmpty);
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    final log = await File(context.logPathFor(job.id)).readAsString();
    expect(log, contains('job blocked, not failed'));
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
    await detachTestQueueIntegration(autoRepo);
    final context = await resolveTestQueueContext(
      callerDirectory: autoRepo.path,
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
    expect(seenLanes, ['client']);
    expect(job!.lanes, ['client']);
    expect(job.verdict, 'green');
  });

}
