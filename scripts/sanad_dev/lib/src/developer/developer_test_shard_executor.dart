part of '../../sanad_dev_cli.dart';

/// One planned shard invocation: a stable index, a display label, and the
/// exact test files it owns.
class TestShardPlan {
  const TestShardPlan({
    required this.index,
    required this.label,
    required this.files,
  });

  final int index;
  final String label;
  final List<String> files;
}

/// Builds one plan per non-empty file partition.
///
/// The partition count is a caller input bounded by eligible files, never a
/// fixed machine constant: an empty partition is skipped so it can never
/// invoke the test binary. Every eligible file appears in exactly one plan
/// when the partitions are disjoint, as `scripts/ci/list_test_shard.sh`
/// produces them.
List<TestShardPlan> buildTestShardPlans({
  required List<List<String>> partitions,
  required String labelPrefix,
  Set<String> excludeFiles = const {},
}) {
  final plans = <TestShardPlan>[];
  for (var index = 0; index < partitions.length; index++) {
    final files = partitions[index]
        .where((file) => !excludeFiles.contains(file))
        .toList();
    if (files.isEmpty) continue;
    plans.add(
      TestShardPlan(
        index: index,
        label: partitions.length == 1
            ? labelPrefix
            : '$labelPrefix shard ${index + 1}/${partitions.length}',
        files: files,
      ),
    );
  }
  return plans;
}

/// Runs planned shards with a hard fan-out cap and a full drain.
///
/// At most [maxConcurrency] shards are active at any instant. Every started
/// shard is awaited before [run] returns, even after a failure, so cleanup can
/// never race a live child. Outcomes are returned in plan order, independent
/// of completion order.
class TestShardExecutor {
  TestShardExecutor({
    required int maxConcurrency,
    required this.runShard,
  }) : maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency;

  final int maxConcurrency;
  final Future<TestQueueShardRetryOutcome> Function(TestShardPlan plan)
  runShard;

  Future<List<TestQueueShardRetryOutcome>> run(List<TestShardPlan> plans) async {
    if (plans.isEmpty) return const [];
    final outcomes = List<TestQueueShardRetryOutcome?>.filled(
      plans.length,
      null,
    );
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= plans.length) return;
        outcomes[index] = await runShard(plans[index]);
      }
    }

    final workers = <Future<void>>[];
    final count = maxConcurrency < plans.length
        ? maxConcurrency
        : plans.length;
    for (var index = 0; index < count; index++) {
      workers.add(worker());
    }
    await Future.wait(workers);
    return [for (final outcome in outcomes) outcome!];
  }
}

/// Merges shard outcomes in plan order.
///
/// The first failing plan in input order owns the summary, so the verdict is
/// deterministic even when shards finish out of order.
TestQueueShardRetryOutcome aggregateTestShardOutcomes(
  List<TestQueueShardRetryOutcome> outcomes,
) {
  final flakes = <String>[];
  final failingFiles = <String>[];
  String? summary;
  var passed = true;
  for (final outcome in outcomes) {
    flakes.addAll(outcome.flakes);
    failingFiles.addAll(outcome.failingFiles);
    if (outcome.passed) continue;
    passed = false;
    summary ??= outcome.summary ?? 'tests-failed';
  }
  return TestQueueShardRetryOutcome(
    passed: passed,
    flakes: flakes,
    failingFiles: failingFiles,
    summary: passed ? null : summary,
  );
}
