import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const _idleCapacity = TestQueueSystemCapacity(
  cpuCores: 4,
  loadAverage: 0.1,
  freeMemoryBytes: 8 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

const _loadedCapacity = TestQueueSystemCapacity(
  cpuCores: 4,
  loadAverage: 12,
  freeMemoryBytes: 8 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

const _grantingCapacity = TestQueueSystemCapacity(
  cpuCores: 10,
  loadAverage: 0.1,
  freeMemoryBytes: 12 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

/// Throwaway admission ledger for in-process lane tests.
///
/// The live ledger under the real user home is never touched: each ledger is
/// rooted in a fresh temp directory that the test removes afterwards.
Future<TestAdmissionLedger> _throwawayLedger({
  TestQueueSystemCapacity Function()? capacity,
  DateTime Function()? now,
}) async {
  final root = await Directory.systemTemp.createTemp('sanad-admission-');
  addTearDown(() => root.delete(recursive: true));
  return TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(root.path),
    readCapacity: capacity ?? () => _idleCapacity,
    retry: const TestAdmissionRetry(attempts: 1),
    sleep: (_) async {},
    now: now,
  );
}

Future<String> _createSupervisorCandidate({required bool flaky}) async {
  final root = await Directory.systemTemp.createTemp('sanad-queue-supervisor-');
  final testDir = Directory(
    p.join(
      root.path,
      '.agent',
      'worktrees',
      'test-queue',
      '.agents',
      'skills',
      'delegate-task-supervisor',
      'test',
    ),
  );
  await testDir.create(recursive: true);
  await File(p.join(testDir.path, 'a_test.mjs')).writeAsString('''
import test from 'node:test';
import assert from 'node:assert';
test('a passes', () => assert.ok(true));
''');
  await File(p.join(testDir.path, 'b_test.mjs')).writeAsString(
    flaky
        ? '''
import test from 'node:test';
import assert from 'node:assert';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
test('b flakes once', () => {
  const marker = fileURLToPath(new URL('./flake.marker', import.meta.url));
  if (!fs.existsSync(marker)) {
    fs.writeFileSync(marker, '1');
    assert.fail('first run');
  }
});
'''
        : '''
import test from 'node:test';
import assert from 'node:assert';
test('b passes', () => assert.ok(true));
''',
  );
  return root.path;
}

void main() {
  test('admission samples capacity once for a granted job', () {
    var reads = 0;
    final admission = TestQueueExecutionAdmission(
      readCapacity: () {
        reads++;
        return reads == 1 ? _grantingCapacity : _loadedCapacity;
      },
    );
    final first = admission.resolve();
    final second = admission.resolve();
    expect(reads, 1);
    expect(identical(first, second), isTrue);
    expect(first.workers, greaterThan(0));
    expect(testQueueShardExecutionFromAdmission(first).useNice, isFalse);
  });

  test('a denied client run is not cached and resamples', () {
    var reads = 0;
    final admission = TestQueueExecutionAdmission(
      readCapacity: () {
        reads++;
        return _idleCapacity;
      },
    );
    expect(admission.resolve().admitted, isFalse);
    expect(admission.resolve().admitted, isFalse);
    expect(reads, 2);
  });

  test('idle admission runs independent lane groups concurrently', () {
    final idle = TestQueueShardExecution(concurrency: 4, nice: 0);
    final loaded = TestQueueShardExecution(concurrency: 1, nice: 10);
    expect(testQueueLanesRunConcurrently(idle), isTrue);
    expect(testQueueLanesRunConcurrently(loaded), isFalse);
    expect(
      testQueueLaneConcurrencyGroups(const [
        'agent',
        'native-stt',
        'supervisor',
        'sanad-dev',
        'docs',
      ]),
      [
        ['agent', 'native-stt'],
        ['supervisor'],
        ['sanad-dev'],
        ['docs'],
      ],
    );
    final groups = testQueueLaneConcurrencyGroups(const [
      'agent',
      'supervisor',
      'sanad-dev',
      'docs',
    ]);
    final budgets = testQueueLaneGroupExecutions(groups, idle);
    expect(budgets.map((budget) => budget.concurrency), [1, 1, 1, 1]);
    final wide = const TestQueueShardExecution(concurrency: 8, nice: 0);
    final wideBudgets = testQueueLaneGroupExecutions(groups, wide);
    expect(wideBudgets.map((budget) => budget.concurrency), [5, 1, 1, 1]);
    // A shared budget never also fans out shards; a lane that owns the whole
    // budget keeps its admitted shard fan-out.
    const fanOut = TestQueueShardExecution(
      concurrency: 8,
      nice: 0,
      shardConcurrency: 4,
    );
    final fanOutBudgets = testQueueLaneGroupExecutions(groups, fanOut);
    expect(fanOutBudgets.map((budget) => budget.shardConcurrency), [1, 1, 1, 1]);
    final solo = testQueueLaneGroupExecutions(const [
      ['agent'],
    ], fanOut);
    expect(solo.single.concurrency, 8);
    expect(solo.single.shardConcurrency, 4);
    final moderate = chooseTestQueueShardExecution(
      cpuCores: 10,
      loadAverage: 2.8,
      freeMemoryBytes: 16 * 1024 * 1024 * 1024,
      totalMemoryBytes: 32 * 1024 * 1024 * 1024,
    );
    expect(moderate.concurrency, 2);
    expect(moderate.useNice, isFalse);
    expect(testQueueLanesRunConcurrently(moderate), isFalse);
  });

  test('shard listings merge into one union without duplicates', () {
    expect(
      mergeTestQueueShardFiles(
        [
          ['test/a_test.dart', 'test/b_test.dart'],
          ['test/b_test.dart', 'test/c_test.dart'],
          ['test/d_test.dart'],
        ],
        excludeFiles: {'test/c_test.dart'},
      ),
      ['test/a_test.dart', 'test/b_test.dart', 'test/d_test.dart'],
    );
  });

  test('supervisor command uses one process and parses node failures', () {
    expect(
      testQueueSupervisorCommand([
        'test/a_test.mjs',
        'test/b_test.mjs',
      ], concurrency: 4),
      [
        'node',
        '--test',
        '--test-concurrency=4',
        'test/a_test.mjs',
        'test/b_test.mjs',
      ],
    );
    expect(
      parseTestQueueNodeTestFailures(
        ['test at test/b_test.mjs:3:1', 'test at test/a_test.mjs:2:1'],
        files: ['test/a_test.mjs', 'test/b_test.mjs'],
      ),
      ['test/a_test.mjs', 'test/b_test.mjs'],
    );
    expect(
      parseTestQueueNodeTestFailures(
        ["  location: '/tmp/work/test/b_test.mjs:9:2'"],
        files: ['test/a_test.mjs', 'test/b_test.mjs'],
      ),
      ['test/b_test.mjs'],
    );
  });

  test(
    'supervisor lane runs one node process at admitted concurrency',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var capacityReads = 0;
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 7,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: await _throwawayLedger(
          capacity: () {
            capacityReads++;
            return _idleCapacity;
          },
        ),
      );
      expect(outcome.passed, isTrue);
      expect(capacityReads, 1);
      final nodeSteps = logs
          .where((line) => line.startsWith('\$ node --test'))
          .toList();
      expect(nodeSteps, hasLength(1));
      expect(nodeSteps.single, contains('--test-concurrency=3'));
      expect(nodeSteps.single, contains('test/a_test.mjs'));
      expect(nodeSteps.single, contains('test/b_test.mjs'));
    },
  );

  test('supervisor failure retries only the failed file as a flake', () async {
    final root = await _createSupervisorCandidate(flaky: true);
    addTearDown(() => Directory(root).delete(recursive: true));
    final context = TestQueueContext(
      workspaceRoot: root,
      primaryRoot: root,
      commonDir: p.join(root, '.git'),
    );
    final logs = <String>[];
    final outcome = await executeTestQueueLanes(
      context: context,
      job: TestQueueJob(
        id: 8,
        branch: 'feat',
        requestedLanes: const ['supervisor'],
        status: 'running',
        enqueuedAt: '',
      ),
      candidateWorktree: context.candidateWorktreePath,
      baseSha: '',
      candidateSha: '',
      lanes: const ['supervisor'],
      log: logs.add,
      admissionLedger: await _throwawayLedger(),
    );
    expect(outcome.passed, isTrue);
    expect(outcome.flakes.map((flake) => flake.file), [
      'supervisor/test/b_test.mjs',
    ]);
    final nodeSteps = logs
        .where((line) => line.startsWith('\$ node --test'))
        .toList();
    expect(nodeSteps, hasLength(2));
    expect(nodeSteps.first, contains('--test-concurrency=3'));
    expect(nodeSteps.last, contains('node --test test/b_test.mjs'));
  });

  // Level 4 (critical) is the level that still refuses everything.
  const criticalCapacity = TestQueueSystemCapacity(
    cpuCores: 10,
    loadAverage: 0.1,
    freeMemoryBytes: 12 * 1024 * 1024 * 1024,
    totalMemoryBytes: 16 * 1024 * 1024 * 1024,
    memoryPressureLevel: 4,
  );

  test(
    'transient memory pressure keeps a queue job waiting instead of failing it',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var clock = DateTime.utc(2026, 12, 22);
      var reads = 0;
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 9,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: await _throwawayLedger(
          capacity: () {
            reads++;
            // Three critical-pressure samples, then pressure clears.
            return reads <= 3 ? criticalCapacity : _idleCapacity;
          },
          now: () => clock,
        ),
        admissionWait: TestAdmissionWaitPolicy(
          sleep: (duration) async => clock = clock.add(duration),
          now: () => clock,
        ),
      );
      expect(outcome.passed, isTrue, reason: logs.join('\n'));
      expect(outcome.blocked, isFalse);
      expect(reads, 4);
      final waits = logs
          .where((line) => line.contains('test admission waiting'))
          .toList();
      expect(waits, isNotEmpty);
      expect(waits.first, contains('memory-pressure-4'));
    },
  );

  test(
    'permanent memory pressure blocks the job at the documented maximum',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var clock = DateTime.utc(2026, 12, 22);
      final ledger = await _throwawayLedger(
        capacity: () => criticalCapacity,
        now: () => clock,
      );
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 10,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: ledger,
        admissionWait: TestAdmissionWaitPolicy(
          limit: const Duration(minutes: 1),
          noticeInterval: const Duration(seconds: 15),
          sleep: (duration) async => clock = clock.add(duration),
          now: () => clock,
        ),
      );
      expect(outcome.passed, isFalse);
      expect(outcome.blocked, isTrue);
      expect(outcome.summary, 'capacity-unavailable');
      // One notice at the first denial and one per notice interval after it.
      expect(
        logs.where((line) => line.contains('test admission waiting')),
        hasLength(2),
      );
      final gaveUp = logs
          .where((line) => line.contains('gave up'))
          .toList();
      expect(gaveUp, hasLength(1));
      expect(gaveUp.single, contains('memory-pressure-4'));
      expect(logs.last, contains('blocking the job instead of failing it'));
      expect(
        (await ledger.snapshot()).pending,
        isEmpty,
        reason: 'a request that gives up at its maximum leaves the order',
      );
    },
  );

}
