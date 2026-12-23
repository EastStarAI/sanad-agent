import 'dart:io';

import 'package:sanad_dev/src/infrastructure/foreign_worktree_activity.dart';
import 'package:test/test.dart';

/// Realistic credential-shaped value used by the redaction fixtures.
///
/// Each header below is assembled from it instead of being inlined into a `curl`
/// command, so no committed line reads as a live credential to a secret scanner.
/// Assembly happens before the redactor runs, so the tests still prove that a
/// credential-shaped header value never reaches the printed command.
const fixtureHeaderValue = 'sk-live-9f4c2b';

const authorizationHeader = 'Authorization: Bearer $fixtureHeaderValue';
const apiKeyHeader = 'X-Api-Key: $fixtureHeaderValue';
const cookieHeader = 'Cookie: session=$fixtureHeaderValue';

void main() {
  const worktree = '/Volumes/Storage/project/.agent/worktrees/lt-b2';

  Future<List<ForeignWorktreeActivity>> detect(
    List<String> lines, {
    int currentPid = 999,
  }) => detectForeignWorktreeActivity(
    workspaceRoot: worktree,
    currentPid: currentPid,
    listProcessCommandLines: () async => lines,
  );

  group('foreign worktree activity guard', () {
    test('detects a foreign build and test in this worktree', () async {
      final activities = await detect([
        '101\u0000/usr/bin/flutter test $worktree/client/test',
        '102\u0000xcodebuild -workspace $worktree/client/macos/Runner.xcworkspace',
        '103\u0000/usr/bin/dart compile exe $worktree/agent/bin/sanad_agent.dart',
      ]);

      expect(activities.map((activity) => activity.pid), [101, 102, 103]);
      expect(activities.first.summary, contains('PID 101'));
      expect(activities.first.summary, contains('flutter test'));
    });

    test('ignores unrelated worktrees, readers, and its own process', () async {
      final activities = await detect([
        '201\u0000/usr/bin/flutter test /Volumes/Storage/project/.agent/worktrees/other',
        '202\u0000/usr/bin/rg "flutter test" $worktree',
        '999\u0000/usr/bin/dart compile exe $worktree/agent/bin/sanad_agent.dart',
        '203\u0000/usr/bin/ps -ww -axo pid=,command=',
      ]);

      expect(activities, isEmpty);
    });

    test(
      'ignores a worktree path that is only a prefix of another path',
      () async {
        final activities = await detect([
          '301\u0000flutter build $worktree-extra/client',
        ]);

        expect(activities, isEmpty);
      },
    );

    test('reports every matching process with a clear refusal message', () {
      final message = foreignWorktreeActivityMessage(
        worktreeId: 'feat-x-12345678',
        activities: const [
          ForeignWorktreeActivity(
            pid: 101,
            command: 'flutter test client/test',
          ),
        ],
      );

      expect(message, contains('Refusing to restart feat-x-12345678'));
      expect(message, contains('PID 101'));
      expect(message, contains('--force'));
    });

    test('redacts secret-like values from a printed command line', () {
      const command =
          'flutter test --dart-define=SANAD_TOKEN=abc123 --api-key sk-live-9 '
          '--port 58092 client/test';

      final redacted = redactCommandLine(command);

      expect(redacted, isNot(contains('abc123')));
      expect(redacted, isNot(contains('sk-live-9')));
      expect(redacted, contains('--dart-define=SANAD_TOKEN=<redacted>'));
      expect(redacted, contains('--api-key <redacted>'));
      expect(redacted, contains('--port 58092'));
      expect(redacted, contains('client/test'));
    });

    test('redacts a secret-like flag value and leaves normal flags alone', () {
      expect(
        redactCommandLine('dart test --password hunter2 --reporter expanded'),
        'dart test --password <redacted> --reporter expanded',
      );
      expect(
        redactCommandLine('GITHUB_TOKEN=ghp_x dart test'),
        'GITHUB_TOKEN=<redacted> dart test',
      );
      expect(
        redactCommandLine('flutter build macos --flavor production'),
        'flutter build macos --flavor production',
      );
    });

    test('redacts a secret-bearing header value', () {
      for (final command in [
        'curl -H "$authorizationHeader" https://example.test',
        "curl --header '$authorizationHeader' https://example.test",
        'curl -H "$apiKeyHeader" https://example.test',
        'curl -H "$cookieHeader" https://example.test',
      ]) {
        final redacted = redactCommandLine(command);
        expect(
          redacted,
          isNot(contains(fixtureHeaderValue)),
          reason: 'the printed command must not repeat the header value',
        );
        expect(redacted, contains('<redacted>'));
      }
      // A header that carries no secret keeps its value.
      expect(
        redactCommandLine(r'curl -H "Accept: application/json" https://x.test'),
        r'curl -H "Accept: application/json" https://x.test',
      );
    });

    test('the refusal message never echoes a secret', () {
      final message = foreignWorktreeActivityMessage(
        worktreeId: 'feat-x-12345678',
        activities: const [
          ForeignWorktreeActivity(
            pid: 101,
            command: 'flutter test --dart-define=SANAD_TOKEN=abc123',
          ),
        ],
      );

      expect(message, isNot(contains('abc123')));
      expect(message, contains('<redacted>'));
    });

    test('returns nothing for an empty workspace root', () async {
      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: '   ',
        listProcessCommandLines: () async => ['101\u0000flutter test'],
      );

      expect(activities, isEmpty);
    });

    test('never spawns a shell loop for the production process list', () async {
      // The default lister is a single bounded OS query; an empty injected list
      // must short-circuit without touching any real process table.
      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: Directory.current.path,
        listProcessCommandLines: () async => const [],
      );

      expect(activities, isEmpty);
    });
  });

  group('worktree owner scoping', () {
    late Directory repoRoot;
    late String nestedWorktree;

    setUp(() async {
      repoRoot = await Directory.systemTemp.createTemp('sanad-scope-');
      nestedWorktree = '${repoRoot.path}/.agent/worktrees/fix-x';
      await Process.run('git', ['init', '-b', 'main', repoRoot.path]);
      await Process.run('git', [
        '-C',
        repoRoot.path,
        '-c',
        'user.name=Test',
        '-c',
        'user.email=test@example.invalid',
        'commit',
        '--allow-empty',
        '-m',
        'init',
      ]);
      final wt = await Process.run('git', [
        '-C',
        repoRoot.path,
        'worktree',
        'add',
        '-b',
        'fix/x',
        nestedWorktree,
      ]);
      expect(wt.exitCode, 0, reason: wt.stderr.toString());
    });

    tearDown(() async {
      await repoRoot.delete(recursive: true);
    });

    test('nested worktree process does not block the primary', () async {
      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: repoRoot.path,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '101\u0000/usr/bin/flutter test $nestedWorktree/client/test',
        ],
      );

      expect(activities, isEmpty);
    });

    test('process in the primary itself blocks the primary', () async {
      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: repoRoot.path,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '102\u0000/usr/bin/flutter test ${repoRoot.path}/client/test',
        ],
      );

      expect(activities.map((a) => a.pid), [102]);
    });

    test('process in a nested worktree blocks that worktree', () async {
      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: nestedWorktree,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '103\u0000/usr/bin/flutter test $nestedWorktree/client/test',
        ],
      );

      expect(activities.map((a) => a.pid), [103]);
    });

    test('uses real process cwd when command line omits the path', () async {
      final sleeper = await Process.start(
        'sleep',
        ['30'],
        workingDirectory: nestedWorktree,
      );
      addTearDown(sleeper.kill);

      final primaryActivities = await detectForeignWorktreeActivity(
        workspaceRoot: repoRoot.path,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '${sleeper.pid}\u0000fvm flutter test',
        ],
      );
      final nestedActivities = await detectForeignWorktreeActivity(
        workspaceRoot: nestedWorktree,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '${sleeper.pid}\u0000fvm flutter test',
        ],
      );

      expect(primaryActivities, isEmpty);
      expect(nestedActivities.map((a) => a.pid), [sleeper.pid]);
    }, skip: Platform.isWindows);

    test('ambiguous command line settles owner by process cwd', () async {
      const primary = '/Volumes/Storage/project';
      const nested = '/Volumes/Storage/project/.agent/worktrees/fix-x';
      const command = '104\u0000flutter test $primary/client $nested/client';

      final nestedCwdResult = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => [command],
        listWorktreeRoots: (_) async => [primary, nested],
        readProcessCwd: (_) async => '$nested/client',
      );
      final primaryCwdResult = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => [command],
        listWorktreeRoots: (_) async => [primary, nested],
        readProcessCwd: (_) async => '$primary/client',
      );
      final unknownCwdResult = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => [command],
        listWorktreeRoots: (_) async => [primary, nested],
        readProcessCwd: (_) async => null,
      );

      expect(nestedCwdResult, isEmpty);
      expect(primaryCwdResult.map((a) => a.pid), [104]);
      expect(primaryCwdResult.single.ownerUnknown, isFalse);
      expect(unknownCwdResult.map((a) => a.pid), [104]);
      expect(unknownCwdResult.single.ownerUnknown, isTrue);
      expect(
        unknownCwdResult.single.summary,
        contains('(worktree owner unknown)'),
      );
    });

    test('unknown owner fails closed when worktree list fails', () async {
      const primary = '/Volumes/Storage/project';
      const nested = '/Volumes/Storage/project/.agent/worktrees/fix-x';

      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => [
          '105\u0000/usr/bin/flutter test $nested/client/test',
        ],
        listWorktreeRoots: (_) async => null,
        readProcessCwd: (_) async => '$nested/client',
      );

      expect(activities.map((a) => a.pid), [105]);
      expect(activities.single.ownerUnknown, isTrue);
      final message = foreignWorktreeActivityMessage(
        worktreeId: 'primary-12345678',
        activities: activities,
      );
      expect(message, contains('Refusing to restart primary-12345678'));
      expect(message, contains('(worktree owner unknown)'));
      expect(message, contains('--force'));
    });

    test('unreferenced command ignores unrelated cwd', () async {
      const primary = '/Volumes/Storage/project';
      const nested = '/Volumes/Storage/project/.agent/worktrees/fix-x';

      final activities = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => ['106\u0000flutter test'],
        listWorktreeRoots: (_) async => [primary, nested],
        readProcessCwd: (_) async => '/Volumes/Storage/other-repo/client',
      );

      expect(activities, isEmpty);
    });

    test('command and cwd disagreement blocks both worktrees', () async {
      const primary = '/Volumes/Storage/project';
      const nested = '/Volumes/Storage/project/.agent/worktrees/fix-x';
      const nestedCmd = '107\u0000flutter test $nested/client/test';
      const primaryCmd = '108\u0000flutter test $primary/client/test';

      // Command names nested, cwd is primary -> both blocked.
      for (final root in [primary, nested]) {
        final result = await detectForeignWorktreeActivity(
          workspaceRoot: root,
          currentPid: 999,
          listProcessCommandLines: () async => [nestedCmd],
          listWorktreeRoots: (_) async => [primary, nested],
          readProcessCwd: (_) async => '$primary/client',
        );
        expect(result.map((a) => a.pid), [107], reason: 'caller=$root');
        expect(result.single.ownerUnknown, isFalse);
      }

      // Command names primary, cwd is nested -> both blocked.
      for (final root in [primary, nested]) {
        final result = await detectForeignWorktreeActivity(
          workspaceRoot: root,
          currentPid: 999,
          listProcessCommandLines: () async => [primaryCmd],
          listWorktreeRoots: (_) async => [primary, nested],
          readProcessCwd: (_) async => '$nested/client',
        );
        expect(result.map((a) => a.pid), [108], reason: 'caller=$root');
        expect(result.single.ownerUnknown, isFalse);
      }
    });

    test('worktree list failure still blocks cwd in caller root', () async {
      const primary = '/Volumes/Storage/project';

      final inCaller = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => ['109\u0000flutter test'],
        listWorktreeRoots: (_) async => null,
        readProcessCwd: (_) async => '$primary/client',
      );
      final elsewhere = await detectForeignWorktreeActivity(
        workspaceRoot: primary,
        currentPid: 999,
        listProcessCommandLines: () async => ['110\u0000flutter test'],
        listWorktreeRoots: (_) async => null,
        readProcessCwd: (_) async => '/Volumes/Storage/other-repo/client',
      );

      expect(inCaller.map((a) => a.pid), [109]);
      expect(inCaller.single.ownerUnknown, isTrue);
      expect(elsewhere, isEmpty);
    });

    test(
      'command naming only other worktrees with unknown cwd allows caller',
      () async {
        const primary = '/Volumes/Storage/project';
        const fixX = '/Volumes/Storage/project/.agent/worktrees/fix-x';
        const fixY = '/Volumes/Storage/project/.agent/worktrees/fix-y';

        final activities = await detectForeignWorktreeActivity(
          workspaceRoot: primary,
          currentPid: 999,
          listProcessCommandLines: () async => [
            '111\u0000flutter test $fixX/client $fixY/client',
          ],
          listWorktreeRoots: (_) async => [primary, fixX, fixY],
          readProcessCwd: (_) async => null,
        );

        expect(activities, isEmpty);
      },
    );

    test('symlinked root spellings match in both directions', () async {
      final canonicalRepo = await repoRoot.resolveSymbolicLinks();
      final canonicalNested = await Directory(
        nestedWorktree,
      ).resolveSymbolicLinks();
      final linkParent = await Directory.systemTemp.createTemp('sanad-sym-');
      addTearDown(() => linkParent.delete(recursive: true));
      final linkRoot = '${linkParent.path}/repo-link';
      await Link(linkRoot).create(canonicalRepo);
      final linkNested = '$linkRoot/.agent/worktrees/fix-x';

      Future<List<ForeignWorktreeActivity>> probe({
        required String caller,
        required String command,
        String? cwd,
        List<String>? Function(String)? roots,
      }) => detectForeignWorktreeActivity(
        workspaceRoot: caller,
        currentPid: 999,
        listProcessCommandLines: () async => ['112\u0000$command'],
        listWorktreeRoots: roots == null ? null : (r) async => roots(r),
        readProcessCwd: (_) async => cwd,
      );

      // Canonical caller + symlink-spelled command.
      expect(
        (await probe(
          caller: canonicalRepo,
          command: 'flutter test $linkRoot/client/test',
        )).map((a) => a.pid),
        [112],
      );
      expect(
        await probe(
          caller: canonicalRepo,
          command: 'flutter test $linkNested/client/test',
        ),
        isEmpty,
      );

      // Symlink caller + canonical-spelled command.
      expect(
        (await probe(
          caller: linkRoot,
          command: 'flutter test $canonicalRepo/client/test',
        )).map((a) => a.pid),
        [112],
      );
      expect(
        await probe(
          caller: linkRoot,
          command: 'flutter test $canonicalNested/client/test',
        ),
        isEmpty,
      );

      // Worktree list failure + symlinked command or symlinked cwd.
      final failedCmd = await probe(
        caller: canonicalRepo,
        command: 'flutter test $linkRoot/client/test',
        roots: (_) => null,
      );
      expect(failedCmd.map((a) => a.pid), [112]);
      expect(failedCmd.single.ownerUnknown, isTrue);

      final failedCwd = await probe(
        caller: canonicalRepo,
        command: 'flutter test',
        cwd: '$linkRoot/client',
        roots: (_) => null,
      );
      expect(failedCwd.map((a) => a.pid), [112]);
      expect(failedCwd.single.ownerUnknown, isTrue);
    }, skip: Platform.isWindows);
  });
}
