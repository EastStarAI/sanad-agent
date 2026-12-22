part of '../../sanad_dev_cli.dart';

/// Where a memory-headroom sample came from.
enum TestQueueMemorySource { unknown, linuxMemAvailable, macosReclaimable }

/// One pre-start capacity sample.
///
/// Unknown values stay `null` with a recorded problem; they are never
/// defaulted to zero or to an idle machine. [loadAverage] is lagging demand,
/// not an exact core meter.
class TestQueueSystemCapacity {
  const TestQueueSystemCapacity({
    required this.cpuCores,
    required this.loadAverage,
    required this.freeMemoryBytes,
    required this.totalMemoryBytes,
    this.memorySource = TestQueueMemorySource.unknown,
    this.memoryPressureLevel,
    this.problems = const <String>[],
  });

  final int cpuCores;
  final double? loadAverage;
  final int? freeMemoryBytes;
  final int? totalMemoryBytes;
  final TestQueueMemorySource memorySource;

  /// macOS `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning,
  /// 4 critical. Pressure may veto admission even with nominal free pages.
  final int? memoryPressureLevel;
  final List<String> problems;

  bool get memoryPressureVeto => (memoryPressureLevel ?? 1) > 1;

  bool get hasUsableReading =>
      problems.isEmpty &&
      loadAverage != null &&
      freeMemoryBytes != null &&
      totalMemoryBytes != null &&
      totalMemoryBytes! > 0;
}

/// Parses the first field of a load-average line.
///
/// Accepts Linux `/proc/loadavg` (`2.50 1.00 0.50 ...`) and the braced macOS
/// `sysctl -n vm.loadavg` form (`{ 3.97 4.20 3.44 }`). Malformed or negative
/// input is unknown, not zero.
double? parseLoadAverage(String text) {
  var body = text.trim();
  if (body.startsWith('{')) body = body.substring(1).trim();
  if (body.endsWith('}')) body = body.substring(0, body.length - 1).trim();
  if (body.isEmpty) return null;
  final first = body.split(RegExp(r'\s+')).first;
  final value = double.tryParse(first);
  if (value == null || value.isNaN || value.isInfinite || value < 0) {
    return null;
  }
  return value;
}

/// Reads `MemTotal` and `MemAvailable` from `/proc/meminfo`.
///
/// A missing or malformed line is `null`; the reader never substitutes zero.
({int? total, int? available}) parseLinuxMeminfo(String text) {
  int? read(String key) {
    final match = RegExp(
      '^$key:\\s*(\\d+)\\s*kB\\s*\$',
      multiLine: true,
    ).firstMatch(text);
    final kb = int.tryParse(match?.group(1) ?? '');
    if (kb == null || kb < 0) return null;
    return kb * 1024;
  }

  return (total: read('MemTotal'), available: read('MemAvailable'));
}

/// Conservative macOS headroom floor: validated free + inactive pages at the
/// page size `vm_stat` reports.
///
/// The page size is required (never guessed) and both page counts must exist.
/// This is only the floor of [macOsAvailableMemoryBytes]: purgeable pages are
/// not added because they may overlap the inactive queue.
int? parseMacOsVmStatHeadroom(String text) {
  final pageSizeMatch = RegExp(r'page size of (\d+) bytes').firstMatch(text);
  final pageSize = int.tryParse(pageSizeMatch?.group(1) ?? '');
  if (pageSize == null || pageSize <= 0) return null;
  int? pages(String label) {
    final match = RegExp('$label:\\s+(\\d+)').firstMatch(text);
    return int.tryParse(match?.group(1) ?? '');
  }

  final free = pages('Pages free');
  final inactive = pages('Pages inactive');
  if (free == null || inactive == null) return null;
  return (free + inactive) * pageSize;
}

/// Parses `kern.memorystatus_vm_pressure_level`; malformed input is unknown.
int? parseMacOsMemoryPressureLevel(String text) {
  final value = int.tryParse(text.trim());
  if (value == null || value < 0) return null;
  return value;
}

/// Parses `kern.memorystatus_level`: the kernel's available-memory
/// percentage, printed by `memory_pressure(8)` as
/// "System-wide memory free percentage". Malformed or out-of-range input is
/// unknown.
int? parseMacOsMemoryStatusLevel(String text) {
  final value = int.tryParse(text.trim());
  if (value == null || value < 0 || value > 100) return null;
  return value;
}

