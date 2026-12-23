import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart' as sanad_dev;
import 'package:test/test.dart';

class _FakeChild implements sanad_dev.UiDriverChildProcess {
  _FakeChild({required this.completesImmediately, this.exitStatus = 0});

  final bool completesImmediately;
  final int exitStatus;
  final Completer<int> _exit = Completer<int>();
  int killCount = 0;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void kill() {
    killCount++;
    if (!_exit.isCompleted) _exit.complete(-9);
  }

  void complete(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

void main() {
  group('sanad-dev ui child wall clock', () {
    test('returns the child exit status when it finishes in time', () async {
      final child = _FakeChild(completesImmediately: true, exitStatus: 3);
      scheduleMicrotask(() => child.complete(3));

      expect(
        await sanad_dev.awaitUiDriverChild(
          child,
          wallTimeout: const Duration(seconds: 5),
        ),
        3,
      );
      expect(child.killCount, 0);
    });

    test('kills the child and reports the timeout status', () async {
      final child = _FakeChild(completesImmediately: false);

      final code = await sanad_dev.awaitUiDriverChild(
        child,
        wallTimeout: const Duration(milliseconds: 30),
      );

      expect(code, sanad_dev.uiDriverTimeoutExitCode);
      expect(child.killCount, 1);
    });
  });

  group('sanad-dev ui process tree termination', () {
    test('resolves descendants deepest first', () {
      final tree = sanad_dev.parseUiDriverProcessTree('''
    1     0
  100     1
  101   100
  102   101
  200     1
''');
      expect(sanad_dev.uiDriverDescendantPids(tree, 100), [102, 101]);
      expect(sanad_dev.uiDriverDescendantPids(tree, 200), isEmpty);
    });

    test(
      'kills a real grandchild so it cannot keep acting after a timeout',
      () async {
        // sh is the child (the `fvm` wrapper); sleep is its grandchild (the
        // `dart` process that would otherwise keep driving the UI).
        final process = await Process.start('sh', [
          '-c',
          'sleep 300 & echo \$!; wait',
        ]);
        final grandchildLine = await process.stdout
            .transform(const SystemEncoding().decoder)
            .firstWhere((line) => line.trim().isNotEmpty)
            .timeout(const Duration(seconds: 10));
        final grandchild = int.tryParse(grandchildLine.trim());
        expect(grandchild, isNotNull);

        sanad_dev.killUiDriverProcessTree(process.pid);

        final gone = await _waitUntil(() => !_isAlive(grandchild!));
        expect(gone, isTrue, reason: 'grandchild sleep survived the tree kill');
        expect(_isAlive(process.pid), isFalse);
      },
    );

    test('aborts a compile that exceeds its deadline', () async {
      final stopwatch = Stopwatch()..start();
      final result = await sanad_dev.compileUiDriverArtifact(
        packageConfig: '/repo/client/.dart_tool/package_config.json',
        toolScript: '/repo/scripts/flutter_driver_cli.dart',
        workingDirectory: Directory.systemTemp.path,
        outputPath: '/repo/.dart_tool/sanad-dev/out',
        timeout: const Duration(milliseconds: 300),
        isWindows: false,
        spawn: (executable, arguments) =>
            Process.start('sh', ['-c', 'sleep 300 & echo \$! ; wait']),
      );

      expect(result.compiled, isFalse);
      expect(result.timedOut, isTrue);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 20)));
    });
  });

  group('sanad-dev ui partial batch evidence', () {
    test('reports the steps that completed before a kill', () {
      final directory = Directory.systemTemp.createTempSync('sanad-ui-partial');
      try {
        final report = File('${directory.path}/batch.json')
          ..writeAsStringSync(
            jsonEncode({
              'steps_total': 3,
              'completed': 2,
              'results': [
                {'success': true, 'action': 'tap'},
                {'success': true, 'action': 'wait_for'},
              ],
            }),
          );
        final partial = sanad_dev.uiDriverPartialBatchReport(report.path);
        expect(partial, isNotNull);
        final payload = jsonDecode(partial!) as Map<String, dynamic>;
        expect(payload['timed_out'], isTrue);
        expect(payload['partial'], isTrue);
        expect(payload['steps_total'], 3);
        expect(payload['total'], 2);
        expect(payload['passed'], 2);
        expect(payload['results'], hasLength(2));

        expect(
          sanad_dev.uiDriverPartialBatchReport(
            '${directory.path}/missing.json',
          ),
          isNull,
        );
        report.writeAsStringSync(
          jsonEncode({'steps_total': 1, 'completed': 0, 'results': []}),
        );
        expect(sanad_dev.uiDriverPartialBatchReport(report.path), isNull);
      } finally {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      }
    });
  });

  group('sanad-dev ui owner window activation', () {
    const clientDir = '/repo/.agent/worktrees/test-home/client';
    const otherClientDir = '/repo/.agent/worktrees/test-home-2/client';
    const primaryClientDir = '/repo/client';
    const appExecutable =
        '$clientDir/build/macos/Build/Products/Debug/Sanad.app/Contents/MacOS/Sanad';
    const psOutput =
        '''
15575 15561 /fvm/dart-sdk/bin/dartvm
18991 15575 $appExecutable
19080 15575 /fvm/dart-sdk/bin/dart
35582 24376 $otherClientDir/build/macos/Build/Products/Debug/Sanad.app/Contents/MacOS/Sanad
10037  8318 $primaryClientDir/build/macos/Build/Products/Debug/Sanad.app/Contents/MacOS/Sanad
''';

    test('finds only the app pid owned by the selected Client', () {
      expect(
        sanad_dev.uiDriverApplicationProcessId(
          psOutput: psOutput,
          ownerPid: 15575,
          clientDirectory: clientDir,
        ),
        18991,
      );
      expect(
        sanad_dev.uiDriverApplicationProcessId(
          psOutput: psOutput,
          ownerPid: 15575,
          clientDirectory: '$clientDir/',
        ),
        18991,
      );
      expect(
        sanad_dev.uiDriverApplicationProcessId(
          psOutput: psOutput,
          ownerPid: 15575,
          clientDirectory: primaryClientDir,
        ),
        isNull,
      );
    });

    test(
      'never activates the owner pid, even if it looks like the app',
      () async {
        final commands = <String>[];
        final activated = await sanad_dev.activateUiDriverOwnerWindow(
          pid: 18991,
          clientDirectory: clientDir,
          isMacOS: true,
          runCommand: (executable, _) async {
            commands.add(executable);
            return ProcessResult(
              0,
              0,
              executable == 'ps' ? psOutput : 'true',
              '',
            );
          },
        );
        expect(activated, isFalse);
        expect(commands, ['ps']);
      },
    );

    test('returns null when no app child or several app children match', () {
      expect(
        sanad_dev.uiDriverApplicationProcessId(
          psOutput: '15575 15561 /fvm/dart-sdk/bin/dartvm\n',
          ownerPid: 15575,
          clientDirectory: clientDir,
        ),
        isNull,
      );
      expect(
        sanad_dev.uiDriverApplicationProcessId(
          psOutput: '$psOutput\n19999 15575 $appExecutable\n',
          ownerPid: 15575,
          clientDirectory: clientDir,
        ),
        isNull,
      );
    });

    test('does nothing without a macOS pid or client directory', () async {
      expect(
        await sanad_dev.activateUiDriverOwnerWindow(
          pid: null,
          clientDirectory: clientDir,
          isMacOS: true,
        ),
        isFalse,
      );
      expect(
        await sanad_dev.activateUiDriverOwnerWindow(
          pid: 15575,
          clientDirectory: '',
          isMacOS: true,
        ),
        isFalse,
      );
      final commands = <String>[];
      expect(
        await sanad_dev.activateUiDriverOwnerWindow(
          pid: 15575,
          clientDirectory: clientDir,
          isMacOS: false,
          runCommand: (executable, _) async {
            commands.add(executable);
            return ProcessResult(0, 0, psOutput, '');
          },
        ),
        isFalse,
      );
      expect(commands, isEmpty);
    });

    test('activates the exact descendant app pid via AppKit', () async {
      final commands = <(String, List<String>)>[];
      final activated = await sanad_dev.activateUiDriverOwnerWindow(
        pid: 15575,
        clientDirectory: clientDir,
        isMacOS: true,
        runCommand: (executable, arguments) async {
          commands.add((executable, arguments));
          if (executable == 'ps') return ProcessResult(0, 0, psOutput, '');
          return ProcessResult(0, 0, 'true\n', '');
        },
      );

      expect(activated, isTrue);
      expect(commands.length, 2);
      expect(commands[0].$1, 'ps');
      expect(commands[0].$2, ['-ww', '-axo', 'pid=,ppid=,comm=']);
      expect(commands[1].$1, 'osascript');
      expect(commands[1].$2.take(3), ['-l', 'JavaScript', '-e']);
      expect(
        commands[1].$2[3],
        contains('runningApplicationWithProcessIdentifier(18991)'),
      );
      expect(commands[1].$2[3], contains('activateWithOptions(3)'));
    });

    test(
      'returns false when no matching app exists or activation fails',
      () async {
        var osascriptCalls = 0;
        expect(
          await sanad_dev.activateUiDriverOwnerWindow(
            pid: 99999,
            clientDirectory: clientDir,
            isMacOS: true,
            runCommand: (executable, arguments) async {
              if (executable == 'osascript') osascriptCalls++;
              return ProcessResult(0, 0, psOutput, '');
            },
          ),
          isFalse,
        );
        expect(osascriptCalls, 0);

        expect(
          await sanad_dev.activateUiDriverOwnerWindow(
            pid: 15575,
            clientDirectory: clientDir,
            isMacOS: true,
            runCommand: (executable, arguments) async {
              if (executable == 'ps') return ProcessResult(0, 0, psOutput, '');
              return ProcessResult(0, 0, 'false\n', '');
            },
          ),
          isFalse,
        );
      },
    );

    test('continues when osascript fails or does not finish', () async {
      for (final reply in <Future<ProcessResult> Function()>[
        () async => ProcessResult(0, 1, 'true\n', 'refused'),
        () => Completer<ProcessResult>().future,
      ]) {
        final result = await sanad_dev
            .activateUiDriverOwnerWindow(
              pid: 15575,
              clientDirectory: clientDir,
              isMacOS: true,
              runCommand: (executable, _) async => executable == 'ps'
                  ? ProcessResult(0, 0, psOutput, '')
                  : reply(),
            )
            .timeout(const Duration(seconds: 5));
        expect(result, isFalse);
      }
    });

    test('only UI-changing commands may take focus with --activate', () {
      for (final command in ['tap', 'enter-text', 'scroll', 'batch']) {
        expect(
          sanad_dev.planUiDriverRun([
            command,
            '--key',
            'k',
            '--activate',
          ]).activatesUi,
          isTrue,
          reason: '$command changes the UI',
        );
      }
      for (final command in ['snapshot', 'find', 'wait-for', 'screenshot']) {
        expect(
          sanad_dev.planUiDriverRun([
            command,
            '--key',
            'k',
            '--activate',
          ]).activatesUi,
          isFalse,
          reason: '$command is read-only',
        );
      }
      expect(
        sanad_dev.planUiDriverRun(['tap', '--key', 'k']).activatesUi,
        isFalse,
      );
    });

    test('a ui action runs no activation command without --activate', () async {
      final commands = <String>[];
      final activated = await sanad_dev.activateUiDriverWindowForPlan(
        sanad_dev.planUiDriverRun(['tap', '--key', 'send_button']),
        pid: 15575,
        clientDirectory: clientDir,
        isMacOS: true,
        runCommand: (executable, _) async {
          commands.add(executable);
          return ProcessResult(0, 0, psOutput, '');
        },
      );
      expect(activated, isFalse);
      expect(commands, isEmpty);
    });

    test('reads the frontmost application pid through AppKit', () async {
      final commands = <(String, List<String>)>[];
      final pid = await sanad_dev.frontmostApplicationPid(
        isMacOS: true,
        runCommand: (executable, arguments) async {
          commands.add((executable, arguments));
          return ProcessResult(0, 0, '4242\n', '');
        },
      );
      expect(pid, 4242);
      expect(commands.single.$1, 'osascript');
      expect(commands.single.$2.take(3), ['-l', 'JavaScript', '-e']);
      expect(commands.single.$2[3], contains('frontmostApplication'));
      expect(await sanad_dev.frontmostApplicationPid(isMacOS: false), isNull);
      expect(
        await sanad_dev.frontmostApplicationPid(
          isMacOS: true,
          runCommand: (_, _) async => ProcessResult(0, 1, '', 'refused'),
        ),
        isNull,
      );
      expect(
        await sanad_dev.frontmostApplicationPid(
          isMacOS: true,
          runCommand: (_, _) async => ProcessResult(0, 0, 'not-a-pid', ''),
        ),
        isNull,
      );
    });

    test('activates one AppKit pid and refuses an absent one', () async {
      final commands = <(String, List<String>)>[];
      expect(
        await sanad_dev.activateApplicationPid(
          4242,
          isMacOS: true,
          runCommand: (executable, arguments) async {
            commands.add((executable, arguments));
            return ProcessResult(0, 0, 'true\n', '');
          },
        ),
        isTrue,
      );
      expect(commands.single.$1, 'osascript');
      expect(
        commands.single.$2[3],
        contains('runningApplicationWithProcessIdentifier(4242)'),
      );
      expect(commands.single.$2[3], contains('activateWithOptions(3)'));
      expect(await sanad_dev.activateApplicationPid(0, isMacOS: true), isFalse);
      expect(
        await sanad_dev.activateApplicationPid(4242, isMacOS: false),
        isFalse,
      );
    });

    test('restores the app behind the Client at restore time', () async {
      // The owner moved from Docker to Chrome to Claude during the build; only
      // the app directly behind the Client when it took the front matters.
      final activations = <int>[];
      final reads = <int>[4242];
      final restored = await sanad_dev
          .restoreApplicationBehindClient(
            clientPid: 4242,
            interval: Duration.zero,
            readFrontmostPid: () async => reads.removeAt(0),
            readBehindPid: (frontPid) async {
              expect(frontPid, 4242);
              return 11268; // Claude
            },
            activatePid: (pid) async {
              activations.add(pid);
              return true;
            },
          )
          .timeout(const Duration(seconds: 5));
      expect(restored, 11268);
      expect(activations, [11268]);
    });

    test(
      'activates nothing when the app behind the Client is unknown',
      () async {
        final activations = <int>[];
        expect(
          await sanad_dev
              .restoreApplicationBehindClient(
                clientPid: 4242,
                window: Duration.zero,
                readFrontmostPid: () async => 4242,
                readBehindPid: (_) async => null,
                activatePid: (pid) async {
                  activations.add(pid);
                  return true;
                },
              )
              .timeout(const Duration(seconds: 5)),
          isNull,
        );
        expect(activations, isEmpty);
        // The Client never came forward: the user keeps what they chose.
        expect(
          await sanad_dev.restoreApplicationBehindClient(
            clientPid: 4242,
            window: Duration.zero,
            readFrontmostPid: () async => 9,
          ),
          isNull,
        );
      },
    );

    test('picks the next distinct app from the front-to-back window order', () {
      // Layer-0 window owners as macOS reports them through CGWindowList,
      // front first, in `owner pid:owner name` form:
      // 15658:Google Chrome
      // 54762:Sanad
      // 15658:Google Chrome
      // 690:Activity Monitor
      const windowList =
          '15658:Google Chrome\n'
          '54762:Sanad\n'
          '15658:Google Chrome\n'
          '690:Activity Monitor\n';
      expect(
        sanad_dev.applicationBehindPid(windowList: windowList, frontPid: 54762),
        15658,
      );
      // Several windows of the same app never hide the app behind it.
      expect(
        sanad_dev.applicationBehindPid(
          windowList: '54762:Sanad\n54762:Sanad\n11268:Claude\n',
          frontPid: 54762,
        ),
        11268,
      );
      // An unknown front app or nothing behind it means no restore.
      expect(
        sanad_dev.applicationBehindPid(windowList: windowList, frontPid: 7),
        isNull,
      );
      expect(
        sanad_dev.applicationBehindPid(
          windowList: '54762:Sanad\n',
          frontPid: 54762,
        ),
        isNull,
      );
    });

    test('reads the window order through one AppKit script', () async {
      final commands = <(String, List<String>)>[];
      final behind = await sanad_dev.readApplicationBehindPid(
        4242,
        isMacOS: true,
        runCommand: (executable, arguments) async {
          commands.add((executable, arguments));
          return ProcessResult(0, 0, '9:Other\n4242:Sanad\n11268:Claude\n', '');
        },
      );
      expect(behind, 11268);
      expect(commands.single.$1, 'osascript');
      expect(commands.single.$2.take(3), ['-l', 'JavaScript', '-e']);
      expect(commands.single.$2[3], contains('CGWindowListCopyWindowInfo'));
      expect(
        await sanad_dev.readApplicationBehindPid(4242, isMacOS: false),
        isNull,
      );
    });
  });
}

/// True when [pid] is still visible in the host process table.
bool _isAlive(int pid) {
  try {
    final result = Process.runSync('ps', ['-p', '$pid', '-o', 'pid=']);
    return result.exitCode == 0 && result.stdout.toString().trim().isNotEmpty;
  } catch (_) {
    return false;
  }
}

Future<bool> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final stopwatch = Stopwatch()..start();
  while (stopwatch.elapsed < timeout) {
    if (condition()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  return condition();
}
