import 'dart:collection';

import 'package:logging/logging.dart';

import '../models/message_delivery_intent.dart';
import '../models/session_execution_snapshot.dart';
import '../stores/session_execution_registry.dart';

/// Monotonic microsecond source used for stage durations.
typedef MonotonicMicros = int Function();

/// Submission timestamp captured at the accepted send gesture and carried by
/// that specific send invocation to its `think` dispatch.
class SendLatencyStamp {
  final int atMicros;

  const SendLatencyStamp(this.atMicros);
}

/// Callback shape for a conversation send gesture that may carry the
/// submission's diagnostic stamp to its durable dispatch.
typedef SendMessageCallback = void Function(
  String text, {
  required MessageDeliveryIntent intent,
  SendLatencyStamp? sendStamp,
});

/// Where an execution snapshot apply came from: a live wire event, an
/// authoritative reconciliation (history tail or session refresh), or initial
/// hydration/seed/restore.
enum ExecutionApplySource { live, reconciliation, hydration }

/// Bounded diagnostic trace for perceived send and completion latency.
///
/// Emits at most one INFO line per send/completion stage:
/// - `send.dispatch` — user tap to durable `think` command dispatch;
/// - `send.echo` — dispatch to the authoritative `user_message` arrival;
/// - `completion.idle` — last streamed thought/content chunk to idle arrival;
/// - `completion.paint` — idle arrival to the first post-frame without the
///   conversation activity bar.
///
/// It also logs one line per non-idempotent `SessionExecutionRegistry.apply`
/// result with session id, revision, state, and disposition. Streamed chunks
/// never log individually. Every line carries only bounded correlation tokens,
/// revisions, states, counts, and monotonic durations; raw ids, message
/// content, attachment payloads, user paths, and credentials never enter this
/// owner.
class ConversationLatencyTrace {
  static const String loggerName = 'ConversationLatency';

  /// Upper bound for each tracked map so a long-lived Client never grows
  /// diagnostic state without limit.
  static const int maxTrackedEntries = 32;

  /// Opt-in switch; diagnostics stay off unless the build passes
  /// `--dart-define=SANAD_LATENCY_TRACE=true`. Read once at construction so
  /// the hot path never reads the environment or config again.
  static const bool defaultEnabled = bool.fromEnvironment(
    'SANAD_LATENCY_TRACE',
  );

  /// Fixed upper bound for every emitted diagnostic line.
  static const int maxLineLength = 240;

  /// Fixed upper bound for a retained raw identifier key. Longer or unsafe
  /// identifiers are folded into a correlation token instead of being kept.
  static const int maxRetainedIdLength = 64;

  /// Fixed upper bound for small enum-like fields such as intent and state.
  static const int maxFieldLength = 40;

  static final ConversationLatencyTrace instance = ConversationLatencyTrace();

  /// Cached opt-in flag; every recording entry point returns on the first
  /// line when false, before any clock read, map mutation, or log emission.
  bool enabled;

  final Logger _logger;
  MonotonicMicros? _monotonicMicros;
  Stopwatch? _stopwatch;

  final LinkedHashMap<String, _DispatchRecord> _dispatchedRequests =
      LinkedHashMap<String, _DispatchRecord>();
  final LinkedHashMap<String, _ChunkRecord> _lastChunksBySession =
      LinkedHashMap<String, _ChunkRecord>();
  final LinkedHashMap<String, _ActiveTurn> _activeTurns =
      LinkedHashMap<String, _ActiveTurn>();
  final LinkedHashMap<String, LinkedHashSet<String>> _retiredRunsBySession =
      LinkedHashMap<String, LinkedHashSet<String>>();
  final LinkedHashMap<String, _PendingCompletion> _pendingCompletions =
      LinkedHashMap<String, _PendingCompletion>();
  String? _lastChunkSessionId;
  String _lastChunkSessionKey = '-';

  ConversationLatencyTrace({
    Logger? logger,
    MonotonicMicros? monotonicMicros,
    bool? enabled,
  }) : _logger = logger ?? Logger(loggerName),
       _monotonicMicros = monotonicMicros,
       enabled = enabled ?? defaultEnabled;

