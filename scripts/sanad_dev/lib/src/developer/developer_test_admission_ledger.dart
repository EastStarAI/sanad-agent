part of '../../sanad_dev_cli.dart';

/// Directory name of the one machine-wide admission ledger.
const String testAdmissionLedgerDirectoryName = 'test-admission';

/// Environment marker inherited by every descendant of one admitted workload.
///
/// Distinct from the shared runner's marker so an admitted group never erases
/// the runner's own marked-descendant protection.
const String testAdmissionWorkMarkerVariable = 'SANAD_DEV_TEST_ADMISSION_RUN';

/// Run-id prefixes that tell the ledger's two writers apart.
///
/// The ledger is same-user and owner-only, so these prefixes are an accounting
/// convention, not a security boundary. They let one focused run be fitted
/// without charging the landing job's memory twice.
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

/// How long a reservation that has not published a process group is kept
/// before a dead owner may be reclaimed.
const Duration testAdmissionLedgerStaleTtl = Duration(minutes: 30);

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

/// Whether an OS process or process group is provably gone.
enum TestAdmissionProcessState { alive, gone, ambiguous }

/// Probes a process or process group without signalling it.
///
/// Only a confirmed `ESRCH` may report [TestAdmissionProcessState.gone];
/// `EPERM`, a missing probe, or any other failure is
/// [TestAdmissionProcessState.ambiguous] and keeps the reservation.
typedef TestAdmissionProcessProbe =
    TestAdmissionProcessState Function(int target, {bool group});

/// Probes a reservation for test work that escaped its recorded group.
///
/// A descendant may start a new session, so an absent group alone never proves
/// the work is gone. Only a confirmed absence may report
/// [TestAdmissionProcessState.gone]; a live or unverifiable scan keeps the
/// reservation.
typedef TestAdmissionEscapedWorkProbe =
    Future<TestAdmissionProcessState> Function(TestAdmissionLedgerEntry entry);

/// System `lsof` used to list the holders of the workload marker file.
const String testAdmissionLsofPath = '/usr/sbin/lsof';

/// Probes the workload marker file for surviving holders.
///
/// Every descendant inherits the open descriptor unless it explicitly closes
/// it, and `lsof` reports holders for every binary class - including macOS
/// platform binaries whose environment the kernel hides. Absence is proof only
/// when the file still exists and `lsof` reports no holder without errors.
Future<TestAdmissionProcessState> probeTestAdmissionMarkerFile(
  String path,
) async {
  if (!Platform.isMacOS) return TestAdmissionProcessState.ambiguous;
  if (!await File(path).exists()) {
    // An unlinked descriptor cannot be found by path, so absence is unproven.
    return TestAdmissionProcessState.ambiguous;
  }
  final ProcessResult result;
  try {
    result = await Process.run(testAdmissionLsofPath, ['-t', '--', path]);
  } on Object {
    return TestAdmissionProcessState.ambiguous;
  }
  if (result.exitCode == 0) return TestAdmissionProcessState.alive;
  // lsof exits 1 both for "no holder" and for scan errors; only a silent
  // failure is proof that nobody holds the file.
  if (result.exitCode == 1 && '${result.stderr}'.trim().isEmpty) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}

