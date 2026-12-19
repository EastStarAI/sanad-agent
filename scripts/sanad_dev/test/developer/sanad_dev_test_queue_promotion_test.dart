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

test('untracked collision fails without advancing or replacing local file', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() => repo.delete(recursive: true));
    final base = await mainIntegrationSha(repo);
    final local = File(p.join(repo.path, 'docs', 'feat.md'));
    await local.parent.create(recursive: true);
    await local.writeAsString('LOCAL UNTRACKED\n');
    final job = await _runPromotion(repo);
    expect(job.verdict, 'failed');
    expect(job.reason, 'update-error');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(await local.readAsString(), 'LOCAL UNTRACKED\n');
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']),
      base,
    );
  });

  test('ignored collision preserves ignored file and does not promote', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await commitTestQueueChange(
      repo,
      '.gitignore',
      'docs/ignored.txt\n',
      'ignore docs file',
    );
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    final ignored = File(p.join(repo.path, 'docs', 'ignored.txt'));
    await ignored.parent.create(recursive: true);
    await ignored.writeAsString('CANDIDATE\n');
    final added = await queueTestGit(repo.path, ['add', '-f', 'docs/ignored.txt']);
    expect(added.exitCode, 0, reason: added.stderr.toString());
    final commit = await queueTestGit(repo.path, ['commit', '-m', 'track ignored']);
    expect(commit.exitCode, 0, reason: commit.stderr.toString());
    await queueTestGit(repo.path, ['checkout', 'main']);
    final base = await mainIntegrationSha(repo);
    await ignored.parent.create(recursive: true);
    await ignored.writeAsString('LOCAL IGNORED\n');
    final job = await _runPromotion(repo);
    expect(job.verdict, 'failed');
    expect(job.reason, 'update-error');
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(await ignored.readAsString(), 'LOCAL IGNORED\n');
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']),
      base,
    );
  });

  test('non-colliding untracked file survives clean checked-out promotion', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() => repo.delete(recursive: true));
    final keep = File(p.join(repo.path, 'keep.txt'));
    await keep.writeAsString('KEEP\n');
    final job = await _runPromotion(repo);
    expect(job.verdict, 'green');
    expect(job.advanced, isTrue);
    expect(job.targetFastForwardWorktree, p.normalize(repo.path));
    expect(job.targetFastForwarded, isTrue);
    expect(await mainIntegrationSha(repo), job.candidate);
    expect(
      await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']),
      job.candidate,
    );
    expect(await keep.readAsString(), 'KEEP\n');
    expect(
      File(p.join(repo.path, 'docs', 'feat.md')).readAsStringSync(),
      '# feat\n',
    );
    expect(
      await queueTestGitOut(repo.path, ['status', '--porcelain']),
      contains('?? keep.txt'),
    );
  });

  test('index lock failure records update-error without advancing primary main', () async {
    final repo = await _primaryMainRepo();
    addTearDown(() async {
      final lock = File(p.join(repo.path, '.git', 'index.lock'));
      if (lock.existsSync()) lock.deleteSync();
      await repo.delete(recursive: true);
    });
    final base = await mainIntegrationSha(repo);
    final lock = File(p.join(repo.path, '.git', 'index.lock'));
    final job = await _runPromotion(
      repo,
      during: () async {
        await lock.writeAsString('held\n');
      },
    );
    expect(job.verdict, 'failed');
    expect(job.reason, startsWith('update-error'));
    expect(job.advanced, isNot(true));
    expect(await mainIntegrationSha(repo), base);
    expect(await queueTestGitOut(repo.path, ['rev-parse', 'HEAD']), base);
    expect(File(p.join(repo.path, 'docs', 'feat.md')).existsSync(), isFalse);
  });
}
