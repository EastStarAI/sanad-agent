import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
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
  await _git(repo.path, ['branch', '-M', 'local/integration']);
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
      expect(linkedContext.stateDir, mainContext.stateDir);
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

  group('lock', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sanad-queue-lock-');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('a live holder blocks another caller and release frees it', () async {
      final lockFile = File('${dir.path}/run.lock');
      final alive = <int>{100};
      final now = DateTime.utc(2026, 1, 1);
      final first = await tryAcquireTestQueueLock(
        lockFile,
        pid: 100,
        startedAt: now,
        isAlive: (pid) async => alive.contains(pid),
      );
      expect(first.acquired, isTrue);
      final second = await tryAcquireTestQueueLock(
        lockFile,
        pid: 200,
        startedAt: now,
        isAlive: (pid) async => alive.contains(pid),
      );
      expect(second.acquired, isFalse);
      expect(second.holderPid, 100);
      await first.handle!.release();
      expect(lockFile.existsSync(), isFalse);
      alive.add(200);
      final third = await tryAcquireTestQueueLock(
        lockFile,
        pid: 200,
        startedAt: now,
        isAlive: (pid) async => alive.contains(pid),
      );
      expect(third.acquired, isTrue);
      await third.handle!.release();
    });

    test('a dead holder is stale and reclaimed', () async {
      final lockFile = File('${dir.path}/run.lock');
      await lockFile.writeAsString(
        jsonEncode({
          'pid': 99999,
          'started_at': '2025-01-01T00:00:00.000Z',
        }),
      );
      final attempt = await tryAcquireTestQueueLock(
        lockFile,
        pid: 300,
        startedAt: DateTime.utc(2026, 1, 1),
        isAlive: (pid) async => pid == 300,
      );
      expect(attempt.acquired, isTrue);
      expect(attempt.reclaimedStale, isTrue);
      final stored = jsonDecode(await lockFile.readAsString()) as Map;
      expect(stored['pid'], 300);
      await attempt.handle!.release();
    });

    test('a freshly created but unwritten lock is treated as held', () async {
      final lockFile = File('${dir.path}/run.lock');
      await lockFile.writeAsString('');
      final attempt = await tryAcquireTestQueueLock(
        lockFile,
        pid: 400,
        startedAt: DateTime.now(),
        isAlive: (pid) async => true,
      );
      expect(attempt.acquired, isFalse);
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
        isAlive: (_) async => true,
      );
      final second = await enqueueTestQueueJob(
        context,
        branch: 'feat/b',
        requestedLanes: ['client', 'agent'],
        isAlive: (_) async => true,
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

    test('status json exposes queue jobs and log paths', () async {
      await enqueueTestQueueJob(
        context,
        branch: 'feat/a',
        requestedLanes: ['docs'],
        isAlive: (_) async => true,
      );
      final document =
          jsonDecode(
                await testQueueStatusJson(
                  context,
                  isAlive: (_) async => true,
                ),
              )
              as Map<String, dynamic>;
      expect(document['schema'], 1);
      expect(document['state_dir'], context.stateDir);
      expect(document['worker_pid'], isNull);
      final jobs = document['jobs'] as List;
      expect(jobs, hasLength(1));
      final job = jobs.single as Map<String, dynamic>;
      expect(job['branch'], 'feat/a');
      expect(job['requested_lanes'], ['docs']);
      expect(
        job['log_path'],
        context.shortPath(context.logPathFor(1)),
      );
    });

    test('worker record is live only while its pid is alive', () async {
      await writeTestQueueWorkerRecord(
        context,
        processId: 555,
        startedAt: DateTime.utc(2026, 1, 1),
      );
      expect(
        await readLiveTestQueueWorkerPid(
          context,
          isAlive: (pid) async => pid == 555,
        ),
        555,
      );
      expect(
        await readLiveTestQueueWorkerPid(
          context,
          isAlive: (_) async => false,
        ),
        isNull,
      );
      await clearTestQueueWorkerRecord(context, processId: 555);
      expect(File(context.workerFile).existsSync(), isFalse);
    });
  });
}
