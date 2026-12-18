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
  test('admission samples capacity once for the whole job', () {
    var reads = 0;
    final admission = TestQueueExecutionAdmission(
      readCapacity: () {
        reads++;
        return reads == 1 ? _idleCapacity : _loadedCapacity;
      },
    );
    final first = admission.resolve();
    final second = admission.resolve();
    expect(reads, 1);
    expect(identical(first, second), isTrue);
    expect(first.concurrency, 4);
    expect(first.useNice, isFalse);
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
    final moderate = chooseTestQueueShardExecution(
      cpuCores: 10,
      loadAverage: 2.8,
      freeMemoryBytes: 16 * 1024 * 1024 * 1024,
      totalMemoryBytes: 32 * 1024 * 1024 * 1024,
    );
    expect(moderate.concurrency, 10);
    expect(moderate.useNice, isFalse);
    expect(testQueueLanesRunConcurrently(moderate), isFalse);
  });

  test('shard listings merge into one union without duplicates', () {
    expect(
      mergeTestQueueShardFiles([
        ['test/a_test.dart', 'test/b_test.dart'],
        ['test/b_test.dart', 'test/c_test.dart'],
        ['test/d_test.dart'],
      ], excludeFiles: {'test/c_test.dart'}),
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
      parseTestQueueNodeTestFailures([
        'test at test/b_test.mjs:3:1',
        'test at test/a_test.mjs:2:1',
      ], files: ['test/a_test.mjs', 'test/b_test.mjs']),
      ['test/a_test.mjs', 'test/b_test.mjs'],
    );
    expect(
      parseTestQueueNodeTestFailures([
        "  location: '/tmp/work/test/b_test.mjs:9:2'",
      ], files: ['test/a_test.mjs', 'test/b_test.mjs']),
      ['test/b_test.mjs'],
    );
  });

  test('supervisor lane runs one node process at admitted concurrency', () async {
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
      capacityReader: () {
        capacityReads++;
        return _idleCapacity;
      },
    );
    expect(outcome.passed, isTrue);
    expect(capacityReads, 1);
    final nodeSteps = logs
        .where((line) => line.startsWith('\$ node --test'))
        .toList();
    expect(nodeSteps, hasLength(1));
    expect(nodeSteps.single, contains('--test-concurrency=4'));
    expect(nodeSteps.single, contains('test/a_test.mjs'));
    expect(nodeSteps.single, contains('test/b_test.mjs'));
  });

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
      capacityReader: () => _idleCapacity,
    );
    expect(outcome.passed, isTrue);
    expect(outcome.flakes.map((flake) => flake.file), [
      'supervisor/test/b_test.mjs',
    ]);
    final nodeSteps = logs
        .where((line) => line.startsWith('\$ node --test'))
        .toList();
    expect(nodeSteps, hasLength(2));
    expect(nodeSteps.first, contains('--test-concurrency=4'));
    expect(nodeSteps.last, contains('node --test test/b_test.mjs'));
  });
}