/// Default escaped-work probe.
///
/// A descendant may start a new session, so an absent group alone never proves
/// the work is gone. Two channels are consulted:
///
/// * The workload marker file, held open by every descendant that did not
///   explicitly close it. On macOS `lsof` reports holders for every binary
///   class, including platform binaries whose environment is hidden.
/// * The workload environment marker. On Linux `/proc` exposes environments,
///   so absence there is proof; on macOS the environment scan is trusted only
///   when it finds the marker.
///
/// Only a channel that can actually observe absence may report
/// [TestAdmissionProcessState.gone]; otherwise the result is
/// [TestAdmissionProcessState.ambiguous] and the reservation is kept. A group
/// reservation without any marker is ambiguous too: group absence alone is
/// never safe.
Future<TestAdmissionProcessState> probeTestAdmissionEscapedWork(
  TestAdmissionLedgerEntry entry,
) async {
  final marker = entry.workMarker;
  final markerFile = entry.workMarkerFile;
  if (marker == null && markerFile == null) {
    return entry.processGroupId == null
        ? TestAdmissionProcessState.gone
        : TestAdmissionProcessState.ambiguous;
  }
  final fileState = markerFile == null
      ? null
      : await probeTestAdmissionMarkerFile(markerFile);
  final environmentAlive =
      marker != null &&
      await sharedTestRunnerMarkerProcessAlive(
        marker,
        variable: testAdmissionWorkMarkerVariable,
      );
  if (environmentAlive || fileState == TestAdmissionProcessState.alive) {
    return TestAdmissionProcessState.alive;
  }
  // The descriptor channel is sound on macOS; `/proc` makes the environment
  // channel sound on Linux. Any other combination is unproven.
  if (fileState == TestAdmissionProcessState.gone ||
      (marker != null && Platform.isLinux)) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}

/// Default probe: `kill -0` on the pid or the negated process-group id.
TestAdmissionProcessState probeTestAdmissionProcess(
  int target, {
  bool group = false,
}) {
  if (target <= 0) return TestAdmissionProcessState.ambiguous;
  final ProcessResult result;
  try {
    result = Process.runSync('kill', [
      '-0',
      '--',
      group ? '-$target' : '$target',
    ]);
  } on Object {
    return TestAdmissionProcessState.ambiguous;
  }
  if (result.exitCode == 0) return TestAdmissionProcessState.alive;
  // ESRCH is the only failure that proves absence; EPERM and every other
  // error keep the reservation because the target may still exist.
  if ('${result.stderr}'.toLowerCase().contains('no such process')) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}

/// Machine-wide ledger location, resolved from the real user home.
class TestAdmissionLedgerRoot {
  const TestAdmissionLedgerRoot(this.directory);

  final String directory;

  String get ledgerFile => p.join(directory, 'ledger.json');
  String get lockFile => p.join(directory, 'ledger.lock');
}

/// One ledger for one OS user, shared by both local test entry points and
/// every worktree.
TestAdmissionLedgerRoot resolveTestAdmissionLedgerRoot(
  Map<String, String> environment,
) {
  final userHome = resolveUserHomeDirectory(environment);
  return TestAdmissionLedgerRoot(
    p.join(userHome, '.sanad', 'dev', testAdmissionLedgerDirectoryName),
  );
}

/// One durable reservation held by an admitted run.
///
/// [processGroupId] is the dedicated group published before any test starts
/// (T22b3 owns its verified identity); [ownerPid] exists only so a reservation
/// that never published a group can be reclaimed after its owner dies.
class TestAdmissionLedgerEntry {
  const TestAdmissionLedgerEntry({
    required this.runId,
    required this.kind,
    required this.cores,
    required this.memoryBytes,
    required this.ticket,
    required this.reservedAt,
    required this.heartbeatAt,
    this.processGroupId,
    this.ownerPid,
    this.workMarker,
    this.workMarkerFile,
  });

  final String runId;
  final String kind;
  final int cores;
  final int memoryBytes;
  final int ticket;
  final DateTime reservedAt;

  /// Diagnostic only: a heartbeat is never proof of liveness.
  final DateTime heartbeatAt;
  final int? processGroupId;
  final int? ownerPid;

  /// Environment marker inherited by every descendant of the workload.
  ///
  /// It is the evidence reclaim uses when the recorded group is absent: a
  /// surviving marked process proves work escaped the group.
  final String? workMarker;

  /// Descriptor marker held open by the workload and every descendant.
  ///
  /// The environment channel cannot observe platform binaries on macOS, while
  /// an inherited open file descriptor can be listed for every binary class.
  final String? workMarkerFile;

