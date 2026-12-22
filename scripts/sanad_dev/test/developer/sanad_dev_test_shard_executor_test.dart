import 'dart:async';

import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

void main() {
  test('file-shard executor stops starting shards after a failure when '
      'asked', () async {
    final started = <int>[];
    final executor = TestShardExecutor(
      maxConcurrency: 1,
      stopStartingAfterFailure: true,
      runShard: (plan) async {
        started.add(plan.index);
        return const TestQueueShardRetryOutcome(
          passed: false,
          failingFiles: ['bad'],
          summary: 'tests-failed',
        );
      },
    );
    final outcomes = await executor.run([
      for (var index = 0; index < 3; index++)
        TestShardPlan(index: index, label: 's$index', files: ['f$index']),
    ]);
    expect(started, [0]);
    expect(outcomes, hasLength(1));
    expect(outcomes.single.passed, isFalse);
  });

  test(
    'file-shard executor drains a live sibling when a callback throws',
    () async {
      final started = <int>[];
      final siblingStarted = Completer<void>();
      final release = Completer<void>();
      final executor = TestShardExecutor(
        maxConcurrency: 2,
        runShard: (plan) async {
          started.add(plan.index);
          if (plan.index == 0) throw StateError('boom');
          siblingStarted.complete();
          await release.future;
          return const TestQueueShardRetryOutcome(passed: true);
        },
      );
      Object? error;
      final drained = executor
          .run([
            for (var index = 0; index < 3; index++)
              TestShardPlan(index: index, label: 's$index', files: ['f$index']),
          ])
          .then<List<TestQueueShardRetryOutcome>>(
            (value) => value,
            onError: (Object caught) {
              error = caught;
              return const <TestQueueShardRetryOutcome>[];
            },
          );
      var completed = false;
      unawaited(drained.whenComplete(() => completed = true));
      await siblingStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed, isFalse);
      release.complete();
      await drained;
      expect(error, isA<StateError>());
      expect(started, [0, 1]);
    },
  );

  test(
    'file-shard executor overlaps shards up to its cap and drains all',
    () async {
      final started = <int>[];
      final active = <int>{};
      final releases = <int, Completer<void>>{};
      final twoStarted = Completer<void>();
      final threeStarted = Completer<void>();
      var peak = 0;
      final executor = TestShardExecutor(
        maxConcurrency: 2,
        runShard: (plan) async {
          started.add(plan.index);
          active.add(plan.index);
          if (active.length > peak) peak = active.length;
          if (active.length == 2 && !twoStarted.isCompleted)
            twoStarted.complete();
          if (active.length == 2 &&
              started.contains(2) &&
              !threeStarted.isCompleted) {
            threeStarted.complete();
          }
          final release = Completer<void>();
          releases[plan.index] = release;
          await release.future;
          active.remove(plan.index);
          return const TestQueueShardRetryOutcome(passed: true);
        },
      );
      final future = executor.run([
        for (var index = 0; index < 3; index++)
          TestShardPlan(index: index, label: 's$index', files: ['f$index']),
      ]);
      await twoStarted.future;
      expect(started, [0, 1]);
      releases[1]!.complete();
      await threeStarted.future;
      expect(started, [0, 1, 2]);
      expect(peak, 2);
      releases[0]!.complete();
      releases[2]!.complete();
      final outcomes = await future;
      expect(outcomes, hasLength(3));
      expect(active, isEmpty);
    },
  );

  test(
    'file-shard executor returns plan order after out-of-order completion',
    () async {
      final executor = TestShardExecutor(
        maxConcurrency: 3,
        runShard: (plan) async {
          await Future<void>.delayed(Duration(milliseconds: 3 - plan.index));
          return TestQueueShardRetryOutcome(
            passed: true,
            flakes: ['flake-${plan.index}'],
          );
        },
      );
      final outcomes = await executor.run([
        for (var index = 0; index < 3; index++)
          TestShardPlan(index: index, label: 's$index', files: ['f$index']),
      ]);
      expect(outcomes.map((outcome) => outcome.flakes.single), [
        'flake-0',
        'flake-1',
        'flake-2',
      ]);
    },
  );

  test('file-shard executor drains every shard after a failure', () async {
    final started = <int>[];
    final executor = TestShardExecutor(
      maxConcurrency: 1,
      runShard: (plan) async {
        started.add(plan.index);
        return TestQueueShardRetryOutcome(
          passed: plan.index != 0,
          failingFiles: plan.index == 0 ? const ['bad'] : const [],
          summary: plan.index == 0 ? 'tests-failed' : null,
        );
      },
    );
    final outcomes = await executor.run([
      for (var index = 0; index < 3; index++)
        TestShardPlan(index: index, label: 's$index', files: ['f$index']),
    ]);
    expect(started, [0, 1, 2]);
    expect(outcomes.map((outcome) => outcome.passed), [false, true, true]);
  });

  test('file-shard plans skip empty partitions and keep exact coverage', () {
    final plans = buildTestShardPlans(
      partitions: [
        ['test/a_test.dart', 'test/b_test.dart'],
        <String>[],
        ['test/c_test.dart'],
        <String>[],
      ],
      labelPrefix: 'client',
    );
    expect(plans.map((plan) => plan.index), [0, 2]);
    expect(plans.map((plan) => plan.label), [
      'client shard 1/4',
      'client shard 3/4',
    ]);
    expect(plans.expand((plan) => plan.files), [
      'test/a_test.dart',
      'test/b_test.dart',
      'test/c_test.dart',
    ]);
    final excluded = buildTestShardPlans(
      partitions: [
        ['test/a_test.dart', 'test/b_test.dart'],
      ],
      labelPrefix: 'agent',
      excludeFiles: {'test/b_test.dart'},
    );
    expect(excluded.single.files, ['test/a_test.dart']);
    expect(excluded.single.label, 'agent');
    expect(
      buildTestShardPlans(
        partitions: [<String>[], <String>[]],
        labelPrefix: 'client',
      ),
      isEmpty,
    );
  });

  test('file-shard aggregation is deterministic in plan order', () {
    const outcomes = [
      TestQueueShardRetryOutcome(
        passed: false,
        flakes: ['flake-a'],
        failingFiles: ['fail-a'],
        summary: 'tests-failed',
      ),
      TestQueueShardRetryOutcome(passed: true, flakes: ['flake-b']),
      TestQueueShardRetryOutcome(
        passed: false,
        failingFiles: ['fail-c'],
        summary: 'infra-failed',
      ),
    ];
    final aggregate = aggregateTestShardOutcomes(outcomes);
    expect(aggregate.passed, isFalse);
    expect(aggregate.flakes, ['flake-a', 'flake-b']);
    expect(aggregate.failingFiles, ['fail-a', 'fail-c']);
    expect(aggregate.summary, 'tests-failed');
    final reversed = aggregateTestShardOutcomes(outcomes.reversed.toList());
    expect(reversed.flakes, ['flake-b', 'flake-a']);
    expect(reversed.failingFiles, ['fail-c', 'fail-a']);
    expect(reversed.summary, 'infra-failed');
    expect(aggregateTestShardOutcomes(const []).passed, isTrue);
  });
}
