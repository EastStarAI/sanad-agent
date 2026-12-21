import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

/// Fake pinned Graphify install under `<root>/refrence_projects/.tools`.
///
/// Every non-version invocation appends its working directory, arguments,
/// environment sentinel probes and a caller-controlled behavior line to
/// `calls.txt` beside the venv.
Future<String> _fakeTools(
  Directory root, {
  String versionLine = testQueueGraphifyVersionLine,
  int exitCode = 0,
  String body = '',
  String versionBody = '',
}) async {
  final bin = Directory(
    p.join(root.path, 'refrence_projects', '.tools', 'graphify-venv', 'bin'),
  )..createSync(recursive: true);
  final calls = p.join(root.path, 'refrence_projects', '.tools', 'calls.txt');
  final script = File(p.join(bin.path, 'graphify'));
  final writeBlock = body.isEmpty
      ? 'mkdir -p graphify-out\n'
            'printf \'{"nodes": [], "built_at_commit": "%s"}\\n\' '
            '"\$(git rev-parse HEAD)" > graphify-out/graph.json'
      : body;
  await script.writeAsString('''#!/bin/sh
if [ "\$1" = "--version" ]; then
  echo "$versionLine"
  $versionBody
  exit 0
fi
{
  echo "pwd=\$(pwd)"
  echo "args=\$*"
  echo "home=\$HOME"
  echo "tmpdir=\$TMPDIR"
  echo "xdg=\${XDG_CACHE_HOME:-}"
  echo "sentinel=\${SANAD_SENTINEL_SECRET:-}"
  echo "sanad_home=\${SANAD_HOME:-}"
  echo "graphify_out=\${GRAPHIFY_OUT:-}"
  echo "no_backup=\${GRAPHIFY_NO_BACKUP:-}"
  echo "no_refresh=\${GRAPHIFY_NO_AUTO_REFRESH:-}"
} >> "$calls"
$writeBlock
exit $exitCode
''');
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
  return root.path;
}

Future<String> _callsText(Directory root) async {
  final file = File(
    p.join(root.path, 'refrence_projects', '.tools', 'calls.txt'),
  );
  if (!await file.exists()) return '';
  return file.readAsString();
}

/// Plants the shared resolver script so the fixture's primary root resolves to
/// [root], whose `refrence_projects/.tools` holds the fake install.
Future<void> _installResolver(Directory repo, Directory root) async {
  final script = File(
    p.join(
      repo.path,
      '.agents',
      'skills',
      'sanad-reference-grounding',
      'scripts',
      'resolve_sanad_root.sh',
    ),
  );
  await script.parent.create(recursive: true);
  await script.writeAsString('#!/bin/sh\nprintf "%s\\n" "${root.path}"\n');
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0);
  // Keep the fixture resolver out of fixture commits so changes stay docs-only.
  final exclude = File(p.join(repo.path, '.git', 'info', 'exclude'));
  await exclude.parent.create(recursive: true);
  await exclude.writeAsString('.agents/\n');
}

Future<void> _seedGraph(Directory repo, String stamp, {String? marker}) async {
  final dir = Directory(p.join(repo.path, 'graphify-out'))
    ..createSync(recursive: true);
  await File(
    p.join(dir.path, 'graph.json'),
  ).writeAsString('{"nodes": [], "built_at_commit": "$stamp"}\n');
  await File(p.join(dir.path, 'manifest.json')).writeAsString('{}\n');
  if (marker != null) {
    await File(p.join(dir.path, '.graphify_root')).writeAsString(marker);
  }
}

bool _groupAlive(int pgid) =>
    Process.runSync('/bin/kill', ['-0', '--', '-$pgid']).exitCode == 0;

bool _processAlive(int processId) =>
    Process.runSync('/bin/kill', ['-0', '$processId']).exitCode == 0;

