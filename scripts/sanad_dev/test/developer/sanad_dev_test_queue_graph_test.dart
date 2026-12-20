import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

/// Builds a fake pinned Graphify install; every invocation is appended to
/// `calls.txt` beside the fake venv.
Future<String> _fakeGraphifyTools(
  Directory root, {
  String versionLine = testQueueGraphifyVersionLine,
  int updateExit = 0,
  String? sleepSeconds,
  bool writeGraph = true,
}) async {
  final bin = Directory(p.join(root.path, 'graphify-venv', 'bin'))
    ..createSync(recursive: true);
  final calls = p.join(root.path, 'calls.txt');
  final script = File(p.join(bin.path, 'graphify'));
  final writeBlock = writeGraph
      ? 'mkdir -p graphify-out\n'
            'printf \'{"nodes": [], "built_at_commit": "%s"}\\n\' '
            '"\$(git rev-parse HEAD)" > graphify-out/graph.json'
      : '';
  await script.writeAsString('''#!/bin/sh
if [ "\$1" = "--version" ]; then
  echo "$versionLine"
  exit 0
fi
echo "\$@" >> "$calls"
echo "no_backup=\${GRAPHIFY_NO_BACKUP:-}" >> "$calls"
echo "no_refresh=\${GRAPHIFY_NO_AUTO_REFRESH:-}" >> "$calls"
if [ "$updateExit" != "0" ]; then
  echo "fake graphify failure" >&2
  exit $updateExit
fi
${sleepSeconds == null ? '' : 'sleep $sleepSeconds'}
$writeBlock
echo "fake graph updated"
''');
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
  return root.path;
}

Future<String> _callsText(String toolsRoot) async {
  final file = File(p.join(toolsRoot, 'calls.txt'));
  if (!await file.exists()) return '';
  return file.readAsString();
}

Future<void> _seedGraph(Directory repo, String stamp) async {
  final dir = Directory(p.join(repo.path, 'graphify-out'))
    ..createSync(recursive: true);
  await File(
    p.join(dir.path, 'graph.json'),
  ).writeAsString('{"nodes": [], "built_at_commit": "$stamp"}\n');
}

TestQueueJob _job({int id = 1, String targetBranch = 'main'}) => TestQueueJob(
  id: id,
  branch: 'feat',
  requestedLanes: const ['docs'],
  status: 'running',
  enqueuedAt: DateTime.utc(2026, 12, 21).toIso8601String(),
  targetBranch: targetBranch,
);

