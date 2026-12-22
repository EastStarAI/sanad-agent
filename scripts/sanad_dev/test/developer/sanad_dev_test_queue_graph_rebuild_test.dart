import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_graph_fixtures.dart';
import '../support/test_queue_runner_repo.dart';

void main() {
  group('rebuildTestQueueGraph', () {
    late Directory repo;
    late Directory tools;
    late TestQueueContext context;
    late String head;

    setUp(() async {
      repo = await createTestQueueRepo();
      tools = await Directory.systemTemp.createTemp('graph-tools-');
      await installGraphResolver(repo, tools);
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
        await fakeGraphTools(tools);
        await seedGraphOutput(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        final calls = await graphCallsText(tools);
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
      await fakeGraphTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      final calls = await graphCallsText(tools);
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
      await fakeGraphTools(tools);
      await seedGraphOutput(repo, head);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(await graphCallsText(tools), isEmpty);
      expect(log.join('\n'), contains('already current at $head'));
    });

    test('wrong pinned version skips without invoking the graph', () async {
      await fakeGraphTools(tools, versionLine: 'graphify 0.9.13');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(await graphCallsText(tools), isEmpty);
      expect(log.join('\n'), contains('not installed'));
    });

    test('nonzero exit logs a bounded safe warning only', () async {
      await fakeGraphTools(
        tools,
        exitCode: 3,
        body:
            'echo "boom \$(printf \'\\n\\x1b[31m\') \$(head -c 2000 /dev/zero | tr \'\\0\' x)" >&2',
      );
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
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
        await fakeGraphTools(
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
          job: graphTestJob(),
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
          attempt < 50 && graphProcessAlive(descendant);
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(graphProcessAlive(descendant), isFalse);
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 6)));
      },
    );

    test(
      'a timeout during the child leaves no live process or record',
      () async {
        final pidFile = p.join(tools.path, 'child.pid');
        await fakeGraphTools(
          tools,
          body:
              'printf "%s\\n" "\$\$" > "$pidFile"\n'
              'sleep 60',
        );
        await seedGraphOutput(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
          timeout: const Duration(milliseconds: 1500),
        );
        expect(log.join('\n'), contains('timed out'));
        expect(File(pidFile).existsSync(), isTrue);
        final child = int.parse(File(pidFile).readAsStringSync().trim());
        for (var attempt = 0; attempt < 50 && graphProcessAlive(child); attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(graphProcessAlive(child), isFalse);
        expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      },
    );

    test('terminates a recorded group before reusing its record', () async {
      await fakeGraphTools(tools);
      await seedGraphOutput(repo, 'previous-head');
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
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: head,
        log: log.add,
      );
      expect(graphGroupAlive(pgid), isFalse);
      expect(File(context.graphRebuildPgidFile).existsSync(), isFalse);
      expect(await graphCallsText(tools), contains('args=update .'));
    });

    test(
      'skips when another process holds the graph lock, then runs after it exits',
      () async {
        await fakeGraphTools(tools);
        await seedGraphOutput(repo, 'previous-head');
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
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(log.join('\n'), contains('holds the queue graph lock'));
        expect(await graphCallsText(tools), isEmpty);
        await probe.exitCode;
        final second = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: second.add,
        );
        expect(await graphCallsText(tools), contains('args=update .'));
        expect(second.join('\n'), contains('Code graph rebuilt at $head'));
      },
    );

    test('revalidates the checkout under the lock before invoking', () async {
      await fakeGraphTools(tools);
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: '0' * 40,
        log: log.add,
      );
      expect(log.join('\n'), contains('not the landed commit'));
      expect(await graphCallsText(tools), isEmpty);

      await queueTestGit(repo.path, ['checkout', '-b', 'other']);
      final branchLog = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
        targetWorktree: repo.path,
        targetSha: head,
        log: branchLog.add,
      );
      expect(branchLog.join('\n'), contains('not on target branch main'));
      expect(await graphCallsText(tools), isEmpty);
    });

    test(
      'revalidates again after the version probe, before invoking',
      () async {
        await fakeGraphTools(
          tools,
          versionBody: 'git -C ${repo.path} checkout -q -b moved',
        );
        await seedGraphOutput(repo, 'previous-head');
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(log.join('\n'), contains('not on target branch main'));
        expect(await graphCallsText(tools), isEmpty);
      },
    );

    test(
      'refuses redirected marker or cache without any external write',
      () async {
        await fakeGraphTools(tools);
        final outside = await Directory.systemTemp.createTemp('graph-outside-');
        addTearDown(() => outside.delete(recursive: true));
        await seedGraphOutput(repo, 'previous-head');
        await File(
          p.join(repo.path, 'graphify-out', '.graphify_root'),
        ).writeAsString(outside.path);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
          targetWorktree: repo.path,
          targetSha: head,
          log: log.add,
        );
        expect(await graphCallsText(tools), isEmpty);
        expect(log.join('\n'), contains('refused'));
        expect(outside.listSync(), isEmpty);
      },
    );

    test(
      'certifies an unchanged code graph left stamped at the parent',
      () async {
        await fakeGraphTools(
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
        await seedGraphOutput(repo, parent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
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
        await fakeGraphTools(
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
        await seedGraphOutput(repo, parent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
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
        await fakeGraphTools(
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
        await seedGraphOutput(repo, grandparent);
        final log = <String>[];
        await rebuildTestQueueGraph(
          context: context,
          job: graphTestJob(),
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
      await fakeGraphTools(
        tools,
        body: 'mkdir -p graphify-out\necho "left untouched"',
      );
      await seedGraphOutput(repo, parent);
      await File(
        p.join(repo.path, 'lib', 'tracked.dart'),
      ).writeAsString('void edited() {}\n');
      final log = <String>[];
      await rebuildTestQueueGraph(
        context: context,
        job: graphTestJob(),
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
}
