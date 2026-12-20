import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:sanad_dev/sanad_dev_cli.dart';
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

    test('non-zero test exit is preserved', () async {
      await fixture.fakeTestScript.writeAsString('#!/bin/sh\necho boom\nexit 3\n');
      final result = await cli(['test/a_test.dart']);
      expect(result.exitCode, 3);
      expect(result.stdout, contains('exit=3'));
    });

    test('settings change is refused while busy and applies when idle', () async {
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

      final accepted = await cli(['--queue', 'off']);
      expect(accepted.exitCode, 0, reason: '${accepted.stderr}');
      final stored = jsonDecode(await File(fixture.settingsPath).readAsString());
      expect(stored['queue'], 'off');
    });

    test('queue on admits at most limit concurrent workloads', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\necho running\nsleep 2\nexit 0\n',
      );
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 2});
      final started = <Future<ProcessResult>>[];
      for (var i = 0; i < 3; i++) {
        started.add(_startSlowRun(fixture, agentDir));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await _waitForSlotHeld(fixture.stateRoot);
      final heldWhileBusy = await _heldCount(fixture.stateRoot, 3);
      expect(heldWhileBusy, lessThanOrEqualTo(2));
      for (final future in started) {
        final result = await future;
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      }
      final recordLines = await File(
        p.join(fixture.stateRoot, 'runs.jsonl'),
      ).readAsLines();
      expect(recordLines, hasLength(3));
      final windows = recordLines
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .map(
            (record) => (
              DateTime.parse(record['ts_slot'] as String),
              DateTime.parse(record['ts_end'] as String),
            ),
          )
          .toList();
      var maxOverlap = 0;
      for (final point in windows.expand((window) => [window.$1, window.$2])) {
        final active = windows
            .where((window) => !point.isBefore(window.$1) && point.isBefore(window.$2))
            .length;
        if (active > maxOverlap) maxOverlap = active;
      }
      expect(maxOverlap, lessThanOrEqualTo(2));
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

    test('settings racing an admission waits on the coordination lock '
        'and then refuses', () async {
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
      final ready = holder.stdout
          .transform(const SystemEncoding().decoder)
          .transform(const LineSplitter());
      await ready.firstWhere((line) => line.trim() == 'slot-held');

      final result = await cli(['--queue', 'off']);
      expect(
        result.exitCode,
        sharedTestRunnerBusyExit,
        reason: '${result.stdout}\n${result.stderr}',
      );
      expect(result.stderr, contains('hold a slot'));
    });

    test('linked-worktree wrapper from nested client/ and agent/ passes '
        'literal arguments and exit codes', () async {
      final linked = Directory(p.join(fixture.root.path, 'linked'));
      await _git(repo, ['worktree', 'add', '-b', 'feat/x', linked.path]);
      final wrapper = p.join(linked.path, 'scripts', 'sanad-dev');
      await Directory(p.dirname(wrapper)).create(recursive: true);
      await File(wrapper).writeAsString(await File(fixture.repoWrapperSource).readAsString());
      await Process.run('chmod', ['+x', wrapper]);
      // The wrapper needs the package entry point that its own project root
      // resolves; point its sibling sanad_dev at this checkout's real package.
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

    test('limit 1: killing the invoking CLI keeps the slot until the '
        'workload exits', () async {
      await fixture.fakeTestScript.writeAsString(
        '#!/bin/sh\nsleep 3\nexit 0\n',
      );
      await _writeSettings(fixture.stateRoot, {'queue': 'on', 'limit': 1});
      final first = await Process.start(
        fixture.dartExecutable,
        [fixture.cliPath, 'test', 'test/a_test.dart'],
        workingDirectory: agentDir,
        environment: {...fixture.environment(), 'SANAD_DEV_CALLER_DIR': agentDir},
      );
      await _waitForSlotHeld(fixture.stateRoot);
      first.kill(ProcessSignal.sigkill);
      await first.exitCode;

      // The slot must stay held by the holder while the workload tree lives,
      // and the next caller from another worktree waits for it.
      expect(await _slotReleased(fixture.stateRoot), isFalse);
      final linked = Directory(p.join(fixture.root.path, 'linked-kill'));
      await _git(repo, ['worktree', 'add', '-b', 'feat/kill', linked.path]);
      final second = await cli([
        'test',
        'b_test.dart',
      ], caller: p.join(linked.path, 'agent'));
      expect(second.exitCode, 0, reason: '${second.stdout}\n${second.stderr}');
      final calls = await fixture.calls();
      expect(calls, hasLength(2));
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
        reason: 'second admitted before the first workload ended',
      );
      expect(firstRecord['wait_ms'], greaterThanOrEqualTo(0));
      // Only the bounded trial fields are recorded, never argv or worktree.
      expect(firstRecord.keys, isNot(contains('command')));
      expect(firstRecord.keys, isNot(contains('worktree')));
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

Future<int> _heldCount(String stateRoot, int limit) async {
  var count = 0;
  for (var i = 0; i < limit; i++) {
    final slot = File(p.join(stateRoot, 'slots', '$i.lock'));
    if (await slot.exists() && await isTestQueueOsLockHeld(slot)) count++;
  }
  return count;
}

Future<bool> _slotReleased(String stateRoot) async {
  final slot = File(p.join(stateRoot, 'slots', '0.lock'));
  return !(await slot.exists()) || !(await isTestQueueOsLockHeld(slot));
}

Future<void> _git(String cwd, List<String> args) async {
  final result = await Process.run('git', ['-C', cwd, ...args]);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
}
