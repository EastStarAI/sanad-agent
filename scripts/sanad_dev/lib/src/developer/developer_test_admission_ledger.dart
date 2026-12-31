part of '../../sanad_dev_cli.dart';

/// Directory name of the one machine-wide admission ledger.
const String testAdmissionLedgerDirectoryName = 'test-admission';

/// Environment marker inherited by every descendant of one admitted workload.
///
/// Distinct from the shared runner's marker so an admitted group never erases
/// the runner's own marked-descendant protection.
const String testAdmissionWorkMarkerVariable = 'SANAD_DEV_TEST_ADMISSION_RUN';

// Run ID prefixes are a same-user accounting convention, not authentication.
const String testAdmissionLandingRunIdPrefix = 'test-queue-';
const String testAdmissionFocusedRunIdPrefix = 'shared-test-runner-';

/// Schema version written to the ledger document.
///
/// A ledger written by an unknown version is refused instead of guessed,
/// because silently dropping a reservation would over-admit the machine.
const int testAdmissionLedgerSchemaVersion = 1;

/// Bound on waiting for the ledger's stable OS lock.
const Duration testAdmissionLedgerLockTimeout = Duration(seconds: 30);

/// How long a pending request keeps its place in the common order.
///
/// A request that waits longer re-registers at the back on its next attempt,
/// so a crashed waiter can never hold the head forever.
const Duration testAdmissionLedgerPendingTtl = Duration(minutes: 10);

/// Cap on the exponential backoff between bounded admission attempts.
const Duration testAdmissionLedgerMaxBackoff = Duration(seconds: 8);

/// Age after which a leftover atomic-write temp file is swept.
const Duration testAdmissionLedgerTempTtl = Duration(hours: 1);

/// Raised when the ledger state is unusable or unsafe to read or write.
///
/// A malformed, unknown-version, or unsafe ledger is never treated as empty:
/// that would silently drop every outstanding reservation.
class TestAdmissionLedgerException implements Exception {
  const TestAdmissionLedgerException(this.reason);

  final String reason;

  @override
  String toString() => 'TestAdmissionLedgerException($reason)';
}


/// A durable reservation returned to an admitted run.
///
/// The caller runs its workload after [TestAdmissionLedger.admit] returns:
/// no child is ever started or awaited while the ledger lock is held.
class TestAdmissionLedgerLease {
  TestAdmissionLedgerLease._(this._ledger, this.entry, this.grant);

  final TestAdmissionLedger _ledger;
  final TestAdmissionLedgerEntry entry;
  final TestAdmissionDecision grant;

  String get runId => entry.runId;

  int get cores => entry.cores;

  int get memoryBytes => entry.memoryBytes;

  /// Removes this reservation durably; idempotent and never waits for a child.
  Future<bool> release() => _ledger.release(runId);

  /// Refreshes the diagnostic heartbeat.
  Future<bool> heartbeat() => _ledger.heartbeat(runId);
}

/// The result of one bounded admission request.
class TestAdmissionLedgerOutcome {
  const TestAdmissionLedgerOutcome({
    required this.attempts,
    this.lease,
    this.waitReason,
  });

  final int attempts;
  final TestAdmissionLedgerLease? lease;

  /// Why no reservation was taken; null when [lease] is set.
  final String? waitReason;

  bool get admitted => lease != null;
}

class _AdmissionLedgerAttempt {
  const _AdmissionLedgerAttempt({this.lease, this.waitReason});

  final TestAdmissionLedgerLease? lease;
  final String? waitReason;
}

class _AdmissionLedgerReclaim {
  const _AdmissionLedgerReclaim(this.document, this.changed);

  final TestAdmissionLedgerDocument document;
  final bool changed;
}