  /// Test-only visibility into whether a clock has been configured or started.
  bool get hasStartedMonotonicClockForTesting =>
      _monotonicMicros != null || _stopwatch != null;

  int _readMonotonicMicros() {
    final injected = _monotonicMicros;
    if (injected != null) return injected();
    final stopwatch = _stopwatch ??= (Stopwatch()..start());
    return stopwatch.elapsedMicroseconds;
  }

  /// Captures a submission timestamp at the accepted send gesture; returns
  /// null when diagnostics are disabled so the send path pays no clock read.
  SendLatencyStamp? captureSendStamp() =>
      enabled ? SendLatencyStamp(_readMonotonicMicros()) : null;

  /// Records a durable `think` command dispatch and logs its tap-to-dispatch
  /// duration once from the stamp carried by that specific submission.
  void recordDispatch({
    required String requestId,
    required String sessionId,
    required String intent,
    required int attachmentCount,
    SendLatencyStamp? stamp,
  }) {
    if (!enabled) return;
    final now = _readMonotonicMicros();
    final tapToDispatchMs = stamp == null ? -1 : (now - stamp.atMicros) ~/ 1000;
    final requestKey = _idKey(requestId);
    final requestToken = _idToken(requestId);
    final sessionToken = _idToken(sessionId);
    _remember(
      _dispatchedRequests,
      requestKey,
      _DispatchRecord(
        atMicros: now,
        sessionId: sessionToken,
      ),
    );
    _logger.info(
      _singleLine(
        'marker=send.dispatch '
        'request_id=$requestToken session_id=$sessionToken '
        'intent=${_safeField(intent)} attachment_count=$attachmentCount '
        'tap_to_dispatch_ms=$tapToDispatchMs',
      ),
    );
  }

  /// Records the authoritative `user_message` echo arrival and logs the
  /// dispatch-to-echo duration once. Duplicate echoes do not log again.
  void recordUserMessageEcho({
    required String? requestId,
    required String? sessionId,
  }) {
    if (!enabled) return;
    if (requestId == null || requestId.isEmpty) return;
    final dispatch = _dispatchedRequests.remove(_idKey(requestId));
    if (dispatch == null) return;
    final elapsedMs = (_readMonotonicMicros() - dispatch.atMicros) ~/ 1000;
    final sessionToken = sessionId != null && sessionId.isNotEmpty
        ? _idToken(sessionId)
        : dispatch.sessionId;
    _logger.info(
      _singleLine(
        'marker=send.echo request_id=${_idToken(requestId)} '
        'session_id=$sessionToken dispatch_to_echo_ms=$elapsedMs',
      ),
    );
  }

  /// Captures the arrival timestamp of an execution payload before apply and
  /// publication work runs; returns null when diagnostics are disabled.
  int? captureArrivalMicros() => enabled ? _readMonotonicMicros() : null;

