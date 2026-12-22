import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const int _mib = 1024 * 1024;
const int _gib = 1024 * _mib;

/// One focused run may be fitted on measured memory alone.
///
/// A landing job's lease is charged in full while available memory already
/// reflects what its shards use, so a short focused run behind it can be
/// denied for minutes. The accepted overcommit is the unused part of one
/// landing lease, for one short run.
void main() {
  late Directory root;
  late int free;
  late double load;
  late int pressure;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sanad-focused-admission-');
    free = 12 * _gib;
    load = 0;
    pressure = 1;
  });

  tearDown(() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on Object {
      // Best-effort cleanup of a test-owned fixture.
    }
  });

  TestAdmissionLedger ledger() => TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(root.path),
    readCapacity: () => TestQueueSystemCapacity(
      cpuCores: 10,
      loadAverage: load,
      freeMemoryBytes: free,
      totalMemoryBytes: 16 * _gib,
      memoryPressureLevel: pressure,
    ),
    costTable: testAdmissionDefaultCostTable,
    retry: const TestAdmissionRetry(attempts: 1),
    sleep: (_) async {},
    probe: (target, {group = false}) => TestAdmissionProcessState.alive,
    escapedWorkProbe: (_) async => TestAdmissionProcessState.gone,
  );

  Future<TestAdmissionLedgerOutcome> ask(
    TestAdmissionLedger admission,
    String runId,
    String kind,
  ) => admission.admit(
    runId: runId,
    kind: kind,
    proposals: [TestAdmissionProposal(kind: kind, ceiling: 1)],
    retainPending: true,
  );

  /// Holds the recorded 4 cores / 4 GiB Client landing lease.
  Future<TestAdmissionLedgerLease> holdLanding(
    TestAdmissionLedger admission,
  ) async {
    final outcome = await ask(admission, 'test-queue-48-123-1', 'client');
    expect(outcome.admitted, isTrue, reason: '${outcome.waitReason}');
    return outcome.lease!;
  }

  /// The recorded sample: 10 cores, 16 GiB, load 2.52, 6.53 GiB available.
  void recordedSample() {
    load = 2.52;
    free = (6.53 * _gib).round();
  }

  test('the recorded sample admits an Agent focused run behind the landing '
      'lease', () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();

    final focused = await ask(admission, 'shared-test-runner-1', 'agent');

    expect(focused.admitted, isTrue, reason: '${focused.waitReason}');
    expect(focused.lease!.memoryBytes, 1536 * _mib);
    expect(focused.lease!.cores, 1);
    // The landing lease is untouched: the exception changes no grant.
    expect(landing.cores, 4);
    expect(landing.memoryBytes, 4 * _gib);
    await focused.lease!.release();
    await landing.release();
  });

  test('a second focused run is not given the same exception', () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();
    final first = await ask(admission, 'shared-test-runner-1', 'agent');
    expect(first.admitted, isTrue, reason: '${first.waitReason}');

    final second = await ask(admission, 'shared-test-runner-2', 'agent');

    expect(second.admitted, isFalse);
    expect(second.waitReason, contains('memory-exhausted'));
    await first.lease!.release();
    await landing.release();
  });

  test('a Client focused run needs more than the recorded sample charges',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();

    // Its measured request is 4 cores / 4 GiB (tester concurrency 2), while
    // the sample leaves 3 cores and 3.33 GiB after the reserve.
    final denied = await ask(admission, 'shared-test-runner-1', 'client');
    expect(denied.admitted, isFalse);
    expect(denied.waitReason, isNotNull);

    // With the sample's load and enough available memory it is admitted.
    load = 0;
    free = 8 * _gib;
    final admitted = await ask(admission, 'shared-test-runner-1', 'client');
    expect(admitted.admitted, isTrue, reason: '${admitted.waitReason}');
    await admitted.lease!.release();
    await landing.release();
  });

  test('a real memory shortage and the pressure veto still deny', () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    load = 2.52;
    free = 3 * _gib; // Below the 3.2 GiB reserve: no budget at all.
    final short = await ask(admission, 'shared-test-runner-1', 'agent');
    expect(short.admitted, isFalse);
    expect(short.waitReason, contains('memory-exhausted'));

    recordedSample();
    pressure = 2;
    final vetoed = await ask(admission, 'shared-test-runner-1', 'agent');
    expect(vetoed.admitted, isFalse);
    expect(vetoed.waitReason, contains('memory-pressure-2'));
    await landing.release();
  });

  test('a landing request gets no exception and is never starved by one',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();
    final focused = await ask(admission, 'shared-test-runner-1', 'agent');
    expect(focused.admitted, isTrue, reason: '${focused.waitReason}');

    final nextLanding = await ask(admission, 'test-queue-49-123-2', 'agent');

    expect(nextLanding.admitted, isFalse);
    expect(nextLanding.waitReason, contains('memory-exhausted'));
    await focused.lease!.release();
    await landing.release();
  });

  test('a denied focused wait samples at 1 s doubling to the 3 s cap',
      () async {
    final start = DateTime.utc(2026, 12, 22);
    var clock = start;
    var samples = 0;
    final sampleAt = <Duration>[];
    final notices = <String>[];
    final admission = TestAdmissionLedger(
      root: TestAdmissionLedgerRoot(root.path),
      readCapacity: () {
        samples += 1;
        sampleAt.add(clock.difference(start));
        return TestQueueSystemCapacity(
          cpuCores: 10,
          loadAverage: 0,
          // Five denials below the reserve, then an idle machine.
          freeMemoryBytes: samples <= 5 ? 3 * _gib : 12 * _gib,
          totalMemoryBytes: 16 * _gib,
        );
      },
      costTable: testAdmissionDefaultCostTable,
      retry: const TestAdmissionRetry(attempts: 1),
      sleep: (_) async {},
    );

    final lease = await admitSharedTestRunnerWorkload(
      ledger: admission,
      runId: 'shared-test-runner-retry',
      packageKind: 'agent',
      now: () => clock,
      sleep: (duration) async => clock = clock.add(duration),
      onWait: (reason) async => notices.add(reason),
    );

    expect(lease, isNotNull);
    expect(sampleAt, const [
      Duration.zero,
      Duration(seconds: 1),
      Duration(seconds: 3),
      Duration(seconds: 6),
      Duration(seconds: 9),
      Duration(seconds: 12),
    ]);
    expect(notices, hasLength(1));
    expect(notices.single, contains('memory-exhausted'));
    await lease!.release();
  });
}
