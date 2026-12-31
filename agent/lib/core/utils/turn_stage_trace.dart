import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';

/// Monotonic clock used by one [TurnStageTrace].
typedef TurnStageClock = Duration Function();

/// Closed-set field tokens emitted by stage trace owners.
enum TurnStageToken { hit, miss, none, ok, error, reuse, connect }

/// One bounded, opt-in diagnostic marker for a send/turn stage.
///
/// The trace is scoped to a Dart [Zone] for the duration of one turn, so every
/// owner on the send/commit path (orchestrator, turn executor, runner, catalog,
/// MCP runtime, context builder, session store) can record its stage without
/// changing method signatures. Every line carries only daemon trace identity,
/// privacy-safe correlated ids, counts, booleans, closed-set tokens, and
/// monotonic durations; message content, file paths, credentials, provider
/// payloads, and caller-supplied identifier text never enter it.
class TurnStageTrace {
  static final Logger _logger = Logger('TurnStageTrace');
  static final Object _zoneKey = Object();
  static final Object _clearedZoneValue = Object();
  static const int maxLineLength = 512;
  static const int maxStageLines = 96;
  static const int maxNonMilestoneLines = 64;
  static const int maxMcpServerLines = 16;
  static const int maxRepeatedStageLines = 8;
  static const int maxDiscoveryLines = 4;
  static const int maxSummaryParts = 16;
  static const int maxSummaryPhases = 4;

  /// Summary stages are emitted only above this total, so ordinary sends pay
  /// nothing extra beyond their existing bounded stage lines.
  static const Duration summaryThreshold = Duration(milliseconds: 500);
  static int _nextTraceId = 0;

  /// Test seam for deterministic durations. Production uses a monotonic
  /// [Stopwatch]; a test can install an auto-advancing or controlled clock.
  @visibleForTesting
  static TurnStageClock Function()? debugClockFactory;

  static final RegExp _namePattern = RegExp(r'^[a-z][a-z0-9_]{0,39}$');
  static final RegExp _fieldKeyPattern = RegExp(r'^[a-z][a-z0-9_]{0,31}$');
  static const int _maxDigestInputChars = 512;

  /// Milestone stages are bounded per category but keep reserved capacity so
  /// a high-cardinality discovery loop cannot displace root or terminal work.
  static const Set<String> _milestoneStages = {
    'intake',
    'admission',
    'enqueue',
    'queued_claim',
    'ctor',
    'reload_history',
    'append_root',
    'attachments_admission',
    'notify_message',
    'echo',
    'save_history',
    'capture_context_usage',
    'terminal_commit',
    'post_commit_lookup',
    'terminal_emit',
  };

  static const Set<String> _singletonMilestoneStages = {
    'intake',
    'admission',
    'enqueue',
    'queued_claim',
    'ctor',
    'append_root',
    'attachments_admission',
    'notify_message',
    'echo',
    'capture_context_usage',
    'terminal_commit',
    'post_commit_lookup',
    'terminal_emit',
  };

  final int traceId;
  final String _sessionDigest;
  final String? _requestDigest;
  final TurnStageClock _clock;
  final Duration _startedAt;
  int _sequence = 0;
  int _emittedLines = 0;
  int _nonMilestoneLines = 0;
  bool _truncationLogged = false;
  final Map<String, int> _stageCounts = <String, int>{};
  final Map<String, Duration> _phaseStarts = <String, Duration>{};
  final Map<String, Map<String, Duration>> _summaryParts =
      <String, Map<String, Duration>>{};
  final Map<String, Duration> _fileAccess = <String, Duration>{};
  int _fileAccessDepth = 0;
  Duration? _fileAccessStartedAt;
  String? _fileAccessPhase;
  final Set<String> _summaryEmitted = <String>{};

  TurnStageTrace._({
    required this.traceId,
    required String sessionDigest,
    required String? requestDigest,
    required TurnStageClock clock,
    required Duration startedAt,
  }) : _sessionDigest = sessionDigest,
       _requestDigest = requestDigest,
       _clock = clock,
       _startedAt = startedAt {
    _phaseStarts['root_commit'] = Duration.zero;
  }

