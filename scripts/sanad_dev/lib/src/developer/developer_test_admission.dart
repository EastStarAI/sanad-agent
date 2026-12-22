part of '../../sanad_dev_cli.dart';

/// Minimum memory kept out of admission, whichever is larger with
/// [testAdmissionReserveFraction] of physical memory.
const int testAdmissionMinimumReserveBytes = 2 * 1024 * 1024 * 1024;

/// Share of physical memory kept in reserve for the OS and other work.
///
/// The reserve is proportional, not fixed: 20% of 16 GiB is 3,435,973,837
/// bytes (the `memory_reserve` recorded in queue jobs 38/40), and 20% of
/// 8 GiB would be below [testAdmissionMinimumReserveBytes], so small machines
/// keep the 2 GiB floor instead.
const double testAdmissionReserveFraction = 0.20;

/// Provisional lower-bound cost of one client test process.
///
/// Calibrate at the chosen tester concurrency; it is not a guaranteed peak.
const TestAdmissionCost testAdmissionClientCost = TestAdmissionCost(
  kind: 'client',
  cores: 2,
  memoryBytes: 2 * 1024 * 1024 * 1024,
  testerConcurrency: 2,
);

/// Provisional lower-bound cost of one Agent test process.
const TestAdmissionCost testAdmissionAgentCost = TestAdmissionCost(
  kind: 'agent',
  cores: 1,
  memoryBytes: 1536 * 1024 * 1024,
);

/// Default cost table for the two package kinds exercised so far.
const TestAdmissionCostTable testAdmissionDefaultCostTable =
    TestAdmissionCostTable(
      costs: {
        'client': testAdmissionClientCost,
        'agent': testAdmissionAgentCost,
      },
    );

/// Cost table for every queue lane.
///
/// Only the client lane carries the measured multi-worker tester setting;
/// every other lane is charged the conservative Agent lower bound.
final TestAdmissionCostTable testAdmissionQueueCostTable =
    TestAdmissionCostTable(
      costs: {
        for (final lane in testQueueLaneOrder)
          lane: lane == 'client'
              ? testAdmissionClientCost
              : TestAdmissionCost(
                  kind: lane,
                  cores: testAdmissionAgentCost.cores,
                  memoryBytes: testAdmissionAgentCost.memoryBytes,
                ),
      },
    );

/// Cost of one test process of a kind plus the tester concurrency to charge.
class TestAdmissionCost {
  const TestAdmissionCost({
    required this.kind,
    required this.cores,
    required this.memoryBytes,
    this.testerConcurrency = 1,
    this.bounded = true,
  });

  final String kind;
  final int cores;
  final int memoryBytes;

  /// Measured tester setting: workers one run of this kind would start.
  final int testerConcurrency;

  /// False when the cost cannot be bounded; such a kind never takes a grant.
  final bool bounded;

  bool get isUsable =>
      bounded && cores > 0 && memoryBytes > 0 && testerConcurrency > 0;
}

/// Per-kind costs available to one admission decision.
class TestAdmissionCostTable {
  const TestAdmissionCostTable({required this.costs});

  final Map<String, TestAdmissionCost> costs;

  /// Unknown kinds return null: an absent cost is never assumed cheap.
  TestAdmissionCost? costFor(String kind) => costs[kind];
}

/// Resources already promised to outstanding runs, charged in full even when
/// the OS may already reflect part of their usage.
class TestAdmissionReservation {
  const TestAdmissionReservation({this.cores = 0, this.memoryBytes = 0});

  final int cores;
  final int memoryBytes;
}

/// One proposed invocation kind; [testerConcurrency] overrides the table and
/// [ceiling] caps that proposal's admitted runs.
class TestAdmissionProposal {
  const TestAdmissionProposal({
    required this.kind,
    this.testerConcurrency,
    this.ceiling,
  });

  final String kind;
  final int? testerConcurrency;
  final int? ceiling;
}

/// Admitted runs of one kind and the tester concurrency charged to each.
class TestAdmissionGrant {
  const TestAdmissionGrant({
    required this.kind,
    required this.runs,
    required this.testerConcurrency,
    required this.cores,
    required this.memoryBytes,
  });

  final String kind;
  final int runs;
  final int testerConcurrency;
  final int cores;
  final int memoryBytes;

  int get workers => runs * testerConcurrency;
}