/// macOS available memory for admission: the kernel's reclaimable-aware
/// figure, never below the validated `vm_stat` floor.
///
/// The kernel computes `kern.memorystatus_level` as
/// `memorystatus_available_pages * 100 / total_pages`, where on macOS the
/// available pages are `active + inactive + free + speculative`
/// (`AVAILABLE_NON_COMPRESSED_MEMORY` in `osfmk/vm/vm_page.h`, applied by
/// `vm_pressure_response` in `osfmk/vm/vm_pageout.c`); `memory_pressure(8)`
/// prints that level. The level is an integer percentage refreshed by pageout
/// activity, so the byte-precise free + inactive sum from `vm_stat` stays as a
/// floor: a stale-low level can only fall back to it, and a missing level uses
/// it entirely. A missing `vm_stat` reading stays unknown; the level alone is
/// never accepted as a validated sample.
int? macOsAvailableMemoryBytes({
  required int? vmStatHeadroomBytes,
  required int? memoryStatusLevel,
  required int? totalMemoryBytes,
}) {
  if (vmStatHeadroomBytes == null) return null;
  final level = memoryStatusLevel;
  final total = totalMemoryBytes;
  if (level == null || level < 0 || total == null || total <= 0) {
    return vmStatHeadroomBytes;
  }
  final levelBytes = total * level ~/ 100;
  return max(vmStatHeadroomBytes, levelBytes);
}

