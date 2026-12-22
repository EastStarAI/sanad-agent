import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart';
import 'package:test/test.dart';

import '../support/test_admission_ledger_fixtures.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sanad-admission-ledger-');
  });

  tearDown(() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on Object {
      // Best-effort cleanup of a test-owned fixture.
    }
  });
  test('the ledger root is one user-level directory under the real home', () {
    final resolved = resolveTestAdmissionLedgerRoot({'HOME': root.path});
    expect(
      resolved.directory,
      p.join(root.path, '.sanad', 'dev', 'test-admission'),
    );
    expect(resolved.ledgerFile, p.join(resolved.directory, 'ledger.json'));
    expect(resolved.lockFile, p.join(resolved.directory, 'ledger.lock'));
  });

  test(
    'a granted run holds one durable reservation that release removes',
    () async {
      final admission = admissionLedger(root, costCores: 2, costMemory: 2 * admissionGib);
      final outcome = await admission.admit(
        runId: 'run-1',
        kind: 'runner',
        proposals: const [admissionProposal],
        processGroupId: 4242,
        workMarker: 'marker-1',
      );
      expect(outcome.admitted, isTrue);
      expect(outcome.lease!.cores, 2);
      expect(outcome.lease!.memoryBytes, 2 * admissionGib);
      final entry = (await admission.snapshot()).reservations.single;
      expect(entry.runId, 'run-1');
      expect(entry.kind, 'runner');
      expect(entry.cores, 2);
      expect(entry.memoryBytes, 2 * admissionGib);
      expect(entry.processGroupId, 4242);
      expect(entry.ownerPid, pid);
      expect(entry.ticket, 1);
      expect(await outcome.lease!.release(), isTrue);
      expect(await outcome.lease!.release(), isFalse);
      expect((await admission.snapshot()).reservations, isEmpty);
    },
  );

  test('the ledger is owner-only', () async {
    final admission = admissionLedger(root, );
    final outcome = await admission.admit(
      runId: 'run-1',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(outcome.admitted, isTrue);
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    expect((await FileStat.stat(root.path)).mode & 0x1FF, 0x1C0);
    expect((await FileStat.stat(ledgerRoot.ledgerFile)).mode & 0x1FF, 0x180);
    expect((await FileStat.stat(ledgerRoot.lockFile)).mode & 0x1FF, 0x180);
  });

  test(
    'a run id that already holds a reservation is never double-booked',
    () async {
      final admission = admissionLedger(root, );
      final first = await admission.admit(
        runId: 'same',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      expect(first.admitted, isTrue);
      final second = await admission.admit(
        runId: 'same',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      expect(second.admitted, isFalse);
      expect(second.waitReason, contains('duplicate-run'));
      expect((await admission.snapshot()).reservations, hasLength(1));
    },
  );

  test('a group reservation without marker evidence is refused', () async {
    final admission = admissionLedger(root, );
    await expectLater(
      admission.admit(
        runId: 'unmarked',
        kind: 'runner',
        proposals: const [admissionProposal],
        processGroupId: 4242,
      ),
      throwsA(isA<TestAdmissionLedgerException>()),
    );
    expect((await admission.snapshot()).reservations, isEmpty);
  });

  test(
    'overlapping in-process callers serialize and never over-grant',
    () async {
      final first = admissionLedger(root, costCores: 6);
      final second = admissionLedger(root, costCores: 6);
      final outcomes = await Future.wait([
        first.admit(runId: 'a', kind: 'runner', proposals: const [admissionProposal]),
        second.admit(runId: 'b', kind: 'runner', proposals: const [admissionProposal]),
      ]);
      expect(outcomes.where((outcome) => outcome.admitted), hasLength(1));
      expect((await first.snapshot()).outstanding.cores, 6);
    },
  );

  test('the combined granted total never exceeds the budget', () async {
    final admission = admissionLedger(root, costCores: 3);
    final leases = <TestAdmissionLedgerLease>[];
    while (leases.length <= 10) {
      final outcome = await admission.admit(
        runId: 'run-${leases.length}',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      if (!outcome.admitted) break;
      leases.add(outcome.lease!);
      expect(
        leases.fold(0, (sum, lease) => sum + lease.cores),
        lessThanOrEqualTo(10),
      );
    }
    expect(leases, hasLength(3));
    expect((await admission.snapshot()).outstanding.cores, 9);
    for (final lease in leases) {
      await lease.release();
    }
    expect((await admission.snapshot()).reservations, isEmpty);
  });

  test(
    'the memory budget binds after the reserve and the outstanding charge',
    () async {
      // 16 GiB total with 12 GiB available reserves max(2 GiB, 20%) = 3.2 GiB,
      // leaving 8.8 GiB: two 4 GiB runs fit, a third cannot.
      final admission = admissionLedger(root, costCores: 1, costMemory: 4 * admissionGib);
      expect(
        (await admission.admit(
          runId: 'a',
          kind: 'runner',
          proposals: const [admissionProposal],
        )).admitted,
        isTrue,
      );
      expect(
        (await admission.admit(
          runId: 'b',
          kind: 'runner',
          proposals: const [admissionProposal],
        )).admitted,
        isTrue,
      );
      final third = await admission.admit(
        runId: 'c',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      expect(third.admitted, isFalse);
      expect(third.waitReason, contains('no-capacity'));
    },
  );

  test('a non-head grant never consumes the head reserve', () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    await secureRuntimeAtomicWrite(
      ledgerRoot.directory,
      ledgerRoot.ledgerFile,
      TestAdmissionLedgerDocument(
        nextTicket: 2,
        reservations: const [],
        pending: [
          TestAdmissionLedgerPending(
            ticket: 1,
            runId: 'head',
            kind: 'queue',
            minCores: 8,
            minMemoryBytes: admissionGib,
            requestedAt: DateTime.now(),
          ),
        ],
      ).toJsonString(),
    );
    final big = await admissionLedger(root, 
      costCores: 4,
    ).admit(runId: 'big-runner', kind: 'runner', proposals: const [admissionProposal]);
    expect(big.admitted, isFalse);
    expect(big.waitReason, contains('pending-order'));
    final small = await admissionLedger(root, costCores: 2).admit(
      runId: 'small-runner',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(small.admitted, isTrue);
  });

  test(
    'a retained pending place protects a waiting request until it gives up',
    () async {
      // One workload holds 6 of 10 cores; the waiter needs 6 and is denied.
      final busy = admissionLedger(root, costCores: 6, costMemory: 2 * admissionGib);
      final held = (await busy.admit(
        runId: 'busy',
        kind: 'runner',
        proposals: const [admissionProposal],
      )).lease;
      expect(held, isNotNull);
      addTearDown(() async {
        await held!.release();
      });
      final waiting = admissionLedger(root, costCores: 6, costMemory: 2 * admissionGib);
      final denied = await waiting.admit(
        runId: 'queue-waiter',
        kind: 'queue',
        proposals: const [admissionProposal],
        retainPending: true,
      );
      expect(denied.admitted, isFalse);
      expect(
        (await waiting.snapshot()).pending.map((entry) => entry.runId),
        ['queue-waiter'],
      );
      // Capacity now leaves room for the head and a 3-core request, but not
      // both: the head's place is still held after the denied sample.
      TestAdmissionLedger roomyLedger(int costCores, int costMemory) =>
          admissionLedger(root, cores: 14, costCores: costCores, costMemory: costMemory);
      final jumper = roomyLedger(3, admissionGib);
      final jumped = await jumper.admit(
        runId: 'small-runner',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      expect(jumped.admitted, isFalse);
      expect(jumped.waitReason, contains('pending-order'));
      // A request that does not retain its place leaves none behind.
      expect(
        (await waiting.admit(
          runId: 'leaving',
          kind: 'queue',
          proposals: const [admissionProposal],
        )).admitted,
        isFalse,
      );
      expect(
        (await waiting.snapshot()).pending.map((entry) => entry.runId),
        ['queue-waiter'],
      );
      expect(await waiting.releasePending('queue-waiter'), isTrue);
      expect((await waiting.snapshot()).pending, isEmpty);
      final admitted = await jumper.admit(
        runId: 'small-runner',
        kind: 'runner',
        proposals: const [admissionProposal],
      );
      expect(admitted.admitted, isTrue);
      await admitted.lease!.release();
    },
  );

  test('a queue contender and a third runner both fit or wait', () async {
    final admission = admissionLedger(root, costCores: 3);
    final first = await admission.admit(
      runId: 'r1',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    final second = await admission.admit(
      runId: 'r2',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    final queue = await admission.admit(
      runId: 'q',
      kind: 'queue',
      proposals: const [admissionProposal],
    );
    expect(first.admitted && second.admitted && queue.admitted, isTrue);
    final third = await admission.admit(
      runId: 'r3',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(third.admitted, isFalse);
    await first.lease!.release();
    final retried = await admission.admit(
      runId: 'r3',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(retried.admitted, isTrue);
  });

  test(
    'a queue head is served as soon as the budget reaches its cost',
    () async {
      final blocker = admissionLedger(root, costCores: 9);
      final runner = admissionLedger(root, costCores: 1);
      late final TestAdmissionLedgerLease held;
      final runnerAdmitted = <bool>[];
      var round = 1;
      final queue = admissionLedger(root, 
        costCores: 4,
        retry: const TestAdmissionRetry(attempts: 3, delay: Duration.zero),
        sleep: (_) async {
          if (round > 1) return;
          round++;
          // A stream of small runner grants while the head cannot fit yet.
          for (final runId in ['runner-1', 'runner-2']) {
            runnerAdmitted.add(
              (await runner.admit(
                runId: runId,
                kind: 'runner',
                proposals: const [admissionProposal],
              )).admitted,
            );
          }
          await held.release();
        },
      );
      held = (await blocker.admit(
        runId: 'blocker',
        kind: 'runner',
        proposals: const [admissionProposal],
      )).lease!;
      final outcome = await queue.admit(
        runId: 'queue',
        kind: 'queue',
        proposals: const [admissionProposal],
      );
      expect(outcome.admitted, isTrue);
      expect(outcome.attempts, 2);
      // The runner filled the last free core; the second had nothing left.
      expect(runnerAdmitted, [true, false]);
      await outcome.lease!.release();
    },
  );

}
