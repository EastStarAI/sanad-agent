import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

import '../support/test_runner_fixture.dart';
import '../support/test_runner_probe_observations.dart';

void main() {
  group('shared test runner queue slot ownership', () {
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

    test('a cancelled caller drops its pending ticket at once', () async {
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final ledgerPath = p.join(
        fixture.home.path,
        '.sanad',
        'dev',
        'test-admission',
        'ledger.json',
      );
      final process = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
          // Far below the memory reserve: the request only waits for admission.
          'SANAD_DEV_TEST_RUNNER_CAPACITY': '8,0,1073741824,17179869184,0',
        },
      );
      final drained = [
        process.stdout.drain<void>(),
        process.stderr.drain<void>(),
      ];
      int? holderPid;
      try {
        await waitForRunnerStatus(fixture.stateRoot, 'waiting');
        holderPid = await holderPidFor(fixture.stateRoot);
        expect(holderPid, isNotNull, reason: 'the holder must be running');
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        Map<String, dynamic>? pending;
        while (DateTime.now().isBefore(deadline)) {
          final decoded = jsonDecode(await File(ledgerPath).readAsString());
          final entries = ((decoded as Map)['pending'] as List)
              .whereType<Map>()
              .where((entry) => entry['run_id'] != null)
              .toList();
          if (entries.isNotEmpty) {
            pending = entries.first.cast<String, dynamic>();
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(pending, isNotNull, reason: 'the waiting request must register');
        expect(pending!['pid'], holderPid);
        expect(pending['pid_identity'], isNotNull);

        Process.killPid(holderPid!, ProcessSignal.sigterm);
        final after = DateTime.now().add(const Duration(seconds: 10));
        var empty = false;
        while (DateTime.now().isBefore(after)) {
          final decoded = jsonDecode(await File(ledgerPath).readAsString());
          final pendingAfter = ((decoded as Map)['pending'] as List);
          if (pendingAfter.isEmpty) {
            empty = true;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          empty,
          isTrue,
          reason: 'a signal-ended caller must drop its pending ticket at once',
        );
      } finally {
        if (holderPid != null) {
          Process.killPid(holderPid, ProcessSignal.sigkill);
        }
        await killRunnerHoldersFor(fixture.stateRoot);
        process.kill();
        await Future.wait(drained);
        await process.exitCode.timeout(const Duration(seconds: 10));
      }
      expect(await holderPidFor(fixture.stateRoot), isNull);
    }, skip: Platform.isWindows);

    test('a holder killed with SIGKILL frees its slot and reservation',
        () async {
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final groupFile = File(p.join(repo, 'slow-group.txt'));
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
printf '%s %s\\n' "\$\$" "\$(ps -o pgid= -p \$\$ | tr -d ' ')" > "${groupFile.path}"
case "\$*" in
  *slow*) sleep 30 ;;
  *) exit 0 ;;
esac
''');
      final ledgerPath = p.join(
        fixture.home.path,
        '.sanad',
        'dev',
        'test-admission',
        'ledger.json',
      );
      final slot = File(p.join(fixture.stateRoot, 'slots', '0.lock'));
      final first = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/slow_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
        },
      );
      final firstOut = first.stdout.drain<void>();
      final firstErr = first.stderr.drain<void>();
      int? holderPid;
      int? workloadGroup;
      try {
        await waitForRunnerStatus(fixture.stateRoot, 'running');
        holderPid = await holderPidFor(fixture.stateRoot);
        expect(holderPid, isNotNull, reason: 'the holder must be running');
        expect(await isTestQueueOsLockHeld(slot), isTrue);
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        var reserved = false;
        while (DateTime.now().isBefore(deadline)) {
          if (await File(ledgerPath).exists()) {
            final decoded = jsonDecode(await File(ledgerPath).readAsString());
            final reservations = (decoded as Map)['reservations'] as List;
            if (reservations.any(
              (entry) => '${(entry as Map)['run_id']}'.startsWith(
                'shared-test-runner-',
              ),
            )) {
              reserved = true;
              break;
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          reserved,
          isTrue,
          reason: 'the running holder must own a reservation',
        );
        final workloadDeadline = DateTime.now().add(const Duration(seconds: 20));
        while (DateTime.now().isBefore(workloadDeadline) &&
            !await groupFile.exists()) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(await groupFile.exists(), isTrue);
        final groupParts = (await groupFile.readAsString()).trim().split(' ');
        workloadGroup = int.parse(groupParts.last);

        // Kill only the holder: the kernel releases the slot lock and the
        // dead owner's reservation is reclaimed by the next request.
        Process.killPid(holderPid!, ProcessSignal.sigkill);
        final released = DateTime.now().add(const Duration(seconds: 3));
        var slotFree = false;
        while (DateTime.now().isBefore(released)) {
          if (!await isTestQueueOsLockHeld(slot)) {
            slotFree = true;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(slotFree, isTrue, reason: 'the dead holder must free its slot');
        final second = await cli(['test/a_test.dart']);
        expect(second.exitCode, 0, reason: '${second.stdout}\n${second.stderr}');
        final decoded = jsonDecode(await File(ledgerPath).readAsString());
        final ids = [
          for (final entry in (decoded as Map)['reservations'] as List)
            '${(entry as Map)['run_id']}',
        ];
        expect(
          ids,
          isEmpty,
          reason: 'the dead holder reservation must be reclaimed',
        );
      } finally {
        if (holderPid != null) {
          Process.killPid(holderPid, ProcessSignal.sigkill);
        }
        if (workloadGroup != null) {
          Process.runSync('kill', ['-KILL', '-$workloadGroup']);
        }
        await killRunnerHoldersFor(fixture.stateRoot);
        first.kill();
        await Future.wait([firstOut, firstErr]);
        await first.exitCode.timeout(const Duration(seconds: 10));
      }
    }, skip: Platform.isWindows);

    test('a request waiting for admission holds no slot', () async {
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final slot = File(p.join(fixture.stateRoot, 'slots', '0.lock'));
      final waiting = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {
          ...fixture.environment(),
          'SANAD_DEV_CALLER_DIR': agentDir,
          'SANAD_DEV_TEST_RUNNER_CAPACITY': '8,0,1073741824,17179869184,0',
        },
      );
      final waitingDrained = [
        waiting.stdout.drain<void>(),
        waiting.stderr.drain<void>(),
      ];
      try {
        await waitForRunnerStatus(fixture.stateRoot, 'waiting');
        expect(
          await slot.exists() && await isTestQueueOsLockHeld(slot),
          isFalse,
          reason: 'a request only waiting for memory must hold no slot',
        );
        final small = await cli(['test/a_test.dart']);
        expect(
          small.exitCode,
          0,
          reason: '${small.stdout}\n${small.stderr}',
        );
        expect(sharedTestRunnerProcessAlive(waiting.pid), isTrue);
      } finally {
        await killRunnerHoldersFor(fixture.stateRoot);
        waiting.kill();
        await Future.wait(waitingDrained);
        await waiting.exitCode.timeout(const Duration(seconds: 10));
      }
      expect(await holderPidFor(fixture.stateRoot), isNull);
    }, skip: Platform.isWindows);

    test('a finished child frees its slot and reservation within two seconds',
        () async {
      await writeRunnerProbeSettings(fixture.stateRoot, {
        'queue': 'on',
        'limit': 1,
      });
      final events = File(p.join(repo, 'release-events.log'));
      await fixture.fakeTestScript.writeAsString('''
#!/bin/sh
sleep 1
printf 'ended\\n' >> "${events.path}"
exit 0
''');
      final ledgerPath = p.join(
        fixture.home.path,
        '.sanad',
        'dev',
        'test-admission',
        'ledger.json',
      );
      final result = await fixture.runCli(
        ['test', 'test/a_test.dart'],
        callerDirectory: agentDir,
      );
      expect(result.exitCode, 0);
      expect(events.existsSync(), isTrue);
      final slot = File(p.join(fixture.stateRoot, 'slots', '0.lock'));
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      var free = false;
      while (DateTime.now().isBefore(deadline)) {
        final slotFree =
            !await slot.exists() || !await isTestQueueOsLockHeld(slot);
        var noReservations = true;
        if (await File(ledgerPath).exists()) {
          final decoded = jsonDecode(await File(ledgerPath).readAsString());
          noReservations = ((decoded as Map)['reservations'] as List).isEmpty;
        }
        if (slotFree && noReservations) {
          free = true;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        free,
        isTrue,
        reason: 'slot and reservation must be free within 2 s of child end',
      );
    }, skip: Platform.isWindows);
  });
}