Future<Process> _spawnGroupLeader(String script, File pidFile) async {
  final process = await Process.start('/bin/bash', [
    '-c',
    'set -m; $script & child=\$!; set +m; '
        'printf "%s\\n" "\$child" > "${pidFile.path}"; wait "\$child"',
  ]);
  for (var attempt = 0; attempt < 100 && !pidFile.existsSync(); attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return process;
}

TestQueueJob _job({int id = 1, String targetBranch = 'main'}) => TestQueueJob(
  id: id,
  branch: 'feat',
  requestedLanes: const ['docs'],
  status: 'done',
  enqueuedAt: DateTime.utc(2026, 12, 21).toIso8601String(),
  targetBranch: targetBranch,
);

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

  group('rebuildTestQueueGraph', () {
    late Directory repo;
    late Directory tools;
    late TestQueueContext context;
    late String head;

    setUp(() async {
      repo = await createTestQueueRepo();
      tools = await Directory.systemTemp.createTemp('graph-tools-');
      await _installResolver(repo, tools);
      context = await resolveTestQueueContext(callerDirectory: repo.path);
      head = await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
    });

    tearDown(() async {
      await repo.delete(recursive: true);
      await tools.delete(recursive: true);
    });

    test(
      'runs one pinned update from the checkout root with the allowlist',
      () async {
        await _fakeTools(tools);
        await _seedGraph(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        final calls = await _callsText(tools);
        expect('args=update .'.allMatches(calls).length, 1);
        expect(calls, contains('pwd=${p.normalize(repo.path)}'));
        expect(calls, contains('args=update .'));
        expect(calls, contains('sentinel=\n'));
        expect(calls, contains('sanad_home=\n'));
        expect(calls, contains('graphify_out=\n'));
        expect(calls, contains('no_backup=1'));
        expect(calls, contains('no_refresh=1'));
        expect(
          calls,
          contains('home=${p.join(context.stateDir, 'graph-run', 'home')}'),
        );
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
      await _fakeTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      final calls = await _callsText(tools);
      expect(calls, contains('args=extract . --code-only'));
      expect(calls, isNot(contains('update .')));
      expect(
        await readGraphBuiltAtCommit(
          p.join(repo.path, 'graphify-out', 'graph.json'),
        ),
        head,
      );
    });

    test('is a no-op when the graph is already stamped at the head', () async {
      await _fakeTools(tools);
      await _seedGraph(repo, head);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(await _callsText(tools), isEmpty);
      expect(log.join('\n'), contains('already current at $head'));
    });

    test('wrong pinned version skips without invoking the graph', () async {
      await _fakeTools(tools, versionLine: 'graphify 0.9.13');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(await _callsText(tools), isEmpty);
      expect(log.join('\n'), contains('not installed'));
    });

    test('nonzero exit logs a bounded safe warning only', () async {
      await _fakeTools(
        tools,
        exitCode: 3,
        body:
            'echo "boom \$(printf \'\\n\\x1b[31m\') \$(head -c 2000 /dev/zero | tr \'\\0\' x)" >&2',
      );
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      final warning = log.firstWhere((line) => line.contains('exited 3'));
      expect(warning.contains('\n'), isFalse);
      expect(warning.contains('\x1b'), isFalse);
      expect(warning.length, lessThan(400));
      expect(log.any((line) => line.contains('landing is unaffected')), isTrue);
    });

    test(
      'timeout kills the child and its descendant before returning',
      () async {
        final descendantFile = p.join(tools.path, 'descendant.pid');
        await _fakeTools(
          tools,
          body:
              'sleep 60 &\n'
              'printf "%s\\n" "\$!" > "$descendantFile"\n'
              'wait',
        );
        final log = <String>[];
        final stopwatch = Stopwatch()..start();
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
          timeout: const Duration(milliseconds: 2000),
        );
        stopwatch.stop();
        expect(log.join('\n'), contains('timed out'));
        expect(File(descendantFile).existsSync(), isTrue);
        final descendant = int.parse(
          File(descendantFile).readAsStringSync().trim(),
        );
        for (
          var attempt = 0;
          attempt < 50 && _processAlive(descendant);
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(_processAlive(descendant), isFalse);
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 6)));
      },
    );

    test(
      'a timeout during the child leaves no live process or record',
      () async {
        final pidFile = p.join(tools.path, 'child.pid');
        await _fakeTools(
          tools,
          body:
              'printf "%s\\n" "\$\$" > "$pidFile"\n'
              'sleep 60',
        );
        await _seedGraph(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
          timeout: const Duration(milliseconds: 1500),
        );
        expect(log.join('\n'), contains('timed out'));
        expect(File(pidFile).existsSync(), isTrue);
        final child = int.parse(File(pidFile).readAsStringSync().trim());
        for (var attempt = 0; attempt < 50 && _processAlive(child); attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(_processAlive(child), isFalse);
        expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      },
    );

    test('terminates a recorded group before reusing its record', () async {
      await _fakeTools(tools);
      await _seedGraph(repo, 'previous-head');
      final pidFile = File(p.join(repo.path, 'desc.pid'));
      final process = await _spawnGroupLeader('sleep 60', pidFile);
      addTearDown(() async {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      });
      final pgid = int.parse(pidFile.readAsStringSync().trim());
      expect(_groupAlive(pgid), isTrue);
      await File(context.graphRebuildPgidFile).parent.create(recursive: true);
      await File(context.graphRebuildPgidFile).writeAsString('$pgid\n');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(_groupAlive(pgid), isFalse);
      expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      expect(await _callsText(tools), contains('args=update .'));
    });

    test(
      'skips when another process holds the graph lock, then runs after it exits',
      () async {
        await _fakeTools(tools);
        await _seedGraph(repo, 'previous-head');
        final lockFile = p.join(
          context.stateDir,
          testQueueGraphRebuildLockName,
        );
        final probe = await Process.start(Platform.resolvedExecutable, [
          p.join(
            Directory.current.path,
            'test',
            'support',
            'test_queue_lock_probe.dart',
          ),
          lockFile,
          '900',
          '0',
        ], workingDirectory: Directory.current.path);
        final firstLine = await probe.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        expect(firstLine.trim(), 'acquired');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(log.join('\n'), contains('holds the queue graph lock'));
        expect(await _callsText(tools), isEmpty);
        await probe.exitCode;
        final second = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: second.add,
        );
        expect(await _callsText(tools), contains('args=update .'));
        expect(second.join('\n'), contains('Code graph rebuilt at $head'));
      },
    );

    test('revalidates the checkout under the lock before invoking', () async {
      await _fakeTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: '0' * 40,
        log: log.add,
      );
      expect(log.join('\n'), contains('not the landed commit'));
      expect(await _callsText(tools), isEmpty);

      await queueTestGit(repo.path, ['checkout', '-b', 'other']);
      final branchLog = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: head,
        log: branchLog.add,
      );
      expect(branchLog.join('\n'), contains('not on target branch main'));
      expect(await _callsText(tools), isEmpty);
    });

    test(
      'revalidates again after the version probe, before invoking',
      () async {
        await _fakeTools(
          tools,
          versionBody: 'git -C ${repo.path} checkout -q -b moved',
        );
        await _seedGraph(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(log.join('\n'), contains('not on target branch main'));
        expect(await _callsText(tools), isEmpty);
      },
    );

    test(
      'refuses redirected marker or cache without any external write',
      () async {
        await _fakeTools(tools);
        final outside = await Directory.systemTemp.createTemp('graph-outside-');
        addTearDown(() => outside.delete(recursive: true));
        await _seedGraph(repo, 'previous-head');
        await File(
          p.join(repo.path, 'graphify-out', '.graphify_root'),
        ).writeAsString(outside.path);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(await _callsText(tools), isEmpty);
        expect(log.join('\n'), contains('refused'));
        expect(outside.listSync(), isEmpty);
      },
    );

    test(
      'certifies an unchanged code graph left stamped at the parent',
      () async {
        await _fakeTools(
          tools,
          body: 'mkdir -p graphify-out\necho "left untouched"',
        );
        final parent = await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
        final docsHead = await commitTestQueueChange(
          repo,
          'docs/note.md',
          '# note\n',
          'docs only',
        );
        await _seedGraph(repo, parent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: docsHead,
          log: log.add,
        );
        expect(
          await readGraphBuiltAtCommit(
            p.join(repo.path, 'graphify-out', 'graph.json'),
          ),
          docsHead,
        );
        expect(
          log.join('\n'),
          contains('unchanged for the landed code-only diff'),
        );
      },
    );

    test(
      'refuses certification when code changed but the stamp stayed at the parent',
      () async {
        await _fakeTools(
          tools,
          body: 'mkdir -p graphify-out\necho "left untouched"',
        );
        final parent = await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
        final codeHead = await commitTestQueueChange(
          repo,
          'lib/change.dart',
          'void changed() {}\n',
          'code change',
        );
        await _seedGraph(repo, parent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: codeHead,
          log: log.add,
        );
        expect(
          await readGraphBuiltAtCommit(
            p.join(repo.path, 'graphify-out', 'graph.json'),
          ),
          parent,
        );
        expect(log.join('\n'), contains('instead of $codeHead'));
      },
    );

    test(
      'refuses certification when the stamp is not the first parent',
      () async {
        await _fakeTools(
          tools,
          body: 'mkdir -p graphify-out\necho "left untouched"',
        );
        final grandparent = await queueTestGitOut(repo.path, [
          'rev-parse',
          'HEAD',
        ]);
        await commitTestQueueChange(repo, 'docs/one.md', '# one\n', 'docs one');
        final head = await commitTestQueueChange(
          repo,
          'docs/two.md',
          '# two\n',
          'docs two',
        );
        await _seedGraph(repo, grandparent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: _job(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(
          await readGraphBuiltAtCommit(
            p.join(repo.path, 'graphify-out', 'graph.json'),
          ),
          grandparent,
        );
        expect(log.join('\n'), contains('instead of $head'));
      },
    );

    test('refuses certification when a tracked code edit is pending', () async {
      await commitTestQueueChange(
        repo,
        'lib/tracked.dart',
        'void original() {}\n',
        'code file',
      );
      final parent = await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
      final docsHead = await commitTestQueueChange(
        repo,
        'docs/note.md',
        '# note\n',
        'docs only',
      );
      await _fakeTools(
        tools,
        body: 'mkdir -p graphify-out\necho "left untouched"',
      );
      await _seedGraph(repo, parent);
      await File(
        p.join(repo.path, 'lib', 'tracked.dart'),
      ).writeAsString('void edited() {}\n');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: _job(),
        targetWorktree: repo.path,
        targetSha: docsHead,
        log: log.add,
      );
      expect(
        await readGraphBuiltAtCommit(
          p.join(repo.path, 'graphify-out', 'graph.json'),
        ),
        parent,
      );
      expect(log.join('\n'), contains('instead of $docsHead'));
    });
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
        final process = await _spawnGroupLeader('sleep 60', pidFile);
        addTearDown(() async {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode;
        });
        final pgid = int.parse(pidFile.readAsStringSync().trim());
        expect(_groupAlive(pgid), isTrue);
        await File(context.graphRebuildPgidFile).parent.create(recursive: true);
        await File(context.graphRebuildPgidFile).writeAsString('$pgid\n');
        await Directory(context.graphRebuildRunDir).create(recursive: true);
        await cleanupAbandonedTestQueueGraphGroup(context);
        expect(_groupAlive(pgid), isFalse);
        expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
        expect(Directory(context.graphRebuildRunDir).existsSync(), isFalse);
      },
    );
  });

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
        await _installResolver(repo, tools);
        final slowMarker = File(p.join(tools.path, 'slow-end.txt'));
        await _fakeTools(
          tools,
          body:
              'sleep 1\n'
              'mkdir -p graphify-out\n'
              'printf \'{"nodes": [], "built_at_commit": "%s"}\\n\' '
              '"\$(git rev-parse HEAD)" > graphify-out/graph.json\n'
              'echo done > "${slowMarker.path}"',
        );
        await _seedGraph(Directory(fixture.linked), 'previous-head');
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
        final calls = await _callsText(tools);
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
        await _installResolver(repo, tools);
        await _seedGraph(Directory(fixture.linked), 'previous-head');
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
          await _fakeTools(tools, body: body);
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
      await _installResolver(repo, tools);
      await _fakeTools(tools);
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
      expect(await _callsText(tools), isEmpty);
    });

    test('failed and diagnostic landings never reach a rebuild', () async {
      final repo = await createTestQueueRepo();
      final tools = await Directory.systemTemp.createTemp('graph-tools-');
      addTearDown(() async {
        await repo.delete(recursive: true);
        await tools.delete(recursive: true);
      });
      await _installResolver(repo, tools);
      await _fakeTools(tools);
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
      expect(await _callsText(tools), isEmpty);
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
      await _installResolver(repo, tools);
      await _fakeTools(tools);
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
      expect(await _callsText(tools), isEmpty);
      final log = await File(context.logPathFor(job.id)).readAsString();
      expect(log, isNot(contains('Graph rebuild')));
    });
  });

  group('worker crash sweep', () {
    test('worker start terminates a recorded abandoned graph group', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final pidFile = File(p.join(repo.path, 'desc.pid'));
      final process = await _spawnGroupLeader('sleep 60', pidFile);
      addTearDown(() async {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      });
      final pgid = int.parse(pidFile.readAsStringSync().trim());
      expect(_groupAlive(pgid), isTrue);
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
      expect(_groupAlive(pgid), isFalse);
      expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      expect(Directory(context.graphRebuildRunDir).existsSync(), isFalse);
    });
  });
}