/// Pure admission result over one capacity reading.
///
/// A waiting request may sample again; an admitted decision is a grant and is
/// never resized by a later sample.
class TestAdmissionDecision {
  const TestAdmissionDecision({
    required this.grants,
    required this.cpuBudget,
    required this.memoryBudget,
    required this.reservedCores,
    required this.reservedBytes,
    required this.memoryReserveBytes,
    this.waitReason,
  });

  final List<TestAdmissionGrant> grants;
  final int cpuBudget;
  final int memoryBudget;
  final int reservedCores;
  final int reservedBytes;
  final int memoryReserveBytes;

  /// Why nothing (or one proposal) was admitted; null when every proposal fit.
  final String? waitReason;

  bool get admitted => runs > 0;

  int get runs => grants.fold(0, (sum, grant) => sum + grant.runs);

  /// Total test workers admitted across grants.
  int get workers => grants.fold(0, (sum, grant) => sum + grant.workers);

  /// Highest charged tester concurrency; per-grant values are authoritative
  /// when kinds differ.
  int get testerConcurrency => grants.fold(
    0,
    (highest, grant) =>
        grant.testerConcurrency > highest ? grant.testerConcurrency : highest,
  );

  /// Cores charged to admitted grants.
  int get grantedCores => grants.fold(0, (sum, grant) => sum + grant.cores);

  /// Memory bytes charged to admitted grants.
  int get grantedMemoryBytes =>
      grants.fold(0, (sum, grant) => sum + grant.memoryBytes);

  /// Budget left after the grants; logged as the conservative underfill.
  int get underfillCores => cpuBudget - grantedCores;

  int get underfillMemoryBytes => memoryBudget - grantedMemoryBytes;

  /// One bounded diagnostic line, including the full reservation charge and
  /// the granted/underfilled budget.
  String describe() {
    final parts = <String>[
      admitted ? 'granted' : 'waiting',
      'cpu=$cpuBudget',
      'memory=$memoryBudget',
      'memory_reserve=$memoryReserveBytes',
      'reserved_cpu=$reservedCores',
      'reserved_memory=$reservedBytes',
      'granted_cpu=$grantedCores',
      'granted_memory=$grantedMemoryBytes',
      'underfill_cpu=$underfillCores',
      'underfill_memory=$underfillMemoryBytes',
      'runs=$runs',
      'workers=$workers',
      'tester_concurrency=$testerConcurrency',
      if (waitReason != null) 'wait="$waitReason"',
    ];
    return 'admission ${parts.join(' ')}';
  }
}

