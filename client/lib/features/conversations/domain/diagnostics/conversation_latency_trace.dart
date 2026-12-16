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
    final requestKey = _idKey(requestId);
    final sessionKey = _idKey(sessionId);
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
    _remember(_latestRequestBySession, sessionKey, requestToken);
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
    final elapsedMs = (_monotonicMicros() - dispatch.atMicros) ~/ 1000;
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

  /// Records one streamed thought/content chunk arrival without logging it.
  void recordStreamChunk(String? sessionId) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final sessionKey = _idKey(sessionId);
    final now = _monotonicMicros();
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
  void recordExecutionApply(SessionExecutionApplyResult result) {
    if (!enabled) return;
    final incoming = result.incoming;
    final sessionKey = _idKey(incoming.sessionId);
    final sessionToken = _idToken(incoming.sessionId);
    if (result.disposition != SessionExecutionApplyDisposition.idempotent) {
      _logger.info(
        _singleLine(
          'marker=execution.apply session_id=$sessionToken '
          'revision=${incoming.revision} '
          'state=${_safeField(incoming.state.name)} '
          'disposition=${_safeField(result.disposition.name)} '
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
      _rememberSet(_activeSessions, sessionKey);
      return;
    }
    if (result.disposition != SessionExecutionApplyDisposition.applied) return;

    final chunk = _lastChunksBySession.remove(sessionKey);
    final wasActive = _activeSessions.remove(sessionKey) || chunk != null;
    if (!wasActive) return;

    final now = _monotonicMicros();
    final requestToken = incoming.requestId != null
        ? _idToken(incoming.requestId)
        : _latestRequestBySession[sessionKey];
    final chunkCount = chunk?.count ?? 0;
    final lastChunkToIdleMs = chunk == null ? -1 : (now - chunk.atMicros) ~/ 1000;
    _remember(
      _pendingCompletions,
      sessionKey,
      _PendingCompletion(
        idleAtMicros: now,
        sessionToken: sessionToken,
        requestToken: requestToken,
        revision: incoming.revision,
        lastChunkAtMicros: chunk?.atMicros,
        chunkCount: chunkCount,
      ),
    );
    _logger.info(
      _singleLine(
        'marker=completion.idle session_id=$sessionToken '
        'request_id=${requestToken ?? '-'} revision=${incoming.revision} '
        'state=idle disposition=applied '
        'last_chunk_to_idle_ms=$lastChunkToIdleMs chunks=$chunkCount',
      ),
    );
  }

  /// Logs the idle-to-paint duration once for the first painted post-frame
  /// that removed the activity bar after the matching idle snapshot.
  void recordCompletionPaint(String? sessionId) {
    if (!enabled) return;
    if (sessionId == null || sessionId.isEmpty) return;
    final pending = _pendingCompletions.remove(_idKey(sessionId));
    if (pending == null) return;
    final now = _monotonicMicros();
    final idleToPaintMs = (now - pending.idleAtMicros) ~/ 1000;
    final lastChunkAtMicros = pending.lastChunkAtMicros;
    final lastChunkToPaintMs =
        lastChunkAtMicros == null ? -1 : (now - lastChunkAtMicros) ~/ 1000;
    _logger.info(
      _singleLine(
        'marker=completion.paint session_id=${pending.sessionToken} '
        'request_id=${pending.requestToken ?? '-'} revision=${pending.revision} '
        'state=idle idle_to_paint_ms=$idleToPaintMs '
        'last_chunk_to_paint_ms=$lastChunkToPaintMs '
        'chunks=${pending.chunkCount}',
      ),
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
    for (final unit in raw.codeUnits) {
      if (!_isSafeIdChar(unit)) {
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
  for (final unit in raw.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Bounds and sanitizes a small enum-like field to printable ASCII tokens.
String _safeField(String? value) {
  if (value == null || value.isEmpty) return '-';
  final buffer = StringBuffer();
  for (final unit in value.codeUnits) {
    if (buffer.length >= ConversationLatencyTrace.maxFieldLength) break;
    buffer.writeCharCode(_isSafeIdChar(unit) ? unit : 0x5F);
  }
  return buffer.isEmpty ? '-' : buffer.toString();
}

/// Guarantees a single printable ASCII line within [maxLineLength].
String _singleLine(String line) {
  final buffer = StringBuffer();
  for (final unit in line.codeUnits) {
    if (buffer.length >= ConversationLatencyTrace.maxLineLength) break;
    final printable = unit >= 0x20 && unit <= 0x7E;
    buffer.writeCharCode(printable ? unit : 0x20);
  }
  return buffer.toString();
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
  final String sessionToken;
  final String? requestToken;
  final int revision;
  final int? lastChunkAtMicros;
  final int chunkCount;

  const _PendingCompletion({
    required this.idleAtMicros,
    required this.sessionToken,
    required this.requestToken,
    required this.revision,
    required this.lastChunkAtMicros,
    required this.chunkCount,
  });
}
