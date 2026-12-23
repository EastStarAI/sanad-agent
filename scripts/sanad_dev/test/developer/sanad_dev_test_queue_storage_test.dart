import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

Future<void> _writeMinFreeFloor(
  TestQueueContext context,
  int bytes,
) async {
  final file = File(context.configFile);
  final decoded = await file.exists()
      ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
      : <String, dynamic>{};
  decoded['min_free_disk_bytes'] = bytes;
  await file.writeAsString(jsonEncode(decoded));
}

Future<String> _externalTempRoot() async {
  final directory = await Directory.systemTemp.createTemp('queue-tmp-root-');
  return directory.resolveSymbolicLinksSync();
}

void main() {
  group('queue disk preflight', () {
    test('parses df and probes each volume once', () async {
      expect(
        parseTestQueueFreeSpace(
          'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
          '/dev/disk 100 20 80 20% /vol\n',
        ),
        80 * 1024,
      );
      final calls = <String>[];
      final reading = await probeTestQueueDiskSpace(
        statePath: '/state',
        tmpRootPath: '/tmp-root',
        systemTempPath: '/system-temp',
        reader: (path) async {
          calls.add(path);
          return 20 * 1024 * 1024 * 1024;
        },
      );
      expect(calls, ['/state', '/tmp-root', '/system-temp']);
      expect(reading.stateFreeBytes, isPositive);
      expect(testQueueDiskSpaceIsLow(reading, 10 * 1024 * 1024 * 1024), false);
      expect(
        testQueueDiskSpaceIsLow(reading, 30 * 1024 * 1024 * 1024),
        isTrue,
      );
      final low = formatTestQueueLowDiskMessage(reading, 30 * 1024 * 1024 * 1024);
      expect(low, contains('Blocked: low disk'));
    });

    test('low space on the job temp root volume blocks without lane work', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      await detachTestQueueIntegration(repo);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final tmpRoot = await _externalTempRoot();
      addTearDown(() => Directory(tmpRoot).delete(recursive: true));
      await setTestQueueTmpRoot(context, tmpRoot);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
      );
      final claimed = await claimNextQueuedTestQueueJob(context);
      expect(claimed, isNotNull);
      final calls = <String>[];
      var laneCalls = 0;
      final job = await executeTestQueueJob(
        context,
        claimed!,
        freeSpaceReader: (path) async {
          calls.add(path);
          return path == tmpRoot ? 1024 : 20 * 1024 * 1024 * 1024;
        },
        minFreeDiskBytes: 10 * 1024 * 1024 * 1024,
        systemTempPath: '/system/temp',
        laneExecutor: ({
          required context,
          required job,
          required candidateWorktree,
          required baseSha,
          required candidateSha,
          required lanes,
          required log,
        }) async {
          laneCalls++;
          return const TestQueueLaneOutcome(passed: true);
        },
      );
      expect(job.verdict, 'blocked');
      expect(job.reason, 'low-disk');
      expect(laneCalls, 0);
      expect(calls, [context.stateDir, tmpRoot, '/system/temp']);
      expect(Directory(context.candidateWorktreePath).existsSync(), isFalse);
      expect(Directory(testQueueJobTempDir(tmpRoot, job.id)).existsSync(), isFalse);
      final log = await File(context.logPathFor(job.id)).readAsString();
      expect(log, contains('Blocked: low disk'));
    });
  });

  group('queue tmp root', () {
    test('rejects tmp root inside repository', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      for (final candidate in [
        p.join(repo.path, 'tmp'),
        p.join(repo.path, '.agent', 'tmp'),
      ]) {
        await expectLater(
          validateTestQueueTmpRoot(context, candidate),
          throwsA(
            isA<TestQueueException>().having(
              (error) => error.message,
              'message',
              contains('Refusing tmp root inside the repository'),
            ),
          ),
        );
      }
    });

    test('CLI refuses --tmp-root inside repository without queueing', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final cli = p.join(Directory.current.path, 'lib', 'sanad_dev_cli.dart');
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          cli,
          'test-queue',
          'enqueue',
          '--branch',
          'feat',
          '--tmp-root',
          p.join(repo.path, 'inside-tmp'),
        ],
        workingDirectory: repo.path,
        environment: {'SANAD_DEV_CALLER_DIR': repo.path},
      );
      expect(result.exitCode, isNonZero);
      expect(result.stderr.toString(), contains('Refusing tmp root'));
      expect(await readTestQueueJobs(context), isEmpty);
    });

    test('persists a valid tmp root and defaults outside the repository', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final defaultRoot = await readTestQueueTmpRoot(context);
      expect(p.isWithin(context.primaryRoot, defaultRoot), isFalse);
      final tmpRoot = await _externalTempRoot();
      addTearDown(() => Directory(tmpRoot).delete(recursive: true));
      await setTestQueueTmpRoot(context, tmpRoot);
      expect(await readTestQueueTmpRoot(context), tmpRoot);
      final config = jsonDecode(await File(context.configFile).readAsString());
      expect((config as Map)['tmp_root'], tmpRoot);
    });

    test('job child process inherits job TMPDIR and cleanup removes it', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
      await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
      await detachTestQueueIntegration(repo);
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final tmpRoot = await _externalTempRoot();
      addTearDown(() => Directory(tmpRoot).delete(recursive: true));
      await setTestQueueTmpRoot(context, tmpRoot);
      await _writeMinFreeFloor(context, 1);
      await enqueueTestQueueJob(
        context,
        branch: 'feat',
        requestedLanes: const ['docs'],
      );
      String? childTmp;
      final job = await runNextTestQueueJob(
        context,
        laneExecutor: ({
          required context,
          required job,
          required candidateWorktree,
          required baseSha,
          required candidateSha,
          required lanes,
          required log,
        }) async {
          final jobTmp = testQueueJobTempDir(tmpRoot, job.id);
          expect(Directory(jobTmp).existsSync(), isTrue);
          final output = <String>[];
          final code = await runTestQueueJobProcess(
            context: context,
            jobId: job.id,
            tmpRoot: tmpRoot,
            command: const ['/bin/sh', '-c', r'printf "%s" "$TMPDIR"'],
            workingDirectory: context.workspaceRoot,
            log: output.add,
          );
          expect(code, 0);
          final lines = output.expand((line) => line.split('\n'));
          childTmp = lines.firstWhere(
            (line) => line == jobTmp,
            orElse: () => '',
          );
          return const TestQueueLaneOutcome(passed: true);
        },
      );
      expect(childTmp, testQueueJobTempDir(tmpRoot, job!.id));
      expect(job.verdict, 'green');
      expect(
        Directory(testQueueJobTempDir(tmpRoot, job.id)).existsSync(),
        isFalse,
      );
    });

    test('default job temp prep never deletes files in a running job', () async {
      final tmpRoot = await _externalTempRoot();
      addTearDown(() => Directory(tmpRoot).delete(recursive: true));
      await prepareTestQueueJobTempDir(tmpRoot, 12, reset: true);
      final sentinel = File(p.join(testQueueJobTempDir(tmpRoot, 12), 'live'));
      await sentinel.writeAsString('keep');
      await prepareTestQueueJobTempDir(tmpRoot, 12);
      expect(await sentinel.exists(), isTrue);
      await prepareTestQueueJobTempDir(tmpRoot, 12, reset: true);
      expect(await sentinel.exists(), isFalse);
    });

    test('worker start removes stale job temp directories', () async {
      final repo = await createTestQueueRepo();
      addTearDown(() => repo.delete(recursive: true));
      final context = await resolveTestQueueContext(callerDirectory: repo.path);
      final tmpRoot = await _externalTempRoot();
      addTearDown(() => Directory(tmpRoot).delete(recursive: true));
      await setTestQueueTmpRoot(context, tmpRoot);
      final stale = Directory(testQueueJobTempDir(tmpRoot, 99));
      await stale.create(recursive: true);
      await File(p.join(stale.path, 'leftover.txt')).writeAsString('stale');
      final keep = File(p.join(tmpRoot, 'keep.txt'));
      await keep.writeAsString('keep');
      final status = await runTestQueueWorker(
        context,
        processId: 4321,
        makeGroupLeader: () => 9001,
        laneExecutor: ({
          required context,
          required job,
          required candidateWorktree,
          required baseSha,
          required candidateSha,
          required lanes,
          required log,
        }) async => const TestQueueLaneOutcome(passed: true),
      );
      expect(status, 0);
      expect(stale.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
    });

    test(
      'each launch gets a fresh unprepared Home and removes its parent',
      () async {
        final tmpRoot = await _externalTempRoot();
        addTearDown(() => Directory(tmpRoot).delete(recursive: true));
        final context = TestQueueContext(
          workspaceRoot: tmpRoot,
          primaryRoot: tmpRoot,
          commonDir: p.join(tmpRoot, '.git'),
        );
        final homes = <String>[];
        Future<int> launch(
          String home,
          String script, [
          List<String> args = const [],
        ]) => runTestQueueJobProcess(
          context: context,
          jobId: 7,
          tmpRoot: tmpRoot,
          command: ['/bin/sh', '-c', script, 'probe', ...args],
          workingDirectory: tmpRoot,
          environment: {'SANAD_HOME': home},
          log: (_) {},
          onOutput: homes.add,
        );

        const probe = r'''
test -n "$SANAD_HOME" && test ! -e "$SANAD_HOME" || exit 77
mkdir "$SANAD_HOME" || exit 78
printf '%s' "$SANAD_HOME"
exit "$1"
''';
        expect(await launch('', probe, ['0']), 0);
        expect(
          await launch('', probe, ['9']),
          9,
          reason: 'the second launch must also start without a Home',
        );
        expect(homes, hasLength(2));
        expect(homes.first, isNot(homes.last));
        final jobTmp = testQueueJobTempDir(tmpRoot, 7);
        for (final home in homes) {
          expect(p.isWithin(jobTmp, home), isTrue);
          expect(
            FileSystemEntity.typeSync(p.dirname(home)),
            FileSystemEntityType.notFound,
          );
        }
        final callerHome = await Directory(tmpRoot).createTemp('caller-');
        expect(
          await launch(callerHome.path, r'test "$SANAD_HOME" = "$1"', [
            callerHome.path,
          ]),
          0,
        );
        expect(callerHome.existsSync(), isTrue);
      },
      skip: Platform.isWindows,
    );
  });
}