/// Decides how many runs fit under the admission lock.
///
/// `cpu = max(0, cores - ceil(load) - reservedCores)` and
/// `memory = max(0, available - max(2 GiB, ceil(20% of total)) - reservedBytes)`.
/// Each proposal charges its cost at its tester concurrency; there is no
/// minimum of one run, and unknown, unbounded or malformed costs never take the
/// cheap tier. Mixed proposals are fitted as a sum in order.
TestAdmissionDecision decideTestAdmission({
  required TestQueueSystemCapacity capacity,
  required TestAdmissionCostTable costTable,
  TestAdmissionReservation reservations = const TestAdmissionReservation(),
  required List<TestAdmissionProposal> proposals,
  int? ceiling,
}) {
  final problems = <String>{...capacity.problems};
  if (capacity.loadAverage == null) problems.add('load-average-unavailable');
  if (capacity.freeMemoryBytes == null) {
    problems.add('available-memory-unavailable');
  }
  if (capacity.totalMemoryBytes == null) {
    problems.add('total-memory-unavailable');
  } else if (capacity.totalMemoryBytes! <= 0) {
    problems.add('total-memory-invalid');
  }
  // Level 2 (warning) is not a veto: it holds the machine to one run below.
  final pressureOneRun = capacity.memoryPressureLevel == 2;
  if (capacity.memoryPressureVeto && !pressureOneRun) {
    problems.add('memory-pressure-${capacity.memoryPressureLevel}');
  }

  // Report the real budgets even on a denial: an unknown reading contributes
  // zero, never a fabricated value.
  final cores = capacity.cpuCores < 1 ? 1 : capacity.cpuCores;
  final load = capacity.loadAverage;
  final available = capacity.freeMemoryBytes;
  final total = capacity.totalMemoryBytes;
  final memoryReserve = total == null || total <= 0
      ? 0
      : max(
          testAdmissionMinimumReserveBytes,
          (total * testAdmissionReserveFraction).ceil(),
        );
  final cpuBudget = load == null
      ? 0
      : max(0, cores - load.ceil() - reservations.cores);
  final memoryBudget = available == null || total == null || total <= 0
      ? 0
      : max(0, available - memoryReserve - reservations.memoryBytes);

  TestAdmissionDecision denied(String reason) => TestAdmissionDecision(
    grants: const [],
    cpuBudget: cpuBudget,
    memoryBudget: memoryBudget,
    reservedCores: reservations.cores,
    reservedBytes: reservations.memoryBytes,
    memoryReserveBytes: memoryReserve,
    waitReason: reason,
  );

  if (problems.isNotEmpty) {
    return denied('capacity-unavailable: ${problems.join(', ')}');
  }
  if (cpuBudget == 0) {
    return denied('cpu-exhausted: no core left after load and reservations');
  }
  if (memoryBudget == 0) {
    return denied(
      'memory-exhausted: no memory left after reserve and reservations',
    );
  }
  // The ledger's outstanding reservations are the only run count: another
  // durable reservation means one run is already using the machine.
  if (pressureOneRun &&
      (reservations.cores > 0 || reservations.memoryBytes > 0)) {
    return denied(
      'memory-pressure-2: one run at a time, another run is running',
    );
  }

  var cpuRemaining = cpuBudget;
  var memoryRemaining = memoryBudget;
  // Level 2 admits one run even when the remaining budget fits more.
  int? runsRemaining = pressureOneRun && (ceiling == null || ceiling > 1)
      ? 1
      : ceiling;
  final grants = <TestAdmissionGrant>[];
  final deniedKinds = <String>[];
  for (final proposal in proposals) {
    if (runsRemaining != null && runsRemaining <= 0) {
      deniedKinds.add(
        pressureOneRun
            ? 'memory-pressure-2: one run at a time'
            : 'ceiling-reached:${proposal.kind}',
      );
      continue;
    }
    final cost = costTable.costFor(proposal.kind);
    if (cost == null || !cost.isUsable) {
      deniedKinds.add('unsupported-cost:${proposal.kind}');
      continue;
    }
    final desired = proposal.testerConcurrency ?? cost.testerConcurrency;
    if (desired <= 0) {
      deniedKinds.add('unsupported-cost:${proposal.kind}');
      continue;
    }
    int? cap = runsRemaining;
    final proposalCeiling = proposal.ceiling;
    if (proposalCeiling != null) {
      cap = cap == null ? proposalCeiling : min(cap, proposalCeiling);
    }
    // The measured tester concurrency is charged before admission: one run
    // costs [desired] workers and is never silently downgraded to fit.
    final runCores = cost.cores * desired;
    final runBytes = cost.memoryBytes * desired;
    var runs = min(cpuRemaining ~/ runCores, memoryRemaining ~/ runBytes);
    if (cap != null) runs = min(runs, cap);
    if (runs <= 0) {
      deniedKinds.add('no-capacity:${proposal.kind}');
      continue;
    }
    final grantCores = runs * runCores;
    final grantBytes = runs * runBytes;
    cpuRemaining -= grantCores;
    memoryRemaining -= grantBytes;
    if (runsRemaining != null) runsRemaining -= runs;
    grants.add(
      TestAdmissionGrant(
        kind: proposal.kind,
        runs: runs,
        testerConcurrency: desired,
        cores: grantCores,
        memoryBytes: grantBytes,
      ),
    );
  }

  return TestAdmissionDecision(
    grants: grants,
    cpuBudget: cpuBudget,
    memoryBudget: memoryBudget,
    reservedCores: reservations.cores,
    reservedBytes: reservations.memoryBytes,
    memoryReserveBytes: memoryReserve,
    waitReason: deniedKinds.isEmpty ? null : deniedKinds.join(', '),
  );
}

// Credit is capped at one lease; it does not bound future allocations or time.
int _testAdmissionLandingMemory(
  Iterable<TestAdmissionLedgerEntry> reservations,
) => reservations
    .where((entry) => entry.runId.startsWith(testAdmissionLandingRunIdPrefix))
    .fold(0, (largest, entry) => max(largest, entry.memoryBytes));

/// Bounded retry policy for a waiting admission request.
class TestAdmissionRetry {
  const TestAdmissionRetry({
    this.attempts = 3,
    this.delay = const Duration(seconds: 2),
  });

  final int attempts;
  final Duration delay;
}

