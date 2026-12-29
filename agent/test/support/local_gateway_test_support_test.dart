import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../e2e_test/support/local_gateway_test_support.dart';

Future<Process> _shell(String script) =>
    Process.start('/bin/sh', <String>['-c', script]);

void main() {
  test(
    'an unrelated failure is thrown once with its output even when another '
    'listener holds the port',
    () async {
      final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blocker.close);
      var reserved = 0;
      Object? caught;

      try {
        await startDaemonOnReservedLoopbackPort(
          spawn: (port) =>
              _shell('echo "unrelated startup exploded" >&2; exit 3'),
          waitForHealth: (port, process) async {
            final code = await process.exitCode;
            throw StateError('daemon exited ($code) before health');
          },
          reserve: () async {
            reserved += 1;
            return blocker.port;
          },
          maxAttempts: 3,
        );
      } catch (error) {
        caught = error;
      }

      expect(caught, isNotNull);
      expect(reserved, 1, reason: 'no retry without a reported bind failure');
      expect(caught.toString(), contains('unrelated startup exploded'));
      expect(caught.toString(), contains('daemon exited (3)'));
    },
    skip: Platform.isWindows ? 'uses /bin/sh' : false,
  );

  test(
    'a process that reports its own bind collision is retried on a fresh port',
    () async {
      final ports = <int>[
        await reserveFreeLoopbackPort(),
        await reserveFreeLoopbackPort(),
      ];
      final spawned = <Process>[];
      addTearDown(() async {
        for (final process in spawned) {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode.timeout(
            const Duration(seconds: 3),
            onTimeout: () => -1,
          );
        }
      });
      var spawns = 0;
      Process? firstProcess;

      final result = await startDaemonOnReservedLoopbackPort(
        spawn: (port) async {
          spawns += 1;
          final process = await _shell(
            spawns == 1
                ? 'echo "Failed to bind local gateway on http://127.0.0.1:$port. '
                      'OS Error: Address already in use, errno = 98" >&2; exit 1'
                : 'exec sleep 30',
          );
          spawned.add(process);
          firstProcess ??= process;
          return process;
        },
        waitForHealth: (port, process) async {
          if (identical(process, firstProcess)) {
            final code = await process.exitCode;
            throw StateError('daemon exited ($code) before health');
          }
        },
        reserve: () async {
          final next = ports[spawns];
          return next;
        },
        maxAttempts: 3,
      );

      expect(spawns, 2);
      expect(result.port, ports[1]);
      expect(result.port, isNot(ports[0]));
    },
    skip: Platform.isWindows ? 'uses /bin/sh' : false,
  );

  test(
    'a process error naming address in use is retried on a fresh port',
    () async {
      final ports = <int>[
        await reserveFreeLoopbackPort(),
        await reserveFreeLoopbackPort(),
      ];
      final spawned = <Process>[];
      addTearDown(() async {
        for (final process in spawned) {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode.timeout(
            const Duration(seconds: 3),
            onTimeout: () => -1,
          );
        }
      });
      var spawns = 0;
      var healthChecks = 0;

      final result = await startDaemonOnReservedLoopbackPort(
        spawn: (port) async {
          final process = await _shell('exec sleep 30');
          spawned.add(process);
          return process;
        },
        waitForHealth: (port, process) async {
          healthChecks += 1;
          if (healthChecks == 1) {
            throw StateError(
              'Failed to create server socket '
              '(OS Error: Address already in use, errno = 48)',
            );
          }
        },
        reserve: () async {
          final next = ports[spawns];
          spawns += 1;
          return next;
        },
        maxAttempts: 3,
      );

      expect(healthChecks, 2);
      expect(result.port, ports[1]);
      expect(result.port, isNot(ports[0]));
    },
    skip: Platform.isWindows ? 'uses /bin/sh' : false,
  );
}
