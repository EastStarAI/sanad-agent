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
    late String clientDir;

    setUp(() async {
      await fixture.setUp();
      repo = fixture.workspace.path;
      agentDir = p.join(repo, 'agent');
      clientDir = p.join(repo, 'client');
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
      // The off switch bypasses admission and slots, never path safety.
      final paths = Directory(p.join(fixture.stateRoot, 'paths'));
      expect(
        await paths.exists() && (await paths.list().toList()).isNotEmpty,
        isTrue,
      );
      expect(
        File(
          p.join(
            fixture.home.path,
            '.sanad',
            'dev',
            'test-admission',
            'ledger.json',
          ),
        ).existsSync(),
        isFalse,
        reason: 'queue off must not touch the admission ledger',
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

    test('one Client file is charged one worker and forwards its argv',
        () async {
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 2});
      final testFile = File(p.join(clientDir, 'test', 'a_test.dart'))
        ..createSync(recursive: true);
      await testFile.writeAsString('');
      final saved = File(p.join(repo, 'saved-ledger.json'));
      final ledgerPath = p.join(
        fixture.home.path,
        '.sanad',
        'dev',
        'test-admission',
        'ledger.json',
      );
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
cp "$ledgerPath" "${saved.path}"
echo test-output
exit 0
''');
      Future<Map<String, Object?>> reserve(List<String> files) async {
        if (await saved.exists()) await saved.delete();
        final result = await cli(['--', ...files], caller: clientDir);
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
        final document =
            jsonDecode(await saved.readAsString()) as Map<String, Object?>;
        return ((document['reservations'] as List).single as Map)
            .cast<String, Object?>();
      }

      final one = await reserve(['test/a_test.dart']);
      expect(one['cores'], 2);
      expect(one['memory_bytes'], 2 * runnerProbeGib);
      final call = (await fixture.calls()).single;
      expect(call, contains('test/a_test.dart'));
      expect(call, isNot(contains('concurrency')));

      final suite = await reserve(['test/a_test.dart', 'test/b_test.dart']);
      expect(suite['cores'], 4);
      expect(suite['memory_bytes'], 4 * runnerProbeGib);

      await File(p.join(clientDir, '--fake_test.dart')).writeAsString('');
      final flag = await reserve(['--fake_test.dart']);
      expect(flag['cores'], 4);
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
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});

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
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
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
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 2});
      // Disjoint package roots: admission, not path serialization, is what
      // this test observes.
      final callers = [
        agentDir,
        p.join(repo, 'shared', 'widgets'),
        p.join(repo, 'scripts', 'sanad_dev'),
      ];
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < 3; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: callers[i],
            environment: {'SANAD_TEST_BARRIER_ID': 'w$i'},
          ),
        );
      }
      await waitForRunnerProbeEventCount(events, 'start', 2);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(await runnerProbeEventLines(events, 'start'), hasLength(2));
      final startedPids = await _eventPids(events, 'start');
      for (final pid in startedPids.take(1)) {
        await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
      }
      await waitForRunnerProbeEventCount(events, 'start', 3);
      for (final pid in await _eventPids(events, 'start')) {
        await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
      }
      final results = await Future.wait(runs);
      for (final result in results) {
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      expect(results.map((result) => result.stdout),
          anyElement(contains('waiting for a slot')));
      final starts = await runnerProbeEventLines(events, 'start');
      final ends = await runnerProbeEventLines(events, 'end');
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

    test('limit 3 with a budget for one admits one workload and keeps peers '
        'waiting', () async {
      final events = File(p.join(repo, 'budget-one-events.log'));
      final releaseDir = Directory(p.join(repo, 'budget-one-release'))
        ..createSync(recursive: true);
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
while [ ! -f "${releaseDir.path}/\$\$" ]; do sleep 0.05; done
printf 'end %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
exit 0
''');
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 3});
      final callers = [
        agentDir,
        p.join(repo, 'shared', 'widgets'),
        p.join(repo, 'scripts', 'sanad_dev'),
      ];
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < callers.length; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: callers[i],
            environment: {
              'SANAD_TEST_BARRIER_ID': 'b$i',
              'SANAD_DEV_TEST_RUNNER_CAPACITY': '1,0,8589934592,17179869184,0',
            },
          ),
        );
      }
      await waitForRunnerProbeEventCount(events, 'start', 1);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(
        await runnerProbeEventLines(events, 'start'),
        hasLength(1),
        reason: 'one core admits exactly one workload even with limit 3',
      );
      for (var admitted = 1; admitted < callers.length; admitted++) {
        for (final pid in await _eventPids(events, 'start')) {
          await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
        }
        await waitForRunnerProbeEventCount(events, 'start', admitted + 1);
      }
      for (final pid in await _eventPids(events, 'start')) {
        await File(p.join(releaseDir.path, '$pid')).writeAsString('go\n');
      }
      for (final run in runs) {
        final result = await run;
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      expect(await runnerProbeEventLines(events, 'end'), hasLength(callers.length));
      final recordLines = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      expect(recordLines, hasLength(callers.length));
    });

    test('a budget for four with limit 2 admits two workloads', () async {
      final events = File(p.join(repo, 'budget-four-events.log'));
      final releaseDir = Directory(p.join(repo, 'budget-four-release'))
        ..createSync(recursive: true);
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf 'start %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
while [ ! -f "${releaseDir.path}/\$\$" ]; do sleep 0.05; done
printf 'end %s %s\\n' "\$SANAD_TEST_BARRIER_ID" "\$\$" >> "${events.path}"
exit 0
''');
      await writeRunnerProbeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 2});
      final callers = [
        agentDir,
        p.join(repo, 'shared', 'widgets'),
        p.join(repo, 'scripts', 'sanad_dev'),
      ];
      final runs = <Future<ProcessResult>>[];
      for (var i = 0; i < callers.length; i++) {
        runs.add(
          fixture.runCli(
            ['test', 'test/a_test.dart'],
            callerDirectory: callers[i],
            environment: {
              'SANAD_TEST_BARRIER_ID': 'f$i',
              'SANAD_DEV_TEST_RUNNER_CAPACITY': '4,0,8589934592,17179869184,0',
            },
          ),
        );
      }
      await waitForRunnerProbeEventCount(events, 'start', 2);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(
        await runnerProbeEventLines(events, 'start'),
        hasLength(2),
        reason: 'the stored limit, not the four-run budget, caps this run',
      );
      final firstPid = (await _eventPids(events, 'start')).first;
      await File(p.join(releaseDir.path, firstPid)).writeAsString('go\n');
      await waitForRunnerProbeEventCount(events, 'start', 3);
      for (final pid in await _eventPids(events, 'start')) {
        await File(p.join(releaseDir.path, pid)).writeAsString('go\n');
      }
      for (final run in runs) {
        final result = await run;
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      expect(await runnerProbeEventLines(events, 'end'), hasLength(callers.length));
    });

    test('a waiting run spawns a bounded number of helper processes', () async {
      // Count every chmod/kill helper the waiting command and its holder
      // spawn; both inherit this PATH.
      final counter = File(p.join(repo, 'helper-spawns.log'));
      await counter.writeAsString('');
      String firstExisting(List<String> paths) =>
          paths.firstWhere((path) => File(path).existsSync());
      final helpers = {
        'chmod': firstExisting(['/bin/chmod', '/usr/bin/chmod']),
        'kill': firstExisting(['/bin/kill', '/usr/bin/kill']),
      };
      for (final helper in helpers.entries) {
        final wrapper = File(p.join(fixture.fakeBin.path, helper.key));
        await wrapper.writeAsString('''
#!/bin/sh
printf 'x' >> '${counter.path}'
exec '${helper.value}' "\$@"
''');
        await Process.run('chmod', ['+x', wrapper.path]);
      }
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      // Hold the only slot so the run waits for one.
      final slot = await TestQueueOsLock.tryAcquire(
        File(p.join(fixture.stateRoot, 'slots', '0.lock')),
      );
      expect(slot, isNotNull);
      final process = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
        },
      );
      final drained = [
        process.stdout.drain<void>(),
        process.stderr.drain<void>(),
      ];
      try {
        await _waitForRunnerStatus(fixture.stateRoot, 'waiting');
        final holderPid = await _holderPidFor(fixture.stateRoot);
        expect(holderPid, isNotNull, reason: 'the holder must be running');
        expect(sharedTestRunnerProcessAlive(holderPid!), isTrue);
        await counter.writeAsString('');
        final clock = Stopwatch()..start();
        await Future<void>.delayed(const Duration(seconds: 3));
        clock.stop();
        // Both ends of the window must be the same live, waiting run.
        await _waitForRunnerStatus(fixture.stateRoot, 'waiting');
        expect(sharedTestRunnerProcessAlive(holderPid), isTrue);
        final spawned = (await counter.readAsString()).length;
        final perMinute = spawned * 60000 ~/ clock.elapsedMilliseconds;
        expect(
          perMinute,
          lessThanOrEqualTo(240),
          reason:
              'a waiting run spawned $spawned helpers in '
              '${clock.elapsedMilliseconds}ms',
        );
      } finally {
        await slot!.release();
        process.kill();
        await Future.wait(drained);
        await process.exitCode.timeout(const Duration(seconds: 10));
      }
      expect(
        await _waitForRunnerIdle(fixture.stateRoot),
        isTrue,
        reason: 'the bounded wait left a holder request behind',
      );
    }, skip: Platform.isWindows);

    test(
      'gives unset SANAD_HOME an unprepared TMPDIR path, cleans it, and preserves caller override',
      () async {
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

        final isolated = await cli(
          ['test/a_test.dart'],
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
        final explicit = await cli(
          ['test/a_test.dart'],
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
  });
}

/// Pid of the holder serving [stateRoot], or null when it is not running.
Future<int?> _holderPidFor(String stateRoot) async {
  final listing = await Process.run('ps', ['-axo', 'pid=,command=']);
  if (listing.exitCode != 0) return null;
  for (final line in listing.stdout.toString().split('\n')) {
    if (!line.contains('__test-runner-holder') || !line.contains(stateRoot)) {
      continue;
    }
    return int.tryParse(line.trim().split(RegExp(r'\s+')).first);
  }
  return null;
}

/// Waits until no holder request remains under [stateRoot].
Future<bool> _waitForRunnerIdle(String stateRoot) async {
  final active = Directory(p.join(stateRoot, 'active'));
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(deadline)) {
    if (!await active.exists() ||
        active.listSync().whereType<File>().every(
          (file) => !file.path.endsWith('.request.json'),
        )) {
      return true;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return false;
}

/// Waits for any status document in [state] under [stateRoot].
Future<Map<String, dynamic>> _waitForRunnerStatus(
  String stateRoot,
  String state,
) async {
  final active = Directory(p.join(stateRoot, 'active'));
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (await active.exists()) {
      for (final entity in active.listSync()) {
        if (entity is! File || !entity.path.endsWith('.status.json')) continue;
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
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('timed out waiting for runner status $state');
}

Future<ProcessResult> _startSlowRun(
  SharedTestRunnerFixture fixture,
  String agentDir,
) => fixture.runCli(
  ['test', 'test/a_test.dart'],
  callerDirectory: agentDir,
);

Future<void> _waitForSlotHeld(String stateRoot) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(deadline)) {
    final slot = File(p.join(stateRoot, 'slots', '0.lock'));
    if (await slot.exists() && await isTestQueueOsLockHeld(slot)) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('slot never became held');
}

Future<bool> _processHasOpenFile(int pid, String path) async {
  final result = await Process.run('lsof', ['-a', '-p', '$pid', '-Fn']);
  if (result.exitCode != 0) return false;
  for (final line in result.stdout.toString().split('\n')) {
    if (line == 'n$path') return true;
  }
  return false;
}

Future<List<String>> _eventPids(File events, String kind) async {
  final lines = await runnerProbeEventLines(events, kind);
  return lines.map((line) => line.split(' ').last).toList();
}