  /// Records one streamed thought/content chunk arrival without logging it.
  ///
  /// Chunks only attach to an accepted active execution for the session. A
  /// late delta after terminal idle, or from a retired run, is ignored so it
  /// cannot leak into the next turn's chunk count or timestamp.
  void recordStreamChunk(String? sessionId, {String? runId}) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final String sessionKey;
    if (sessionId == _lastChunkSessionId) {
      sessionKey = _lastChunkSessionKey;
    } else {
      sessionKey = _idKey(sessionId);
      _lastChunkSessionId = sessionId;
      _lastChunkSessionKey = sessionKey;
    }
    final active = _activeTurns[sessionKey];
    if (active == null) return;
    if (runId != null && runId.isNotEmpty && runId != active.rawRunId) {
      final runKey = _idKey(runId);
      if (_isRetiredRun(sessionKey, runKey)) return;
      if (active.runKey != null && active.runKey != runKey) {
        _retireRun(sessionKey, active.runKey);
        _lastChunksBySession.remove(sessionKey);
      }
      active.runKey = runKey;
      active.rawRunId = runId;
    }
    final now = _readMonotonicMicros();
    final current = _lastChunksBySession[sessionKey];
    if (current != null) {
      current.atMicros = now;
      current.count += 1;
      return;
    }
    _remember(
      _lastChunksBySession,
      sessionKey,
      _ChunkRecord(atMicros: now, count: 1),
    );
  }

  /// Logs every non-idempotent execution apply disposition and emits the
  /// completion idle marker when an active turn settles to idle.
  void recordExecutionApply(
    SessionExecutionApplyResult result, {
    int? arrivedAtMicros,
    ExecutionApplySource source = ExecutionApplySource.live,
    bool hadRetainedState = true,
  }) {
    if (!enabled) return;
    final incoming = result.incoming;
    final sessionKey = _idKey(incoming.sessionId);
    final sessionToken = _idToken(incoming.sessionId);
    final isSeed = source == ExecutionApplySource.hydration ||
        (source == ExecutionApplySource.reconciliation && !hadRetainedState);
    final shouldLogDisposition =
        result.disposition != SessionExecutionApplyDisposition.idempotent && !isSeed;
    if (shouldLogDisposition) {
      _logger.info(
        _singleLine(
          'marker=execution.apply session_id=$sessionToken '
          'revision=${incoming.revision} '
          'state=${_safeField(incoming.state.name)} '
          'disposition=${_safeField(result.disposition.name)} '
          'source=${source.name} '
          'current_revision=${result.current.revision} '
          'current_state=${_safeField(result.current.state.name)} '
          'request_id=${_idToken(incoming.requestId)}',
        ),
      );
    }
    if (result.disposition != SessionExecutionApplyDisposition.applied &&
        result.disposition != SessionExecutionApplyDisposition.refreshedObservation) {
      return;
    }
    if (incoming.state != SessionExecutionState.idle) {
      _pendingCompletions.remove(sessionKey);
      _syncActiveTurn(sessionKey, incoming);
      return;
    }
    // Initial seed/restore hydration and reconciliation over virtual idle stay
    // quiet and never fabricate a completion.
    if (isSeed) return;
    if (result.disposition != SessionExecutionApplyDisposition.applied) return;

    final active = _activeTurns.remove(sessionKey);
    final chunk = _lastChunksBySession.remove(sessionKey);
    if (active == null) return;
    _retireRun(sessionKey, active.runKey);

    final now = arrivedAtMicros ?? _readMonotonicMicros();
    final requestToken = active.requestToken ?? 'unattributed';
    final turnToken = active.turnToken;
    final chunkCount = chunk?.count ?? 0;
    final lastChunkToIdleMs = chunk == null ? -1 : (now - chunk.atMicros) ~/ 1000;
    _remember(
      _pendingCompletions,
      sessionKey,
      _PendingCompletion(
        idleAtMicros: now,
        sessionToken: sessionToken,
        turnToken: turnToken,
        requestToken: requestToken,
        source: source,
        revision: incoming.revision,
        lastChunkAtMicros: chunk?.atMicros,
        chunkCount: chunkCount,
      ),
    );
    _logger.info(
      _singleLine(
        'marker=completion.idle session_id=$sessionToken '
        'request_id=$requestToken turn_id=$turnToken '
        'revision=${incoming.revision} '
        'state=idle disposition=applied source=${source.name} '
        'last_chunk_to_idle_ms=$lastChunkToIdleMs chunks=$chunkCount',
      ),
    );
  }

  void _syncActiveTurn(
    String sessionKey,
    SessionExecutionSnapshot incoming,
  ) {
    final turnToken = _turnTokenFor(incoming);
    final requestToken = incoming.requestId == null
        ? null
        : _idToken(incoming.requestId);
    final existing = _activeTurns[sessionKey];
    if (existing != null && existing.turnToken == turnToken) {
      if (existing.requestToken == null && requestToken != null) {
        existing.requestToken = requestToken;
      }
      return;
    }
    if (existing != null) {
      _retireRun(sessionKey, existing.runKey);
      _lastChunksBySession.remove(sessionKey);
    }
    _remember(
      _activeTurns,
      sessionKey,
      _ActiveTurn(turnToken: turnToken, requestToken: requestToken),
    );
  }

  /// Logs the idle-to-paint duration once for the first painted post-frame
  /// that reflects the matching session and authoritative idle revision with
  /// the activity bar absent. A stale or mismatched frame leaves the pending
  /// completion for the matching idle frame.
  void recordCompletionPaint(String? sessionId, {int? revision}) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final sessionKey = _idKey(sessionId);
    final pending = _pendingCompletions[sessionKey];
    if (pending == null) return;
    if (revision != null && pending.revision != revision) return;
    _pendingCompletions.remove(sessionKey);
    final now = _readMonotonicMicros();
    final idleToPaintMs = (now - pending.idleAtMicros) ~/ 1000;
    final lastChunkAtMicros = pending.lastChunkAtMicros;
    final lastChunkToPaintMs =
        lastChunkAtMicros == null ? -1 : (now - lastChunkAtMicros) ~/ 1000;
    _logger.info(
      _singleLine(
        'marker=completion.paint session_id=${pending.sessionToken} '
        'request_id=${pending.requestToken} turn_id=${pending.turnToken} '
        'revision=${pending.revision} '
        'state=idle source=${pending.source.name} '
        'idle_to_paint_ms=$idleToPaintMs '
        'last_chunk_to_paint_ms=$lastChunkToPaintMs '
        'chunks=${pending.chunkCount}',
      ),
    );
  }

  /// Logs one bounded aggregate counters/timings line for a finished assistant
  /// Markdown row. Carries only counters and elapsed milliseconds; never
  /// message content, attachment payloads, paths, or raw identifiers.
  void recordMarkdownRowFinished({
    required String arm,
    required int elapsedMs,
    required int parseCalls,
    required int parsedSourceUnits,
    required int buildCalls,
    required int builtSourceUnits,
    required int materializationReads,
    required int materializedSourceUnits,
    required int directionScans,
    required int fallbackRevisions,
    required int cacheHits,
    required int cacheMisses,
    required int promotions,
    required int completedBlockBuilds,
    required int tailBuilds,
  }) {
    if (!enabled) return;
    _logger.info(
      _singleLine(
        'marker=markdown.row arm=${_safeField(arm)} '
        'elapsed_ms=$elapsedMs '
        'parse=$parseCalls parse_u=$parsedSourceUnits '
        'build=$buildCalls built_u=$builtSourceUnits '
        'mat=$materializationReads mat_u=$materializedSourceUnits '
        'dir=$directionScans fallback=$fallbackRevisions '
        'hits=$cacheHits misses=$cacheMisses promo=$promotions '
        'completed=$completedBlockBuilds tail=$tailBuilds',
      ),
    );
  }

  /// Replaces the monotonic clock for isolated widget tests.
  void setMonotonicClockForTesting(MonotonicMicros monotonicMicros) {
    _monotonicMicros = monotonicMicros;
  }

  /// Clears all bounded diagnostic state; intended for isolated tests.
  void resetForTesting() {
    _dispatchedRequests.clear();
    _lastChunksBySession.clear();
    _activeTurns.clear();
    _retiredRunsBySession.clear();
    _pendingCompletions.clear();
    _lastChunkSessionId = null;
    _lastChunkSessionKey = '-';
  }

  void _retireRun(String sessionKey, String? runKey) {
    if (runKey == null || runKey.isEmpty) return;
    var retired = _retiredRunsBySession.remove(sessionKey);
    retired ??= LinkedHashSet<String>();
    retired.remove(runKey);
    retired.add(runKey);
    while (retired.length > maxTrackedEntries) {
      retired.remove(retired.first);
    }
    _remember(_retiredRunsBySession, sessionKey, retired);
  }

  bool _isRetiredRun(String sessionKey, String runKey) =>
      _retiredRunsBySession[sessionKey]?.contains(runKey) ?? false;

  void _remember<K, V>(
    LinkedHashMap<K, V> entries,
    K key,
    V value,
  ) {
    entries.remove(key);
    entries[key] = value;
    while (entries.length > maxTrackedEntries) {
      entries.remove(entries.keys.first);
    }
  }

}

