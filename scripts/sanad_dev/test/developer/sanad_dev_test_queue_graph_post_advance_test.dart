import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_graph_fixtures.dart';
import '../support/test_queue_runner_repo.dart';

void main() {
  group('post-advance hook in executeTestQueueJob', () {
    Future<({Directory repo, String linked})> linkedTargetRepo() async {
      final repo = await createTestQueueRepo();
      await commitTestQueueChange(
        repo,
        'docs/base.md',
        '# base\n',
        'base commit on main',
      );
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(
        repo,
        'docs/feat.md',
        '# feat\n',
        'feat change',
      );
      // The primary checkout stays on `feat`; only the linked worktree holds
      // the target branch, so the queue fast-forwards that checkout.
      final linked = p.join(repo.path, 'linked-target');
      final added = await queueTestGit(repo.path, [
        'worktree',
        'add',
        linked,
        'main',
      ]);
      expect(added.exitCode, 0, reason: added.stderr.toString());
      return (repo: repo, linked: linked);
    }

    TestQueueLaneExecutor laneExecutor({required bool passed}) =>
        ({
          required context,
          required job,
          required candidateWorktree,
          required baseSha,
          required candidateSha,
          required lanes,
          required log,
        }) async => TestQueueLaneOutcome(passed: passed);

    test(
      'persists green before refresh and rebuilds the linked checkout, not primary or candidate',
      () async {
        final fixture = await linkedTargetRepo();
        final repo = fixture.repo;
        final tools = await Directory.systemTemp.createTemp('graph-tools-');
        addTearDown(() async {
          await repo.delete(recursive: true);
          await tools.delete(recursive: true);
        });
        await installGraphResolver(repo, tools);
        final slowMarker = File(p.join(tools.path, 'slow-end.txt'));
        await fakeGraphTools(
          tools,
          body:
              'sleep 1\n'
              'mkdir -p graphify-out\n'
              'printf \'{"nodes": [], "built_at_commit": "%s"}\\n\' '
              '"\$(git rev-parse HEAD)" > graphify-out/graph.json\n'
              'echo done > "${slowMarker.path}"',
        );
        await seedGraphOutput(Directory(fixture.linked), 'previous-head');
        final context = await resolveTestQueueContext(
          callerDirectory: repo.path,
        );
        await enqueueTestQueueJob(
          context,
          branch: 'feat',
          requestedLanes: const ['docs'],
        );
        final claimed = await claimNextQueuedTestQueueJob(context);
        final running = executeTestQueueJob(
          context,
          claimed!,
          laneExecutor: laneExecutor(passed: true),
        );
        // The durable record must flip to green before the slowed refresh ends.
        TestQueueJob? durable;
        for (var attempt = 0; attempt < 100; attempt++) {
          durable = await readTestQueueJob(context, claimed.id);
          if (durable?.status == 'done' && durable?.verdict == 'green') break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(durable!.status, 'done');
        expect(durable.verdict, 'green');
        expect(durable.advanced, isTrue);
        expect(
          slowMarker.existsSync(),
          isFalse,
          reason: 'refresh has not finished when durable result appears',
        );
        final job = await running;
        expect(job.verdict, 'green');
        final calls = await graphCallsText(tools);
        expect('args=update .'.allMatches(calls).length, 1);
        expect(calls, contains('pwd=${p.normalize(fixture.linked)}'));
        expect(calls, isNot(contains('pwd=${p.normalize(repo.path)}\n')));
        expect(
          calls,
          isNot(
            contains('pwd=${p.normalize(context.candidateWorktreePath)}\n'),
          ),
        );
        expect(
          await readGraphBuiltAtCommit(
            p.join(fixture.linked, 'graphify-out', 'graph.json'),
          ),
          job.candidate,
        );
      },
    );

    test(
      'a failing, hung, or locked rebuild never changes the green verdict',
      () async {
        final fixture = await linkedTargetRepo();
        final repo = fixture.repo;
        final tools = await Directory.systemTemp.createTemp('graph-tools-');
        addTearDown(() async {
          await repo.delete(recursive: true);
          await tools.delete(recursive: true);
        });
        await installGraphResolver(repo, tools);
        await seedGraphOutput(Directory(fixture.linked), 'previous-head');
        final context = await resolveTestQueueContext(
          callerDirectory: repo.path,
        );
        var round = 0;
        Future<({TestQueueJob job, String log})> runJob({
          String body = '',
          bool holdLock = false,
          Duration? timeout,
        }) async {
          round++;
          await queueTestGit(repo.path, ['checkout', 'feat']);
          await commitTestQueueChange(
            repo,
            'docs/round-$round.md',
            '# $round\n',
            'round $round',
          );
          await fakeGraphTools(tools, body: body);
          Process? probe;
          if (holdLock) {
            probe = await Process.start(Platform.resolvedExecutable, [
              p.join(
                Directory.current.path,
                'test',
                'support',
                'test_queue_lock_probe.dart',
              ),
              p.join(context.stateDir, testQueueGraphRebuildLockName),
              '900',
              '0',
            ], workingDirectory: Directory.current.path);
            final line = await probe.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .first;
            expect(line.trim(), 'acquired');
          }
          try {
            await enqueueTestQueueJob(
              context,
              branch: 'feat',
              requestedLanes: const ['docs'],
            );
            final claimed = (await claimNextQueuedTestQueueJob(context))!;
            final job = await executeTestQueueJob(
              context,
              claimed,
              laneExecutor: laneExecutor(passed: true),
              graphRebuildTimeout: timeout ?? testQueueGraphRebuildTimeout,
            );
            final log = await File(context.logPathFor(job.id)).readAsString();
            return (job: job, log: log);
          } finally {
            if (probe != null) {
              probe.kill();
              await probe.exitCode;
            }
          }
        }

        final failed = await runJob(body: 'exit 1');
        expect(failed.job.verdict, 'green');
        expect(failed.job.advanced, isTrue);
        expect(failed.log, contains('graphify exited 1'));

        final hung = await runJob(
          body: 'sleep 60',
          timeout: const Duration(seconds: 2),
        );
        expect(hung.job.verdict, 'green');
        expect(hung.job.advanced, isTrue);
        expect(hung.log, contains('timed out'));
        expect(hung.log, contains('the landing is unaffected'));

        final locked = await runJob(holdLock: true);
        expect(locked.job.verdict, 'green');
        expect(locked.job.advanced, isTrue);
        expect(locked.log, contains('another rebuild holds'));
      },
    );

    test('ref-only advance skips even when a checkout appears later', () async {
      final repo = await createTestQueueRepo();
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() async {
        await repo.delete(recursive: true);
        await tools.delete(recursive: true);
      });
      await installGraphResolver(repo, tools);
      await fakeGraphTools(tools);
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      await detachTestQueueIntegration(repo);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
      );
      final claimed = await claimNextQueuedTestQueueJob(context);
      final job = await executeTestQueueJob(
        context,
        claimed!,
        laneExecutor: laneExecutor(passed: true),
      );
      expect(job.verdict, 'green');
      expect(job.advanced, isTrue);
      expect(job.targetFastForwardWorktree, isNull);
      final added = await queueTestGit(repo.path, [
        'worktree',
        'add',
        p.join(repo.path, 'late-main'),
        'main',
      ]);
      expect(added.exitCode, 0, reason: added.stderr.toString());
      final log = await File(context.logPathFor(job.id)).readAsString();
      expect(log, contains('advance was ref-only'));
      expect(await graphCallsText(tools), isEmpty);
    });

    test('failed and diagnostic landings never reach a rebuild', () async {
      final repo = await createTestQueueRepo();
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() async {
        await repo.delete(recursive: true);
        await tools.delete(recursive: true);
      });
      await installGraphResolver(repo, tools);
      await fakeGraphTools(tools);
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      await queueTestGit(repo.path, ['checkout', 'main']);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
      );
      final failed = await executeTestQueueJob(
        context,
        (await claimNextQueuedTestQueueJob(context))!,
        laneExecutor: laneExecutor(passed: false),
      );
      expect(failed.verdict, 'failed');
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
        noAdvance: true,
      );
      final diagnostic = await executeTestQueueJob(
        context,
        (await claimNextQueuedTestQueueJob(context))!,
        laneExecutor: laneExecutor(passed: true),
      );
      expect(diagnostic.verdict, 'green');
      expect(diagnostic.advanced, isFalse);
      expect(await graphCallsText(tools), isEmpty);
      for (final id in [failed.id, diagnostic.id]) {
        final log = await File(context.logPathFor(id)).readAsString();
        expect(log, isNot(contains('Graph rebuild')));
      }
    });

    test('requeued job (moved target) never reaches a rebuild', () async {
      final repo = await createTestQueueRepo();
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() async {
        await repo.delete(recursive: true);
        await tools.delete(recursive: true);
      });
      await installGraphResolver(repo, tools);
      await fakeGraphTools(tools);
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      await queueTestGit(repo.path, ['checkout', 'main']);
      await queueTestGit(repo.path, ['checkout', '-b', 'mover']);
      final moverSha = await commitTestQueueChange(
        repo,
        'docs/mover.md',
        '# mover\n',
        'mover',
      );
      await detachTestQueueIntegration(repo);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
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
      expect(await graphCallsText(tools), isEmpty);
      final log = await File(context.logPathFor(job.id)).readAsString();
      expect(log, isNot(contains('Graph rebuild')));
    });
  });
}