/// Documented maximum one waiting admission request may hold the queue.
///
/// Every reason to wait here (memory pressure, load, outstanding reservations,
/// an unreadable probe) is transient, so a request keeps its place and waits
/// instead of failing the job. Past this bound the caller records a `blocked`
/// outcome, never a test failure.
const Duration testQueueAdmissionWaitLimit = Duration(minutes: 10);

/// How often a still-waiting request repeats its notice after the first one.
const Duration testQueueAdmissionNoticeInterval = Duration(seconds: 30);

/// First backoff between admission samples.
const Duration testQueueAdmissionInitialDelay = Duration(seconds: 2);

/// Cap of the exponential admission backoff.
const Duration testQueueAdmissionMaxDelay = Duration(seconds: 30);

const TestAdmissionWaitPolicy _focusedAdmissionWaitPolicy =
    TestAdmissionWaitPolicy(
      initialDelay: Duration(seconds: 1),
      maxDelay: Duration(seconds: 3),
    );

/// Injectable seams and bounds for one waiting admission.
///
/// Tests pass a fake [now] and a [sleep] that advances it, so no test sleeps
/// through the production backoff. A [sleep] that does not advance [now] would
/// spin forever; the two seams always travel together.
class TestAdmissionWaitPolicy {
  const TestAdmissionWaitPolicy({
    this.limit = testQueueAdmissionWaitLimit,
    this.noticeInterval = testQueueAdmissionNoticeInterval,
    this.initialDelay = testQueueAdmissionInitialDelay,
    this.maxDelay = testQueueAdmissionMaxDelay,
    this.sleep,
    this.now,
  });

  final Duration limit;
  final Duration noticeInterval;
  final Duration initialDelay;
  final Duration maxDelay;
  final Future<void> Function(Duration duration)? sleep;
  final DateTime Function()? now;

  Future<void> wait(Duration duration) =>
      (sleep ?? Future<void>.delayed)(duration);

  DateTime clock() => (now ?? DateTime.now)();
}

String _formatAdmissionElapsed(Duration duration) {
  final seconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final minutes = seconds ~/ 60;
  final rest = (seconds % 60).toString().padLeft(2, '0');
  return '${minutes}m${rest}s';
}

/// Waits for admission with a first notice and then periodic ones, up to
/// [TestAdmissionWaitPolicy.limit].
///
/// Returns the admitted value, or null when the documented maximum expired.
/// The null result means `blocked`: the caller must never turn a transient
/// capacity wait into a failed job. [attempt] returns the value when admitted
/// and the current wait reason otherwise.
Future<T?> waitForTestQueueAdmission<T>({
  required FutureOr<({T? value, String? waitReason})> Function() attempt,
  required void Function(String message) log,
  TestAdmissionWaitPolicy policy = const TestAdmissionWaitPolicy(),
}) async {
  final started = policy.clock();
  var delay = policy.initialDelay;
  var nextNotice = Duration.zero;
  while (true) {
    final result = await attempt();
    final value = result.value;
    if (value != null) return value;
    final reason = result.waitReason ?? 'no-capacity';
    final elapsed = policy.clock().difference(started);
    if (elapsed >= policy.limit) {
      log(
        'test admission gave up after ${_formatAdmissionElapsed(elapsed)} '
        '(limit ${_formatAdmissionElapsed(policy.limit)}): $reason',
      );
      return null;
    }
    if (elapsed >= nextNotice) {
      log(
        'test admission waiting ${_formatAdmissionElapsed(elapsed)} of '
        '${_formatAdmissionElapsed(policy.limit)}: $reason',
      );
      nextNotice = elapsed + policy.noticeInterval;
    }
    final remaining = policy.limit - elapsed;
    await policy.wait(delay < remaining ? delay : remaining);
    delay = delay * 2 > policy.maxDelay ? policy.maxDelay : delay * 2;
  }
}

/// Samples until admitted or the bounded attempt count is spent.
///
/// Only a waiting request retries; an admitted decision is returned at once and
/// is never resampled. The caller reports the final wait reason.
Future<TestAdmissionDecision> waitForTestAdmission({
  required TestAdmissionDecision Function() sample,
  TestAdmissionRetry retry = const TestAdmissionRetry(),
  Future<void> Function(Duration duration)? sleep,
}) async {
  var decision = sample();
  for (
    var attempt = 1;
    attempt < retry.attempts && !decision.admitted;
    attempt++
  ) {
    await (sleep ?? Future<void>.delayed)(retry.delay);
    decision = sample();
  }
  return decision;
}
