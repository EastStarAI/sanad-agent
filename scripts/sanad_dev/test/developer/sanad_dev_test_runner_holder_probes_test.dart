import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

import '../support/test_runner_fixture.dart';
import '../support/test_runner_probe_observations.dart';

void main() {
  group('shared test runner process probes', () {
    final fixture = SharedTestRunnerFixture();
    late String repo;
    late String agentDir;

    setUp(() async {
      await fixture.setUp();
      repo = fixture.workspace.path;
      agentDir = p.join(repo, 'agent');
      await runRunnerProbeGit(repo, ['init']);
      await runRunnerProbeGit(repo, ['config', 'user.name', 'Test']);
      await runRunnerProbeGit(repo, ['config', 'user.email', 'test@example.com']);
      await runRunnerProbeGit(repo, ['add', '.']);
      await runRunnerProbeGit(repo, ['commit', '-m', 'base']);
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


    test('one canonical package path serializes, its symlink alias too, and '
        'disjoint paths overlap', () async {
      final events = File(p.join(repo, 'path-events.log'));
      Future<void> runPair(String first, String second, String idA, String idB) async {
        events.writeAsStringSync('');
        await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start %s\\n' "\$SANAD_TEST_PATH_ID" >> "${events.path}"
sleep 1
printf 'end %s\\n' "\$SANAD_TEST_PATH_ID" >> "${events.path}"
exit 0
''');
        final results = await Future.wait([
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: first,
            environment: {'SANAD_TEST_PATH_ID': idA},
          ),
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: second,
            environment: {'SANAD_TEST_PATH_ID': idB},
          ),
        ]);
        for (final result in results) {
          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
        }
        final lines = events.readAsLinesSync();
        expect(lines, hasLength(4), reason: '$lines');
        expect(lines.map((line) => line.split(' ').first), [
          'start',
          'end',
          'start',
          'end',
        ], reason: 'the second run must not start before the first ends');
        expect(lines[0].split(' ').last, lines[1].split(' ').last);
        expect(lines[2].split(' ').last, lines[3].split(' ').last);
      }

      await runPair(agentDir, agentDir, 'same-a', 'same-b');

      final alias = p.join(repo, 'agent-alias');
      await Link(alias).create(agentDir);
      await runPair(agentDir, alias, 'alias-target', 'alias-link');

      events.writeAsStringSync('');
      final readyDir = Directory(p.join(repo, 'path-ready'))
        ..createSync(recursive: true);
      final goFile = File(p.join(repo, 'path-go'));
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start %s\\n' "\$SANAD_TEST_PATH_ID" >> "${events.path}"
: > "${readyDir.path}/\$SANAD_TEST_PATH_ID"
while [ ! -f "${goFile.path}" ]; do sleep 0.05; done
printf 'end %s\\n' "\$SANAD_TEST_PATH_ID" >> "${events.path}"
exit 0
''');
      final disjoint = [
        fixture.runCli(
          ['test', 'test/a_test.dart'],
          callerDirectory: agentDir,
          environment: {'SANAD_TEST_PATH_ID': 'disjoint-agent'},
        ),
        fixture.runCli(
          ['test', 'test/a_test.dart'],
          callerDirectory: p.join(repo, 'shared', 'widgets'),
          environment: {'SANAD_TEST_PATH_ID': 'disjoint-shared'},
        ),
      ];
      await _waitForReadyFiles(readyDir, 2);
      await goFile.writeAsString('go\n');
      for (final result in await Future.wait(disjoint)) {
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      final lines = events.readAsLinesSync();
      expect(lines, hasLength(4), reason: '$lines');
      expect(lines.take(2).every((line) => line.startsWith('start ')), isTrue,
          reason: 'disjoint package roots must overlap: $lines');
      expect(lines.skip(2).every((line) => line.startsWith('end ')), isTrue);
    });

    test('a serialized run prints the package-lock wait', () async {
      final root = SharedTestRunnerRoot(fixture.stateRoot);
      final canonical = await sharedTestRunnerCanonicalPackagePath(agentDir);
      final lock = await TestQueueOsLock.tryAcquire(
        File(root.pathLockFile(canonical)),
      );
      expect(lock, isNotNull);
      final process = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
        },
      );
      final output = StringBuffer();
      final printed = Completer<void>();
      final stdoutLines = process.stdout.transform(utf8.decoder).listen((text) {
        output.write(text);
        if (!printed.isCompleted &&
            output.toString().contains('waiting for the package lock')) {
          printed.complete();
        }
      });
      final stderrLines = process.stderr.transform(utf8.decoder).listen((_) {});
      try {
        // Hold the lock until the CLI itself reports the wait.
        await printed.future.timeout(
          const Duration(seconds: 30),
          onTimeout: () {
            process.kill();
            fail('the CLI did not print the wait line:\n$output');
          },
        );
      } finally {
        await lock!.release();
      }
      final exitCode = await process.exitCode;
      await stdoutLines.cancel();
      await stderrLines.cancel();
      expect(exitCode, 0, reason: output.toString());
      expect(output.toString(), contains('waiting for the package lock'));
    });

    test('a queue reservation makes the runner wait until it is released', () async {
      const capacity = TestQueueSystemCapacity(
        cpuCores: 1,
        loadAverage: 0,
        freeMemoryBytes: 8 * runnerProbeGib,
        totalMemoryBytes: 16 * runnerProbeGib,
        memoryPressureLevel: 1,
      );
      final ledger = _fixtureLedger(fixture, capacity);
      final queueLease = (await ledger.admit(
        runId: 'queue-job-1',
        kind: 'agent',
        proposals: const [TestAdmissionProposal(kind: 'agent', ceiling: 1)],
      )).lease;
      expect(queueLease, isNotNull);
      addTearDown(() async {
        await queueLease!.release();
      });
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      final events = File(p.join(repo, 'mutual-queue-first.log'));
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
echo started >> "${events.path}"
exit 0
''');
      final run = fixture.runCli(
        ['test', 'test/a_test.dart'],
        callerDirectory: agentDir,
        environment: {
          'SANAD_DEV_TEST_RUNNER_CAPACITY': '1,0,8589934592,17179869184,0',
        },
      );
      await _waitForRunnerStatus(fixture.stateRoot, 'waiting');
      expect(await events.exists(), isFalse);
      expect(await queueLease!.release(), isTrue);
      final result = await run;
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(await events.exists(), isTrue);
    });

    test('a runner reservation makes the queue wait until the runner ends', () async {
      const capacity = TestQueueSystemCapacity(
        cpuCores: 1,
        loadAverage: 0,
        freeMemoryBytes: 8 * runnerProbeGib,
        totalMemoryBytes: 16 * runnerProbeGib,
        memoryPressureLevel: 1,
      );
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 3\nexit 0\n',
      );
      final run = fixture.runCli(
        ['test', 'test/a_test.dart'],
        callerDirectory: agentDir,
        environment: {
          'SANAD_DEV_TEST_RUNNER_CAPACITY': '1,0,8589934592,17179869184,0',
        },
      );
      await _waitForLedgerRunIds(
        fixture,
        (ids) => ids.any((id) => id.startsWith('shared-test-runner-')),
      );
      final ledger = _fixtureLedger(fixture, capacity);
      final blocked = await ledger.admit(
        runId: 'queue-job-wait',
        kind: 'agent',
        proposals: const [TestAdmissionProposal(kind: 'agent', ceiling: 1)],
      );
      expect(blocked.lease, isNull);
      expect(blocked.waitReason, isNotNull);
      final result = await run;
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final admitted = await ledger.admit(
        runId: 'queue-job-wait',
        kind: 'agent',
        proposals: const [TestAdmissionProposal(kind: 'agent', ceiling: 1)],
      );
      expect(admitted.lease, isNotNull);
      await admitted.lease!.release();
    });

    test('a malformed capacity override is refused before a test starts', () async {
      final result = await cli(
        ['test/a_test.dart'],
        environment: {'SANAD_DEV_TEST_RUNNER_CAPACITY': 'not-a-capacity'},
      );
      expect(result.exitCode, sharedTestRunnerStateErrorExit);
      expect(result.stderr, contains('SANAD_DEV_TEST_RUNNER_CAPACITY'));
      expect(await fixture.calls(), isEmpty);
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
      await runRunnerProbeGit(repo, ['worktree', 'add', '-b', 'feat/x', linked.path]);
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
      final ready = File(p.join(repo, 'kill-detached-ready.txt'));
      // macOS `ps -E` hides the environment of Apple system binaries, so a
      // detached `/usr/bin/perl` alone is invisible to the holder's probe.
      // Perl only performs `setsid`, execs a visible Dart descendant, and the
      // direct child waits until that descendant published its readiness.
      final sleeper = File(p.join(repo, 'kill_detached_sleeper.dart'));
      await sleeper.writeAsString('''
import 'dart:io';
void main(List<String> args) {
  File(args[0]).writeAsStringSync('\$pid\\n');
  sleep(const Duration(seconds: 6));
}
''');
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start \$\$\\n' >> "${events.path}"
perl -MPOSIX=setsid -e 'setsid(); open(STDIN, "</dev/null"); open(STDOUT, ">/dev/null"); open(STDERR, ">/dev/null"); exec @ARGV' "${fixture.dartExecutable}" "${sleeper.path}" "${ready.path}" &
i=0
while [ ! -s "${ready.path}" ] && [ \$i -lt 500 ]; do sleep 0.02; i=\$((i+1)); done
printf 'end \$\$\\n' >> "${events.path}"
exit 0
''');
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      const oneRunCapacity = '1,0,8589934592,17179869184,0';
      final first = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
          'SANAD_DEV_TEST_RUNNER_CAPACITY': oneRunCapacity,
        },
      );
      await waitForRunnerProbeEventCount(events, 'start', 1);
      await waitForRunnerProbeEventCount(events, 'end', 1);
      final detachedPid = int.parse((await ready.readAsString()).trim());
      final detachedAlive = await Process.run('ps', ['-p', '$detachedPid']);
      expect(
        detachedAlive.exitCode,
        0,
        reason: 'the detached descendant must outlive the direct child',
      );
      final heldRunIds = await _ledgerRunIds(fixture);
      expect(
        heldRunIds.where((id) => id.startsWith('shared-test-runner-')),
        isNotEmpty,
        reason: 'the holder must own a ledger reservation while it runs',
      );
      first.kill(ProcessSignal.sigkill);
      await first.exitCode;

      // The direct child already ended, but its detached session descendant
      // still runs: the slot and the ledger reservation stay held until a
      // successful probe sees the tree gone.
      expect(await _slotReleased(fixture.stateRoot), isFalse);
      expect(
        await _ledgerRunIds(fixture),
        containsAll(
          heldRunIds.where((id) => id.startsWith('shared-test-runner-')),
        ),
        reason: 'CLI death must not release the holder reservation',
      );
      final linked = Directory(p.join(fixture.root.path, 'linked-kill'));
      await runRunnerProbeGit(repo, ['worktree', 'add', '-b', 'feat/kill', linked.path]);
      final second = await cli([
        'test',
        'b_test.dart',
      ], caller: p.join(linked.path, 'agent'), environment: {
        'SANAD_DEV_TEST_RUNNER_CAPACITY': oneRunCapacity,
      });
      expect(second.exitCode, 0, reason: '${second.stdout}\n${second.stderr}');
      expect(await _slotReleased(fixture.stateRoot), isTrue);
      expect(await _ledgerRunIds(fixture), isEmpty);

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
      // Only the bounded trial fields are recorded, never argv or environment.
      expect(firstRecord.keys, isNot(contains('command')));
      expect(firstRecord.keys, containsAll(['worktree', 'branch', 'tests']));
      expect(
        Directory(firstRecord['worktree'] as String).resolveSymbolicLinksSync(),
        Directory(repo).resolveSymbolicLinksSync(),
      );
      expect(firstRecord['tests'], 'test/a_test.dart');
    });

    test('a run record names worktree, branch and relative test arguments',
        () async {
      final absolute = p.join(agentDir, 'test', 'a_test.dart');
      final result = await cli(
        ['--', absolute],
        environment: {'SANAD_TEST_SECRET': 'must-not-be-recorded'},
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final rows = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      final record = jsonDecode(rows.single) as Map<String, dynamic>;
      expect(
        Directory(record['worktree'] as String).resolveSymbolicLinksSync(),
        Directory(repo).resolveSymbolicLinksSync(),
      );
      final branch = (await Process.run('git', [
        '-C',
        repo,
        'rev-parse',
        '--abbrev-ref',
        'HEAD',
      ])).stdout.toString().trim();
      expect(record['branch'], branch);
      expect(record['tests'], 'test/a_test.dart');
      expect(record['tests'].toString().length, lessThanOrEqualTo(200));
      expect(rows.single, isNot(contains('must-not-be-recorded')));
    });

    test('an idle test is ended with its group and names test and reason',
        () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 30\nexit 0\n',
      );
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final clock = Stopwatch()..start();
      final result = await cli(
        ['test/a_test.dart'],
        environment: {
          sharedTestRunnerIdleTimeoutVariable: '1500',
          sharedTestRunnerIdlePollVariable: '200',
        },
      );
      clock.stop();
      expect(result.exitCode, isNot(0));
      expect(clock.elapsed, lessThan(const Duration(seconds: 15)));
      final out = result.stdout as String;
      expect(out, contains('test idle stop'));
      expect(out, contains('test/a_test.dart'));
      expect(out, contains('no output and used no CPU'));
      expect(await _slotReleased(fixture.stateRoot), isTrue);
      expect(await _ledgerRunIds(fixture), isEmpty);
    });

    test('an idle group member that ignores SIGTERM is still ended', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\ntrap \'\' TERM\nsleep 30\nexit 0\n',
      );
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final clock = Stopwatch()..start();
      final result = await cli(
        ['test/a_test.dart'],
        environment: {
          sharedTestRunnerIdleTimeoutVariable: '1500',
          sharedTestRunnerIdlePollVariable: '200',
        },
      ).timeout(const Duration(seconds: 25));
      clock.stop();
      expect(result.exitCode, isNot(0));
      expect(clock.elapsed, lessThan(const Duration(seconds: 20)));
      expect(result.stdout, contains('test idle stop'));
      expect(await _slotReleased(fixture.stateRoot), isTrue);
      expect(await _ledgerRunIds(fixture), isEmpty);
    });

    test('a computing test outlives the idle timeout', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\n'
        'perl -e \'my \$t = time() + 3; my \$x = 0; \$x++ while time() < \$t; exit 0\'\n',
      );
      final result = await cli(
        ['test/a_test.dart'],
        environment: {
          sharedTestRunnerIdleTimeoutVariable: '1500',
          sharedTestRunnerIdlePollVariable: '200',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, isNot(contains('test idle stop')));
    });

    test('concurrent completions keep every trial record', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 1\nexit 0\n',
      );
      await prepareSharedTestRunnerRoot(
        SharedTestRunnerRoot(fixture.stateRoot),
      );
      final callers = [
        agentDir,
        p.join(repo, 'client'),
        p.join(repo, 'scripts', 'sanad_dev'),
        p.join(repo, 'scripts', 'workflow_guards'),
        p.join(repo, 'release', 'contract'),
        p.join(repo, 'shared', 'widgets'),
      ];
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < callers.length; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: callers[i],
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

