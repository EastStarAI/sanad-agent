import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

import '../support/test_runner_fixture.dart';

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
        await appendSharedTestRunnerRecord(root, {'seq': 1000 + i});
      }
      final rows = await File(root.recordsFile).readAsLines();
      expect(rows, hasLength(sharedTestRunnerRecordRetention));
      final seqs = rows
          .map((line) => (jsonDecode(line) as Map)['seq'] as int)
          .toList();
      expect(seqs.first, greaterThanOrEqualTo(2));
      expect(seqs.last, 1005);
      expect(seqs, orderedEquals(List.of(seqs)..sort()));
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
  });

  group('shared test runner process probes', () {
    final fixture = SharedTestRunnerFixture();
    late String repo;
    late String agentDir;
    late String clientDir;

    setUp(() async {
      await fixture.setUp();
      repo = fixture.workspace.path;
      agentDir = p.join(repo, 'agent');
      clientDir = p.join(repo, 'client');
      await _git(repo, ['init']);
      await _git(repo, ['config', 'user.name', 'Test']);
      await _git(repo, ['config', 'user.email', 'test@example.com']);
      await _git(repo, ['add', '.']);
      await _git(repo, ['commit', '-m', 'base']);
    });

    tearDown(() => fixture.tearDown());

    Future<ProcessResult> cli(
      List<String> args, {
      String? caller,
      Map<String, String>? environment,
    }) => fixture.runCli(
      ['test', ...args],
      callerDirectory: caller ?? agentDir,
      environment: environment,
    );

    test('queue off runs immediately, prints tail five, keeps exit', () async {
      final result = await cli(['test/a_test.dart']);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('line-6'));
      expect(result.stdout, contains('stderr-line'));
      final lines = (result.stdout as String).trim().split('\n');
      expect(lines.last, contains('exit=0'));
      expect(lines.last, contains('log='));
      expect(lines.length, 6, reason: 'tail 5 plus summary, got: $lines');
      final calls = await fixture.calls();
      expect(calls, hasLength(1));
      expect(calls.single, contains(agentDir));
      final slots = Directory(p.join(fixture.stateRoot, 'slots'));
      expect(
        await slots.exists() ? await slots.list().isEmpty : true,
        isTrue,
      );
    });

    test('flutter package and literal arguments after -- reach fvm', () async {
      final result = await cli([
        '--',
        'test/widget_test.dart',
        '--limit',
        '9',
      ], caller: clientDir);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final calls = await fixture.calls();
      expect(calls, hasLength(1));
      expect(calls.single, contains(clientDir));
      expect(calls.single, contains('flutter|test'));
      expect(calls.single, contains('--limit 9'));
    });

    test('non-zero test exit is preserved and noisy output is bounded', () async {
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
i=0
while [ \$i -lt 4000 ]; do
  printf 'noisy-line-%s-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\\n' "\$i"
  i=\$((i + 1))
done
echo boom
exit 3
''');
      final result = await cli(['test/a_test.dart']);
      expect(result.exitCode, 3);
      final out = result.stdout as String;
      final outLines = out.trim().split('\n');
      expect(outLines, hasLength(6));
      // The printed tail is the true end of the test output, not the prefix.
      expect(outLines[0], startsWith('noisy-line-3996-'));
      expect(outLines[1], startsWith('noisy-line-3997-'));
      expect(outLines[2], startsWith('noisy-line-3998-'));
      expect(outLines[3], startsWith('noisy-line-3999-'));
      expect(outLines[4], 'boom');
      expect(outLines[5], contains('exit=3'));
      final logPath = RegExp(
        r'log=(.+)$',
        multiLine: true,
      ).firstMatch(out)!.group(1)!.trim();
      final log = File(logPath);
      expect(log.existsSync(), isTrue);
      expect(
        log.lengthSync(),
        lessThanOrEqualTo(
          sharedTestRunnerLogByteLimit + 200,
        ),
      );
      final stored = log.readAsStringSync();
      expect(stored, contains('output truncated; showing final'));
      expect(stored, contains('noisy-line-3999-'));
      expect(stored.trimRight(), endsWith('boom'));
      expect(stored, isNot(contains('noisy-line-0-')));
    });

    test('settings change is refused while busy and the idle change applies '
        'to the next run', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 4\nexit 0\n',
      );
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});

      final runFuture = _startSlowRun(fixture, agentDir);
      await _waitForSlotHeld(fixture.stateRoot);
      final refused = await cli(['--queue', 'off']);
      expect(
        refused.exitCode,
        sharedTestRunnerBusyExit,
        reason: '${refused.stderr}',
      );
      expect(refused.stderr, contains('cannot change'));
      final running = await runFuture;
      expect(running.exitCode, 0, reason: '${running.stdout}\n${running.stderr}');

      final accepted = await cli(['--queue', 'off', '--limit', '3']);
      expect(accepted.exitCode, 0, reason: '${accepted.stderr}');
      final stored = jsonDecode(await File(fixture.settingsPath).readAsString());
      expect(stored, {'queue': 'off', 'limit': 3});

      final next = await cli(['test/a_test.dart']);
      expect(next.exitCode, 0, reason: '${next.stdout}\n${next.stderr}');
      final recordLines = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      final lastRun = jsonDecode(recordLines.last) as Map<String, dynamic>;
      expect(lastRun['queue'], isFalse);
      expect(lastRun['limit'], 3);
      expect(lastRun['slot'], isNull);
    });

    test('settings race a held admission lock and mutate only after it '
        'commits the slot', () async {
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      final holder = await Process.start(
        fixture.dartExecutable,
        [
          p.join(
            Directory.current.path,
            'test',
            'support',
            'test_runner_lock_probe.dart',
          ),
          fixture.stateRoot,
          '3',
        ],
      );
      addTearDown(() async {
        holder.kill(ProcessSignal.sigkill);
        await holder.exitCode;
      });
      final slotCommitted = Completer<void>();
      holder.stderr.drain<void>();
      holder.stdout
          .transform(const SystemEncoding().decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.trim() == 'slot-committed' && !slotCommitted.isCompleted) {
              slotCommitted.complete();
            }
          });
      await slotCommitted.future;

      // The settings process is started directly so the test can observe its
      // open-file table: while it waits on the real coordination lock it holds
      // admission.lock open, proving the blocked attempt without a fixed sleep
      // or any product-side test hook.
      final settingsProcess = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', '--queue', 'off'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
        },
      );
      final settingsStdout = settingsProcess.stdout
          .transform(const SystemEncoding().decoder)
          .join();
      final settingsStderr = settingsProcess.stderr
          .transform(const SystemEncoding().decoder)
          .join();
      addTearDown(() async {
        settingsProcess.kill(ProcessSignal.sigkill);
        await settingsProcess.exitCode;
      });
      final coordinationLock = p.join(fixture.stateRoot, 'admission.lock');
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      var observedBlocked = false;
      while (DateTime.now().isBefore(deadline)) {
        if (await _processHasOpenFile(settingsProcess.pid, coordinationLock)) {
          observedBlocked = true;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(
        observedBlocked,
        isTrue,
        reason: 'settings request never reached the held coordination lock',
      );
      final whileHeld = jsonDecode(
        await File(fixture.settingsPath).readAsString(),
      );
      expect(whileHeld['queue'], 'on');

      holder.stdin.writeln('release');
      await holder.stdin.flush();
      final settingsExit = await settingsProcess.exitCode;
      final result = ProcessResult(
        0,
        settingsExit,
        await settingsStdout,
        await settingsStderr,
      );
      expect(
        result.exitCode,
        sharedTestRunnerBusyExit,
        reason: '${result.stdout}\n${result.stderr}',
      );
      expect(result.stderr, contains('hold a slot'));
      final afterRefusal = jsonDecode(
        await File(fixture.settingsPath).readAsString(),
      );
      expect(afterRefusal['queue'], 'on');
    });

    test('queue on admits at most limit workloads and admits the next '
        'only after one ends', () async {
      final events = File(p.join(repo, 'barrier-events.log'));
      final releaseDir = Directory(p.join(repo, 'release'))
        ..createSync(recursive: true);
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
while [ ! -f "${releaseDir.path}/\$\$" ]; do sleep 0.05; done
printf 'end %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
exit 0
''');
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 2});
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < 3; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: agentDir,
            environment: {'SANAD_TEST_BARRIER_ID': 'w$i'},
          ),
        );
      }
      await _waitForEventCount(events, 'start', 2);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(await _eventLines(events, 'start'), hasLength(2));
      final startedPids = await _eventPids(events, 'start');
      for (final pid in startedPids.take(1)) {
        await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
      }
      await _waitForEventCount(events, 'start', 3);
      for (final pid in await _eventPids(events, 'start')) {
        await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
      }
      for (final run in runs) {
        final result = await run;
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      final starts = await _eventLines(events, 'start');
      final ends = await _eventLines(events, 'end');
      expect(starts, hasLength(3));
      expect(ends, hasLength(3));
      final concurrent = <String>{};
      for (final line in events.readAsLinesSync()) {
        final parts = line.split(' ');
        if (parts.first == 'start') {
          concurrent.add(parts[1]);
        } else {
          concurrent.remove(parts[1]);
        }
        expect(
          concurrent.length,
          lessThanOrEqualTo(2),
          reason: 'more than limit workloads ran together: ${line}',
        );
      }
      final recordLines = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      expect(recordLines, hasLength(3));
    });

    test('unwritable state root fails clearly with exit 74', () async {
      final blocker = File(fixture.stateRoot);
      await blocker.parent.create(recursive: true);
      await blocker.writeAsString('not a directory\n');

      final result = await cli(['test', 'test/a_test.dart']);
      expect(result.exitCode, sharedTestRunnerStateErrorExit);
      expect(result.stderr, contains('state root is unusable'));
      expect(await fixture.calls(), isEmpty);
      await blocker.delete();
    });

    test('linked-worktree wrapper from nested client/ and agent/ passes '
        'literal arguments and exit codes', () async {
      final linked = Directory(p.join(fixture.root.path, 'linked'));
      await _git(repo, ['worktree', 'add', '-b', 'feat/x', linked.path]);
      final wrapper = p.join(linked.path, 'scripts', 'sanad-dev');
      await Directory(p.dirname(wrapper)).create(recursive: true);
      await File(wrapper).writeAsString(await File(fixture.repoWrapperSource).readAsString());
      await Process.run('chmod', ['+x', wrapper]);
      await Directory(p.join(linked.path, 'scripts', 'sanad_dev', 'lib')).create(recursive: true);
      for (final file in Directory(p.join(Directory.current.path, 'lib')).listSync(recursive: true)) {
        if (file is! File) continue;
        final relative = p.relative(file.path, from: Directory.current.path);
        final target = File(p.join(linked.path, 'scripts', 'sanad_dev', relative));
        await target.parent.create(recursive: true);
        await target.writeAsString(await file.readAsString());
      }
      await Directory(p.join(linked.path, 'scripts', 'sanad_dev', '.dart_tool')).create(recursive: true);
      final originalConfig = File(
        p.join(Directory.current.path, '.dart_tool', 'package_config.json'),
      );
      final decoded = jsonDecode(await originalConfig.readAsString()) as Map<String, dynamic>;
      final packages = decoded['packages'] as List;
      final copiedPackage = Directory(
        p.join(linked.path, 'scripts', 'sanad_dev'),
      ).resolveSymbolicLinksSync();
      for (final entry in packages) {
        final map = entry as Map<String, dynamic>;
        final rootUri = map['rootUri'] as String;
        if (map['name'] == 'sanad_dev') {
          map['rootUri'] = 'file://$copiedPackage';
          continue;
        }
        if (Uri.parse(rootUri).scheme.isNotEmpty) continue;
        final resolved = originalConfig.parent.uri.resolve(rootUri);
        map['rootUri'] = resolved.toString();
      }
      await File(
        p.join(linked.path, 'scripts', 'sanad_dev', '.dart_tool', 'package_config.json'),
      ).writeAsString(jsonEncode(decoded));

      final clientResult = await fixture.runWrapper(
        ['test', '--', 'test/widget_test.dart', '--limit', '9'],
        wrapperPath: wrapper,
        callerDirectory: p.join(linked.path, 'client'),
      );
      expect(clientResult.exitCode, 0, reason: '${clientResult.stdout}\n${clientResult.stderr}');
      expect(clientResult.stdout, contains('exit=0'));

      final agentResult = await fixture.runWrapper(
        ['test', 'test/unit_test.dart'],
        wrapperPath: wrapper,
        callerDirectory: p.join(linked.path, 'agent'),
      );
      expect(agentResult.exitCode, 0, reason: '${agentResult.stdout}\n${agentResult.stderr}');
      final calls = await fixture.calls();
      expect(calls, hasLength(2));
      expect(calls.first, contains('${p.join(linked.path, 'client')}|flutter|test'));
      expect(calls.first, contains('--limit 9'));
      expect(calls.last, contains('${p.join(linked.path, 'agent')}|dart|test'));
    });

    test('missing FVM is rejected without running anything', () async {
      final result = await cli(
        ['test/a_test.dart'],
        environment: {'PATH': '/usr/bin:/bin', 'SANAD_DEV_FVM_BIN': ''},
      );
      expect(result.exitCode, sharedTestRunnerUnsupportedExit);
      expect(result.stderr, contains('FVM'));
      expect(await fixture.calls(), isEmpty);
    });

    test('limit 1: killing the invoking CLI keeps the slot while a detached '
        'descendant with closed pipes outlives the direct child', () async {
      final events = File(p.join(repo, 'kill-events.log'));
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start \$\$\\n' >> "${events.path}"
perl -MPOSIX=setsid -e 'setsid(); open(STDIN, "</dev/null"); open(STDOUT, ">/dev/null"); open(STDERR, ">/dev/null"); sleep 4'
printf 'end \$\$\\n' >> "${events.path}"
exit 0
''');
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      final first = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {...fixture.environment(), 'SANAD_DEV_CALLER_DIR': agentDir},
      );
      await _waitForEventCount(events, 'start', 1);
      await _waitForEventCount(events, 'end', 1);
      first.kill(ProcessSignal.sigkill);
      await first.exitCode;

      // The direct child already ended, but its detached session descendant
      // still runs: the slot stays held until a successful probe sees it gone.
      expect(await _slotReleased(fixture.stateRoot), isFalse);
      final linked = Directory(p.join(fixture.root.path, 'linked-kill'));
      await _git(repo, ['worktree', 'add', '-b', 'feat/kill', linked.path]);
      final second = await cli([
        'test',
        'b_test.dart',
      ], caller: p.join(linked.path, 'agent'));
      expect(second.exitCode, 0, reason: '${second.stdout}\n${second.stderr}');
      expect(await _slotReleased(fixture.stateRoot), isTrue);

      final recordLines = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      expect(recordLines, hasLength(2));
      final firstRecord = jsonDecode(recordLines.first) as Map<String, dynamic>;
      final secondRecord = jsonDecode(recordLines.last) as Map<String, dynamic>;
      expect(
        DateTime.parse(
          secondRecord['ts_slot'] as String,
        ).isAfter(DateTime.parse(firstRecord['ts_end'] as String)),
        isTrue,
        reason: 'second admitted before the first workload tree ended',
      );
      expect(firstRecord['wait_ms'], greaterThanOrEqualTo(0));
      // Only the bounded trial fields are recorded, never argv or worktree.
      expect(firstRecord.keys, isNot(contains('command')));
      expect(firstRecord.keys, isNot(contains('worktree')));
    });

    test('concurrent completions keep every trial record', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 1\nexit 0\n',
      );
      await prepareSharedTestRunnerRoot(
        SharedTestRunnerRoot(fixture.stateRoot),
      );
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < 6; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: agentDir,
          ),
        );
      }
      for (final run in runs) {
        final result = await run;
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      final rows = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      expect(rows, hasLength(6));
      for (final row in rows) {
        final decoded = jsonDecode(row) as Map<String, dynamic>;
        expect(decoded['exit'], 0);
      }
    });
  });
}

Future<ProcessResult> _startSlowRun(
  SharedTestRunnerFixture fixture,
  String agentDir,
) => fixture.runCli(
  ['test', 'test/a_test.dart'],
  callerDirectory: agentDir,
);

Future<void> _writeSettings(String stateRoot, Map<String, Object> value) async {
  await Directory(stateRoot).create(recursive: true);
  await File(
    p.join(stateRoot, 'settings.json'),
  ).writeAsString('${jsonEncode(value)}\n');
}

Future<void> _waitForSlotHeld(String stateRoot) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(deadline)) {
    final slot = File(p.join(stateRoot, 'slots', '0.lock'));
    if (await slot.exists() && await isTestQueueOsLockHeld(slot)) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('slot never became held');
}

Future<bool> _slotReleased(String stateRoot) async {
  final slot = File(p.join(stateRoot, 'slots', '0.lock'));
  return !(await slot.exists()) || !(await isTestQueueOsLockHeld(slot));
}

/// True when [pid] currently has [path] open (via `lsof` on POSIX hosts).
Future<bool> _processHasOpenFile(int pid, String path) async {
  final result = await Process.run('lsof', ['-a', '-p', '$pid', '-Fn']);
  if (result.exitCode != 0) return false;
  for (final line in result.stdout.toString().split('\n')) {
    if (line == 'n$path') return true;
  }
  return false;
}

Future<List<String>> _eventLines(File events, String kind) async {
  if (!await events.exists()) return const [];
  return events
      .readAsLinesSync()
      .where((line) => line.startsWith('$kind '))
      .toList();
}

Future<List<String>> _eventPids(File events, String kind) async {
  final lines = await _eventLines(events, kind);
  return lines.map((line) => line.split(' ').last).toList();
}

Future<void> _waitForEventCount(File events, String kind, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 27));
  while (DateTime.now().isBefore(deadline)) {
    if ((await _eventLines(events, kind)).length >= count) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('timed out waiting for $count $kind events');
}

Future<void> _git(String cwd, List<String> args) async {
  final result = await Process.run('git', ['-C', cwd, ...args]);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
}