/// The one owner-only admission ledger for this OS user.
///
/// Every state transition runs as one transaction under a stable OS lock
/// (paired with an in-process mutex, because POSIX record locks belong to the
/// process): reclaim, final capacity sampling, fit, and the durable
/// reservation. Callers wait for children only after the transaction returns.
class TestAdmissionLedger {
  TestAdmissionLedger({
    required this.root,
    required TestQueueSystemCapacity Function() readCapacity,
    TestAdmissionCostTable costTable = testAdmissionDefaultCostTable,
    TestAdmissionRetry retry = const TestAdmissionRetry(),
    Future<void> Function(Duration duration)? sleep,
    DateTime Function()? now,
    void Function(String message)? log,
    TestAdmissionProcessProbe probe = probeTestAdmissionProcess,
    TestAdmissionEscapedWorkProbe escapedWorkProbe =
        probeTestAdmissionEscapedWork,
    Future<String?> Function(int pid) processIdentity = readProcessIdentity,
  }) : _readCapacity = readCapacity,
       _costTable = costTable,
       _retry = retry,
       _sleep = sleep ?? Future<void>.delayed,
       _now = now ?? DateTime.now,
       _log = log,
       _probe = probe,
       _escapedWorkProbe = escapedWorkProbe,
       _processIdentity = processIdentity;

  final TestAdmissionLedgerRoot root;
  final TestQueueSystemCapacity Function() _readCapacity;
  final TestAdmissionCostTable _costTable;
  final TestAdmissionRetry _retry;
  final Future<void> Function(Duration duration) _sleep;
  final DateTime Function() _now;
  final void Function(String message)? _log;
  final TestAdmissionProcessProbe _probe;
  final TestAdmissionEscapedWorkProbe _escapedWorkProbe;
  final Future<String?> Function(int pid) _processIdentity;
  bool _temporaryFilesSwept = false;

