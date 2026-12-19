import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

/// Builds a repository whose primary checkout stays on `main`, with a `feat`
/// branch that adds a docs file, so promotion runs against the primary checkout.
Future<Directory> _primaryMainRepo() async {
  final repo = await createTestQueueRepo();
  await commitTestQueueChange(
    repo,
    'docs/base.md',
    '# base\n',
    'base commit on main',
  );
  await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
  await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'feat change');
  await queueTestGit(repo.path, ['checkout', 'main']);
  return repo;
}

TestQueueLaneExecutor _laneExecutor([Future<void> Function()? during]) => ({
  required context,
  required job,
  required candidateWorktree,
  required baseSha,
  required candidateSha,
  required lanes,
  required log,
}) async {
  if (during != null) await during();
  return const TestQueueLaneOutcome(passed: true);
};

Future<TestQueueJob> _runPromotion(
  Directory repo, {
  Future<void> Function()? during,
  List<String>? lanes,
}) async {
  final context = await resolveTestQueueContext(callerDirectory: repo.path);
  await enqueueTestQueueJob(
    context,
    branch: 'feat',
    requestedLanes: lanes ?? const ['docs'],
  );
  final job = await runNextTestQueueJob(
    context,
    laneExecutor: _laneExecutor(during),
  );
  return job!;
}

void main() {
  test('checkout switch during lanes never advances the switched branch or target', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() => repo.delete(recursive: true));
    final base = await mainIntegrationSha(repo);
    final job = await _runPromotion(
      repo,
      during: () async {
        final switched = await queueTestGit(repo.path, [
          'checkout',
          '-b',
          'other',
        ]);
        expect(switched.exitCode, 0, reason: switched.stderr.toString());
      },
    );
    expect(job.verdict, 'failed');
    expect(job.reason, 'update-error');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'refs/heads/other']),
      base,
    );
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', '--abbrev-ref', 'HEAD']),
      'other',
    );
    expect(File(p.join(repo.path, 'docs', 'feat.md')).existsSync(), isFalse);
  });

  test('moved target tip that is still an ancestor fails closed', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() => repo.delete(recursive: true));
    final base = await mainIntegrationSha(repo);
    final ancestor = await queueTestGitOut(repo.path, ['rev-parse', 'main~1']);
    final job = await _runPromotion(
      repo,
      during: () async {
        final moved = await queueTestGit(repo.path, [
          'reset',
          '--hard',
          ancestor,
        ]);
        expect(moved.exitCode, 0, reason: moved.stderr.toString());
      },
    );
    expect(job.verdict, 'failed');
    expect(job.reason, 'update-error');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), ancestor);
    expect(await mainIntegrationSha(repo), isNot(base));
    expect(job.candidate, isNot(ancestor));
    expect(
      File(p.join(repo.path, 'docs', 'feat.md')).existsSync(),
      isFalse,
    );
  });

  test('late tracked edit during lanes aborts promotion and is preserved', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() => repo.delete(recursive: true));
    final base = await mainIntegrationSha(repo);
    final edited = File(p.join(repo.path, 'shared.txt'));
    final job = await _runPromotion(
      repo,
      during: () async {
        await edited.writeAsString('LATE\n');
      },
    );
    expect(job.verdict, 'failed');
    expect(job.reason, startsWith('update-error'));
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(await edited.readAsString(), 'LATE\n');
    expect(File(p.join(repo.path, 'docs', 'feat.md')).existsSync(), isFalse);
    expect(
      await queueTestGitOut(repo.path, ['status', '--porcelain']),
      contains('M shared.txt'),
    );
  });
}