  TestAdmissionLedgerEntry withHeartbeat(DateTime at) =>
      TestAdmissionLedgerEntry(
        runId: runId,
        kind: kind,
        cores: cores,
        memoryBytes: memoryBytes,
        ticket: ticket,
        reservedAt: reservedAt,
        heartbeatAt: at,
        processGroupId: processGroupId,
        ownerPid: ownerPid,
        workMarker: workMarker,
        workMarkerFile: workMarkerFile,
      );

  Map<String, Object?> toJson() => {
    'run_id': runId,
    'kind': kind,
    'cores': cores,
    'memory_bytes': memoryBytes,
    'ticket': ticket,
    'reserved_at': reservedAt.toUtc().toIso8601String(),
    'heartbeat_at': heartbeatAt.toUtc().toIso8601String(),
    if (processGroupId != null) 'pgid': processGroupId,
    if (ownerPid != null) 'pid': ownerPid,
    if (workMarker != null) 'marker': workMarker,
    if (workMarkerFile != null) 'marker_file': workMarkerFile,
  };

  static TestAdmissionLedgerEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final runId = raw['run_id'];
    final kind = raw['kind'];
    final cores = raw['cores'];
    final memory = raw['memory_bytes'];
    final ticket = raw['ticket'];
    final reservedAt = DateTime.tryParse('${raw['reserved_at'] ?? ''}');
    final heartbeatAt = DateTime.tryParse('${raw['heartbeat_at'] ?? ''}');
    if (runId is! String || runId.isEmpty) return null;
    if (kind is! String || kind.isEmpty) return null;
    if (cores is! int || cores < 1) return null;
    if (memory is! int || memory < 1) return null;
    if (ticket is! int || ticket < 0) return null;
    if (reservedAt == null || heartbeatAt == null) return null;
    final pgid = raw['pgid'];
    final pid = raw['pid'];
    final marker = raw['marker'];
    final markerFile = raw['marker_file'];
    return TestAdmissionLedgerEntry(
      runId: runId,
      kind: kind,
      cores: cores,
      memoryBytes: memory,
      ticket: ticket,
      reservedAt: reservedAt,
      heartbeatAt: heartbeatAt,
      processGroupId: pgid is int && pgid > 0 ? pgid : null,
      ownerPid: pid is int && pid > 0 ? pid : null,
      workMarker: marker is String && marker.isNotEmpty ? marker : null,
      workMarkerFile: markerFile is String && markerFile.isNotEmpty
          ? markerFile
          : null,
    );
  }
}

/// One waiting request in the common order.
///
/// [minCores]/[minMemoryBytes] are the cost of one run of the head's primary
/// proposal, so a non-head grant can be checked against the capacity the head
/// still needs. They are zero when the head's kind has no bounded cost: such a
/// head can never be admitted and must not block the machine.
class TestAdmissionLedgerPending {
  const TestAdmissionLedgerPending({
    required this.ticket,
    required this.runId,
    required this.kind,
    required this.minCores,
    required this.minMemoryBytes,
    required this.requestedAt,
  });

  final int ticket;
  final String runId;
  final String kind;
  final int minCores;
  final int minMemoryBytes;
  final DateTime requestedAt;

  Map<String, Object?> toJson() => {
    'ticket': ticket,
    'run_id': runId,
    'kind': kind,
    'min_cores': minCores,
    'min_memory_bytes': minMemoryBytes,
    'requested_at': requestedAt.toUtc().toIso8601String(),
  };

  static TestAdmissionLedgerPending? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ticket = raw['ticket'];
    final runId = raw['run_id'];
    final kind = raw['kind'];
    final minCores = raw['min_cores'];
    final minMemory = raw['min_memory_bytes'];
    final requestedAt = DateTime.tryParse('${raw['requested_at'] ?? ''}');
    if (ticket is! int || ticket < 0) return null;
    if (runId is! String || runId.isEmpty) return null;
    if (kind is! String || kind.isEmpty) return null;
    if (minCores is! int || minCores < 0) return null;
    if (minMemory is! int || minMemory < 0) return null;
    if (requestedAt == null) return null;
    return TestAdmissionLedgerPending(
      ticket: ticket,
      runId: runId,
      kind: kind,
      minCores: minCores,
      minMemoryBytes: minMemory,
      requestedAt: requestedAt,
    );
  }
}