bool _isSafeIdChar(int unit) {
  return (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A) ||
      unit == 0x2E ||
      unit == 0x5F ||
      unit == 0x2D ||
      unit == 0x3A;
}

/// Normalizes an identifier into a bounded map key. Safe short ids stay as
/// keys; overlength or unsafe ids are replaced by their correlation token.
String _idKey(String? raw) {
  if (raw == null || raw.isEmpty) return '-';
  if (raw.length <= ConversationLatencyTrace.maxRetainedIdLength) {
    var safe = true;
    for (var i = 0; i < raw.length; i++) {
      if (!_isSafeIdChar(raw.codeUnitAt(i))) {
        safe = false;
        break;
      }
    }
    if (safe) return raw;
  }
  return _correlationToken(raw);
}

/// Bounded opaque correlation token for an identifier; raw ids are never
/// emitted, but the same raw id always maps to the same token.
String _idToken(String? raw) {
  if (raw == null || raw.isEmpty) return '-';
  return _correlationToken(raw);
}

String _correlationToken(String raw) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < raw.length; i++) {
    hash ^= raw.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Bounds and sanitizes a small enum-like field to printable ASCII tokens.
String _safeField(String? value) {
  if (value == null || value.isEmpty) return '-';
  final buffer = StringBuffer();
  final limit = value.length < ConversationLatencyTrace.maxFieldLength
      ? value.length
      : ConversationLatencyTrace.maxFieldLength;
  for (var i = 0; i < limit; i++) {
    final unit = value.codeUnitAt(i);
    buffer.writeCharCode(_isSafeIdChar(unit) ? unit : 0x5F);
  }
  return buffer.isEmpty ? '-' : buffer.toString();
}

/// Turn identity carried by an execution snapshot: the work item id when
/// present, otherwise the turn start time. Unknown identity stays explicit.
String _turnTokenFor(SessionExecutionSnapshot snapshot) {
  final workItemId = snapshot.workItemId;
  if (workItemId != null && workItemId.isNotEmpty) {
    return _correlationToken('work-item:$workItemId');
  }
  final turnStartedAt = snapshot.turnStartedAt;
  if (turnStartedAt != null) {
    return _correlationToken(
      'turn-start:${turnStartedAt.toUtc().microsecondsSinceEpoch}',
    );
  }
  return 'unattributed';
}

/// Guarantees a single printable ASCII line within [maxLineLength].
String _singleLine(String line) {
  final buffer = StringBuffer();
  final limit = line.length < ConversationLatencyTrace.maxLineLength
      ? line.length
      : ConversationLatencyTrace.maxLineLength;
  for (var i = 0; i < limit; i++) {
    final unit = line.codeUnitAt(i);
    final printable = unit >= 0x20 && unit <= 0x7E;
    buffer.writeCharCode(printable ? unit : 0x20);
  }
  return buffer.toString();
}

class _DispatchRecord {
  final int atMicros;
  final String sessionId;

  const _DispatchRecord({required this.atMicros, required this.sessionId});
}

class _ChunkRecord {
  int atMicros;
  int count;

  _ChunkRecord({required this.atMicros, required this.count});
}

class _ActiveTurn {
  final String turnToken;
  String? requestToken;
  String? runKey;
  String? rawRunId;

  _ActiveTurn({required this.turnToken, required this.requestToken});
}

class _PendingCompletion {
  final int idleAtMicros;
  final String sessionToken;
  final String turnToken;
  final String requestToken;
  final ExecutionApplySource source;
  final int revision;
  final int? lastChunkAtMicros;
  final int chunkCount;

  const _PendingCompletion({
    required this.idleAtMicros,
    required this.sessionToken,
    required this.turnToken,
    required this.requestToken,
    required this.source,
    required this.revision,
    required this.lastChunkAtMicros,
    required this.chunkCount,
  });
}