  /// Starts one trace when [enabled] is true; returns null otherwise so the
  /// default path allocates no trace object, clock, zone, or formatted work.
  static TurnStageTrace? start({
    required bool enabled,
    required String sessionId,
    String? requestId,
  }) {
    if (!enabled) return null;
    final factory = debugClockFactory ?? _monotonicClock;
    final clock = factory();
    final startedAt = clock();
    return TurnStageTrace._(
      traceId: ++_nextTraceId,
      sessionDigest: _digestId(sessionId),
      requestDigest: _digestRequestId(requestId),
      clock: clock,
      startedAt: startedAt,
    );
  }

  /// Derives a short privacy-safe request correlation digest only for IDs
  /// that fit the bounded input. Out-of-range IDs are omitted (`request=-`)
  /// so distinct long IDs never share hash input; the daemon trace number
  /// remains the correlation identity. UTF-16 code units are hashed
  /// losslessly as little-endian byte pairs so distinct lone surrogates never
  /// collapse to the same UTF-8 replacement bytes.
  static String? _digestRequestId(String? value) {
    if (value == null || value.isEmpty) return null;
    if (value.length > _maxDigestInputChars) return null;
    final bytes = Uint8List(value.length * 2);
    for (var index = 0; index < value.length; index++) {
      final unit = value.codeUnitAt(index);
      bytes[index * 2] = unit & 0xff;
      bytes[index * 2 + 1] = unit >> 8;
    }
    final digest = sha256.convert(bytes).toString();
    return digest.substring(0, 16);
  }

  static TurnStageClock _monotonicClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  /// Derives a short, stable, privacy-safe correlation token at creation time.
  ///
  /// Input is bounded before UTF-8 hashing so a pathological internal id
  /// cannot force full-length temporary allocations or work on every marker.
  static String _digestId(String value) {
    final bounded = value.length <= _maxDigestInputChars
        ? value
        : value.substring(0, _maxDigestInputChars);
    final material = value.length <= _maxDigestInputChars
        ? bounded
        : '$bounded:${value.length}';
    final digest = sha256.convert(utf8.encode(material)).toString();
    return digest.substring(0, 16);
  }

  /// The trace active for the current asynchronous zone, if any.
  static TurnStageTrace? get current {
    final value = Zone.current[_zoneKey];
    return value is TurnStageTrace ? value : null;
  }

  /// Runs [body] with this trace visible to every nested async operation.
  R runZoned<R>(R Function() body) =>
      Zone.current.fork(zoneValues: {_zoneKey: this}).run(body);

  /// Runs [body] in an explicit trace zone when enabled, avoiding a zone fork
  /// on the disabled production path.
  static R runIfActive<R>(TurnStageTrace? trace, R Function() body) =>
      trace == null ? body() : trace.runZoned(body);

  /// Attributes wall time awaited inside [body] to the latest marked summary
  /// phase. Concurrent tracked waits share one union interval so parallel
  /// file operations are not double-counted.
  static Future<T> trackFileAccess<T>(Future<T> Function() body) {
    final trace = current;
    if (trace == null) return body();
    return trace._trackFileAccess(body);
  }

  /// Runs [body] in a fresh trace zone that never inherits a caller's trace.
  ///
  /// Used for queued handoff work even when tracing is disabled so an older
  /// turn's zone value cannot be attributed to the claimed turn. When both
  /// the explicit trace and the inherited trace are absent, [body] runs
  /// directly without a disabled-path zone fork.
  static R runIn<R>(TurnStageTrace? trace, R Function() body) {
    if (trace == null && current == null) return body();
    return Zone.current
        .fork(zoneValues: {_zoneKey: trace ?? _clearedZoneValue})
        .run(body);
  }

  /// Starts measuring one stage.
  TurnStageWatch begin() => TurnStageWatch._(this, _clock());