/// The complete durable ledger document.
///
/// One document keeps reservations and the pending order in one atomic write,
/// so a reader never observes a grant without its fairness effect.
class TestAdmissionLedgerDocument {
  const TestAdmissionLedgerDocument({
    required this.nextTicket,
    required this.reservations,
    required this.pending,
  });

  static const TestAdmissionLedgerDocument empty = TestAdmissionLedgerDocument(
    nextTicket: 1,
    reservations: [],
    pending: [],
  );

  final int nextTicket;
  final List<TestAdmissionLedgerEntry> reservations;
  final List<TestAdmissionLedgerPending> pending;

  /// Every outstanding reservation charged in full.
  TestAdmissionReservation get outstanding => TestAdmissionReservation(
    cores: reservations.fold(0, (sum, entry) => sum + entry.cores),
    memoryBytes: reservations.fold(0, (sum, entry) => sum + entry.memoryBytes),
  );

  /// Waiting requests in their common order; the lowest ticket is the head.
  List<TestAdmissionLedgerPending> get pendingInOrder =>
      [...pending]..sort((a, b) => a.ticket.compareTo(b.ticket));

  TestAdmissionLedgerPending? get head {
    final ordered = pendingInOrder;
    return ordered.isEmpty ? null : ordered.first;
  }

  TestAdmissionLedgerDocument withReservations(
    List<TestAdmissionLedgerEntry> entries,
  ) => TestAdmissionLedgerDocument(
    nextTicket: nextTicket,
    reservations: entries,
    pending: pending,
  );

  TestAdmissionLedgerDocument withPending(
    List<TestAdmissionLedgerPending> entries,
  ) => TestAdmissionLedgerDocument(
    nextTicket: nextTicket,
    reservations: reservations,
    pending: entries,
  );

  TestAdmissionLedgerDocument withNextTicket(int value) =>
      TestAdmissionLedgerDocument(
        nextTicket: value,
        reservations: reservations,
        pending: pending,
      );

  Map<String, Object?> toJson() => {
    'version': testAdmissionLedgerSchemaVersion,
    'next_ticket': nextTicket,
    'reservations': [for (final entry in reservations) entry.toJson()],
    'pending': [for (final entry in pending) entry.toJson()],
  };

  String toJsonString() => '${jsonEncode(toJson())}\n';

