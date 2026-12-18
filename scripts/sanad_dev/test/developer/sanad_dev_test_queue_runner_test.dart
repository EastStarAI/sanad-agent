import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

Future<ProcessResult> _git(String cwd, List<String> args) =>
    Process.run('git', ['-C', cwd, ...args]);

Future<String> _gitOut(String cwd, List<String> args) async {
  final result = await _git(cwd, args);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

Future<Directory> _createRepo({String laneInputs = ''}) async {
  final repo = await Directory.systemTemp.createTemp('sanad-queue-runner-');
  await _git(repo.path, ['init']);
  await _git(repo.path, ['config', 'user.name', 'Test']);
  await _git(repo.path, ['config', 'user.email', 'test@example.com']);
  await _git(repo.path, ['config', 'commit.gpgsign', 'false']);
  await Directory('${repo.path}/scripts/ci').create(recursive: true);
  await File(
    '${repo.path}/scripts/ci/lane_inputs.txt',
  ).writeAsString(laneInputs);
  await File('${repo.path}/shared.txt').writeAsString('base\n');
  await _git(repo.path, ['add', '.']);
  await _git(repo.path, ['commit', '-m', 'base']);
  await _git(repo.path, ['branch', '-M', 'local/integration']);
  return repo;
}

Future<String> _commitChange(
  Directory repo,
  String path,
  String content,
  String message,
) async {
  final file = File(p.join(repo.path, path));
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
  await _git(repo.path, ['add', '.']);
  await _git(repo.path, ['commit', '-m', message]);
  return _gitOut(repo.path, ['rev-parse', 'HEAD']);
}

Future<String> _mainIntegration(Directory repo) =>
    _gitOut(repo.path, ['rev-parse', 'refs/heads/local/integration']);

void main() {
  late Directory repo;

  setUp(() async {
    repo = await _createRepo();
  });

  tearDown(() async {
    await repo.delete(recursive: true);
  });

  test('conflicting branch is rejected with reason conflict', () async {
    await _git(repo.path, ['checkout', '-b', 'conflict']);
    await _commitChange(repo, 'shared.txt', 'conflict\n', 'conflict change');
    await _git(repo.path, ['checkout', 'local/integration']);
    // A conflicting base change on local/integration.
    await _commitChange(repo, 'shared.txt', 'integration\n', 'integration');
    final base = await _mainIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'conflict',
      requestedLanes: ['agent'],
      isAlive: (_) async => true,
    );
    var laneCalls = 0;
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
        laneCalls++;
        return const TestQueueLaneOutcome(passed: true);
      },
      isAlive: (_) async => true,
    );
    expect(job, isNotNull);
    expect(job!.status, 'done');
    expect(job.verdict, 'rejected');
    expect(job.reason, 'conflict');
    expect(laneCalls, 0);
    expect(await _mainIntegration(repo), base);
    expect(File(context.logPathFor(job.id)).existsSync(), isTrue);
  });

  test('green result advances local/integration to the merge candidate', () async {
    // Branch off local/integration, then advance local/integration separately so
    // the candidate is a real merge commit.
    await _git(repo.path, ['checkout', '-b', 'feat']);
    await _commitChange(repo, 'feat.txt', 'feat\n', 'feat change');
    await _git(repo.path, ['checkout', 'local/integration']);
    final base = await _commitChange(
      repo,
      'base2.txt',
      'base2\n',
      'base advance',
    );
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['agent'],
      isAlive: (_) async => true,
    );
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
        expect(baseSha, base);
        expect(Directory(candidateWorktree).existsSync(), isTrue);
        expect(File(p.join(candidateWorktree, 'feat.txt')).existsSync(), isTrue);
        expect(
          File(p.join(candidateWorktree, 'base2.txt')).existsSync(),
          isTrue,
        );
        return const TestQueueLaneOutcome(
          passed: true,
          flakes: [
            TestQueueFlake(lane: 'agent', file: 'agent/test/a_test.dart'),
          ],
        );
      },
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'green');
    expect(job.advanced, isTrue);
    expect(job.flakes, hasLength(1));
    expect(job.candidate, isNotNull);
    expect(job.candidate, isNot(base));
    expect(await _mainIntegration(repo), job.candidate);
    final parents = (await _gitOut(repo.path, [
      'rev-list',
      '--parents',
      '-n',
      '1',
      job.candidate!,
    ])).split(' ');
    expect(parents, hasLength(3));
    expect(File(context.logPathFor(job.id)).existsSync(), isTrue);
    final resultLine = formatTestQueueResultLine(
      job,
      logPath: context.shortPath(context.logPathFor(job.id)),
    );
    expect(resultLine, contains('verdict=green'));
    expect(resultLine, contains('flakes=agent:agent/test/a_test.dart'));
  });

  test('moved integration re-queues the branch instead of advancing', () async {
    await _git(repo.path, ['checkout', '-b', 'feat']);
    await _commitChange(repo, 'feat.txt', 'feat\n', 'feat change');
    await _git(repo.path, ['checkout', 'local/integration']);
    await _git(repo.path, ['checkout', '-b', 'mover']);
    final moverSha = await _commitChange(
      repo,
      'mover.txt',
      'mover\n',
      'mover change',
    );
    await _git(repo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['agent'],
      isAlive: (_) async => true,
    );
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
        final moved = await _git(repo.path, [
          'update-ref',
          'refs/heads/local/integration',
          moverSha,
        ]);
        expect(moved.exitCode, 0);
        return const TestQueueLaneOutcome(passed: true);
      },
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'requeued');
    expect(job.reason, 'integration-moved');
    expect(job.advanced, isFalse);
    expect(job.requeuedId, 2);
    expect(await _mainIntegration(repo), moverSha);
    final jobs = await readTestQueueJobs(context);
    expect(jobs, hasLength(2));
    final requeued = jobs.last;
    expect(requeued.id, 2);
    expect(requeued.branch, 'feat');
    expect(requeued.requestedLanes, ['agent']);
    expect(requeued.status, 'queued');
  });

  test('failed result records failing files and keeps integration', () async {
    await _git(repo.path, ['checkout', '-b', 'feat']);
    await _commitChange(repo, 'feat.txt', 'feat\n', 'feat change');
    await _git(repo.path, ['checkout', 'local/integration']);
    final base = await _mainIntegration(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: ['agent'],
      isAlive: (_) async => true,
    );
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
      }) async => const TestQueueLaneOutcome(
        passed: false,
        failingFiles: ['agent/test/failing_test.dart'],
        summary: 'tests-failed',
      ),
      isAlive: (_) async => true,
    );
    expect(job!.verdict, 'failed');
    expect(job.failingFiles, ['agent/test/failing_test.dart']);
    expect(await _mainIntegration(repo), base);
  });

  test('auto lanes are classified from the candidate changed files', () async {
    final autoRepo = await _createRepo(
      laneInputs: 'glob client client/*\n',
    );
    addTearDown(() => autoRepo.delete(recursive: true));
    await _git(autoRepo.path, ['checkout', '-b', 'feat']);
    await _commitChange(
      autoRepo,
      'client/lib/a.dart',
      '// a\n',
      'client change',
    );
    await _git(autoRepo.path, ['checkout', 'local/integration']);
    final context = await resolveTestQueueContext(
      callerDirectory: autoRepo.path,
    );
    await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: null,
      isAlive: (_) async => true,
    );
    List<String>? seenLanes;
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
        seenLanes = lanes;
        return const TestQueueLaneOutcome(passed: true);
      },
      isAlive: (_) async => true,
    );
    expect(seenLanes, ['client']);
    expect(job!.lanes, ['client']);
    expect(job.verdict, 'green');
  });
}
