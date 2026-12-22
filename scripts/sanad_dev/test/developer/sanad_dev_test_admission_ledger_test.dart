import 'dart:async';
import 'dart:convert';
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
  test('a reservation is reclaimed only on a confirmed absent group', () async {
    var groupState = TestAdmissionProcessState.alive;
    final admission = admissionLedger(root,
      probe: (target, {group = false}) =>
          group ? groupState : TestAdmissionProcessState.alive,
    );
    final held = await admission.admit(
      runId: 'held',
      kind: 'runner',
      proposals: const [admissionProposal],
      processGroupId: 4242,
      workMarker: 'marker-1',
    );
    expect(held.admitted, isTrue);

    Future<List<String>> attempt(String runId) async {
      final outcome = await admission.admit(
        runId: runId,
        kind: 'runner',
        proposals: const [admissionProposal],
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
      final admission = admissionLedger(root,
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
        proposals: const [admissionProposal],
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
          proposals: const [admissionProposal],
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
    final admission = admissionLedger(root,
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
      proposals: const [admissionProposal],
      processGroupId: 4242,
      workMarker: 'marker-1',
    );
    expect(held.admitted, isTrue);

    Future<List<String>> attempt(String runId) async {
      final outcome = await admission.admit(
        runId: runId,
        kind: 'runner',
        proposals: const [admissionProposal],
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
    'a group-less reservation is reclaimed when its owner is gone and no work survives',
    () async {
      final base = DateTime.now();
      Future<List<String>> attempt(
        String runId, {
        required TestAdmissionProcessState ownerState,
        required Duration later,
      }) async {
        // One ledger per case: a reclaim in an earlier case must not decide a
        // later one.
        final caseRoot = Directory(p.join(root.path, runId))..createSync();
        final seed = admissionLedger(caseRoot, now: () => base);
        await seed.admit(
          runId: 'no-group',
          kind: 'runner',
          proposals: const [admissionProposal],
        );
        final next = admissionLedger(
          caseRoot,
          now: () => base.add(later),
          probe: (target, {group = false}) => ownerState,
        );
        final outcome = await next.admit(
          runId: runId,
          kind: 'runner',
          proposals: const [admissionProposal],
        );
        final ids = await reservationIds(next);
        if (outcome.lease != null) await outcome.lease!.release();
        return ids;
      }

      // A dead owner with no surviving workload is freed at once, not after
      // the 30-minute stale TTL.
      expect(
        await attempt(
          'fresh',
          ownerState: TestAdmissionProcessState.gone,
          later: const Duration(minutes: 1),
        ),
        isNot(contains('no-group')),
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

  test('a killed owner without a group frees the next level-2 run', () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    final probe = p.join(
      Directory.current.path,
      'test',
      'support',
      'test_admission_ledger_probe.dart',
    );
    final killed = await Process.start(Platform.resolvedExecutable, [
      probe,
      'admit',
      '--root',
      ledgerRoot.directory,
      '--run',
      'killed-owner',
      '--kind',
      'runner',
      '--cores',
      '10',
      '--cost-cores',
      '1',
      '--cost-memory',
      '$admissionGib',
      '--pressure',
      '2',
      '--hold',
      '5000',
    ], workingDirectory: Directory.current.path);
    final killedOutput = killed.stdout.transform(utf8.decoder).join();
    final admission = admissionLedger(
      root,
      pressure: 2,
      probe: probeTestAdmissionProcess,
      retry: const TestAdmissionRetry(
        attempts: 3,
        delay: Duration(milliseconds: 50),
      ),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!(await reservationIds(admission)).contains('killed-owner')) {
      if (DateTime.now().isAfter(deadline)) fail('the probe never reserved');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    killed.kill(ProcessSignal.sigkill);
    await killed.exitCode;
    await killedOutput;

    // The waiting request is admitted in the same bounded retry: a dead owner
    // with no surviving workload is reclaimed at once, not after 30 minutes.
    final next = await admission.admit(
      runId: 'next',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(next.admitted, isTrue, reason: '${next.waitReason}');
    expect(await reservationIds(admission), isNot(contains('killed-owner')));
    await next.lease!.release();
  });

  test('a gone owner with a surviving workload keeps the charge', () async {
    final admission = admissionLedger(root);
    final held = await admission.admit(
      runId: 'held',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(held.admitted, isTrue);

    // Fresh heartbeat and a dead owner: only the marker scan can keep it.
    final next = admissionLedger(
      root,
      pressure: 2,
      probe: (target, {group = false}) => TestAdmissionProcessState.gone,
      escapedWorkProbe: (_) async => TestAdmissionProcessState.alive,
    );
    final blocked = await next.admit(
      runId: 'next',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(blocked.admitted, isFalse);
    expect(blocked.waitReason, contains('memory-pressure-2'));
    expect(await reservationIds(next), contains('held'));
    await held.lease!.release();
  });

  test(
    'a level-2 race between two processes admits one, then the waiter',
    () async {
      final ledgerRoot = TestAdmissionLedgerRoot(root.path);
      final probe = p.join(
        Directory.current.path,
        'test',
        'support',
        'test_admission_ledger_probe.dart',
      );
      final startAt = DateTime.now()
          .add(const Duration(milliseconds: 800))
          .millisecondsSinceEpoch;
      Future<Map<String, dynamic>> run(String id) async {
        final process = await Process.start(Platform.resolvedExecutable, [
          probe,
          'admit',
          '--root',
          ledgerRoot.directory,
          '--run',
          id,
          '--kind',
          'runner',
          '--cores',
          '10',
          '--cost-cores',
          '1',
          '--cost-memory',
          '$admissionGib',
          '--pressure',
          '2',
          '--attempts',
          '40',
          '--delay',
          '50',
          '--hold',
          '800',
          '--start-at',
          '$startAt',
        ], workingDirectory: Directory.current.path);
        final output = await process.stdout.transform(utf8.decoder).join();
        await process.exitCode;
        return jsonDecode(output.trim().split('\n').last)
            as Map<String, dynamic>;
      }

      final results = await Future.wait([run('race-a'), run('race-b')]);
      final later = (results[0]['ts_grant'] as int) >
              (results[1]['ts_grant'] as int)
          ? results[0]
          : results[1];
      for (final result in results) {
        expect(result['admitted'], isTrue, reason: '${result['wait']}');
        // Each grant saw only its own charge: never two runs at once.
        expect(result['outstanding_cores'], 1);
      }
      // The loser waited inside its one request and was admitted after.
      expect(later['attempts'] as int, greaterThan(1));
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
        freeMemoryBytes: 12 * admissionGib,
        totalMemoryBytes: 16 * admissionGib,
      ),
    );
    final outcome = await admission.admit(
      runId: 'runner',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(outcome.admitted, isFalse);
    expect(outcome.waitReason, contains('ledger-unavailable'));
    expect(outcome.waitReason, contains('unsafe-ledger-directory'));
    expect(await File(p.join(real.path, 'ledger.json')).exists(), isFalse);
  });

  test('heartbeat refreshes only a live reservation', () async {
    var now = DateTime.now();
    final admission = admissionLedger(root, now: () => now);
    final outcome = await admission.admit(
      runId: 'beat',
      kind: 'runner',
      proposals: const [admissionProposal],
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
    final outcome = await admissionLedger(root,
      costCores: 9,
    ).admit(runId: 'runner', kind: 'runner', proposals: const [admissionProposal]);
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
            minMemoryBytes: 9 * admissionGib,
            requestedAt: old,
          ),
        ],
      ).toJsonString(),
    );
    final admission = admissionLedger(root, );
    final outcome = await admission.admit(
      runId: 'runner',
      kind: 'runner',
      proposals: const [admissionProposal],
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
      final admission = admissionLedger(root, );
      final outcome = await admission.admit(
        runId: 'runner',
        kind: 'runner',
        proposals: const [admissionProposal],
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
        proposals: const [admissionProposal],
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
        proposals: const [admissionProposal],
      );
      expect(unknown.admitted, isFalse);
      expect(await file.readAsString(), futureVersion);
    },
  );

  test('level 2 pressure admits one run at a time from the ledger', () async {
    final admission = admissionLedger(root, pressure: 2);

    // Two requests at the same instant: the lock and the durable reservation
    // leave exactly one admitted.
    final racing = await Future.wait([
      admission.admit(
        runId: 'race-a',
        kind: 'probe',
        proposals: const [admissionProposal],
      ),
      admission.admit(
        runId: 'race-b',
        kind: 'probe',
        proposals: const [admissionProposal],
      ),
    ]);
    final granted = racing.where((outcome) => outcome.admitted).toList();
    expect(granted, hasLength(1));
    final waiting = racing.firstWhere((outcome) => !outcome.admitted);
    expect(waiting.waitReason, contains('memory-pressure-2'));
    expect(waiting.waitReason, contains('one run at a time'));

    // The second starts only after the first ends.
    final held = granted.single.lease!;
    final blocked = await admission.admit(
      runId: 'blocked',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(blocked.admitted, isFalse);
    await held.release();
    final next = await admission.admit(
      runId: 'blocked',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(next.admitted, isTrue);
    await next.lease!.release();
  });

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
          '$admissionGib',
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
    expect((await admissionLedger(root, ).snapshot()).reservations, isEmpty);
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
    final admission = admissionLedger(root, );
    final outcome = await admission.admit(
      runId: 'after-kill',
      kind: 'runner',
      proposals: const [admissionProposal],
    );
    expect(outcome.admitted, isTrue);
    await outcome.lease!.release();
  });
}
