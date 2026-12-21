import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const int _gib = 1024 * 1024 * 1024;

const TestAdmissionProposal _proposal = TestAdmissionProposal(
  kind: 'probe',
  ceiling: 1,
);

void main() {
  late Directory root;
  final ownedProcesses = <Process>[];
  final ownedGroups = <int>{};

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sanad-admission-group-');
  });

  tearDown(() async {
    for (final group in ownedGroups) {
      if (group <= 0) continue;
      try {
        Process.killPid(-group, ProcessSignal.sigkill);
      } on Object {
        // Group already gone.
      }
    }
    for (final process in ownedProcesses) {
      try {
        process.kill(ProcessSignal.sigkill);
      } on Object {
        // Already exited.
      }
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } on Object {
        // Best-effort reap of a test-owned fixture.
      }
    }
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on Object {
      // Best-effort cleanup of a test-owned fixture.
    }
  });

  Directory sub(String name) =>
      Directory(p.join(root.path, name))..createSync(recursive: true);

  String cliPath() =>
      p.join(Directory.current.path, 'lib', 'sanad_dev_cli.dart');

  TestAdmissionLedger ledgerFor(
    Directory directory, {
    int cores = 10,
    double load = 0,
    int free = 12 * _gib,
    int total = 16 * _gib,
    TestAdmissionProcessProbe? probe,
    TestAdmissionEscapedWorkProbe? escapedWorkProbe,
  }) => TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(directory.path),
    readCapacity: () => TestQueueSystemCapacity(
      cpuCores: cores,
      loadAverage: load,
      freeMemoryBytes: free,
      totalMemoryBytes: total,
    ),
    costTable: TestAdmissionCostTable(
      costs: {
        'probe': const TestAdmissionCost(
          kind: 'probe',
          cores: 1,
          memoryBytes: _gib,
        ),
      },
    ),
    retry: const TestAdmissionRetry(attempts: 1, delay: Duration.zero),
    probe: probe ?? probeTestAdmissionProcess,
    escapedWorkProbe: escapedWorkProbe ?? probeTestAdmissionEscapedWork,
  );

  TestAdmissionGroupSupervisor supervisorFor({
    required TestAdmissionLedger ledger,
    required Directory scratch,
    required String runId,
    required List<String> command,
    String? marker,
    TestAdmissionProcessProbe? probe,
    TestAdmissionEscapedWorkProbe? escapedWorkProbe,
    void Function(List<int>)? stdoutSink,
    void Function(List<int>)? stderrSink,
  }) => TestAdmissionGroupSupervisor(
    ledger: ledger,
    command: command,
    runId: runId,
    kind: 'probe',
    scratchDirectory: scratch.path,
    proposals: const [_proposal],
    marker: marker,
    leaderScript: cliPath(),
    dartExecutable: Platform.resolvedExecutable,
    probe: probe ?? probeTestAdmissionProcess,
    escapedWorkProbe: escapedWorkProbe ?? probeTestAdmissionEscapedWork,
    stdoutSink: stdoutSink,
    stderrSink: stderrSink,
  );

  Future<void> waitForFile(
    String path, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await File(path).exists()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('timed out waiting for $path');
  }

  Future<void> waitForGroupGone(
    int processGroupId, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (probeTestAdmissionProcess(processGroupId, group: true) ==
          TestAdmissionProcessState.gone) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('process group $processGroupId never disappeared');
  }

  int processGroupOf(int processId) {
    final result = Process.runSync('ps', ['-o', 'pgid=', '-p', '$processId']);
    return int.tryParse(result.stdout.toString().trim()) ?? -1;
  }

  test('a reservation starts and releases inside its verified group', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledger = ledgerFor(ledgerDirectory);
    final startedFile = p.join(root.path, 'started');
    final marker = 'group-release-${pid}-1';
    final outcome = await supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'release',
      marker: marker,
      command: [
        '/bin/sh',
        '-c',
        'echo started > "\$1"; exit 0',
        'sh',
        startedFile,
      ],
    ).start();

    expect(outcome.started, isTrue, reason: outcome.reason);
    final run = outcome.run!;
    ownedGroups.add(run.processGroupId);
    expect(run.identity.processGroupId, run.identity.leaderPid);
    expect(run.identity.processGroupId, isNot(currentProcessGroupId()));
    final entry = (await ledger.snapshot()).reservations.single;
    expect(entry.processGroupId, run.processGroupId);
    expect(entry.workMarker, marker);
    expect(entry.workMarkerFile, run.markerFile);

    final finish = await run.finish(timeout: const Duration(seconds: 20));
    expect(finish.released, isTrue, reason: finish.reason);
    expect((await ledger.snapshot()).reservations, isEmpty);
    expect(await File(startedFile).exists(), isTrue);
    expect(await File(run.markerFile).exists(), isFalse);
    expect(
      await sharedTestRunnerMarkerProcessAlive(
        marker,
        variable: testAdmissionWorkMarkerVariable,
      ),
      isFalse,
    );
  });

  test('no workload child starts before the reservation is durable', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledgerRoot = TestAdmissionLedgerRoot(ledgerDirectory.path);
    final startedFile = p.join(root.path, 'started');
    final probePath = p.join(
      Directory.current.path,
      'test',
      'support',
      'test_queue_lock_probe.dart',
    );
    // A separate process holds the ledger's OS lock: a same-process lock would
    // not exclude POSIX record locks.
    final locker = await Process.start(Platform.resolvedExecutable, [
      probePath,
      ledgerRoot.lockFile,
      '60000',
    ], workingDirectory: Directory.current.path);
    ownedProcesses.add(locker);
    final acquired = Completer<void>();
    locker.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim() == 'acquired' && !acquired.isCompleted) {
            acquired.complete();
          }
        });
    await acquired.future.timeout(const Duration(seconds: 30));

    final ledger = ledgerFor(ledgerDirectory);
    final pending = supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'waiting',
      command: ['/bin/sh', '-c', 'echo started > "\$1"', 'sh', startedFile],
    ).start();

    // The dedicated group is published while admission is still blocked.
    await waitForFile(p.join(scratch.path, 'group-waiting.pgid'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await File(startedFile).exists(), isFalse);
    // No reservation has been written while the lock is held elsewhere; the
    // ledger itself cannot be read without waiting on that same lock.
    expect(
      await File(
        TestAdmissionLedgerRoot(ledgerDirectory.path).ledgerFile,
      ).exists(),
      isFalse,
    );

    locker.kill(ProcessSignal.sigkill);
    await locker.exitCode;

    final outcome = await pending.timeout(const Duration(seconds: 60));
    expect(outcome.started, isTrue, reason: outcome.reason);
    ownedGroups.add(outcome.run!.processGroupId);
    await waitForFile(startedFile);
    expect((await ledger.snapshot()).reservations, hasLength(1));
    final finish = await outcome.run!.finish(
      timeout: const Duration(seconds: 20),
    );
    expect(finish.released, isTrue, reason: finish.reason);
  });

  test('a denied reservation starts no child and leaves no group', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final startedFile = p.join(root.path, 'started');
    final marker = 'group-denied-${pid}-1';
    final ledger = ledgerFor(ledgerDirectory, load: 10);
    final outcome = await supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'denied',
      marker: marker,
      command: ['/bin/sh', '-c', 'echo started > "\$1"', 'sh', startedFile],
    ).start();

    expect(outcome.started, isFalse);
    expect(outcome.state, TestAdmissionGroupStartState.denied);
    expect(outcome.reason, isNotNull);
    expect(outcome.reason, isNotEmpty);
    expect(outcome.run, isNull);
    expect(await File(startedFile).exists(), isFalse);
    expect((await ledger.snapshot()).reservations, isEmpty);
    expect(
      await sharedTestRunnerMarkerProcessAlive(
        marker,
        variable: testAdmissionWorkMarkerVariable,
      ),
      isFalse,
    );
  });

  test('identity verification rejects borrowed or unverifiable groups', () {
    TestAdmissionProcessState alive(int target, {bool group = false}) =>
        TestAdmissionProcessState.alive;
    expect(
      verifyTestAdmissionGroupIdentity(
        processGroupId: 42,
        leaderPid: 42,
        callerProcessGroupId: 7,
        probe: alive,
      ),
      isTrue,
    );
    expect(
      verifyTestAdmissionGroupIdentity(
        processGroupId: 42,
        leaderPid: 42,
        callerProcessGroupId: 42,
        probe: alive,
      ),
      isFalse,
      reason: 'the caller group is borrowed, never a job group',
    );
    expect(
      verifyTestAdmissionGroupIdentity(
        processGroupId: 42,
        leaderPid: 43,
        callerProcessGroupId: 7,
        probe: alive,
      ),
      isFalse,
      reason: 'the published group must be led by the published leader',
    );
    for (final state in [
      TestAdmissionProcessState.gone,
      TestAdmissionProcessState.ambiguous,
    ]) {
      expect(
        verifyTestAdmissionGroupIdentity(
          processGroupId: 42,
          leaderPid: 42,
          callerProcessGroupId: 7,
          probe: (target, {bool group = false}) => state,
        ),
        isFalse,
      );
    }
    expect(
      verifyTestAdmissionGroupIdentity(
        processGroupId: 42,
        leaderPid: 42,
        callerProcessGroupId: 7,
        probe: (target, {bool group = false}) => throw StateError('boom'),
      ),
      isFalse,
    );
  });

  test(
    'a surviving child after holder death keeps the charge until the group is gone',
    () async {
      final ledgerDirectory = sub('ledger');
      final scratch = sub('scratch');
      final ledger = ledgerFor(ledgerDirectory);
      final childFile = p.join(root.path, 'child');
      final outcome = await supervisorFor(
        ledger: ledger,
        scratch: scratch,
        runId: 'crash',
        command: [
          '/bin/sh',
          '-c',
          'sleep 60 & echo \$! > "\$1"; wait',
          'sh',
          childFile,
        ],
      ).start();
      expect(outcome.started, isTrue, reason: outcome.reason);
      final run = outcome.run!;
      ownedGroups.add(run.processGroupId);
      await waitForFile(childFile);

      // The holder dies; its workload child survives in the group.
      run.leader.kill(ProcessSignal.sigkill);
      await run.leader.exitCode;
      final kept = await run.finish(timeout: const Duration(milliseconds: 500));
      expect(kept.released, isFalse);
      expect(kept.reason, 'group-alive');
      expect(
        (await ledger.snapshot()).reservations.map((entry) => entry.runId),
        contains('crash'),
      );

      // Capacity is still available, so a new run is granted while the dead
      // one stays charged.
      final next = await ledger.admit(
        runId: 'next',
        kind: 'probe',
        proposals: const [_proposal],
      );
      expect(next.admitted, isTrue);
      expect(
        (await ledger.snapshot()).reservations.map((entry) => entry.runId),
        containsAll(['crash', 'next']),
      );
      await next.lease!.release();

      // Only confirmed group absence permits reclaim.
      Process.killPid(-run.processGroupId, ProcessSignal.sigkill);
      await waitForGroupGone(run.processGroupId);
      final after = await ledger.admit(
        runId: 'after',
        kind: 'probe',
        proposals: const [_proposal],
      );
      expect(after.admitted, isTrue);
      expect(
        (await ledger.snapshot()).reservations.map((entry) => entry.runId),
        isNot(contains('crash')),
      );
      await after.lease!.release();
    },
  );

  test('escaped real work keeps the charge until the marker is gone', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledger = ledgerFor(ledgerDirectory);
      final escapeProbe = p.join(
        Directory.current.path,
        'test',
        'support',
        'test_admission_escape_probe.dart',
      );
      final survivorPidFile = p.join(root.path, 'survivor.pid');
      final outcome = await supervisorFor(
        ledger: ledger,
        scratch: scratch,
        runId: 'escaped',
        command: [
          '/bin/sh',
          '-c',
          '"\$1" "\$2" "\$3" & wait',
          'sh',
          Platform.resolvedExecutable,
          escapeProbe,
          survivorPidFile,
        ],
      ).start();
      expect(outcome.started, isTrue, reason: outcome.reason);
      final run = outcome.run!;
      ownedGroups.add(run.processGroupId);
      await waitForFile(survivorPidFile);
      final survivorPid = int.parse(
        (await File(survivorPidFile).readAsString()).trim(),
      );

      // The survivor left the owning group and outlives it.
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (DateTime.now().isBefore(deadline) &&
          processGroupOf(survivorPid) == run.processGroupId) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(processGroupOf(survivorPid), isNot(run.processGroupId));
      await waitForGroupGone(run.processGroupId);
      expect(sharedTestRunnerProcessAlive(survivorPid), isTrue);

      // The real scan must see the inherited marker of the survivor even when
      // its environment is hidden (a platform binary on macOS).
      final kept = await run.finish(timeout: const Duration(seconds: 2));
      expect(kept.released, isFalse);
      expect(kept.reason, 'escaped-work-alive');

      Process.killPid(survivorPid, ProcessSignal.sigkill);
      final goneDeadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(goneDeadline) &&
          sharedTestRunnerProcessAlive(survivorPid)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final released = await run.finish(timeout: const Duration(seconds: 20));
      expect(released.released, isTrue, reason: released.reason);
      expect((await ledger.snapshot()).reservations, isEmpty);
  });

  test('an unverifiable marker keeps the charge', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledger = ledgerFor(ledgerDirectory);
    final outcome = await supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'unverifiable',
      escapedWorkProbe: (_) async => TestAdmissionProcessState.ambiguous,
      command: const ['/bin/sh', '-c', 'exit 0'],
    ).start();
    expect(outcome.started, isTrue, reason: outcome.reason);
    final run = outcome.run!;
    ownedGroups.add(run.processGroupId);
    final kept = await run.finish(timeout: const Duration(milliseconds: 500));
    expect(kept.released, isFalse);
    expect(kept.reason, 'escaped-work-unverifiable');
    expect(
      (await ledger.snapshot()).reservations.map((entry) => entry.runId),
      contains('unverifiable'),
    );
  });

  test('a verbose workload never deadlocks the leader pipes', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledger = ledgerFor(ledgerDirectory);
    final out = BytesBuilder();
    final err = BytesBuilder();
    const megabytes = 1024 * 1024;
    final outcome = await supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'verbose',
      stdoutSink: out.add,
      stderrSink: err.add,
      command: const [
        '/bin/sh',
        '-c',
        'dd if=/dev/zero bs=1024 count=1024 2>/dev/null; '
            'dd if=/dev/zero bs=1024 count=1024 1>&2 2>/dev/null',
      ],
    ).start().timeout(const Duration(seconds: 90));
    expect(outcome.started, isTrue, reason: outcome.reason);
    final finish = await outcome.run!.finish(
      timeout: const Duration(seconds: 90),
    );
    expect(finish.released, isTrue, reason: finish.reason);
    expect(out.length, greaterThanOrEqualTo(megabytes));
    expect(err.length, greaterThanOrEqualTo(megabytes));
  });

  test('finish bounds the wait for a leader that never exits', () async {
    final ledgerDirectory = sub('ledger');
    final scratch = sub('scratch');
    final ledger = ledgerFor(ledgerDirectory);
    final outcome = await supervisorFor(
      ledger: ledger,
      scratch: scratch,
      runId: 'stuck',
      command: const ['/bin/sh', '-c', 'sleep 60'],
    ).start();
    expect(outcome.started, isTrue, reason: outcome.reason);
    final run = outcome.run!;
    ownedGroups.add(run.processGroupId);
    final startedAt = DateTime.now();
    final kept = await run.finish(timeout: const Duration(milliseconds: 500));
    expect(kept.released, isFalse);
    expect(kept.reason, 'leader-running');
    expect(
      DateTime.now().difference(startedAt),
      lessThan(const Duration(seconds: 15)),
    );
  });

  test('a killed holder never releases on lock close or parent exit', () async {
    final ledgerDirectory = sub('ledger');
    final ledger = ledgerFor(ledgerDirectory);
    final probePath = p.join(
      Directory.current.path,
      'test',
      'support',
      'test_admission_ledger_probe.dart',
    );
    // This throwaway ledger records a live group: the test's own process group.
    final holder = await Process.start(Platform.resolvedExecutable, [
      probePath,
      'admit',
      '--root',
      ledgerDirectory.path,
      '--run',
      'killed',
      '--kind',
      'probe',
      '--pgid',
      '$pid',
      '--marker',
      'killed-holder-${pid}',
      '--hold',
      '60000',
    ], workingDirectory: Directory.current.path);
    ownedProcesses.add(holder);

    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (DateTime.now().isBefore(deadline)) {
      final reservations = (await ledger.snapshot()).reservations;
      if (reservations.any((entry) => entry.runId == 'killed')) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      (await ledger.snapshot()).reservations.map((entry) => entry.runId),
      contains('killed'),
    );

    holder.kill(ProcessSignal.sigkill);
    await holder.exitCode;

    // The OS lock is closed by process death; the durable charge is not.
    expect(
      (await ledger.snapshot()).reservations.map((entry) => entry.runId),
      contains('killed'),
    );
  });
}