  /// Requests one reservation with bounded retry.
  ///
  /// Each attempt is its own transaction: it registers the request in the
  /// common order, reclaims provably dead reservations, samples capacity under
  /// the lock, and either writes the durable reservation or records why it is
  /// waiting. Between attempts the caller backs off outside the lock.
  Future<TestAdmissionLedgerOutcome> admit({
    required String runId,
    required String kind,
    List<TestAdmissionProposal> proposals = const [],
    int? processGroupId,
    String? workMarker,
    String? workMarkerFile,
    int? ceiling,
    bool retainPending = false,
    bool singleFileRun = false,
  }) async {
    if (runId.isEmpty) {
      throw const TestAdmissionLedgerException('run-id-required');
    }
    // Group absence is never safe on its own, so a group reservation must
    // carry at least one marker channel that reclaim can verify.
    if (processGroupId != null &&
        workMarker == null &&
        workMarkerFile == null) {
      throw const TestAdmissionLedgerException('work-marker-required');
    }
    final attempts = _retry.attempts < 1 ? 1 : _retry.attempts;
    String? waitReason;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        final result = await _attempt(
          runId: runId,
          kind: kind,
          proposals: proposals,
          processGroupId: processGroupId,
          workMarker: workMarker,
          workMarkerFile: workMarkerFile,
          ceiling: ceiling,
          singleFileRun: singleFileRun,
        );
        final lease = result.lease;
        if (lease != null) {
          return TestAdmissionLedgerOutcome(attempts: attempt, lease: lease);
        }
        waitReason = result.waitReason;
      } on TestAdmissionLedgerException catch (error) {
        waitReason = 'ledger-unavailable: ${error.reason}';
      } on TimeoutException {
        waitReason = 'ledger-lock-timeout';
      } on FileSystemException catch (error) {
        waitReason = 'ledger-io-error: ${error.message}';
      }
      if (attempt < attempts) {
        final backoff = _backoff(attempt);
        _log?.call(
          'admission waiting: $waitReason (retry in ${backoff.inMilliseconds}ms)',
        );
        await _sleep(backoff);
      }
    }
    // Give up the place so a dead request cannot hold the head. A caller that
    // keeps waiting across samples passes [retainPending] and keeps its ticket
    // so the common pending order protects it from a stream of small grants;
    // it removes the ticket with [releasePending] when it finally gives up.
    if (!retainPending) {
      try {
        await _withLock(() async {
          final document = await _readDocumentLocked();
          if (document.pending.every((entry) => entry.runId != runId)) return;
          await _writeDocumentLocked(
            document.withPending(
              document.pending.where((entry) => entry.runId != runId).toList(),
            ),
          );
        });
      } on Object {
        // The pending TTL reclaims an abandoned place anyway.
      }
    }
    return TestAdmissionLedgerOutcome(
      attempts: attempts,
      waitReason: waitReason ?? 'no-capacity',
    );
  }

  /// Durably removes [runId]'s pending ticket without touching reservations.
  ///
  /// Called when a request that retained its place gives up at its documented
  /// maximum, so it stops holding the head before the pending TTL expires.
  Future<bool> releasePending(String runId) => _withLock(() async {
    final document = await _readDocumentLocked();
    if (document.pending.every((entry) => entry.runId != runId)) return false;
    await _writeDocumentLocked(
      document.withPending(
        document.pending.where((entry) => entry.runId != runId).toList(),
      ),
    );
    return true;
  });

  /// Durably removes [runId]'s reservation and returns whether one existed.
  ///
  /// Called only after the owned test tree is verifiably gone; a crash never
  /// releases through lock close or parent exit.
  Future<bool> release(String runId) => _withLock(() async {
    final document = await _readDocumentLocked();
    final remaining = document.reservations
        .where((entry) => entry.runId != runId)
        .toList();
    if (remaining.length == document.reservations.length) return false;
    await _writeDocumentLocked(document.withReservations(remaining));
    return true;
  });

  /// Refreshes [runId]'s diagnostic heartbeat; never used as liveness proof.
  Future<bool> heartbeat(String runId) => _withLock(() async {
    final document = await _readDocumentLocked();
    final at = _now();
    final updated = <TestAdmissionLedgerEntry>[];
    var found = false;
    for (final entry in document.reservations) {
      if (entry.runId == runId) {
        found = true;
        updated.add(entry.withHeartbeat(at));
      } else {
        updated.add(entry);
      }
    }
    if (!found) return false;
    await _writeDocumentLocked(document.withReservations(updated));
    return true;
  });

  /// Read-only view of the durable ledger for diagnostics and tests.
  ///
  /// It performs no reclaim and writes nothing.
  Future<TestAdmissionLedgerDocument> snapshot() =>
      _withLock(_readDocumentLocked);

  Future<_AdmissionLedgerAttempt> _attempt({
    required String runId,
    required String kind,
    required List<TestAdmissionProposal> proposals,
    required int? processGroupId,
    required String? workMarker,
    required String? workMarkerFile,
    required int? ceiling,
    required bool singleFileRun,
  }) => _withLock(() async {
    var document = await _readDocumentLocked();
    if (document.reservations.any((entry) => entry.runId == runId)) {
      return _AdmissionLedgerAttempt(waitReason: 'duplicate-run: $runId');
    }
    final at = _now();
    final reclaim = await _reclaim(document, at);
    document = reclaim.document;
    var changed = reclaim.changed;

    TestAdmissionLedgerPending? mine;
    for (final entry in document.pending) {
      if (entry.runId == runId) {
        mine = entry;
        break;
      }
    }
    if (mine == null) {
      final minimum = _minimumCost(proposals);
      document = document
          .withPending([
            ...document.pending,
            TestAdmissionLedgerPending(
              ticket: document.nextTicket,
              runId: runId,
              kind: kind,
              minCores: minimum.cores,
              minMemoryBytes: minimum.memoryBytes,
              requestedAt: at,
              singleFileRun: singleFileRun,
              ownerPid: pid,
              ownerIdentity: await _safeProcessIdentity(pid),
            ),
          ])
          .withNextTicket(document.nextTicket + 1);
      changed = true;
    }
    final ticket = document.pending
        .firstWhere((entry) => entry.runId == runId)
        .ticket;

    // Final sampling happens inside the transaction, after reclaim, so a
    // grant is always fitted to the ledger it is written into.
    final capacity = _readCapacity();
    final focusedHeld = document.reservations.any(
      (entry) => entry.runId.startsWith(testAdmissionFocusedRunIdPrefix),
    );
    final landingMemory = _testAdmissionLandingMemory(document.reservations);
    final outstanding = document.outstanding;
    final callerFocused = runId.startsWith(testAdmissionFocusedRunIdPrefix);
    final credit = callerFocused && singleFileRun && !focusedHeld
        ? landingMemory
        : 0;
    TestAdmissionReservation charged(int credit) => TestAdmissionReservation(
      cores: outstanding.cores,
      memoryBytes: outstanding.memoryBytes - credit,
    );
    final decision = decideTestAdmission(
      capacity: capacity,
      costTable: _costTable,
      reservations: charged(credit),
      proposals: proposals,
      ceiling: ceiling,
    );
    _log?.call(decision.describe());

    if (!decision.admitted) {
      if (changed) await _writeDocumentLocked(document);
      return _AdmissionLedgerAttempt(
        waitReason: decision.waitReason ?? 'no-capacity',
      );
    }

    // Fairness: a non-head grant may not take capacity the head still needs.
    // The head is judged by its own charge - a landing head always in full, a
    // focused one-file head with the exception only while it is free - so a
    // head that fits is preserved and one that cannot fit never blocks.
    final head = document.head;
    if (head != null && head.runId != runId) {
      final headEligible = !focusedHeld && head.singleFileRun &&
          head.runId.startsWith(testAdmissionFocusedRunIdPrefix);
      final headCredit = headEligible ? landingMemory : 0;
      final budget = decideTestAdmission(
        capacity: capacity,
        costTable: _costTable,
        reservations: charged(headCredit),
        proposals: const [],
      );
      // Only an eligible head can gain credit from a larger landing lease.
      final creditDelta = callerFocused
          ? -headCredit
          : headEligible && runId.startsWith(testAdmissionLandingRunIdPrefix)
          ? max(0, decision.grantedMemoryBytes - landingMemory)
          : 0;
      final fitsNow =
          head.minCores <= budget.cpuBudget &&
          head.minMemoryBytes <= budget.memoryBudget;
      final fitsAfter =
          head.minCores <= budget.cpuBudget - decision.grantedCores &&
          head.minMemoryBytes <=
              budget.memoryBudget -
                  decision.grantedMemoryBytes +
                  creditDelta;
      if (fitsNow && !fitsAfter) {
        if (changed) await _writeDocumentLocked(document);
        return _AdmissionLedgerAttempt(
          waitReason:
              'pending-order: ticket ${head.ticket} (${head.kind}) keeps its turn',
        );
      }
    }

    final entry = TestAdmissionLedgerEntry(
      runId: runId,
      kind: kind,
      cores: decision.grantedCores,
      memoryBytes: decision.grantedMemoryBytes,
      ticket: ticket,
      reservedAt: at,
      heartbeatAt: at,
      processGroupId: processGroupId,
      ownerPid: pid,
      workMarker: workMarker,
      workMarkerFile: workMarkerFile,
    );
    document = document
        .withReservations([...document.reservations, entry])
        .withPending(
          document.pending.where((item) => item.runId != runId).toList(),
        );
    // The reservation is durable before the caller starts any child.
    await _writeDocumentLocked(document);
    return _AdmissionLedgerAttempt(
      lease: TestAdmissionLedgerLease._(this, entry, decision),
    );
  });

  /// Smallest one-run cost of the primary proposal; zero when unbounded.
  ///
  /// A proposal whose ceiling is zero or negative can never be admitted, so it
  /// never reserves capacity from other requests either.
  TestAdmissionReservation _minimumCost(List<TestAdmissionProposal> proposals) {
    for (final proposal in proposals) {
      final ceiling = proposal.ceiling;
      if (ceiling != null && ceiling <= 0) continue;
      final cost = _costTable.costFor(proposal.kind);
      if (cost == null || !cost.isUsable) continue;
      final concurrency = proposal.testerConcurrency ?? cost.testerConcurrency;
      if (concurrency <= 0) continue;
      return TestAdmissionReservation(
        cores: cost.cores * concurrency,
        memoryBytes: cost.memoryBytes * concurrency,
      );
    }
    return const TestAdmissionReservation();
  }

  Future<_AdmissionLedgerReclaim> _reclaim(
    TestAdmissionLedgerDocument document,
    DateTime at,
  ) async {
    var changed = false;
    final reservations = <TestAdmissionLedgerEntry>[];
    for (final entry in document.reservations) {
      final pgid = entry.processGroupId;
      if (pgid != null) {
        // Only a confirmed ESRCH for the recorded group frees it. Live,
        // reused or ambiguous identity, EPERM, or a failed probe keeps it,
        // and reclaim never signals the group.
        final groupState = _safeProbe(pgid, group: true);
        // Group absence alone is not proof: a descendant may have escaped into
        // a new session. The recorded workload marker must also be absent.
        final escapedState = groupState == TestAdmissionProcessState.gone
            ? await _safeEscapedWorkProbe(entry)
            : TestAdmissionProcessState.alive;
        if (groupState == TestAdmissionProcessState.gone &&
            escapedState == TestAdmissionProcessState.gone) {
          changed = true;
          continue;
        }
        reservations.add(entry);
        continue;
      }
      final owner = entry.ownerPid;
      // shortcut: dead group-less owner frees slot at once (no pgid/marker
      // recorded); upgrade when runner/queue wire TestAdmissionGroupSupervisor.
      if (owner != null &&
          _safeProbe(owner, group: false) == TestAdmissionProcessState.gone) {
        changed = true;
        continue;
      }
      reservations.add(entry);
    }
    final pending = <TestAdmissionLedgerPending>[];
    for (final entry in document.pending) {
      if (at.difference(entry.requestedAt) >= testAdmissionLedgerPendingTtl ||
          await _pendingOwnerGone(entry)) {
        changed = true;
        continue;
      }
      pending.add(entry);
    }
    if (!changed) return _AdmissionLedgerReclaim(document, false);
    return _AdmissionLedgerReclaim(
      document.withReservations(reservations).withPending(pending),
      true,
    );
  }

  /// True when a waiting request's owner process is provably gone.
  ///
  /// A confirmed absent pid drops the ticket at once. A live pid whose start
  /// identity no longer matches the recorded one is a reused pid, so the
  /// original owner is gone too; an unverifiable identity keeps the ticket for
  /// the TTL.
  Future<bool> _pendingOwnerGone(TestAdmissionLedgerPending entry) async {
    final owner = entry.ownerPid;
    if (owner == null) return false;
    final state = _safeProbe(owner, group: false);
    if (state == TestAdmissionProcessState.gone) return true;
    if (state != TestAdmissionProcessState.alive) return false;
    final recorded = entry.ownerIdentity;
    if (recorded == null) return false;
    final current = await _safeProcessIdentity(owner);
    return current != null && current != recorded;
  }

  Future<String?> _safeProcessIdentity(int target) async {
    try {
      return await _processIdentity(target);
    } on Object {
      return null;
    }
  }

  /// A probe that throws is unverifiable, never absent.
  TestAdmissionProcessState _safeProbe(int target, {required bool group}) {
    try {
      return _probe(target, group: group);
    } on Object {
      return TestAdmissionProcessState.ambiguous;
    }
  }

  /// A marker scan that throws is unverifiable, never absent.
  Future<TestAdmissionProcessState> _safeEscapedWorkProbe(
    TestAdmissionLedgerEntry entry,
  ) async {
    try {
      return await _escapedWorkProbe(entry);
    } on Object {
      return TestAdmissionProcessState.ambiguous;
    }
  }

  Duration _backoff(int attempt) {
    final base = _retry.delay.inMilliseconds;
    if (base <= 0) return Duration.zero;
    final exponent = attempt - 1;
    final factor = exponent > 20 ? 1 << 20 : 1 << exponent;
    final millis = base * factor;
    final cap = testAdmissionLedgerMaxBackoff.inMilliseconds;
    return Duration(milliseconds: millis > cap ? cap : millis);
  }

  /// Runs [action] under the in-process mutex and the stable OS lock.
  Future<T> _withLock<T>(Future<T> Function() action) {
    final key = p.normalize(p.absolute(root.lockFile));
    return sanadDevWithProcessLock(key, () async {
      await _prepareLockFile();
      final lock = await TestQueueOsLock.acquire(
        File(root.lockFile),
        timeout: testAdmissionLedgerLockTimeout,
      );
      try {
        return await action();
      } finally {
        await lock.release();
      }
    });
  }

  Future<void> _prepareLockFile() async {
    try {
      await secureRuntimeDirectory(root.directory, root.directory);
      final type = await FileSystemEntity.type(
        root.lockFile,
        followLinks: false,
      );
      if (type == FileSystemEntityType.link ||
          (type != FileSystemEntityType.file &&
              type != FileSystemEntityType.notFound)) {
        throw const TestAdmissionLedgerException('unsafe-lock-file');
      }
      if (type == FileSystemEntityType.notFound) {
        await File(root.lockFile).create();
      }
      // Restricted on every acquisition: a lock file recreated after removal
      // starts with the default mode and must not stay group-readable.
      await restrictRuntimePath(root.lockFile);
    } on SecureRuntimeFileException catch (error) {
      throw TestAdmissionLedgerException(
        'unsafe-ledger-directory: ${error.code}',
      );
    }
    if (_temporaryFilesSwept) return;
    await _sweepTemporaryFiles();
    _temporaryFilesSwept = true;
  }

  /// Removes atomic-write temp files left by an interrupted writer.
  ///
  /// Only files older than [testAdmissionLedgerTempTtl] are removed, so a
  /// concurrent writer's in-flight temp is never touched.
  Future<void> _sweepTemporaryFiles() async {
    final directory = Directory(root.directory);
    if (!await directory.exists()) return;
    final cutoff = _now().subtract(testAdmissionLedgerTempTtl);
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('${p.basename(root.ledgerFile)}.tmp.')) continue;
      try {
        if ((await entity.lastModified()).isBefore(cutoff)) {
          await entity.delete();
        }
      } on FileSystemException {
        // Another writer may still own it.
      }
    }
  }

  Future<TestAdmissionLedgerDocument> _readDocumentLocked() async {
    final type = await FileSystemEntity.type(
      root.ledgerFile,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return TestAdmissionLedgerDocument.empty;
    }
    if (type != FileSystemEntityType.file) {
      throw const TestAdmissionLedgerException('unsafe-ledger-file');
    }
    final String raw;
    try {
      raw = await File(root.ledgerFile).readAsString();
    } on FileSystemException catch (error) {
      throw TestAdmissionLedgerException('ledger-unreadable: ${error.message}');
    }
    if (raw.isEmpty) {
      // Only a missing ledger is empty; an existing empty file is malformed.
      throw const TestAdmissionLedgerException('ledger-malformed');
    }
    final document = TestAdmissionLedgerDocument.fromJsonString(raw);
    if (document == null) {
      throw const TestAdmissionLedgerException('ledger-malformed');
    }
    return document;
  }

  /// Replaces the ledger atomically: a reader sees the old or the new
  /// complete document, never a torn one.
  Future<void> _writeDocumentLocked(
    TestAdmissionLedgerDocument document,
  ) async {
    try {
      await secureRuntimeAtomicWrite(
        root.directory,
        root.ledgerFile,
        document.toJsonString(),
      );
    } on SecureRuntimeFileException catch (error) {
      throw TestAdmissionLedgerException('ledger-write-failed: ${error.code}');
    } on FileSystemException catch (error) {
      throw TestAdmissionLedgerException(
        'ledger-write-failed: ${error.message}',
      );
    }
  }
}