  Duration _elapsedNow() {
    final elapsed = _clock() - _startedAt;
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  /// Marks the trace clock position for a later phase summary.
  void markPhase(String name) {
    if (_phaseStarts.length >= maxSummaryPhases &&
        !_phaseStarts.containsKey(name)) {
      return;
    }
    _phaseStarts.putIfAbsent(name, _elapsedNow);
  }

  /// Adds one measured preparation part to the open summary phase: the root
  /// commit until it closes, then the first-model-send preparation behind it.
  void notePreparationPart(String part, Duration? elapsed) {
    noteSummaryPart(
      _phaseStarts.containsKey('root_commit')
          ? 'root_commit'
          : 'first_model_send',
      part,
      elapsed,
    );
  }

  /// Adds one measured part to a later summary line for [phase].
  void noteSummaryPart(String phase, String part, Duration? elapsed) {
    if (elapsed == null) return;
    if (_summaryParts.length >= maxSummaryPhases &&
        !_summaryParts.containsKey(phase)) {
      return;
    }
    final parts = _summaryParts.putIfAbsent(phase, () => <String, Duration>{});
    if (parts.length >= maxSummaryParts && !parts.containsKey(part)) return;
    parts[part] = (parts[part] ?? Duration.zero) + elapsed;
  }

  /// Emits one summary line for [name] with its noted parts only when
  /// [elapsed] is above [threshold]; at most once per trace and name.
  void emitSummary(
    String name,
    Duration elapsed, {
    Duration threshold = summaryThreshold,
  }) {
    if (elapsed <= threshold) return;
    if (_summaryEmitted.length >= maxSummaryPhases &&
        !_summaryEmitted.contains(name)) {
      return;
    }
    if (!_summaryEmitted.add(name)) return;
    stage(
      name,
      duration: elapsed,
      fields: {
        ...?_summaryParts[name],
        'file_ms': _fileAccess[name] ?? Duration.zero,
        'isolate_ms': _nonNegative(elapsed - (_fileAccess[name] ?? Duration.zero)),
      },
    );
  }

  /// Emits the summary for a marked [phase] from its mark until now.
  void finishPhase(String phase, {Duration threshold = summaryThreshold}) {
    final start = _phaseStarts.remove(phase);
    if (start == null) return;
    emitSummary(phase, _nonNegative(_elapsedNow() - start), threshold: threshold);
  }

  Duration _nonNegative(Duration value) =>
      value.isNegative ? Duration.zero : value;

  Future<T> _trackFileAccess<T>(Future<T> Function() body) async {
    _beginFileAccess();
    try {
      return await body();
    } finally {
      _endFileAccess();
    }
  }

  void _beginFileAccess() {
    if (_fileAccessDepth++ > 0) return;
    _fileAccessStartedAt = _clock();
    _fileAccessPhase = _phaseStarts.isEmpty ? null : _phaseStarts.keys.last;
  }

  void _endFileAccess() {
    if (_fileAccessDepth <= 0) return;
    _fileAccessDepth--;
    if (_fileAccessDepth > 0) return;
    final start = _fileAccessStartedAt;
    final phase = _fileAccessPhase;
    _fileAccessStartedAt = null;
    _fileAccessPhase = null;
    if (start == null || phase == null) return;
    final elapsed = _nonNegative(_clock() - start);
    if (_fileAccess.length >= maxSummaryPhases &&
        !_fileAccess.containsKey(phase)) {
      return;
    }
    _fileAccess[phase] = (_fileAccess[phase] ?? Duration.zero) + elapsed;
  }

  /// Whether [name] has remaining budget and per-stage capacity.
  bool canRecord(String name) {
    if (_emittedLines >= maxStageLines) return false;
    final limit = _stageLimit(name);
    if ((_stageCounts[name] ?? 0) >= limit) return false;
    if (!_milestoneStages.contains(name) &&
        _nonMilestoneLines >= maxNonMilestoneLines) {
      return false;
    }
    return true;
  }

  /// Emits the single omission marker after a caller short-circuits on budget.
  void noteOmitted() => _emitTruncationMarker();

  int _stageLimit(String name) {
    if (_singletonMilestoneStages.contains(name)) return 1;
    if (name == 'mcp_server') return maxMcpServerLines;
    if (name.startsWith('discovery_')) return maxDiscoveryLines;
    if (name == 'reload_history' ||
        name == 'save_history' ||
        _milestoneStages.contains(name)) {
      return maxRepeatedStageLines;
    }
    return 8;
  }

  Duration _elapsedSince(TurnStageWatch watch) {
    final delta = _clock() - watch._startedAt;
    return delta.isNegative ? Duration.zero : delta;
  }

  /// Records one bounded marker line for [name].
  ///
  /// [watch] supplies the stage duration when [duration] is absent. Stage and
  /// field names are validated against a strict lowercase identifier grammar;
  /// unsupported field values are dropped rather than stringified, and the
  /// whole line is bounded to [maxLineLength] characters. Budget checks run
  /// before the clock or field formatting. At most [maxStageLines] stage lines
  /// are emitted plus one `trace_truncated` marker line.
  void stage(
    String name, {
    TurnStageWatch? watch,
    Duration? duration,
    Map<String, Object?> fields = const {},
  }) {
    if (!_namePattern.hasMatch(name)) return;
    if (!canRecord(name)) {
      _emitTruncationMarker();
      return;
    }
    final now = _clock();
    final measured =
        duration ?? (watch == null ? Duration.zero : now - watch._startedAt);
    final safeDuration = measured.isNegative ? Duration.zero : measured;
    final at = now - _startedAt;
    final safeAt = at.isNegative ? Duration.zero : at;
    final buffer = StringBuffer()
      ..write('turn_stage trace=$traceId seq=${++_sequence} ')
      ..write('session=$_sessionDigest ')
      ..write('request=${_requestDigest ?? '-'} ')
      ..write('stage=$name ')
      ..write('at_ms=${_millis(safeAt)} ms=${_millis(safeDuration)}');
    for (final entry in fields.entries) {
      if (!_fieldKeyPattern.hasMatch(entry.key)) continue;
      final value = _formatFieldValue(entry.value);
      if (value == null) continue;
      buffer
        ..write(' ')
        ..write(entry.key)
        ..write('=')
        ..write(value);
    }
    var line = buffer.toString();
    if (line.length > maxLineLength) {
      line = '${line.substring(0, maxLineLength - 3)}...';
    }
    _emittedLines++;
    _stageCounts[name] = (_stageCounts[name] ?? 0) + 1;
    if (!_milestoneStages.contains(name)) {
      _nonMilestoneLines++;
    }
    _logger.info(line);
  }

  void _emitTruncationMarker() {
    if (_truncationLogged) return;
    _truncationLogged = true;
    final now = _clock();
    final at = now - _startedAt;
    final safeAt = at.isNegative ? Duration.zero : at;
    final buffer = StringBuffer()
      ..write('turn_stage trace=$traceId seq=${++_sequence} ')
      ..write('session=$_sessionDigest ')
      ..write('request=${_requestDigest ?? '-'} ')
      ..write('stage=trace_truncated ')
      ..write('at_ms=${_millis(safeAt)} ms=0.00 omitted=1');
    var line = buffer.toString();
    if (line.length > maxLineLength) {
      line = '${line.substring(0, maxLineLength - 3)}...';
    }
    _logger.info(line);
  }
}

/// A stage start captured from a [TurnStageTrace].
class TurnStageWatch {
  TurnStageWatch._(this._trace, this._startedAt);

  final TurnStageTrace _trace;
  final Duration _startedAt;

  TurnStageTrace get trace => _trace;

  /// Captures elapsed time for a caller that summarizes after the timed region.
  Duration finish() => _trace._elapsedSince(this);
}

String _millis(Duration duration) =>
    (duration.inMicroseconds / 1000).toStringAsFixed(2);

final RegExp _enumValuePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$');

String? _formatFieldValue(Object? value) {
  if (value == null) return null;
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) return value.toString();
  if (value is double) return value.isFinite ? value.toString() : null;
  if (value is Duration) {
    final safe = value.isNegative ? Duration.zero : value;
    return _millis(safe);
  }
  if (value is Enum) {
    final name = value.name;
    return _enumValuePattern.hasMatch(name) ? name : null;
  }
  return null;
}
