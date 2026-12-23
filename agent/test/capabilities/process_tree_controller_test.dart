import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:test/test.dart';

void main() {
  group('ProcessTreeController', () {
    test('terminates a simple child process', () async {
      final process = await Process.start('sh', ['-c', 'sleep 30']);
      final tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: false,
      );

      final report = await tree.terminate(
        gracePeriod: const Duration(milliseconds: 100),
      );

      expect(
        report.outcome,
        anyOf(
          ToolProcessCleanupOutcome.exited,
          ToolProcessCleanupOutcome.escalated,
        ),
      );
      expect(process.pid, greaterThan(0));
    }, skip: Platform.isWindows);

    test('releases natural completion without forced kill', () async {
      final process = await Process.start('sh', ['-c', 'echo done']);
      final tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: false,
      );
      await process.exitCode;
      tree.release();

      final report = await tree.terminate();
      expect(report.outcome, ToolProcessCleanupOutcome.exited);
      expect(report.diagnostics, 'already_released');
    }, skip: Platform.isWindows);

    test('Linux process group kills background grandchild', () async {
      final workspace = await Directory.systemTemp.createTemp('tree-test');
      final childPidFile = File('${workspace.path}/child.pid');

      final process = await Process.start('setsid', [
        'sh',
        '-c',
        'sleep 30 & child=\$!; echo "\$child" > ${childPidFile.path}; wait',
      ]);
      final tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: true,
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tree.terminate(gracePeriod: const Duration(milliseconds: 500));

      expect(childPidFile.existsSync(), isTrue);
      final childPid = childPidFile.readAsStringSync().trim();
      var childAlive = true;
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (DateTime.now().isBefore(deadline)) {
        final probe = await Process.run('kill', ['-0', childPid]);
        if (probe.exitCode != 0) {
          childAlive = false;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      expect(childAlive, isFalse);
      await workspace.delete(recursive: true);
    }, skip: !Platform.isLinux);

    test('fingerprint mismatch refuses to signal a live process', () async {
      final process = await Process.start('sh', ['-c', 'sleep 30']);
      var reads = 0;
      final tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: false,
        identityReader: (_) => reads++ == 0 ? 'spawn-identity' : 'reused',
      );

      final report = await tree.terminate(
        gracePeriod: const Duration(milliseconds: 50),
      );

      expect(report.outcome, ToolProcessCleanupOutcome.ownershipLost);
      expect(report.diagnostics, 'fingerprint_mismatch');
      expect(
        await Process.run('kill', ['-0', '${process.pid}']),
        isA<ProcessResult>().having((result) => result.exitCode, 'exit', 0),
      );

      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }, skip: Platform.isWindows);

    test(
      're-checks identity before KILL and refuses to kill a reused PID',
      () async {
        final process = await Process.start('sh', [
          '-c',
          "trap '' TERM; echo ready; sleep 30",
        ]);
        await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        var reads = 0;
        final tree = ProcessTreeController.attach(
          process,
          usesProcessGroup: false,
          // attach -> spawn, pre-TERM -> spawn, pre-KILL -> reused.
          identityReader: (_) => ++reads <= 2 ? 'spawn-identity' : 'reused',
        );

        final report = await tree.terminate(
          gracePeriod: const Duration(milliseconds: 50),
        );

        expect(report.outcome, ToolProcessCleanupOutcome.ownershipLost);
        expect(report.diagnostics, contains('before_kill'));
        expect(
          (await Process.run('kill', ['-0', '${process.pid}'])).exitCode,
          0,
        );

        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      },
      skip: Platform.isWindows,
    );

    test('terminatePersisted re-checks identity before KILL', () async {
      final fp = ProcessFingerprint(
        pid: 4242,
        capturedAt: DateTime.utc(2026, 12, 23),
        startIdentity: 'spawn-id',
        containmentIdentity: 'pid:4242',
        processGroupId: null,
        usesProcessGroup: false,
      );
      final signals = <bool>[];
      var reads = 0;

      final report = await ProcessTreeController.terminatePersisted(
        fp,
        gracePeriod: const Duration(milliseconds: 10),
        containmentProbe: (_) async => ProcessProbeState.alive,
        identityProbe: (_) => (
          state: ProcessProbeState.alive,
          identity: ++reads == 1 ? 'spawn-id' : 'reused-id',
        ),
        signalSender: (_, {required bool force}) async {
          signals.add(force);
          return true;
        },
      );

      expect(signals, [false], reason: 'KILL must never be sent after mismatch');
      expect(report.outcome, ToolProcessCleanupOutcome.ownershipLost);
      expect(report.diagnostics, 'fingerprint_mismatch_before_kill');
    });

    test('terminatePersisted treats failed probes as unknown, not absent', () async {
      final fp = ProcessFingerprint(
        pid: 4242,
        capturedAt: DateTime.utc(2026, 12, 23),
        startIdentity: 'spawn-id',
        containmentIdentity: 'pgid:4242',
        processGroupId: 4242,
        usesProcessGroup: true,
      );
      var signals = 0;

      final report = await ProcessTreeController.terminatePersisted(
        fp,
        containmentProbe: (_) async => ProcessProbeState.unknown,
        signalSender: (_, {required bool force}) async {
          signals++;
          return true;
        },
      );

      expect(signals, 0);
      expect(report.outcome, ToolProcessCleanupOutcome.failed);
      expect(report.diagnostics, 'probe_unknown_after_restart');
    });

    test('terminatePersisted claims termination only after successful signal '
        'and confirmed absent exit', () async {
      final fp = ProcessFingerprint(
        pid: 4242,
        capturedAt: DateTime.utc(2026, 12, 23),
        startIdentity: 'spawn-id',
        containmentIdentity: 'pid:4242',
        processGroupId: null,
        usesProcessGroup: false,
      );
      var probes = 0;

      final failedSignal = await ProcessTreeController.terminatePersisted(
        fp,
        containmentProbe: (_) async =>
            probes++ == 0 ? ProcessProbeState.alive : ProcessProbeState.absent,
        identityProbe: (_) => (
          state: ProcessProbeState.alive,
          identity: 'spawn-id',
        ),
        signalSender: (_, {required bool force}) async => false,
      );
      expect(failedSignal.outcome, ToolProcessCleanupOutcome.failed);
      expect(failedSignal.diagnostics, 'term_signal_failed');

      var killed = false;
      final confirmed = await ProcessTreeController.terminatePersisted(
        fp,
        gracePeriod: const Duration(milliseconds: 10),
        containmentProbe: (_) async =>
            killed ? ProcessProbeState.absent : ProcessProbeState.alive,
        identityProbe: (_) => (
          state: ProcessProbeState.alive,
          identity: 'spawn-id',
        ),
        signalSender: (_, {required bool force}) async {
          if (force) killed = true;
          return true;
        },
      );
      expect(confirmed.outcome, ToolProcessCleanupOutcome.escalated);
      expect(confirmed.diagnostics, isNull);

      final failedKill = await ProcessTreeController.terminatePersisted(
        fp,
        gracePeriod: const Duration(milliseconds: 10),
        containmentProbe: (_) async =>
            killed ? ProcessProbeState.alive : ProcessProbeState.absent,
        identityProbe: (_) => (
          state: ProcessProbeState.alive,
          identity: 'spawn-id',
        ),
        signalSender: (_, {required bool force}) async {
          if (force) {
            killed = false;
            return false;
          }
          return true;
        },
      );
      expect(failedKill.outcome, ToolProcessCleanupOutcome.failed);
      expect(failedKill.diagnostics, 'kill_signal_failed');
    });

    test('persisted fingerprint reclaims an orphaned process group', () async {
      final process = await Process.start('setsid', ['sh', '-c', 'sleep 30']);
      final tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: true,
      );
      final restored = ProcessFingerprint.tryParse(tree.fingerprint.toJson());

      final report = await ProcessTreeController.terminatePersisted(
        restored!,
        gracePeriod: const Duration(milliseconds: 100),
      );

      expect(
        report.outcome,
        anyOf(
          ToolProcessCleanupOutcome.exited,
          ToolProcessCleanupOutcome.escalated,
        ),
      );
      await process.exitCode;
    }, skip: !Platform.isLinux);

    test(
      'natural wrapper exit still kills a TERM-resistant descendant',
      () async {
        final workspace = await Directory.systemTemp.createTemp('tree-natural');
        final childPidFile = File('${workspace.path}/child.pid');
        final process = await Process.start('setsid', [
          'sh',
          '-c',
          "trap '' TERM; sleep 30 & echo \"\$!\" > ${childPidFile.path}; exit 0",
        ]);
        final tree = ProcessTreeController.attach(
          process,
          usesProcessGroup: true,
        );
        await process.exitCode;

        final report = await tree.completeNaturally(
          gracePeriod: const Duration(milliseconds: 50),
        );

        expect(report.outcome, ToolProcessCleanupOutcome.escalated);
        final childPid = childPidFile.readAsStringSync().trim();
        expect(
          (await Process.run('kill', ['-0', childPid])).exitCode,
          isNot(0),
        );
        await workspace.delete(recursive: true);
      },
      skip: !Platform.isLinux,
    );
  });
}
