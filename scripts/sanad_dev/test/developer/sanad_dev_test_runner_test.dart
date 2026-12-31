import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart';
import 'package:test/test.dart';

import '../support/test_runner_fixture.dart';
import '../support/test_runner_probe_observations.dart';

void main() {
  group('shared test runner argument parsing and package resolution', () {
    test('settings form accepts --queue and --limit; bare --queue prints', () {
      final on = parseSharedTestRunnerArguments([
        '--queue',
        'on',
        '--limit',
        '2',
      ]);
      expect(on.kind, SharedTestRunnerCommandKind.settings);
      expect(on.queueOn, isTrue);
      expect(on.limit, 2);
      final show = parseSharedTestRunnerArguments(['--queue']);
      expect(show.kind, SharedTestRunnerCommandKind.settings);
      expect(show.printOnly, isTrue);
    });

    test('test form keeps arguments literal and rejects runner options', () {
      final plain = parseSharedTestRunnerArguments([
        'test/a_test.dart',
        '-n',
        'x',
      ]);
      expect(plain.kind, SharedTestRunnerCommandKind.run);
      expect(plain.testArguments, ['test/a_test.dart', '-n', 'x']);
      final afterSeparator = parseSharedTestRunnerArguments([
        '--',
        '--limit',
        '9',
      ]);
      expect(afterSeparator.kind, SharedTestRunnerCommandKind.run);
      expect(afterSeparator.testArguments, ['--limit', '9']);
      expect(
        () => parseSharedTestRunnerArguments([
          'test/a_test.dart',
          '--limit',
          '3',
        ]),
        throwsA(
          isA<SharedTestRunnerException>().having(
            (e) => e.exitStatus,
            'exit',
            sharedTestRunnerUsageExit,
          ),
        ),
      );
    });

    test('package resolution selects flutter or dart and rejects unknown', () async {
      final fixture = SharedTestRunnerFixture();
      await fixture.setUp();
      addTearDown(fixture.tearDown);
      expect(
        resolveSharedTestRunnerPackage(
          callerDirectory: p.join(fixture.workspace.path, 'client', 'lib'),
          workspaceRoot: fixture.workspace.path,
        ).commandFor(['x']),
        ['flutter', 'test', 'x'],
      );
      expect(
        resolveSharedTestRunnerPackage(
          callerDirectory: p.join(fixture.workspace.path, 'agent', 'test'),
          workspaceRoot: fixture.workspace.path,
        ).commandFor(['x']),
        ['dart', 'test', 'x'],
      );
      expect(
        () => resolveSharedTestRunnerPackage(
          callerDirectory: p.join(fixture.workspace.path, 'other'),
          workspaceRoot: fixture.workspace.path,
        ),
        throwsA(isA<SharedTestRunnerException>()),
      );
    });
  });

  group('shared test runner state and diagnostics', () {
    final fixture = SharedTestRunnerFixture();
    late SharedTestRunnerRoot root;

    setUp(() async {
      await fixture.setUp();
      root = SharedTestRunnerRoot(fixture.stateRoot);
    });

    tearDown(() => fixture.tearDown());

    test('tail read and log prune stay bounded and keep active logs', () async {
      await prepareSharedTestRunnerRoot(root);
      final big = File(p.join(fixture.root.path, 'big.log'));
      final lines = List.generate(200000, (i) => 'line-$i');
      await big.writeAsString('${lines.join('\n')}\n');
      expect(await readSharedTestRunnerLogTail(big.path), lines.sublist(199995));
      expect(big.lengthSync(), greaterThan(sharedTestRunnerLogTailByteLimit));

      for (var i = 0; i < sharedTestRunnerLogRetention + 5; i++) {
        final log = File(root.logPathFor('done-$i'))
          ..writeAsStringSync('done $i\n');
        log.setLastModifiedSync(
          DateTime.now().subtract(Duration(minutes: i)),
        );
      }
      final activeLog = File(root.logPathFor('active'));
      activeLog.writeAsStringSync('still running\n');
      activeLog.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 1)),
      );
      await secureRuntimeAtomicWrite(
        root.directory,
        root.requestPathFor('active'),
        jsonEncode({'log_path': activeLog.path}),
      );
      await pruneSharedTestRunnerLogs(root);
      final remaining = Directory(root.logsDirectory)
          .listSync()
          .whereType<File>()
          .length;
      expect(remaining, sharedTestRunnerLogRetention + 1);
      expect(activeLog.existsSync(), isTrue);
      expect(File(root.logPathFor('done-0')).existsSync(), isTrue);
      expect(
        File(root.logPathFor('done-${sharedTestRunnerLogRetention + 4}'))
            .existsSync(),
        isFalse,
      );
    });

    test('record append keeps the newest rows at the retention boundary', () async {
      await prepareSharedTestRunnerRoot(root);
      final historical = List.generate(
        sharedTestRunnerRecordRetention - 2,
        (i) => jsonEncode({'seq': i}),
      );
      await File(root.recordsFile).writeAsString('${historical.join('\n')}\n');
      for (var i = 0; i < 6; i++) {
        await appendSharedTestRunnerRecord(root, {'seq': 100000 + i});
      }
      final rows = await File(root.recordsFile).readAsLines();
      expect(rows.length, lessThanOrEqualTo(sharedTestRunnerRecordRetention));
      final seqs = rows
          .map((line) => (jsonDecode(line) as Map)['seq'] as int)
          .toList();
      expect(seqs.first, 1000);
      expect(seqs.last, 100005);
      expect(seqs, orderedEquals(List.of(seqs)..sort()));
    });

    test('record appends stay fast at the retention cap and keep old lines',
        () async {
      await prepareSharedTestRunnerRoot(root);
      Future<int> appendBatch(int historyLines, int batch) async {
        final rows = List.generate(
          historyLines,
          (i) => jsonEncode({'ts_start': '2026-01-01T00:00:00Z', 'seq': i}),
        );
        await File(root.recordsFile).writeAsString('${rows.join('\n')}\n');
        final clock = Stopwatch()..start();
        for (var i = 0; i < batch; i++) {
          await appendSharedTestRunnerRecord(root, {'seq': 200000 + i});
        }
        clock.stop();
        return clock.elapsedMilliseconds;
      }

      final small = await appendBatch(200, 20);
      final capped = await appendBatch(
        sharedTestRunnerRecordRetention - 200,
        20,
      );
      // Appending with 10,000 lines costs the same as with 200 lines: the
      // file is appended in place, never rewritten.
      expect(
        capped,
        lessThanOrEqualTo(small * 3 + 200),
        reason: 'small=${small}ms capped=${capped}ms',
      );

      final file = File(root.recordsFile);
      final original = await file.open(mode: FileMode.read);
      final before = await original.length();
      await appendSharedTestRunnerRecord(root, {'seq': 300000});
      expect(
        await original.length(),
        greaterThan(before),
        reason: 'appends below the retention cap must not rewrite the file',
      );
      await original.close();
      // Old-format lines (without the new fields) stay readable.
      final rows = await file.readAsLines();
      expect(rows.length, lessThanOrEqualTo(sharedTestRunnerRecordRetention));
      final decoded = rows.map((line) => jsonDecode(line) as Map).toList();
      expect(decoded.first['ts_start'], '2026-01-01T00:00:00Z');
      expect(decoded.last['seq'], 300000);
    });

    test('a failed liveness probe reports alive, a successful one reports gone', () async {
      final probe = p.join(
        Directory.current.path,
        'test',
        'support',
        'test_runner_probe_absence.dart',
      );
      final failed = await Process.run(
        Platform.resolvedExecutable,
        [probe, 'absent-marker'],
        environment: {'PATH': '/nonexistent-dir'},
      );
      expect(failed.exitCode, 0, reason: '${failed.stderr}');
      expect((failed.stdout as String).trim(), 'alive');

      final gone = await Process.run(Platform.resolvedExecutable, [
        probe,
        'absent-marker-$pid-${Random().nextInt(1 << 32)}',
      ]);
      expect(gone.exitCode, 0, reason: '${gone.stderr}');
      expect((gone.stdout as String).trim(), 'gone');
    });

    test('a same-stamp rewrite is only late, and a forced read recovers it',
        () async {
      final statusPath = p.join(root.activeDirectory, 'stamp.status.json');
      await Directory(root.activeDirectory).create(recursive: true);
      final file = File(statusPath);
      String document(String state) =>
          '${jsonEncode(SharedTestRunnerStatus(state: state, limit: 1).toJson())}\n';
      await file.writeAsString(document('waiting'));
      final first = readChangedSharedTestRunnerStatus(statusPath, '');
      expect(first.status?.state, 'waiting');
      final stamp = first.stamp;
      final modified = file.lastModifiedSync();
      // Same size and same mtime: the stamp cannot see this rewrite.
      await file.writeAsString(document('running'));
      file.setLastModifiedSync(modified);
      expect(
        readChangedSharedTestRunnerStatus(statusPath, stamp).status,
        isNull,
      );
      expect(
        readChangedSharedTestRunnerStatus(
          statusPath,
          stamp,
          force: true,
        ).status?.state,
        'running',
      );
      // A failed read keeps the stamp so the next poll retries it.
      await file.writeAsString('{broken');
      final failed = readChangedSharedTestRunnerStatus(statusPath, stamp);
      expect(failed.status, isNull);
      expect(failed.stamp, stamp);
      await file.writeAsString(document('done'));
      expect(
        readChangedSharedTestRunnerStatus(statusPath, failed.stamp)
            .status
            ?.state,
        'done',
      );
    });

    test('environ token match is exact and portable across NUL entries', () {
      final environ = utf8.encode(
        'PATH=/bin\u0000$sharedTestRunnerRunMarkerVariable=run-1\u0000',
      );
      expect(
        sharedTestRunnerEnvironHasToken(
          environ,
          '$sharedTestRunnerRunMarkerVariable=run-1',
        ),
        isTrue,
      );
      expect(
        sharedTestRunnerEnvironHasToken(
          environ,
          '$sharedTestRunnerRunMarkerVariable=run-',
        ),
        isFalse,
      );
    });

    test('linux probe fails closed on unreadable entries and ignores vanished ones', () async {
      final token = '$sharedTestRunnerRunMarkerVariable=run-1';
      final environ = utf8.encode('$token\u0000');
      final diagnostics = <String>[];
      Future<bool> probe(
        Map<int, Object> outcomes, {
        int ownPid = 999,
      }) => sharedTestRunnerProcMarkerProcessAlive(
        token: token,
        candidatePids: outcomes.keys,
        ownPid: ownPid,
        readEnviron: (entryPid) async {
          final outcome = outcomes[entryPid]!;
          if (outcome is List<int>) return outcome;
          throw outcome;
        },
        reportDiagnostic: diagnostics.add,
      );

      // Unreadable existing process (EACCES) must report alive, never gone.
      final alive = await probe({
        42: FileSystemException(
          'cannot read',
          '/proc/42/environ',
          OSError('Permission denied', 13),
        ),
      });
      expect(alive, isTrue);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single, contains('could not read process 42'));
      expect(diagnostics.single, contains('treating the workload as alive'));

      // Vanished processes (ENOENT/ESRCH) contribute nothing.
      expect(sharedTestRunnerProcEntryVanished(
        FileSystemException('gone', '/proc', OSError('No such file', 2)),
      ), isTrue);
      expect(sharedTestRunnerProcEntryVanished(
        FileSystemException('gone', '/proc', OSError('No such process', 3)),
      ), isTrue);
      expect(sharedTestRunnerProcEntryVanished(
        FileSystemException('denied', '/proc', OSError('Permission denied', 13)),
      ), isFalse);
      final gone = await probe({
        43: FileSystemException('gone', '/proc/43/environ', OSError('No such file', 2)),
        44: FileSystemException('gone', '/proc/44/environ', OSError('No such process', 3)),
      });
      expect(gone, isFalse);

      // Matching token, own pid skip, and unmatched readable process.
      expect(await probe({45: environ}), isTrue);
      expect(await probe({999: environ}), isFalse);
      expect(await probe({46: utf8.encode('PATH=/bin\u0000')}), isFalse);
    });

    test(
      'gives unset SANAD_HOME an unprepared TMPDIR path, cleans it, and preserves caller override',
      () async {
        final repo = fixture.workspace.path;
        final agentDir = p.join(repo, 'agent');
        await runRunnerProbeGit(repo, ['init']);
        await runRunnerProbeGit(repo, ['config', 'user.name', 'Test']);
        await runRunnerProbeGit(repo, ['config', 'user.email', 'test@example.com']);
        await runRunnerProbeGit(repo, ['add', '.']);
        await runRunnerProbeGit(repo, ['commit', '-m', 'base']);
        final tmpDir = Directory(p.join(fixture.root.path, 'runner-tmp'))
          ..createSync(recursive: true);
        final recorded = File(p.join(repo, 'home-probe.txt'));
        await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
existed=no
if [ -e "\$SANAD_HOME" ]; then existed=yes; fi
printf '%s\\n%s\\n%s\\n' "\$SANAD_HOME" "\$existed" "\${SANAD_STATE_HOME:-<unset>}" > "${recorded.path}"
mkdir -p "\$SANAD_HOME"
printf 'leftover' > "\$SANAD_HOME/file.txt"
exit 0
''');

        final isolated = await fixture.runCli(
          ['test', 'test/a_test.dart'],
          callerDirectory: agentDir,
          environment: {
            'TMPDIR': tmpDir.path,
            'SANAD_HOME': '',
            'SANAD_STATE_HOME': '',
          },
        );
        expect(isolated.exitCode, 0, reason: '${isolated.stdout}\n${isolated.stderr}');
        final lines = recorded.readAsLinesSync();
        expect(lines, hasLength(3));
        final injectedHome = lines[0];
        expect(injectedHome, isNotEmpty);
        expect(p.isWithin(tmpDir.path, injectedHome), isTrue);
        expect(lines[1], 'no', reason: 'SANAD_HOME must not exist before the test starts');
        expect(lines[2], '<unset>', reason: 'SANAD_STATE_HOME must not be injected');
        expect(
          Directory(injectedHome).existsSync(),
          isFalse,
          reason: 'runner must remove what the test left under the unprepared Home',
        );

        final callerHome = Directory(p.join(fixture.root.path, 'caller-home'))
          ..createSync(recursive: true);
        final sentinel = File(p.join(callerHome.path, 'keep.txt'))
          ..writeAsStringSync('keep');
        final explicit = await fixture.runCli(
          ['test', 'test/a_test.dart'],
          callerDirectory: agentDir,
          environment: {
            'TMPDIR': tmpDir.path,
            'SANAD_HOME': callerHome.path,
          },
        );
        expect(explicit.exitCode, 0, reason: '${explicit.stdout}\n${explicit.stderr}');
        expect(recorded.readAsLinesSync().first, callerHome.path);
        expect(sentinel.existsSync(), isTrue);
      },
      skip: Platform.isWindows,
    );

    test(
      'a git command inside a run with fsmonitor leaves no helper and the run ends',
      () async {
        final repo = fixture.workspace.path;
        final agentDir = p.join(repo, 'agent');
        await runRunnerProbeGit(repo, ['init']);
        await runRunnerProbeGit(repo, ['config', 'user.name', 'Test']);
        await runRunnerProbeGit(repo, ['config', 'user.email', 'test@example.com']);
        await runRunnerProbeGit(repo, ['add', '.']);
        await runRunnerProbeGit(repo, ['commit', '-m', 'base']);
        await runRunnerProbeGit(repo, ['config', 'core.fsmonitor', 'true']);
        await runRunnerProbeGit(repo, ['config', 'core.quotepath', 'true']);
        addTearDown(() async {
          await Process.run('git', [
            '-c',
            'core.fsmonitor=false',
            '-C',
            repo,
            'fsmonitor--daemon',
            'stop',
          ]);
        });
        final recorded = File(p.join(repo, 'git-probe.txt'));
        await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
git -C "\$PWD" status --porcelain > /dev/null || exit 1
test "\$(git config --get core.fsmonitor)" = false || exit 2
git config --get core.quotepath > "${recorded.path}"
''');

        Future<void> checkRun(String count, String quotePath) async {
          final result = await fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: agentDir,
            environment: {
              'GIT_CONFIG_COUNT': count,
              'GIT_CONFIG_KEY_0': 'core.quotepath',
              'GIT_CONFIG_VALUE_0': 'false',
            },
            timeout: const Duration(seconds: 20),
          );
          expect(
            result.exitCode,
            0,
            reason: 'count=$count\n${result.stdout}\n${result.stderr}',
          );
          expect(
            recorded.readAsStringSync().trim(),
            quotePath,
            reason: 'count=$count',
          );
        }

        await checkRun('1', 'false');
        for (final count in ['', '0', '-2', '0x1', 'bogus', '2147483648']) {
          await checkRun(count, 'true');
        }
        if (Platform.isMacOS) {
          final daemonArgs = ['-C', repo, 'fsmonitor--daemon'];
          final before = await Process.run('git', [...daemonArgs, 'status']);
          expect(before.stdout, contains('not watching'));
          final environment = {...Platform.environment}
            ..remove(sharedTestRunnerRunMarkerVariable);
          final start = await Process.run(
            'git',
            ['-c', 'core.fsmonitor=true', ...daemonArgs, 'start'],
            environment: environment,
            includeParentEnvironment: false,
          );
          expect(start.exitCode, 0, reason: '${start.stderr}');
          await checkRun('1', 'false');
          final after = await Process.run('git', [...daemonArgs, 'status']);
          expect(after.exitCode, 0, reason: '${after.stderr}');
        }
      },
      skip: Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 1)),
    );
  });
}