/// The same ledger the CLI resolves from the fixture HOME, read in-process.
TestAdmissionLedger _fixtureLedger(
  SharedTestRunnerFixture fixture,
  TestQueueSystemCapacity capacity,
) => TestAdmissionLedger(
  root: TestAdmissionLedgerRoot(
    p.join(fixture.home.path, '.sanad', 'dev', 'test-admission'),
  ),
  readCapacity: () => capacity,
  retry: const TestAdmissionRetry(attempts: 1),
);

Future<List<String>> _ledgerRunIds(SharedTestRunnerFixture fixture) async {
  try {
    final document = await _fixtureLedger(
      fixture,
      const TestQueueSystemCapacity(
        cpuCores: 8,
        loadAverage: 0,
        freeMemoryBytes: 8 * runnerProbeGib,
        totalMemoryBytes: 16 * runnerProbeGib,
        memoryPressureLevel: 1,
      ),
    ).snapshot();
    return [for (final entry in document.reservations) entry.runId];
  } on Object {
    return const [];
  }
}

Future<List<String>> _waitForLedgerRunIds(
  SharedTestRunnerFixture fixture,
  bool Function(List<String> ids) matches,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  var last = const <String>[];
  while (DateTime.now().isBefore(deadline)) {
    last = await _ledgerRunIds(fixture);
    if (matches(last)) return last;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('ledger never matched; last reservations: $last');
}

Future<Map<String, dynamic>> _waitForRunnerStatus(
  String stateRoot,
  String state,
) async {
  final active = Directory(p.join(stateRoot, 'active'));
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    try {
      if (await active.exists()) {
        for (final entity in active.listSync()) {
          if (entity is! File || !entity.path.endsWith('.status.json')) {
            continue;
          }
          try {
            final decoded = jsonDecode(entity.readAsStringSync());
            if (decoded is Map<String, dynamic> && decoded['state'] == state) {
              return decoded;
            }
          } on Object {
            // The status file may be between two atomic writes.
          }
        }
      }
    } on FileSystemException {
      // Another run may be pruning the active directory.
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('runner never reported status $state');
}

Future<void> _waitForReadyFiles(Directory directory, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (directory.listSync().whereType<File>().length >= count) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('timed out waiting for $count ready files');
}

Future<bool> _slotReleased(String stateRoot) async {
  final slot = File(p.join(stateRoot, 'slots', '0.lock'));
  return !(await slot.exists()) || !(await isTestQueueOsLockHeld(slot));
}

/// True when [pid] currently has [path] open (via `lsof` on POSIX hosts).