void main() {
  group('graph commit stamp', () {
    test('reads built_at_commit from the graph tail only', () async {
      final dir = await Directory.systemTemp.createTemp('graph-stamp-');
      addTearDown(() => dir.delete(recursive: true));
      final graph = File(p.join(dir.path, 'graph.json'));
      final padding = 'x' * (100 * 1024);
      await graph.writeAsString(
        '{"nodes": [], "padding": "$padding", '
        '"built_at_commit": "abc123"}\n',
      );
      expect(await readGraphBuiltAtCommit(graph.path), 'abc123');
      expect(
        await readGraphBuiltAtCommit(p.join(dir.path, 'missing.json')),
        isNull,
      );
      await graph.writeAsString('{"nodes": []}\n');
      expect(await readGraphBuiltAtCommit(graph.path), isNull);
    });
  });

  group('queue graph rebuild', () {
    late Directory repo;
    late TestQueueContext context;
    late String head;

    setUp(() async {
      repo = await createTestQueueRepo();
      context = await resolveTestQueueContext(callerDirectory: repo.path);
      head = await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
    });

    tearDown(() => repo.delete(recursive: true));

    test(
      'runs one pinned code-only update and stamps the landed commit',
      () async {
        final tools = await Directory.systemTemp.createTemp('graph-tools-');
        addTearDown(() => tools.delete(recursive: true));
        final toolsRoot = await _fakeGraphifyTools(tools);
        await _seedGraph(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
          toolsRootResolver: (_) async => toolsRoot,
        );
        final calls = await _callsText(toolsRoot);
        expect('update .'.allMatches(calls).length, 1);
        expect(calls, contains('no_backup=1'));
        expect(calls, contains('no_refresh=1'));
        expect(
          await readGraphBuiltAtCommit(
            p.join(repo.path, 'graphify-out', 'graph.json'),
          ),
          head,
        );
        expect(log.join('\n'), contains('Code graph rebuilt at $head'));
      },
    );

    test('bootstraps a missing graph with the code-only extract', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
      );
      final calls = await _callsText(toolsRoot);
      expect(calls, contains('extract . --code-only'));
      expect(calls, isNot(contains('update .')));
      expect(
        await readGraphBuiltAtCommit(
          p.join(repo.path, 'graphify-out', 'graph.json'),
        ),
        head,
      );
    });

    test('is a no-op when the graph is already stamped at the head', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools);
      final graphDir = Directory(p.join(repo.path, 'graphify-out'))
        ..createSync(recursive: true);
      await File(
        p.join(graphDir.path, 'graph.json'),
      ).writeAsString('{"nodes": [], "built_at_commit": "$head"}\n');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
      );
      expect(await _callsText(toolsRoot), isEmpty);
      expect(log.join('\n'), contains('already current at $head'));
    });

    test('wrong pinned version skips without running the graph', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(
        tools,
        versionLine: 'graphify 0.9.13',
      );
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
      );
      expect(await _callsText(toolsRoot), isEmpty);
      expect(log.join('\n'), contains('not installed'));
    });

    test('a failing rebuild only logs a warning', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools, updateExit: 3);
      await _seedGraph(repo, 'previous-head');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
      );
      expect(await _callsText(toolsRoot), contains('update .'));
      expect(log.join('\n'), contains('exited 3'));
    });

    test('skips when another rebuild holds the graph lock', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
        acquireLock: (_) async => null,
      );
      expect(await _callsText(toolsRoot), isEmpty);
      expect(log.join('\n'), contains('holds the queue graph lock'));
    });

    test('warns when the rebuilt graph is not stamped at the head', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools, writeGraph: false);
      await _seedGraph(repo, 'previous-head');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        toolsRootResolver: (_) async => toolsRoot,
      );
      expect(await _callsText(toolsRoot), contains('update .'));
      expect(log.join('\n'), contains('instead of $head'));
    });

    test('a hung rebuild is killed at the bound', () async {
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() => tools.delete(recursive: true));
      final toolsRoot = await _fakeGraphifyTools(tools, sleepSeconds: '5');
      final log = <String>[];
      final stopwatch = Stopwatch()..start();
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
        timeout: const Duration(milliseconds: 300),
        toolsRootResolver: (_) async => toolsRoot,
      );
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 4)));
      expect(log.join('\n'), contains('timed out'));
    });
  });

  group('post-advance hook', () {
    Future<Directory> primaryMainRepo() async {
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
      await queueTestGit(repo.path, ['checkout', 'main']);
      return repo;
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
      'a green landing rebuilds exactly once even when the rebuild throws',
      () async {
        final repo = await primaryMainRepo();
        addTearDown(() => repo.delete(recursive: true));
        final context = await resolveTestQueueContext(
          callerDirectory: repo.path,
        );
        await enqueueTestQueueJob(
          context,
          branch: 'feat',
          requestedLanes: const ['docs'],
        );
        final claimed = await claimNextQueuedTestQueueJob(context);
        final rebuilds = <String>[];
        final job = await executeTestQueueJob(
          context,
          claimed!,
          laneExecutor: laneExecutor(passed: true),
          graphRebuilder:
              ({
                required context,
                required job,
                required targetWorktree,
                required targetSha,
                required log,
              }) async {
                rebuilds.add('$targetWorktree@$targetSha');
                throw StateError('rebuild exploded');
              },
        );
        expect(job.verdict, 'green');
        expect(job.advanced, isTrue);
        expect(rebuilds, hasLength(1));
        expect(rebuilds.single, endsWith('@${job.candidate}'));
        final log = await File(context.logPathFor(job.id)).readAsString();
        expect(
          log,
          contains('Graph rebuild warning: Bad state: rebuild exploded'),
        );
      },
    );

    test('a failed landing rebuilds nothing', () async {
      final repo = await primaryMainRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
      );
      final claimed = await claimNextQueuedTestQueueJob(context);
      var rebuilds = 0;
      final job = await executeTestQueueJob(
        context,
        claimed!,
        laneExecutor: laneExecutor(passed: false),
        graphRebuilder:
            ({
              required context,
              required job,
              required targetWorktree,
              required targetSha,
              required log,
            }) async {
              rebuilds++;
            },
      );
      expect(job.verdict, 'failed');
      expect(rebuilds, 0);
    });

    test('a diagnostic no-advance landing rebuilds nothing', () async {
      final repo = await primaryMainRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
        noAdvance: true,
      );
      final claimed = await claimNextQueuedTestQueueJob(context);
      var rebuilds = 0;
      final job = await executeTestQueueJob(
        context,
        claimed!,
        laneExecutor: laneExecutor(passed: true),
        graphRebuilder:
            ({
              required context,
              required job,
              required targetWorktree,
              required targetSha,
              required log,
            }) async {
              rebuilds++;
            },
      );
      expect(job.verdict, 'green');
      expect(job.advanced, isFalse);
      expect(rebuilds, 0);
    });
  });
}
