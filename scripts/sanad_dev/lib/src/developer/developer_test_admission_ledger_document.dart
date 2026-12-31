part of '../../sanad_dev_cli.dart';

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
    this.singleFileRun = false,
    this.ownerPid,
    this.ownerIdentity,
  });

  final int ticket;
  final String runId;
  final String kind;
  final int minCores;
  final int minMemoryBytes;
  final DateTime requestedAt;

  /// The admitting process; a ticket whose owner is gone (or whose pid now
  /// names another process) is dropped at once instead of waiting out the TTL.
  final int? ownerPid;
  final String? ownerIdentity;

  /// True when the request is one existing test file, the only shape that may
  /// use the focused memory exception.
  final bool singleFileRun;

  Map<String, Object?> toJson() => {
    'ticket': ticket,
    'run_id': runId,
    'kind': kind,
    'min_cores': minCores,
    'min_memory_bytes': minMemoryBytes,
    'requested_at': requestedAt.toUtc().toIso8601String(),
    if (singleFileRun) 'single_file': true,
    if (ownerPid != null) 'pid': ownerPid,
    if (ownerIdentity != null) 'pid_identity': ownerIdentity,
  };

  static TestAdmissionLedgerPending? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ticket = raw['ticket'];
    final runId = raw['run_id'];
    final kind = raw['kind'];
    final minCores = raw['min_cores'];
    final minMemory = raw['min_memory_bytes'];
    final requestedAt = DateTime.tryParse('${raw['requested_at'] ?? ''}');
    final ownerPid = raw['pid'];
    final ownerIdentity = raw['pid_identity'];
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
      singleFileRun: raw['single_file'] == true,
      ownerPid: ownerPid is int && ownerPid > 0 ? ownerPid : null,
      ownerIdentity: ownerIdentity is String && ownerIdentity.isNotEmpty
          ? ownerIdentity
          : null,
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
