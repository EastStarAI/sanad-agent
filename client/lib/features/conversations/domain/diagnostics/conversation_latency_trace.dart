import 'dart:collection';

import 'package:logging/logging.dart';

import '../models/session_execution_snapshot.dart';
import '../stores/session_execution_registry.dart';

/// Monotonic microsecond source used for stage durations.
typedef MonotonicMicros = int Function();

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
/// never log individually. Every line carries only opaque ids, revisions,
/// states, counts, and monotonic durations; message content, attachment
/// payloads, user paths, and credentials never enter this owner.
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

  static final ConversationLatencyTrace instance = ConversationLatencyTrace();

  /// Cached opt-in flag; every recording entry point returns on the first
  /// line when false, before any clock read, map mutation, or log emission.
  bool enabled;

  final Logger _logger;
  final MonotonicMicros _monotonicMicros;

  _PendingTap? _pendingTap;
  final LinkedHashMap<String, _DispatchRecord> _dispatchedRequests =
      LinkedHashMap<String, _DispatchRecord>();
  final LinkedHashMap<String, _ChunkRecord> _lastChunksBySession =
      LinkedHashMap<String, _ChunkRecord>();
  final LinkedHashMap<String, String> _latestRequestBySession =
      LinkedHashMap<String, String>();
  final LinkedHashSet<String> _activeSessions = LinkedHashSet<String>();
  final LinkedHashMap<String, _PendingCompletion> _pendingCompletions =
      LinkedHashMap<String, _PendingCompletion>();

  ConversationLatencyTrace({
    Logger? logger,
    MonotonicMicros? monotonicMicros,
    bool? enabled,
  }) : _logger = logger ?? Logger(loggerName),
       _monotonicMicros = monotonicMicros ?? _startMonotonicClock(),
       enabled = enabled ?? defaultEnabled;

  static MonotonicMicros _startMonotonicClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsedMicroseconds;
  }

  /// Records the user tap/submit timestamp. Only the text length is kept so
  /// a later dispatch can confirm the same draft without ever storing content.
  void recordTap({required int textLength}) {
    if (!enabled) return;
    _pendingTap = _PendingTap(
      atMicros: _monotonicMicros(),
      textLength: textLength,
    );
  }

  /// Records a durable `think` command dispatch and logs its tap-to-dispatch
  /// duration once.
  void recordDispatch({
    required String requestId,
    required String sessionId,
    required String intent,
    required int attachmentCount,
    required int textLength,
  }) {
    if (!enabled) return;
    final now = _monotonicMicros();
    final tap = _pendingTap;
    _pendingTap = null;
    final tapToDispatchMs = tap != null && tap.textLength == textLength
        ? (now - tap.atMicros) ~/ 1000
        : -1;
    _remember(
      _dispatchedRequests,
      requestId,
      _DispatchRecord(atMicros: now, sessionId: sessionId),
    );
    _remember(_latestRequestBySession, sessionId, requestId);
    _logger.info(
      'marker=send.dispatch request_id=$requestId session_id=$sessionId '
      'intent=$intent attachment_count=$attachmentCount '
      'tap_to_dispatch_ms=$tapToDispatchMs',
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
    final dispatch = _dispatchedRequests.remove(requestId);
    if (dispatch == null) return;
    final elapsedMs = (_monotonicMicros() - dispatch.atMicros) ~/ 1000;
    _logger.info(
      'marker=send.echo request_id=$requestId '
      'session_id=${sessionId ?? dispatch.sessionId} '
      'dispatch_to_echo_ms=$elapsedMs',
    );
  }

  /// Records one streamed thought/content chunk arrival without logging it.
  void recordStreamChunk(String? sessionId) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final now = _monotonicMicros();
    final current = _lastChunksBySession[sessionId];
    if (current != null) {
      current.atMicros = now;
      current.count += 1;
      return;
    }
    _remember(
      _lastChunksBySession,
      sessionId,
      _ChunkRecord(atMicros: now, count: 1),
    );
  }

  /// Logs every non-idempotent execution apply disposition and emits the
  /// completion idle marker when an active turn settles to idle.
  void recordExecutionApply(SessionExecutionApplyResult result) {
    if (!enabled) return;
    final incoming = result.incoming;
    if (result.disposition != SessionExecutionApplyDisposition.idempotent) {
      _logger.info(
        'marker=execution.apply session_id=${incoming.sessionId} '
        'revision=${incoming.revision} state=${incoming.state.name} '
        'disposition=${result.disposition.name} '
        'current_revision=${result.current.revision} '
        'current_state=${result.current.state.name} '
        'request_id=${incoming.requestId ?? '-'}',
      );
    }
    if (result.disposition != SessionExecutionApplyDisposition.applied &&
        result.disposition != SessionExecutionApplyDisposition.refreshedObservation) {
      return;
    }
    if (incoming.state != SessionExecutionState.idle) {
      _pendingCompletions.remove(incoming.sessionId);
      _rememberSet(_activeSessions, incoming.sessionId);
      return;
    }
    if (result.disposition != SessionExecutionApplyDisposition.applied) return;

    final chunk = _lastChunksBySession.remove(incoming.sessionId);
    final wasActive = _activeSessions.remove(incoming.sessionId) || chunk != null;
    if (!wasActive) return;

    final now = _monotonicMicros();
    final requestId = incoming.requestId ?? _latestRequestBySession[incoming.sessionId];
    final chunkCount = chunk?.count ?? 0;
    final lastChunkToIdleMs = chunk == null ? -1 : (now - chunk.atMicros) ~/ 1000;
    _remember(
      _pendingCompletions,
      incoming.sessionId,
      _PendingCompletion(
        idleAtMicros: now,
        requestId: requestId,
        revision: incoming.revision,
        lastChunkAtMicros: chunk?.atMicros,
        chunkCount: chunkCount,
      ),
    );
    _logger.info(
      'marker=completion.idle session_id=${incoming.sessionId} '
      'request_id=${requestId ?? '-'} revision=${incoming.revision} '
      'state=idle disposition=applied '
      'last_chunk_to_idle_ms=$lastChunkToIdleMs chunks=$chunkCount',
    );
  }

  /// Logs the idle-to-paint duration once for the first painted post-frame
  /// that removed the activity bar after the matching idle snapshot.
  void recordCompletionPaint(String? sessionId) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final pending = _pendingCompletions.remove(sessionId);
    if (pending == null) return;
    final now = _monotonicMicros();
    final idleToPaintMs = (now - pending.idleAtMicros) ~/ 1000;
    final lastChunkAtMicros = pending.lastChunkAtMicros;
    final lastChunkToPaintMs =
        lastChunkAtMicros == null ? -1 : (now - lastChunkAtMicros) ~/ 1000;
    _logger.info(
      'marker=completion.paint session_id=$sessionId '
      'request_id=${pending.requestId ?? '-'} revision=${pending.revision} '
      'state=idle idle_to_paint_ms=$idleToPaintMs '
      'last_chunk_to_paint_ms=$lastChunkToPaintMs '
      'chunks=${pending.chunkCount}',
    );
  }

  /// Clears all bounded diagnostic state; intended for isolated tests.
  void resetForTesting() {
    _pendingTap = null;
    _dispatchedRequests.clear();
    _lastChunksBySession.clear();
    _latestRequestBySession.clear();
    _activeSessions.clear();
    _pendingCompletions.clear();
  }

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

  void _rememberSet(LinkedHashSet<String> entries, String value) {
    entries.remove(value);
    entries.add(value);
    while (entries.length > maxTrackedEntries) {
      entries.remove(entries.first);
    }
  }
}

class _PendingTap {
  final int atMicros;
  final int textLength;

  const _PendingTap({required this.atMicros, required this.textLength});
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

class _PendingCompletion {
  final int idleAtMicros;
  final String? requestId;
  final int revision;
  final int? lastChunkAtMicros;
  final int chunkCount;

  const _PendingCompletion({
    required this.idleAtMicros,
    required this.requestId,
    required this.revision,
    required this.lastChunkAtMicros,
    required this.chunkCount,
  });
}
