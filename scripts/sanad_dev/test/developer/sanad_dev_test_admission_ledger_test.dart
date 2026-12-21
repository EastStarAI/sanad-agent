import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart';
import 'package:test/test.dart';

const int _gib = 1024 * 1024 * 1024;

const TestAdmissionProposal _proposal = TestAdmissionProposal(
  kind: 'probe',
  ceiling: 1,
);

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

  TestAdmissionLedger ledger({
    int cores = 10,
    double load = 0,
    int free = 12 * _gib,
    int total = 16 * _gib,
    int costCores = 1,
    int costMemory = _gib,
    int costConcurrency = 1,
    TestAdmissionRetry retry = const TestAdmissionRetry(
      attempts: 1,
      delay: Duration.zero,
    ),
    Future<void> Function(Duration duration)? sleep,
    DateTime Function()? now,
    TestAdmissionProcessProbe? probe,
    TestAdmissionEscapedWorkProbe? escapedWorkProbe,
  }) => TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(root.path),
    readCapacity: () => TestQueueSystemCapacity(
      cpuCores: cores,
      loadAverage: load,
      freeMemoryBytes: free,
      totalMemoryBytes: total,
    ),
    costTable: TestAdmissionCostTable(
      costs: {
        'probe': TestAdmissionCost(
          kind: 'probe',
          cores: costCores,
          memoryBytes: costMemory,
          testerConcurrency: costConcurrency,
        ),
      },
    ),
    retry: retry,
    sleep: sleep ?? (_) async {},
    now: now,
    probe:
        probe ?? (target, {group = false}) => TestAdmissionProcessState.alive,
    escapedWorkProbe:
        escapedWorkProbe ?? (_) async => TestAdmissionProcessState.gone,
  );

  Future<List<String>> reservationIds(TestAdmissionLedger admission) async =>
      (await admission.snapshot()).reservations
          .map((entry) => entry.runId)
          .toList();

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
      final admission = ledger(costCores: 2, costMemory: 2 * _gib);
      final outcome = await admission.admit(
        runId: 'run-1',
        kind: 'runner',
        proposals: const [_proposal],
        processGroupId: 4242,
        workMarker: 'marker-1',
      );
      expect(outcome.admitted, isTrue);
      expect(outcome.lease!.cores, 2);
      expect(outcome.lease!.memoryBytes, 2 * _gib);
      final entry = (await admission.snapshot()).reservations.single;
      expect(entry.runId, 'run-1');
      expect(entry.kind, 'runner');
      expect(entry.cores, 2);
      expect(entry.memoryBytes, 2 * _gib);
      expect(entry.processGroupId, 4242);
      expect(entry.ownerPid, pid);
      expect(entry.ticket, 1);
      expect(await outcome.lease!.release(), isTrue);
      expect(await outcome.lease!.release(), isFalse);
      expect((await admission.snapshot()).reservations, isEmpty);
    },
  );

  test('the ledger is owner-only', () async {
    final admission = ledger();
    final outcome = await admission.admit(
      runId: 'run-1',
      kind: 'runner',
      proposals: const [_proposal],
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
      final admission = ledger();
      final first = await admission.admit(
        runId: 'same',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(first.admitted, isTrue);
      final second = await admission.admit(
        runId: 'same',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(second.admitted, isFalse);
      expect(second.waitReason, contains('duplicate-run'));
      expect((await admission.snapshot()).reservations, hasLength(1));
    },
  );

  test('a group reservation without marker evidence is refused', () async {
    final admission = ledger();
    await expectLater(
      admission.admit(
        runId: 'unmarked',
        kind: 'runner',
        proposals: const [_proposal],
        processGroupId: 4242,
      ),
      throwsA(isA<TestAdmissionLedgerException>()),
    );
    expect((await admission.snapshot()).reservations, isEmpty);
  });

  test(
    'overlapping in-process callers serialize and never over-grant',
    () async {
      final first = ledger(costCores: 6);
      final second = ledger(costCores: 6);
      final outcomes = await Future.wait([
        first.admit(runId: 'a', kind: 'runner', proposals: const [_proposal]),
        second.admit(runId: 'b', kind: 'runner', proposals: const [_proposal]),
      ]);
      expect(outcomes.where((outcome) => outcome.admitted), hasLength(1));
      expect((await first.snapshot()).outstanding.cores, 6);
    },
  );

  test('the combined granted total never exceeds the budget', () async {
    final admission = ledger(costCores: 3);
    final leases = <TestAdmissionLedgerLease>[];
    while (leases.length <= 10) {
      final outcome = await admission.admit(
        runId: 'run-${leases.length}',
        kind: 'runner',
        proposals: const [_proposal],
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
      final admission = ledger(costCores: 1, costMemory: 4 * _gib);
      expect(
        (await admission.admit(
          runId: 'a',
          kind: 'runner',
          proposals: const [_proposal],
        )).admitted,
        isTrue,
      );
      expect(
        (await admission.admit(
          runId: 'b',
          kind: 'runner',
          proposals: const [_proposal],
        )).admitted,
        isTrue,
      );
      final third = await admission.admit(
        runId: 'c',
        kind: 'runner',
        proposals: const [_proposal],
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
            minMemoryBytes: _gib,
            requestedAt: DateTime.now(),
          ),
        ],
      ).toJsonString(),
    );
    final big = await ledger(
      costCores: 4,
    ).admit(runId: 'big-runner', kind: 'runner', proposals: const [_proposal]);
    expect(big.admitted, isFalse);
    expect(big.waitReason, contains('pending-order'));
    final small = await ledger(costCores: 2).admit(
      runId: 'small-runner',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(small.admitted, isTrue);
  });

  test(
    'a retained pending place protects a waiting request until it gives up',
    () async {
      // One workload holds 6 of 10 cores; the waiter needs 6 and is denied.
      final busy = ledger(costCores: 6, costMemory: 2 * _gib);
      final held = (await busy.admit(
        runId: 'busy',
        kind: 'runner',
        proposals: const [_proposal],
      )).lease;
      expect(held, isNotNull);
      addTearDown(() async {
        await held!.release();
      });
      final waiting = ledger(costCores: 6, costMemory: 2 * _gib);
      final denied = await waiting.admit(
        runId: 'queue-waiter',
        kind: 'queue',
        proposals: const [_proposal],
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
          ledger(cores: 14, costCores: costCores, costMemory: costMemory);
      final jumper = roomyLedger(3, _gib);
      final jumped = await jumper.admit(
        runId: 'small-runner',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(jumped.admitted, isFalse);
      expect(jumped.waitReason, contains('pending-order'));
      // A request that does not retain its place leaves none behind.
      expect(
        (await waiting.admit(
          runId: 'leaving',
          kind: 'queue',
          proposals: const [_proposal],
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
        proposals: const [_proposal],
      );
      expect(admitted.admitted, isTrue);
      await admitted.lease!.release();
    },
  );

  test('a queue contender and a third runner both fit or wait', () async {
    final admission = ledger(costCores: 3);
    final first = await admission.admit(
      runId: 'r1',
      kind: 'runner',
      proposals: const [_proposal],
    );
    final second = await admission.admit(
      runId: 'r2',
      kind: 'runner',
      proposals: const [_proposal],
    );
    final queue = await admission.admit(
      runId: 'q',
      kind: 'queue',
      proposals: const [_proposal],
    );
    expect(first.admitted && second.admitted && queue.admitted, isTrue);
    final third = await admission.admit(
      runId: 'r3',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(third.admitted, isFalse);
    await first.lease!.release();
    final retried = await admission.admit(
      runId: 'r3',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(retried.admitted, isTrue);
  });

  test(
    'a queue head is served as soon as the budget reaches its cost',
    () async {
      final blocker = ledger(costCores: 9);
      final runner = ledger(costCores: 1);
      late final TestAdmissionLedgerLease held;
      final runnerAdmitted = <bool>[];
      var round = 1;
      final queue = ledger(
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
                proposals: const [_proposal],
              )).admitted,
            );
          }
          await held.release();
        },
      );
      held = (await blocker.admit(
        runId: 'blocker',
        kind: 'runner',
        proposals: const [_proposal],
      )).lease!;
      final outcome = await queue.admit(
        runId: 'queue',
        kind: 'queue',
        proposals: const [_proposal],
      );
      expect(outcome.admitted, isTrue);
      expect(outcome.attempts, 2);
      // The runner filled the last free core; the second had nothing left.
      expect(runnerAdmitted, [true, false]);
      await outcome.lease!.release();
    },
  );

  test('a reservation is reclaimed only on a confirmed absent group', () async {
    var groupState = TestAdmissionProcessState.alive;
    final admission = ledger(
      probe: (target, {group = false}) =>
          group ? groupState : TestAdmissionProcessState.alive,
    );
    final held = await admission.admit(
      runId: 'held',
      kind: 'runner',
      proposals: const [_proposal],
      processGroupId: 4242,
      workMarker: 'marker-1',
    );
    expect(held.admitted, isTrue);

    Future<List<String>> attempt(String runId) async {
      final outcome = await admission.admit(
        runId: runId,
        kind: 'runner',
        proposals: const [_proposal],
      );
      final ids = await reservationIds(admission);
      if (outcome.lease != null) await outcome.lease!.release();
      return ids;
    }

    expect(await attempt('next-1'), containsAll(['held', 'next-1']));
    groupState = TestAdmissionProcessState.ambiguous;
    expect(await attempt('next-2'), containsAll(['held', 'next-2']));
    groupState = TestAdmissionProcessState.gone;
    final afterGone = await attempt('next-3');
    expect(afterGone, isNot(contains('held')));
    expect(afterGone, contains('next-3'));
  });

  test(
    'a marker-bearing reservation is reclaimed only when the marked work is gone',
    () async {
      var escaped = TestAdmissionProcessState.alive;
      final admission = ledger(
        probe: (target, {group = false}) => group
            ? TestAdmissionProcessState.gone
            : TestAdmissionProcessState.alive,
        escapedWorkProbe: (entry) async {
          expect(entry.workMarker, 'marker-1');
          return escaped;
        },
      );
      final held = await admission.admit(
        runId: 'held',
        kind: 'runner',
        proposals: const [_proposal],
        processGroupId: 4242,
        workMarker: 'marker-1',
      );
      expect(held.admitted, isTrue);
      expect(
        (await admission.snapshot()).reservations.single.workMarker,
        'marker-1',
      );

      Future<List<String>> attempt(String runId) async {
        final outcome = await admission.admit(
          runId: runId,
          kind: 'runner',
          proposals: const [_proposal],
        );
        final ids = await reservationIds(admission);
        if (outcome.lease != null) await outcome.lease!.release();
        return ids;
      }

      expect(await attempt('next-1'), contains('held'));
      escaped = TestAdmissionProcessState.ambiguous;
      expect(await attempt('next-2'), contains('held'));
      escaped = TestAdmissionProcessState.gone;
      expect(await attempt('next-3'), isNot(contains('held')));
    },
  );

  test('a throwing probe or marker scan never frees a reservation', () async {
    var groupThrows = true;
    var escapedThrows = true;
    final admission = ledger(
      probe: (target, {group = false}) {
        if (group && groupThrows) throw StateError('group probe failed');
        return TestAdmissionProcessState.gone;
      },
      escapedWorkProbe: (_) async {
        if (escapedThrows) throw StateError('marker scan failed');
        return TestAdmissionProcessState.gone;
      },
    );
    final held = await admission.admit(
      runId: 'held',
      kind: 'runner',
      proposals: const [_proposal],
      processGroupId: 4242,
      workMarker: 'marker-1',
    );
    expect(held.admitted, isTrue);

    Future<List<String>> attempt(String runId) async {
      final outcome = await admission.admit(
        runId: runId,
        kind: 'runner',
        proposals: const [_proposal],
      );
      final ids = await reservationIds(admission);
      if (outcome.lease != null) await outcome.lease!.release();
      return ids;
    }

    expect(await attempt('next-1'), contains('held'));
    groupThrows = false;
    expect(await attempt('next-2'), contains('held'));
    escapedThrows = false;
    expect(await attempt('next-3'), isNot(contains('held')));
  });

  test(
    'a group-less reservation is reclaimed only when stale and orphaned',
    () async {
      final base = DateTime.now();
      final admission = ledger(now: () => base);
      await admission.admit(
        runId: 'no-group',
        kind: 'runner',
        proposals: const [_proposal],
      );

      Future<List<String>> attempt(
        String runId, {
        required TestAdmissionProcessState ownerState,
        required Duration later,
      }) async {
        final next = ledger(
          now: () => base.add(later),
          probe: (target, {group = false}) => ownerState,
        );
        final outcome = await next.admit(
          runId: runId,
          kind: 'runner',
          proposals: const [_proposal],
        );
        final ids = await reservationIds(next);
        if (outcome.lease != null) await outcome.lease!.release();
        return ids;
      }

      expect(
        await attempt(
          'fresh',
          ownerState: TestAdmissionProcessState.gone,
          later: const Duration(minutes: 1),
        ),
        contains('no-group'),
      );
      expect(
        await attempt(
          'owner-alive',
          ownerState: TestAdmissionProcessState.alive,
          later: const Duration(hours: 2),
        ),
        contains('no-group'),
      );
      expect(
        await attempt(
          'owner-gone',
          ownerState: TestAdmissionProcessState.gone,
          later: const Duration(hours: 2),
        ),
        isNot(contains('no-group')),
      );
    },
  );

  test('an unsafe ledger directory is a denial, not a thrown error', () async {
    final real = Directory(p.join(root.path, 'real'))..createSync();
    final link = Link(p.join(root.path, 'linked'))..createSync(real.path);
    final admission = TestAdmissionLedger(
      root: TestAdmissionLedgerRoot(link.path),
      readCapacity: () => const TestQueueSystemCapacity(
        cpuCores: 10,
        loadAverage: 0,
        freeMemoryBytes: 12 * _gib,
        totalMemoryBytes: 16 * _gib,
      ),
    );
    final outcome = await admission.admit(
      runId: 'runner',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(outcome.admitted, isFalse);
    expect(outcome.waitReason, contains('ledger-unavailable'));
    expect(outcome.waitReason, contains('unsafe-ledger-directory'));
    expect(await File(p.join(real.path, 'ledger.json')).exists(), isFalse);
  });

  test('heartbeat refreshes only a live reservation', () async {
    var now = DateTime.now();
    final admission = ledger(now: () => now);
    final outcome = await admission.admit(
      runId: 'beat',
      kind: 'runner',
      proposals: const [_proposal],
    );
    final first = (await admission.snapshot()).reservations.single;
    now = now.add(const Duration(minutes: 5));
    expect(await outcome.lease!.heartbeat(), isTrue);
    final second = (await admission.snapshot()).reservations.single;
    expect(second.heartbeatAt, now.toUtc());
    expect(second.reservedAt, first.reservedAt);
    expect(second.cores, first.cores);
    expect(await admission.heartbeat('unknown-run'), isFalse);
    await outcome.lease!.release();
    expect(await admission.heartbeat('beat'), isFalse);
  });

  test('a head that can never be admitted never blocks the machine', () async {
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
            runId: 'impossible',
            kind: 'queue',
            minCores: 0,
            minMemoryBytes: 0,
            requestedAt: DateTime.now(),
          ),
        ],
      ).toJsonString(),
    );
    final outcome = await ledger(
      costCores: 9,
    ).admit(runId: 'runner', kind: 'runner', proposals: const [_proposal]);
    expect(outcome.admitted, isTrue);
  });

  test('an expired pending request no longer blocks a later grant', () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    final old = DateTime.now().subtract(const Duration(minutes: 30));
    await secureRuntimeAtomicWrite(
      ledgerRoot.directory,
      ledgerRoot.ledgerFile,
      TestAdmissionLedgerDocument(
        nextTicket: 2,
        reservations: const [],
        pending: [
          TestAdmissionLedgerPending(
            ticket: 1,
            runId: 'dead',
            kind: 'queue',
            minCores: 9,
            minMemoryBytes: 9 * _gib,
            requestedAt: old,
          ),
        ],
      ).toJsonString(),
    );
    final admission = ledger();
    final outcome = await admission.admit(
      runId: 'runner',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(outcome.admitted, isTrue);
    expect((await admission.snapshot()).pending, isEmpty);
  });

  test(
    'a malformed or unknown-version ledger is a denial, never empty',
    () async {
      final ledgerRoot = TestAdmissionLedgerRoot(root.path);
      await Directory(root.path).create(recursive: true);
      final file = File(ledgerRoot.ledgerFile);
      const malformed =
          '{"version":1,"next_ticket":1,"reservations":['
          '{"run_id":"x"}],"pending":[]}';
      await file.writeAsString(malformed);
      final admission = ledger();
      final outcome = await admission.admit(
        runId: 'runner',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(outcome.admitted, isFalse);
      expect(outcome.waitReason, contains('ledger-unavailable'));
      expect(outcome.waitReason, contains('ledger-malformed'));
      expect(await file.readAsString(), malformed);
      await expectLater(
        admission.release('runner'),
        throwsA(isA<TestAdmissionLedgerException>()),
      );

      // An existing but empty file is malformed too: only a missing ledger is the
      // empty document.
      await file.writeAsString('');
      final empty = await admission.admit(
        runId: 'runner',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(empty.admitted, isFalse);
      expect(empty.waitReason, contains('ledger-malformed'));
      expect(await file.readAsString(), '');

      const futureVersion =
          '{"version":99,"next_ticket":1,'
          '"reservations":[],"pending":[]}';
      await file.writeAsString(futureVersion);
      final unknown = await admission.admit(
        runId: 'runner',
        kind: 'runner',
        proposals: const [_proposal],
      );
      expect(unknown.admitted, isFalse);
      expect(await file.readAsString(), futureVersion);
    },
  );

  test('concurrent processes never hold more than the budget', () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    final startAt = DateTime.now()
        .add(const Duration(milliseconds: 1500))
        .millisecondsSinceEpoch;
    final probe = p.join(
      Directory.current.path,
      'test',
      'support',
      'test_admission_ledger_probe.dart',
    );
    final processes = <Process>[];
    for (var index = 0; index < 4; index++) {
      processes.add(
        await Process.start(Platform.resolvedExecutable, [
          probe,
          'admit',
          '--root',
          ledgerRoot.directory,
          '--run',
          'probe-$index',
          '--kind',
          'runner',
          '--cores',
          '10',
          '--cost-cores',
          '3',
          '--cost-memory',
          '$_gib',
          '--attempts',
          '1',
          '--hold',
          '1500',
          '--start-at',
          '$startAt',
        ], workingDirectory: Directory.current.path),
      );
    }
    final outputs = await Future.wait([
      for (final process in processes)
        process.stdout.transform(utf8.decoder).join(),
    ]);
    await Future.wait([for (final process in processes) process.exitCode]);
    final results = [
      for (final output in outputs)
        jsonDecode(output.trim().split('\n').last) as Map<String, dynamic>,
    ];
    for (final result in results) {
      expect(result['outstanding_cores'] as int, lessThanOrEqualTo(10));
      if (result['admitted'] == true) expect(result['cores'], 3);
    }
    // Max simultaneous charge from the grant/release intervals: three 3-core
    // runs fit in a 10-core budget, and never four.
    final events = <(int, int)>[];
    for (final result in results) {
      if (result['admitted'] != true) continue;
      events
        ..add(((result['ts_grant'] as int), 3))
        ..add(((result['ts_release'] as int), -3));
    }
    events.sort((a, b) => a.$1.compareTo(b.$1));
    var charge = 0;
    var peak = 0;
    for (final event in events) {
      charge += event.$2;
      if (charge > peak) peak = charge;
    }
    expect(peak, lessThanOrEqualTo(9));
    expect(peak, greaterThanOrEqualTo(6));
    expect((await ledger().snapshot()).reservations, isEmpty);
  });

  test('a killed writer leaves the old or the new complete ledger', () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    final probe = p.join(
      Directory.current.path,
      'test',
      'support',
      'test_admission_ledger_probe.dart',
    );
    final process = await Process.start(Platform.resolvedExecutable, [
      probe,
      'churn',
      '--root',
      ledgerRoot.directory,
      '--cores',
      '10',
      '--cost-cores',
      '1',
    ], workingDirectory: Directory.current.path);
    // Wait for a completed transaction before killing: a cold Dart start could
    // otherwise be killed before it ever wrote, leaving the test vacuous.
    final file = File(ledgerRoot.ledgerFile);
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    var completedWrite = false;
    while (DateTime.now().isBefore(deadline)) {
      if (await file.exists()) {
        final parsed = TestAdmissionLedgerDocument.fromJsonString(
          await file.readAsString(),
        );
        if (parsed != null) {
          completedWrite = true;
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      completedWrite,
      isTrue,
      reason: 'the churn writer must complete one transaction before the kill',
    );
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    expect(
      TestAdmissionLedgerDocument.fromJsonString(await file.readAsString()),
      isNotNull,
    );
    final admission = ledger();
    final outcome = await admission.admit(
      runId: 'after-kill',
      kind: 'runner',
      proposals: const [_proposal],
    );
    expect(outcome.admitted, isTrue);
    await outcome.lease!.release();
  });
}