  /// Parses a ledger, or null when any part is unusable.
  ///
  /// One invalid reservation invalidates the whole document: dropping it would
  /// silently free capacity that is still in use.
  static TestAdmissionLedgerDocument? fromJsonString(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    if (decoded['version'] != testAdmissionLedgerSchemaVersion) return null;
    final nextTicket = decoded['next_ticket'];
    final reservationsRaw = decoded['reservations'];
    final pendingRaw = decoded['pending'];
    if (nextTicket is! int || nextTicket < 1) return null;
    if (reservationsRaw is! List || pendingRaw is! List) return null;
    final reservations = <TestAdmissionLedgerEntry>[];
    for (final raw in reservationsRaw) {
      final entry = TestAdmissionLedgerEntry.fromJson(raw);
      if (entry == null) return null;
      reservations.add(entry);
    }
    final pending = <TestAdmissionLedgerPending>[];
    for (final raw in pendingRaw) {
      final entry = TestAdmissionLedgerPending.fromJson(raw);
      if (entry == null) return null;
      pending.add(entry);
    }
    return TestAdmissionLedgerDocument(
      nextTicket: nextTicket,
      reservations: reservations,
      pending: pending,
    );
  }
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

/// Outstanding charges seen by one request, with at most one focused exception.
///
/// A landing job keeps its lease while its shards run, and available memory
/// already reflects what those shards use. Charging the whole lease again can
/// deny a short focused run that fits. One focused run at a time - no other
/// focused reservation exists - may set aside the memory of at most one landing
/// lease. Its cores, the reserve, every other reservation and the landing
/// grant itself stay unchanged, so the accepted overcommit is the unused part
/// of that lease for one short run.
TestAdmissionReservation _chargedReservations(
  TestAdmissionLedgerDocument document,
  String runId,
) {
  final outstanding = document.outstanding;
  if (!runId.startsWith(testAdmissionFocusedRunIdPrefix)) return outstanding;
  final otherFocusedHolds = document.reservations.any(
    (entry) => entry.runId.startsWith(testAdmissionFocusedRunIdPrefix),
  );
  if (otherFocusedHolds) return outstanding;
  var landingMemory = 0;
  for (final entry in document.reservations) {
    if (!entry.runId.startsWith(testAdmissionLandingRunIdPrefix)) continue;
    if (entry.memoryBytes > landingMemory) landingMemory = entry.memoryBytes;
  }
  if (landingMemory == 0) return outstanding;
  return TestAdmissionReservation(
    cores: outstanding.cores,
    memoryBytes: max(0, outstanding.memoryBytes - landingMemory),
  );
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
  }) : _readCapacity = readCapacity,
       _costTable = costTable,
       _retry = retry,
       _sleep = sleep ?? Future<void>.delayed,
       _now = now ?? DateTime.now,
       _log = log,
       _probe = probe,
       _escapedWorkProbe = escapedWorkProbe;

  final TestAdmissionLedgerRoot root;
  final TestQueueSystemCapacity Function() _readCapacity;
  final TestAdmissionCostTable _costTable;
  final TestAdmissionRetry _retry;
  final Future<void> Function(Duration duration) _sleep;
  final DateTime Function() _now;
  final void Function(String message)? _log;
  final TestAdmissionProcessProbe _probe;
  final TestAdmissionEscapedWorkProbe _escapedWorkProbe;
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
    final charged = _chargedReservations(document, runId);
    if (charged.memoryBytes != document.outstanding.memoryBytes) {
      _log?.call(
        'admission focused exception: set aside ${document.outstanding.memoryBytes - charged.memoryBytes} '
        'bytes of one landing lease for $runId',
      );
    }
    final decision = decideTestAdmission(
      capacity: capacity,
      costTable: _costTable,
      reservations: charged,
      proposals: proposals,
      ceiling: ceiling,
    );
    _log?.call(decision.describe());
    final head = document.head;

    if (!decision.admitted) {
      if (changed) await _writeDocumentLocked(document);
      return _AdmissionLedgerAttempt(
        waitReason: decision.waitReason ?? 'no-capacity',
      );
    }

    // Fairness: a non-head request may only take capacity the head still
    // needs, so a stream of small grants cannot starve it. A head that does
    // not fit even in the empty budget can never be admitted by waiting and
    // must not block the machine.
    if (head != null && head.runId != runId) {
      final headFitsNow =
          head.minCores <= decision.cpuBudget &&
          head.minMemoryBytes <= decision.memoryBudget;
      final headPreserved =
          head.minCores <= decision.cpuBudget - decision.grantedCores &&
          head.minMemoryBytes <=
              decision.memoryBudget - decision.grantedMemoryBytes;
      if (headFitsNow && !headPreserved) {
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
      final stale =
          at.difference(entry.heartbeatAt) >= testAdmissionLedgerStaleTtl;
      if (stale &&
          owner != null &&
          _safeProbe(owner, group: false) == TestAdmissionProcessState.gone) {
        changed = true;
        continue;
      }
      reservations.add(entry);
    }
    final pending = <TestAdmissionLedgerPending>[];
    for (final entry in document.pending) {
      if (at.difference(entry.requestedAt) >= testAdmissionLedgerPendingTtl) {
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
