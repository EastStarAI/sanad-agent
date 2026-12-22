import 'dart:convert';
import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

import '../support/test_queue_runner_repo.dart';

Future<Map<String, dynamic>> _readRaw(String path) async {
  return jsonDecode(await File(path).readAsString()) as Map<String, dynamic>;
}

Future<void> _writeRaw(String path, Map<String, dynamic> json) async {
  await File(path).parent.create(recursive: true);
  await File(path).writeAsString(jsonEncode(json));
}

/// Mirrors the legacy main worker's claim scan: only `jobs/*.json` with
/// `status == queued` in the old namespace.
Future<List<Map<String, dynamic>>> _legacyQueuedRecords(
  TestQueueContext context,
) async {
  final directory = Directory(context.legacyJobsDir);
  if (!await directory.exists()) return const [];
  final queued = <Map<String, dynamic>>[];
  await for (final entity in directory.list()) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    final decoded = jsonDecode(await entity.readAsString());
    if (decoded is Map && decoded['status'] == 'queued') {
      queued.add(Map<String, dynamic>.from(decoded));
    }
  }
  return queued;
}

void main() {
  test('new protocol jobs are invisible to the legacy worker namespace', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final job = await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
    );

    expect(context.jobsDir, isNot(context.legacyJobsDir));
    expect(
      File(context.jobPathFor(job.id)).path,
      startsWith('${context.jobsDir}${Platform.pathSeparator}'),
    );
    expect(
      File(context.legacyJobPathFor(job.id)).existsSync(),
      isFalse,
    );
    expect(await _legacyQueuedRecords(context), isEmpty);
  });

  test('legacy pending record is blocked without retargeting or marker rewrite', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final legacyPath = context.legacyJobPathFor(7);
    await _writeRaw(legacyPath, {
      'id': 7,
      'branch': 'feat',
      'requested_lanes': ['docs'],
      'status': 'queued',
      'enqueued_at': '2026-01-01T00:00:00Z',
      'custom_protocol_marker': 'legacy-v1',
    });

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
    );

    expect(job, isNull);
    expect(laneCalls, 0);
    final raw = await _readRaw(legacyPath);
    expect(raw['status'], 'done');
    expect(raw['verdict'], 'rejected');
    expect(raw['reason'], 'legacy-protocol');
    expect(raw.containsKey('target_branch'), isFalse);
    expect(raw.containsKey('job_version'), isFalse);
    expect(raw.containsKey('advance_mode'), isFalse);
    expect(raw.containsKey('no_advance'), isFalse);
    expect(raw['custom_protocol_marker'], 'legacy-v1');
    expect(raw['branch'], 'feat');
    expect(await mainIntegrationSha(repo), base);
    expect(Directory(context.candidateWorktreePath).existsSync(), isFalse);
    expect(await _legacyQueuedRecords(context), isEmpty);
  });

  test('incomplete current record rejects before candidate work and preserves markers', () async {
    final repo = await createTestQueueRepo();
    addTearDown(() => repo.delete(recursive: true));
    await queueTestGit(repo.path, ['checkout', '-b', 'feat']);
    await commitTestQueueChange(repo, 'docs/feat.md', '# feat\n', 'docs');
    await detachTestQueueIntegration(repo);
    final base = await mainIntegrationSha(repo);
    final context = await resolveTestQueueContext(callerDirectory: repo.path);
    final queued = await enqueueTestQueueJob(
      context,
      branch: 'feat',
      requestedLanes: const ['docs'],
      noAdvance: true,
    );
    final raw = await _readRaw(context.jobPathFor(queued.id));
    expect(raw['job_version'], testQueueJobSchemaVersion);
    expect(raw['advance_mode'], 'no-advance');
    raw.remove('no_advance');
    await _writeRaw(context.jobPathFor(queued.id), raw);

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
    );

    expect(laneCalls, 0);
    expect(job, isNotNull);
    expect(job!.verdict, 'failed');
    expect(job.reason, startsWith('unsupported-job:'));
    expect(job.reason, contains('no_advance'));
    expect(job.advanced, isNot(true));
    expect(job.candidate, isNull);
    expect(await mainIntegrationSha(repo), base);
    expect(Directory(context.candidateWorktreePath).existsSync(), isFalse);
    final rejected = await _readRaw(context.jobPathFor(queued.id));
    expect(rejected['status'], 'done');
    expect(rejected['verdict'], 'failed');
    expect(rejected['job_version'], testQueueJobSchemaVersion);
    expect(rejected['advance_mode'], 'no-advance');
    expect(rejected['target_branch'], 'main');
    expect(rejected.containsKey('no_advance'), isFalse);
  });

  test('protocol validator rejects every missing marker', () {
    expect(
      testQueueUnsupportedJobReason({'advance_mode': 'advance'}),
      isNotNull,
    );
    expect(
      testQueueUnsupportedJobReason({
        'job_version': testQueueJobSchemaVersion,
        'advance_mode': 'advance',
        'no_advance': false,
      }),
      isNotNull,
    );
    expect(
      testQueueUnsupportedJobReason({
        'job_version': testQueueJobSchemaVersion,
        'advance_mode': 'no-advance',
        'target_branch': 'main',
      }),
      isNotNull,
    );
    expect(
      testQueueUnsupportedJobReason({
        'job_version': testQueueJobSchemaVersion,
        'advance_mode': 'no-advance',
        'no_advance': true,
        'target_branch': '',
      }),
      isNotNull,
    );
  });
}