/// Samples machine capacity for admission decisions.
///
/// Linux uses `/proc/loadavg` and `MemAvailable`; macOS uses `vm.loadavg`,
/// `hw.memsize`, [macOsAvailableMemoryBytes] (the kernel's available-memory
/// level over the validated free + inactive floor) and the memory-pressure
/// level as a separate veto. A failed, missing or malformed required probe
/// records a problem and leaves the value null so admission fails closed with
/// a clear reason and bounded retry; a missing optional level only falls back
/// to the floor.
TestQueueSystemCapacity readTestQueueSystemCapacity() {
  final cores = Platform.numberOfProcessors < 1
      ? 1
      : Platform.numberOfProcessors;
  double? load;
  int? freeMemory;
  int? totalMemory;
  var memorySource = TestQueueMemorySource.unknown;
  int? pressure;
  final problems = <String>[];
  try {
    if (Platform.isLinux) {
      final loadFile = File('/proc/loadavg');
      if (loadFile.existsSync()) {
        load = parseLoadAverage(loadFile.readAsStringSync());
      }
      if (load == null) problems.add('load-average-unavailable');
      final memFile = File('/proc/meminfo');
      if (memFile.existsSync()) {
        final meminfo = parseLinuxMeminfo(memFile.readAsStringSync());
        totalMemory = meminfo.total;
        freeMemory = meminfo.available;
        if (freeMemory != null) {
          memorySource = TestQueueMemorySource.linuxMemAvailable;
        }
      }
      if (totalMemory == null) problems.add('total-memory-unavailable');
      if (freeMemory == null) problems.add('available-memory-unavailable');
    } else if (Platform.isMacOS) {
      final loadResult = Process.runSync('sysctl', ['-n', 'vm.loadavg']);
      if (loadResult.exitCode == 0) {
        load = parseLoadAverage(loadResult.stdout.toString());
      }
      if (load == null) problems.add('load-average-unavailable');

      final totalResult = Process.runSync('sysctl', ['-n', 'hw.memsize']);
      if (totalResult.exitCode == 0) {
        final parsed = int.tryParse(totalResult.stdout.toString().trim());
        if (parsed != null && parsed > 0) totalMemory = parsed;
      }
      if (totalMemory == null) problems.add('total-memory-unavailable');

      final vmStat = Process.runSync('vm_stat', const []);
      final vmStatHeadroom = vmStat.exitCode == 0
          ? parseMacOsVmStatHeadroom(vmStat.stdout.toString())
          : null;
      // The kernel's own available-memory percentage. It is optional: the
      // validated vm_stat floor remains a usable reading without it.
      int? memoryLevel;
      final levelResult = Process.runSync('sysctl', [
        '-n',
        'kern.memorystatus_level',
      ]);
      if (levelResult.exitCode == 0) {
        memoryLevel = parseMacOsMemoryStatusLevel(
          levelResult.stdout.toString(),
        );
      }
      freeMemory = macOsAvailableMemoryBytes(
        vmStatHeadroomBytes: vmStatHeadroom,
        memoryStatusLevel: memoryLevel,
        totalMemoryBytes: totalMemory,
      );
      if (freeMemory != null) {
        memorySource = TestQueueMemorySource.macosReclaimable;
      }
      if (freeMemory == null) problems.add('free-memory-unavailable');

      final pressureResult = Process.runSync('sysctl', [
        '-n',
        'kern.memorystatus_vm_pressure_level',
      ]);
      if (pressureResult.exitCode == 0) {
        pressure = parseMacOsMemoryPressureLevel(
          pressureResult.stdout.toString(),
        );
      }
      if (pressure == null) problems.add('memory-pressure-unavailable');
    } else {
      problems.add('unsupported-platform');
    }
  } on Object {
    problems.add('probe-failed');
  }
  return TestQueueSystemCapacity(
    cpuCores: cores,
    loadAverage: load,
    freeMemoryBytes: freeMemory,
    totalMemoryBytes: totalMemory,
    memorySource: memorySource,
    memoryPressureLevel: pressure,
    problems: problems,
  );
}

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
  if (capacity.memoryPressureVeto) {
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

  var cpuRemaining = cpuBudget;
  var memoryRemaining = memoryBudget;
  int? runsRemaining = ceiling;
  final grants = <TestAdmissionGrant>[];
  final deniedKinds = <String>[];
  for (final proposal in proposals) {
    if (runsRemaining != null && runsRemaining <= 0) {
      deniedKinds.add('ceiling-reached:${proposal.kind}');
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

/// Outstanding charges seen by one request, with at most one focused exception.
///
/// A landing job keeps its lease while its shards run, and available memory
/// already reflects what those shards use. Charging the whole lease again can
/// deny a short focused run that fits. One focused run at a time - no other
/// focused reservation exists - may set aside the memory of at most one landing
/// lease. Its cores, the reserve, every other reservation and the landing grant
/// stay unchanged, so the accepted overcommit is the unused part of that lease
/// for one short run.
TestAdmissionReservation testAdmissionChargedReservations({
  required Iterable<TestAdmissionLedgerEntry> reservations,
  required String runId,
}) {
  var cores = 0;
  var memoryBytes = 0;
  for (final entry in reservations) {
    cores += entry.cores;
    memoryBytes += entry.memoryBytes;
  }
  final outstanding = TestAdmissionReservation(
    cores: cores,
    memoryBytes: memoryBytes,
  );
  if (!runId.startsWith(testAdmissionFocusedRunIdPrefix)) return outstanding;
  if (reservations.any(
    (entry) => entry.runId.startsWith(testAdmissionFocusedRunIdPrefix),
  )) {
    return outstanding;
  }
  var landingMemory = 0;
  for (final entry in reservations) {
    if (!entry.runId.startsWith(testAdmissionLandingRunIdPrefix)) continue;
    if (entry.memoryBytes > landingMemory) landingMemory = entry.memoryBytes;
  }
  if (landingMemory == 0) return outstanding;
  return TestAdmissionReservation(
    cores: cores,
    memoryBytes: max(0, memoryBytes - landingMemory),
  );
}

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

/// Wait policy of one focused shared-runner run.
///
/// A focused run is short and may wait behind a landing job's lease, so it
/// samples on a 1 s to 3 s ladder instead of the queue's 2 s to 30 s one while
/// keeping its pending ticket for fairness.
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

  /// This policy with the given clock and sleep seams replaced.
  ///
  /// Lets a test drive the real caller's delays without reconstructing them.
  TestAdmissionWaitPolicy withSeams({
    DateTime Function()? now,
    Future<void> Function(Duration duration)? sleep,
  }) => TestAdmissionWaitPolicy(
    limit: limit,
    noticeInterval: noticeInterval,
    initialDelay: initialDelay,
    maxDelay: maxDelay,
    sleep: sleep ?? this.sleep,
    now: now ?? this.now,
  );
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
