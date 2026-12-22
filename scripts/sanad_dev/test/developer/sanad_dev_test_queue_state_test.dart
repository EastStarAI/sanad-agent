import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';
import 'package:test/test.dart';

Future<ProcessResult> _git(String cwd, List<String> args) =>
    Process.run('git', ['-C', cwd, ...args]);

Future<Directory> _createRepo() async {
  final repo = await Directory.systemTemp.createTemp('sanad-queue-state-');
  await _git(repo.path, ['init']);
  await _git(repo.path, ['config', 'user.name', 'Test']);
  await _git(repo.path, ['config', 'user.email', 'test@example.com']);
  await _git(repo.path, ['config', 'commit.gpgsign', 'false']);
  await File('${repo.path}/README.md').writeAsString('# base\n');
  await _git(repo.path, ['add', '.']);
  await _git(repo.path, ['commit', '-m', 'base']);
  await _git(repo.path, ['branch', '-M', 'main']);
  return repo;
}

void main() {
  group('queue context', () {
    late Directory repo;

    setUp(() async {
      repo = await _createRepo();
    });

    tearDown(() async {
      await repo.delete(recursive: true);
    });

    test('state lives under the shared git common dir, not ~/.sanad', () async {
      final context = await resolveTestQueueContext(
        callerDirectory: repo.path,
      );
      final toplevel = (await _git(repo.path, [
        'rev-parse',
        '--show-toplevel',
      ])).stdout.toString().trim();
      expect(p.equals(context.workspaceRoot, toplevel), isTrue);
      expect(context.stateDir, isNot(contains('.sanad')));
      expect(
        context.stateDir,
        p.join(context.commonDir, 'sanad-test-queue'),
      );
      expect(
        context.candidateWorktreePath,
        p.join(context.primaryRoot, '.agent', 'worktrees', 'test-queue'),
      );
    });

    test('linked worktrees share the same queue state directory', () async {
      final mainContext = await resolveTestQueueContext(
        callerDirectory: repo.path,
      );
      final linkedPath = p.join(repo.path, '.agent', 'worktrees', 'other');
      await Directory(p.dirname(linkedPath)).create(recursive: true);
      final add = await _git(repo.path, [
        'worktree',
        'add',
        '-b',
        'other',
        linkedPath,
      ]);
      expect(add.exitCode, 0, reason: add.stderr.toString());
      final linkedContext = await resolveTestQueueContext(
        callerDirectory: linkedPath,
      );
      final linkedSubfolder = p.join(linkedPath, 'scripts', 'sanad_dev');
      await Directory(linkedSubfolder).create(recursive: true);
      final linkedSubContext = await resolveTestQueueContext(
        callerDirectory: linkedSubfolder,
      );
      expect(linkedContext.stateDir, mainContext.stateDir);
      expect(linkedSubContext.stateDir, mainContext.stateDir);
      expect(
        p.equals(linkedContext.primaryRoot, mainContext.primaryRoot),
        isTrue,
      );
      expect(
        linkedContext.candidateWorktreePath,
        mainContext.candidateWorktreePath,
      );
    });
  });

  group('OS advisory lock', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sanad-queue-lock-');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<Process> startProbe(
      String lockPath,
      int holdMs,
      int startAtMs,
    ) {
      return Process.start(
        Platform.resolvedExecutable,
        [
          p.join(
            Directory.current.path,
            'test',
            'support',
            'test_queue_lock_probe.dart',
          ),
          lockPath,
          '$holdMs',
          '$startAtMs',
        ],
        workingDirectory: Directory.current.path,
      );
    }

    test('acquire, held detection, release, and reacquire', () async {
      final lockFile = File('${dir.path}/run.lock');
      final lock = await TestQueueOsLock.tryAcquire(lockFile);
      expect(lock, isNotNull);
      await lock!.release();
      expect(await isTestQueueOsLockHeld(lockFile), isFalse);
      final again = await TestQueueOsLock.acquire(
        lockFile,
        timeout: const Duration(seconds: 2),
      );
      await again.release();
    });

    test('only one of two simultaneous processes acquires the lock', () async {
      final lockFile = '${dir.path}/run.lock';
      final startAt = DateTime.now()
          .add(const Duration(milliseconds: 800))
          .millisecondsSinceEpoch;
      final first = await startProbe(lockFile, 400, startAt);
      final second = await startProbe(lockFile, 400, startAt);
      final firstOut = first.stdout.transform(utf8.decoder).join();
      final secondOut = second.stdout.transform(utf8.decoder).join();
      final codes = await Future.wait([first.exitCode, second.exitCode]);
      final outputs = [await firstOut, await secondOut]
          .map((text) => text.trim())
          .toList()
        ..sort();
      expect(codes, [0, 0]);
      expect(outputs, ['acquired', 'busy']);
    });

    test('lock is released when the holding process dies', () async {
      final lockFile = File('${dir.path}/run.lock');
      final child = await startProbe(lockFile.path, 5000, 0);
      final firstLine = await child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      expect(firstLine.trim(), 'acquired');
      final held = await Process.run(
        Platform.resolvedExecutable,
        [
          p.join(
            Directory.current.path,
            'test',
            'support',
            'test_queue_lock_probe.dart',
          ),
          lockFile.path,
          '0',
          '0',
        ],
        workingDirectory: Directory.current.path,
      );
      expect(held.stdout.toString().trim(), 'busy');
      child.kill(ProcessSignal.sigkill);
      await child.exitCode;
      TestQueueOsLock? acquired;
      for (var attempt = 0; attempt < 50 && acquired == null; attempt++) {
        acquired = await TestQueueOsLock.tryAcquire(lockFile);
        if (acquired == null) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      expect(acquired, isNotNull);
      await acquired!.release();
      expect(await isTestQueueOsLockHeld(lockFile), isFalse);
    });
  });

  group('queue storage and worker records', () {
    late Directory repo;
    late TestQueueContext context;

    setUp(() async {
      repo = await _createRepo();
      context = await resolveTestQueueContext(callerDirectory: repo.path);
    });

    tearDown(() async {
      await repo.delete(recursive: true);
    });

    test('enqueue assigns monotonic FIFO ids and preserves requests', () async {
      final first = await enqueueTestQueueJob(
        context,
        branch: 'feat/a',
        requestedLanes: null,
      );
      final second = await enqueueTestQueueJob(
        context,
        branch: 'feat/b',
        requestedLanes: ['client', 'agent'],
      );
      expect(first.id, 1);
      expect(second.id, 2);
      expect(first.status, 'queued');
      expect(first.requestedLanes, isNull);
      expect(second.requestedLanes, ['client', 'agent']);
      final jobs = await readTestQueueJobs(context);
      expect(jobs.map((job) => job.id), [1, 2]);
      expect(jobs.map((job) => job.branch), ['feat/a', 'feat/b']);
      expect(File(context.jobPathFor(1)).existsSync(), isTrue);
    });

    test('status json exposes queue jobs and worker metadata', () async {
      await enqueueTestQueueJob(
        context,
        branch: 'feat/a',
        requestedLanes: ['docs'],
      );
      await writeTestQueueWorkerRecord(
        context,
        processId: 555,
        processGroupId: 556,
        startedAt: DateTime.utc(2026, 1, 1),
      );
      final idle =
          jsonDecode(
                await testQueueStatusJson(
                  context,
                  runLockHeld: () async => false,
                ),
              )
              as Map<String, dynamic>;
      expect(idle['schema'], 1);
      expect(idle['state_dir'], context.stateDir);
      expect(idle['worker_pid'], isNull);
      expect(idle['worker_pgid'], isNull);
      final active =
          jsonDecode(
                await testQueueStatusJson(
                  context,
                  runLockHeld: () async => true,
                ),
              )
              as Map<String, dynamic>;
      expect(active['worker_pid'], 555);
      expect(active['worker_pgid'], 556);
      final jobs = active['jobs'] as List;
      expect(jobs, hasLength(1));
      final job = jobs.single as Map<String, dynamic>;
      expect(job['branch'], 'feat/a');
      expect(job['requested_lanes'], ['docs']);
      expect(
        job['log_path'],
        context.shortPath(context.logPathFor(1)),
      );
    });

    test('enqueue starts worker atomically and ignores stale PID reuse', () async {
      var starts = 0;
      Future<int> starter({
        required String executable,
        required List<String> arguments,
        required String workingDirectory,
        required String callerDirectory,
      }) async {
        starts++;
        return 777;
      }

      await enqueueTestQueueJob(
        context,
        branch: 'feat/a',
        requestedLanes: const ['docs'],
        startWorker: true,
        startChild: starter,
        runLockHeld: () async => false,
      );
      expect(starts, 1);
      expect(File(context.workerFile).existsSync(), isFalse);
      await enqueueTestQueueJob(
        context,
        branch: 'feat/b',
        requestedLanes: const ['docs'],
        startWorker: true,
        startChild: starter,
        runLockHeld: () async => true,
      );
      expect(starts, 1);
      await writeTestQueueWorkerRecord(
        context,
        processId: 99999,
        processGroupId: 99999,
        startedAt: DateTime.utc(2026, 1, 1),
      );
      await enqueueTestQueueJob(
        context,
        branch: 'feat/c',
        requestedLanes: const ['docs'],
        startWorker: true,
        startChild: starter,
        runLockHeld: () async => false,
      );
      expect(starts, 2);
      expect((await readTestQueueJobs(context)).length, 3);
    });

    test('enqueue racing worker retirement never strands a job', () async {
      final marker = '${repo.path}/worker-started.marker';
      final probe = p.join(
        Directory.current.path,
        'test',
        'support',
        'test_queue_lifecycle_probe.dart',
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        final jobsDir = Directory(context.jobsDir);
        if (jobsDir.existsSync()) {
          for (final entity in jobsDir.listSync()) {
            entity.deleteSync(recursive: true);
          }
        }
        if (File(context.workerFile).existsSync()) {
          File(context.workerFile).deleteSync();
        }
        if (File(context.nextIdFile).existsSync()) {
          File(context.nextIdFile).deleteSync();
        }
        if (File(marker).existsSync()) File(marker).deleteSync();
        await writeTestQueueWorkerRecord(
          context,
          processId: 555,
          processGroupId: 555,
          startedAt: DateTime.utc(2026, 1, 1),
        );
        final startAt = DateTime.now()
            .add(const Duration(milliseconds: 900))
            .millisecondsSinceEpoch;
        final retire = await Process.start(
          Platform.resolvedExecutable,
          [probe, 'retire', repo.path, '$startAt'],
          workingDirectory: Directory.current.path,
        );
        final enqueue = await Process.start(
          Platform.resolvedExecutable,
          [probe, 'enqueue', repo.path, '$startAt', marker],
          workingDirectory: Directory.current.path,
        );
        final retireOut = retire.stdout.transform(utf8.decoder).join();
        final enqueueOut = enqueue.stdout.transform(utf8.decoder).join();
        final errors = await Future.wait([
          retire.stderr.transform(utf8.decoder).join(),
          enqueue.stderr.transform(utf8.decoder).join(),
        ]);
        final codes = await Future.wait([retire.exitCode, enqueue.exitCode]);
        expect(codes, [0, 0], reason: errors.join('\n'));
        final retireText = (await retireOut).trim();
        final enqueueText = (await enqueueOut).trim();
        expect(enqueueText, startsWith('enqueued 1'));
        final jobs = await readTestQueueJobs(context);
        expect(jobs, hasLength(1));
        expect(jobs.single.status, 'queued');
        final recordExists = File(context.workerFile).existsSync();
        final markerExists = File(marker).existsSync();
        expect(recordExists || markerExists, isTrue);
        if (retireText == 'retired') {
          expect(markerExists, isTrue);
        } else {
          expect(retireText, 'kept');
          expect(recordExists, isTrue);
        }
      }
    });

    test('worker liveness follows the run lock, not PID existence', () async {
      await writeTestQueueWorkerRecord(
        context,
        processId: 555,
        processGroupId: 556,
        startedAt: DateTime.utc(2026, 1, 1),
      );
      final live = await readLiveTestQueueWorkerRecord(
        context,
        runLockHeld: () async => true,
      );
      expect(live?.processId, 555);
      expect(live?.processGroupId, 556);
      expect(
        await readLiveTestQueueWorkerRecord(
          context,
          runLockHeld: () async => false,
        ),
        isNull,
      );
      await clearTestQueueWorkerRecord(context, processId: 555);
      expect(File(context.workerFile).existsSync(), isFalse);
    });

    test('backup remote persists in queue state', () async {
      expect(await readTestQueueBackupRemote(context), isNull);
      await setTestQueueBackupRemote(context, 'gitlab');
      expect(await readTestQueueBackupRemote(context), 'gitlab');
      await setTestQueueBackupRemote(context, 'backup');
      expect(await readTestQueueBackupRemote(context), 'backup');
    });

    test('POSIX guard refuses Windows with a clear message', () {
      ensureTestQueuePosixPlatform(isWindows: false);
      expect(
        () => ensureTestQueuePosixPlatform(isWindows: true),
        throwsA(
          isA<TestQueueException>().having(
            (error) => error.message,
            'message',
            contains('POSIX-only'),
          ),
        ),
      );
    });

    test('process-group leader helper creates a session only when needed', () {
      expect(
        testQueueBecomeProcessGroupLeader(
          processId: 77,
          getProcessGroup: () => 77,
          createSession: () => throw StateError('unexpected setsid'),
        ),
        77,
      );
      var created = 0;
      final pgid = testQueueBecomeProcessGroupLeader(
        processId: 77,
        getProcessGroup: () => created == 0 ? 10 : 77,
        createSession: () {
          created++;
          return 77;
        },
      );
      expect(pgid, 77);
      expect(created, 1);
      expect(
        () => testQueueBecomeProcessGroupLeader(
          processId: 77,
          getProcessGroup: () => 10,
          createSession: () => -1,
        ),
        throwsA(isA<TestQueueException>()),
      );
    });

    test('worker records its process group before spawning suites', () async {
      await enqueueTestQueueJob(
        context,
        branch: 'main',
        requestedLanes: const ['docs'],
      );
      TestQueueWorkerRecord? seen;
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
        }) async {
          seen = await readTestQueueWorkerRecord(context);
          return const TestQueueLaneOutcome(
            passed: false,
            failingFiles: ['docs/step-1'],
            summary: 'tests-failed',
          );
        },
      );
      expect(status, 0);
      expect(seen?.processId, 4321);
      expect(seen?.processGroupId, 9001);
      expect(File(context.workerFile).existsSync(), isFalse);
    });

    test('worker refuses a running job when previous record is missing or corrupt', () async {
      await enqueueTestQueueJob(
        context,
        branch: 'main',
        requestedLanes: const ['docs'],
      );
      final claimed = await claimNextQueuedTestQueueJob(context);
      expect(claimed!.status, 'running');
      var groupAliveCalls = 0;
      var terminateCalls = 0;
      var laneCalls = 0;
      for (final mode in ['missing', 'corrupt', 'pre-pgid']) {
        if (File(context.workerFile).existsSync()) {
          File(context.workerFile).deleteSync();
        }
        if (mode == 'corrupt') {
          await File(context.workerFile).writeAsString('{broken');
        } else if (mode == 'pre-pgid') {
          await File(context.workerFile).writeAsString(
            jsonEncode({
              'pid': 5,
              'started_at': '2026-01-01T00:00:00.000Z',
            }),
          );
        }
        final status = await runTestQueueWorker(
          context,
          processId: 4321,
          makeGroupLeader: () => 9001,
          groupAlive: (pgid) async {
            groupAliveCalls++;
            return false;
          },
          terminateGroup: (pgid) async {
            terminateCalls++;
          },
          waitTimeout: Duration.zero,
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
            return const TestQueueLaneOutcome(passed: false);
          },
        );
        expect(status, 1, reason: mode);
        expect(groupAliveCalls, 0, reason: mode);
        expect(terminateCalls, 0, reason: mode);
        expect(laneCalls, 0, reason: mode);
        final stillRunning = await readTestQueueJob(context, claimed.id);
        expect(stillRunning!.status, 'running', reason: mode);
        expect(File(context.workerFile).existsSync(), isFalse, reason: mode);
      }
    });

    test('brief status line shows running lanes, queued count, and last verdict', () {
      final jobs = [
        TestQueueJob(
          id: 1,
          branch: 'old',
          requestedLanes: null,
          status: 'done',
          enqueuedAt: '',
          verdict: 'green',
        ),
        TestQueueJob(
          id: 2,
          branch: 'mid',
          requestedLanes: null,
          status: 'done',
          enqueuedAt: '',
          verdict: 'failed',
        ),
        TestQueueJob(
          id: 3,
          branch: 'now',
          requestedLanes: null,
          status: 'running',
          enqueuedAt: '',
          lanes: const ['client', 'agent'],
        ),
        TestQueueJob(
          id: 4,
          branch: 'next',
          requestedLanes: null,
          status: 'queued',
          enqueuedAt: '',
        ),
        TestQueueJob(
          id: 5,
          branch: 'later',
          requestedLanes: null,
          status: 'queued',
          enqueuedAt: '',
        ),
      ];
      expect(
        formatTestQueueBriefLine(jobs),
        'running=3:now:client,agent queued=2 last=2:failed',
      );
    });
  });
}
