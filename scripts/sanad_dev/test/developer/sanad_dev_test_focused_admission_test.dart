import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const int _gib = 1024 * 1024 * 1024;
const int _mib = 1024 * 1024;

/// The focused memory exception is conditional and bounded.
///
/// One focused run at a time, and only for one existing test file, may set
/// aside the largest landing lease's memory. It bounds the amount, not the
/// lifetime, and guarantees neither side a fixed wait.
void main() {
  late Directory root;
  late int free;
  late double load;
  late int pressure;
  late int samples;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sanad-focused-admission-');
    free = 12 * _gib;
    load = 0;
    pressure = 1;
    samples = 0;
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
    readCapacity: () {
      samples += 1;
      return TestQueueSystemCapacity(
        cpuCores: 10,
        loadAverage: load,
        freeMemoryBytes: free,
        totalMemoryBytes: 16 * _gib,
        memoryPressureLevel: pressure,
      );
    },
    retry: const TestAdmissionRetry(attempts: 1),
    sleep: (_) async {},
    probe: (target, {group = false}) => TestAdmissionProcessState.alive,
    escapedWorkProbe: (_) async => TestAdmissionProcessState.gone,
  );

  Future<TestAdmissionLedgerOutcome> ask(
    TestAdmissionLedger admission,
    String runId,
    String kind, {
    bool singleFile = true,
    int? testerConcurrency,
  }) => admission.admit(
    runId: runId,
    kind: kind,
    proposals: [
      TestAdmissionProposal(
        kind: kind,
        ceiling: 1,
        testerConcurrency: testerConcurrency,
      ),
    ],
    retainPending: true,
    singleFileRun: singleFile,
  );

  /// Holds the recorded 4 cores / 4 GiB Client landing lease.
  Future<TestAdmissionLedgerLease> holdLanding(
    TestAdmissionLedger admission,
  ) async {
    final outcome = await ask(admission, 'test-queue-48-123-1', 'client');
    expect(outcome.admitted, isTrue, reason: '${outcome.waitReason}');
    return outcome.lease!;
  }

  /// Recorded sample: 10 cores, 16 GiB, load 2.52, 6.53 GiB available.
  void recordedSample() {
    load = 2.52;
    free = (6.53 * _gib).round();
  }

  test('the recorded sample admits one Agent file behind the landing lease',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();

    final focused = await ask(admission, 'shared-test-runner-1', 'agent');

    expect(focused.admitted, isTrue, reason: '${focused.waitReason}');
    expect(focused.lease!.cores, 1);
    expect(focused.lease!.memoryBytes, 1536 * _mib);
    // The landing lease is untouched: the exception changes no grant.
    expect(landing.cores, 4);
    expect(landing.memoryBytes, 4 * _gib);
    await focused.lease!.release();
    await landing.release();
  });

  test('one Agent file and one Client file are admitted on the first sample',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();

    for (final (kind, concurrency) in [('agent', null), ('client', 1)]) {
      samples = 0;
      final outcome = await ask(
        admission,
        'shared-test-runner-$kind',
        kind,
        testerConcurrency: concurrency,
      );
      expect(outcome.admitted, isTrue, reason: '$kind: ${outcome.waitReason}');
      expect(samples, 1, reason: '$kind must not need a second sample');
      await outcome.lease!.release();
    }
    await landing.release();
  });

  test('a second focused run gets no credit', () async {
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

  test('a Client suite keeps the two-worker charge and gets no exception',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    recordedSample();

    final suite = await ask(
      admission,
      'shared-test-runner-1',
      'client',
      singleFile: false,
    );

    expect(suite.admitted, isFalse);
    expect(suite.waitReason, contains('memory-exhausted'));
    await landing.release();
  });

  test('a real shortage and the pressure rule still deny', () async {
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

  test('an unfittable head never blocks, a fitting one is preserved', () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    load = 0;
    free = (7.3 * _gib).round();
    // A landing head has 0.10 GiB after charges, so it cannot fit at all.
    final head = await ask(
      admission,
      'test-queue-49-123-2',
      'client',
      singleFile: false,
    );
    expect(head.admitted, isFalse);
    final focused = await ask(admission, 'shared-test-runner-1', 'agent');
    expect(focused.admitted, isTrue, reason: '${focused.waitReason}');
    await focused.lease!.release();

    // At 11.30 GiB the 4 GiB head fits, but not after a 1.5 GiB grant.
    free = (11.3 * _gib).round();
    final preserved = await ask(admission, 'shared-test-runner-2', 'agent');
    expect(preserved.admitted, isFalse);
    expect(preserved.waitReason, contains('pending-order'));
    await landing.release();
  });

  test('a landing grant must preserve a fitting landing head', () async {
    final admission = ledger();
    free = 4 * _gib;
    final head = await ask(
      admission, 'test-queue-head', 'client', singleFile: false,
    );
    expect(head.admitted, isFalse);

    free = (7.3 * _gib).round();
    final newcomer = await ask(
      admission, 'test-queue-new', 'agent', singleFile: false,
    );
    expect(newcomer.waitReason, contains('pending-order'));
  });

  test('a focused head keeps its credit only while no grant takes it',
      () async {
    final admission = ledger();
    final landing = await holdLanding(admission);
    load = 0;
    free = 5 * _gib; // The one-file head cannot fit yet: 1.80 GiB left.
    final head = await ask(
      admission,
      'shared-test-runner-head',
      'client',
      testerConcurrency: 1,
    );
    expect(head.admitted, isFalse);

    free = (8.2 * _gib).round(); // It fits now with the exception: 5.00 GiB.
    final blocked = await ask(admission, 'shared-test-runner-1', 'agent');

    expect(blocked.admitted, isFalse);
    expect(blocked.waitReason, contains('pending-order'));
    await landing.release();
  });
}
