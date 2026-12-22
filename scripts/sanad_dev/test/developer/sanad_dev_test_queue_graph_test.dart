import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_graph_fixtures.dart';
import '../support/test_queue_runner_repo.dart';

void main() {
  group('graph commit stamp', () {
    test('reads from the tail and patches only the hash bytes', () async {
      final dir = await Directory.systemTemp.createTemp('graph-stamp-');
      addTearDown(() => dir.delete(recursive: true));
      final graph = File(p.join(dir.path, 'graph.json'));
      final padding = 'x' * (100 * 1024);
      await graph.writeAsString(
        '{"nodes": [], "padding": "$padding", '
        '"built_at_commit": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}\n',
      );
      expect(
        await readGraphBuiltAtCommit(graph.path),
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      final before = await graph.length();
      expect(
        await updateGraphBuiltAtCommit(
          graphPath: graph.path,
          from: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          to: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        ),
        isTrue,
      );
      expect(await graph.length(), before);
      expect(
        await readGraphBuiltAtCommit(graph.path),
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      );
      expect(
        await updateGraphBuiltAtCommit(
          graphPath: graph.path,
          from: 'cccccccccccccccccccccccccccccccccccccccc',
          to: 'dddddddddddddddddddddddddddddddddddddddd',
        ),
        isFalse,
      );
      expect(await readGraphBuiltAtCommit(p.join(dir.path, 'm.json')), isNull);
    });

    test('patches a graph with non-ASCII text without corrupting it', () async {
      final dir = await Directory.systemTemp.createTemp('graph-stamp-');
      addTearDown(() => dir.delete(recursive: true));
      final graph = File(p.join(dir.path, 'graph.json'));
      const from = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const to = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      const head = '{"nodes":[{"id":"café","label":"日本語"}],"links":[],';
      final original = utf8.encode('$head"built_at_commit":"$from"}\n');
      await graph.writeAsBytes(original);
      expect(
        await updateGraphBuiltAtCommit(
          graphPath: graph.path,
          from: from,
          to: to,
        ),
        isTrue,
      );
      final patched = await graph.readAsBytes();
      expect(patched, utf8.encode('$head"built_at_commit":"$to"}\n'));
      expect(patched.length, original.length);
      final decoded =
          jsonDecode(await graph.readAsString()) as Map<String, dynamic>;
      expect(decoded['built_at_commit'], to);
      expect((decoded['nodes'] as List<dynamic>), hasLength(1));
      expect(await File('${graph.path}.patching').exists(), isFalse);
    });
  });

  group('code-only path classification', () {
    test('docs and assets do not affect the graph; code and unknown do', () {
      expect(testQueueGraphPathAffectsCodeGraph('docs/plan.md'), isFalse);
      expect(testQueueGraphPathAffectsCodeGraph('README.txt'), isFalse);
      expect(testQueueGraphPathAffectsCodeGraph('image.png'), isFalse);
      expect(testQueueGraphPathAffectsCodeGraph('lib/a.dart'), isTrue);
      expect(testQueueGraphPathAffectsCodeGraph('pubspec.yaml'), isTrue);
      expect(testQueueGraphPathAffectsCodeGraph('scripts/run.sh'), isTrue);
      expect(testQueueGraphPathAffectsCodeGraph('pyproject.toml'), isTrue);
      expect(testQueueGraphPathAffectsCodeGraph('Makefile'), isTrue);
      expect(testQueueGraphPathAffectsCodeGraph('file.unknownext'), isTrue);
    });
  });

  group('child environment and diagnostics', () {
    test('allowlist drops synthetic secrets and runtime overrides', () {
      final env = testQueueGraphChildEnvironment(
        home: '/tmp/home',
        tmpDir: '/tmp/tmp',
        cacheDir: '/tmp/cache',
        workingDirectory: '/repo',
        base: const {
          'LANG': 'en_US.UTF-8',
          'PATH': '/evil/bin',
          'SANAD_SENTINEL_SECRET': 'secret',
          'SANAD_HOME': '/owner/home',
          'GRAPHIFY_OUT': '/shared',
          'GRAPHIFY_REBUILD_TIMEOUT': '1',
          'AWS_SECRET_ACCESS_KEY': 'secret',
        },
      );
      expect(env['PATH'], '/usr/bin:/bin:/usr/sbin:/sbin');
      expect(env['HOME'], '/tmp/home');
      expect(env['TMPDIR'], '/tmp/tmp');
      expect(env['XDG_CACHE_HOME'], '/tmp/cache');
      expect(env['LANG'], 'en_US.UTF-8');
      expect(env['GRAPHIFY_NO_BACKUP'], '1');
      expect(env['GRAPHIFY_NO_AUTO_REFRESH'], '1');
      for (final key in [
        'SANAD_SENTINEL_SECRET',
        'SANAD_HOME',
        'GRAPHIFY_OUT',
        'GRAPHIFY_REBUILD_TIMEOUT',
        'AWS_SECRET_ACCESS_KEY',
      ]) {
        expect(env.containsKey(key), isFalse, reason: key);
      }
    });

    test('diagnostics collapse control characters and stay bounded', () {
      final messy = 'line1\nline2\x1b[31m\tsecret-token ${'x' * 500}';
      final safe = testQueueGraphSafeDiagnostic(messy);
      expect(safe.contains('\n'), isFalse);
      expect(safe.contains('\x1b'), isFalse);
      expect(safe.length, lessThanOrEqualTo(303));
    });
  });

  group('output tree validation', () {
    late Directory repo;

    setUp(() async {
      repo = await createTestQueueRepo();
    });

    tearDown(() => repo.delete(recursive: true));

    test(
      'rejects symlinked directory, marker, cache entry, and non-regular file',
      () async {
        final outside = await Directory.systemTemp.createTemp('graph-outside-');
        addTearDown(() => outside.delete(recursive: true));
        final graphDir = Directory(p.join(repo.path, 'graphify-out'));

        await graphDir.create(recursive: true);
        await File(p.join(outside.path, 'graph.json')).writeAsString('{}');
        await Link(
          p.join(graphDir.path, 'graph.json'),
        ).create(p.join(outside.path, 'graph.json'));
        await File(p.join(graphDir.path, 'manifest.json')).writeAsString('{}');
        expect(
          (await inspectTestQueueGraphOutputTree(repo.path)).refusal,
          contains('graph.json is a symbolic link'),
        );
        await Link(p.join(graphDir.path, 'graph.json')).delete();
        await graphDir.delete(recursive: true);

        // Redirected marker: marker itself is a link and marker value outside.
        await graphDir.create(recursive: true);
        await File(p.join(graphDir.path, 'graph.json')).writeAsString('{}');
        await File(p.join(graphDir.path, 'manifest.json')).writeAsString('{}');
        await File(p.join(outside.path, 'marker')).writeAsString(outside.path);
        await Link(
          p.join(graphDir.path, '.graphify_root'),
        ).create(p.join(outside.path, 'marker'));
        expect(
          (await inspectTestQueueGraphOutputTree(repo.path)).refusal,
          contains('.graphify_root is a symbolic link'),
        );
        await Link(p.join(graphDir.path, '.graphify_root')).delete();
        await File(
          p.join(graphDir.path, '.graphify_root'),
        ).writeAsString(outside.path);
        final marker = await inspectTestQueueGraphOutputTree(repo.path);
        expect(marker.safe, isFalse);
        expect(marker.markerOutside, isTrue);
        await File(p.join(graphDir.path, '.graphify_root')).delete();

        // Redirected cache entry deep in the tree.
        await Directory(p.join(graphDir.path, 'cache')).create(recursive: true);
        await File(p.join(outside.path, 'entry')).writeAsString('x');
        await Link(
          p.join(graphDir.path, 'cache', 'entry'),
        ).create(p.join(outside.path, 'entry'));
        expect(
          (await inspectTestQueueGraphOutputTree(repo.path)).refusal,
          contains('cache/entry is a symbolic link'),
        );
        await Link(p.join(graphDir.path, 'cache', 'entry')).delete();

        // Non-regular artifact (FIFO).
        final fifo = p.join(graphDir.path, 'pipe');
        final mkfifo = await Process.run('/usr/bin/mkfifo', [fifo]);
        expect(mkfifo.exitCode, 0);
        expect(
          (await inspectTestQueueGraphOutputTree(repo.path)).refusal,
          contains('pipe is not a regular file'),
        );
        await File(fifo).delete();
      },
    );

    test(
      'refuses partial bootstrap destinations and missing manifest',
      () async {
        final graphDir = Directory(p.join(repo.path, 'graphify-out'))
          ..createSync(recursive: true);
        await File(
          p.join(graphDir.path, 'graph.html'),
        ).writeAsString('<html/>');
        final partial = await inspectTestQueueGraphOutputTree(repo.path);
        expect(partial.safe, isFalse);
        expect(partial.refusal, contains('partial bootstrap destination'));

        await File(p.join(graphDir.path, 'graph.json')).writeAsString('{}');
        final noManifest = await inspectTestQueueGraphOutputTree(repo.path);
        expect(noManifest.safe, isFalse);
        expect(noManifest.refusal, contains('no manifest.json'));

        await File(p.join(graphDir.path, 'manifest.json')).writeAsString('{}');
        final good = await inspectTestQueueGraphOutputTree(repo.path);
        expect(good.safe, isTrue);
        expect(good.hasGraph, isTrue);
      },
    );
  });

  group('crash cleanup', () {
    test(
      'terminates a recorded group from a dead worker and clears scratch',
      () async {
        final repo = await createTestQueueRepo();
        addTearDown(() => repo.delete(recursive: true));
        final context = await resolveTestQueueContext(
          callerDirectory: repo.path,
        );
        final pidFile = File(p.join(repo.path, 'desc.pid'));
        final process = await spawnGraphGroupLeader('sleep 60', pidFile);
        addTearDown(() async {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode;
        });
        final pgid = int.parse(pidFile.readAsStringSync().trim());
        expect(graphGroupAlive(pgid), isTrue);
        await File(context.graphRebuildPgidFile).parent.create(recursive: true);
        await File(context.graphRebuildPgidFile).writeAsString('$pgid\n');
        await Directory(context.graphRebuildRunDir).create(recursive: true);
        await cleanupAbandonedTestQueueGraphGroup(context);
        expect(graphGroupAlive(pgid), isFalse);
        expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
        expect(Directory(context.graphRebuildRunDir).existsSync(), isFalse);
      },
    );
  });
  group('worker crash sweep', () {
    test('worker start terminates a recorded abandoned graph group', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final pidFile = File(p.join(repo.path, 'desc.pid'));
      final process = await spawnGraphGroupLeader('sleep 60', pidFile);
      addTearDown(() async {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      });
      final pgid = int.parse(pidFile.readAsStringSync().trim());
      expect(graphGroupAlive(pgid), isTrue);
      await File(context.graphRebuildPgidFile).parent.create(recursive: true);
      await File(context.graphRebuildPgidFile).writeAsString('$pgid\n');
      await Directory(context.graphRebuildRunDir).create(recursive: true);
      final status = await runTestQueueWorker(
        context,
        processId: 4321,
        makeGroupLeader: () => 9001,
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
      expect(status, 0);
      expect(graphGroupAlive(pgid), isFalse);
      expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      expect(Directory(context.graphRebuildRunDir).existsSync(), isFalse);
    });
  });
}
