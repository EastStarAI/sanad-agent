import 'dart:async';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';

/// Monotonic clock used by one [TurnStageTrace].
typedef TurnStageClock = Duration Function();

/// One bounded diagnostic marker for a send/turn stage.
///
/// The trace is scoped to a Dart [Zone] for the duration of one turn, so every
/// owner on the send/commit path (orchestrator, turn executor, runner, catalog,
/// MCP runtime, context builder, session store) can record its stage without
/// changing method signatures. Every line carries only ids, counts, size
/// characters, booleans, and monotonic durations; message content, file paths,
/// credentials, and provider payloads never enter it.
class TurnStageTrace {
  static final Logger _logger = Logger('TurnStageTrace');
  static final Object _zoneKey = Object();
  static const int maxLineLength = 512;
  static const int maxStageLines = 96;
  static int _nextTraceId = 0;

  /// Test seam for deterministic durations. Production uses a monotonic
  /// [Stopwatch]; a test can install an auto-advancing or controlled clock.
  @visibleForTesting
  static TurnStageClock Function()? debugClockFactory;

  final int traceId;
  final String sessionId;
  final String? requestId;
  final TurnStageClock _clock;
  final Duration _startedAt;
  int _sequence = 0;
  int _emittedLines = 0;
  bool _truncationLogged = false;

  TurnStageTrace._({
    required this.traceId,
    required this.sessionId,
    required this.requestId,
    required TurnStageClock clock,
  }) : _clock = clock,
       _startedAt = clock();

  factory TurnStageTrace.start({required String sessionId, String? requestId}) {
    final factory = debugClockFactory ?? _monotonicClock;
    return TurnStageTrace._(
      traceId: ++_nextTraceId,
      sessionId: sessionId,
      requestId: requestId,
      clock: factory(),
    );
  }

  static TurnStageClock _monotonicClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  /// The trace active for the current asynchronous zone, if any.
  static TurnStageTrace? get current {
    final value = Zone.current[_zoneKey];
    return value is TurnStageTrace ? value : null;
  }

  /// Runs [body] with this trace visible to every nested async operation.
  R runZoned<R>(R Function() body) =>
      Zone.current.fork(zoneValues: {_zoneKey: this}).run(body);

  /// Starts measuring one stage.
  TurnStageWatch begin() => TurnStageWatch._(this, _clock());

  /// Elapsed time since [watch] began.
  Duration elapsed(TurnStageWatch watch) {
    final delta = _clock() - watch._startedAt;
    return delta.isNegative ? Duration.zero : delta;
  }

  /// Records one bounded marker line for [name].
  ///
  /// [watch] supplies the stage duration when [duration] is absent. Fields are
  /// sanitized to single tokens and the whole line is bounded to
  /// [maxLineLength] characters and [maxStageLines] lines per trace.
  void stage(
    String name, {
    TurnStageWatch? watch,
    Duration? duration,
    Map<String, Object?> fields = const {},
  }) {
    if (_emittedLines >= maxStageLines) {
      if (!_truncationLogged) {
        _truncationLogged = true;
        _logger.info(
          'turn_stage trace=$traceId session=${_token(sessionId, 64)} '
          'request=${_token(requestId ?? '-', 64)} stage=trace_truncated '
          'omitted=1',
        );
      }
      return;
    }
    final now = _clock();
    final measured =
        duration ?? (watch == null ? Duration.zero : now - watch._startedAt);
    final safeDuration = measured.isNegative ? Duration.zero : measured;
    final at = now - _startedAt;
    final buffer = StringBuffer()
      ..write('turn_stage trace=$traceId seq=${++_sequence} ')
      ..write('session=${_token(sessionId, 64)} ')
      ..write('request=${_token(requestId ?? '-', 64)} ')
      ..write('stage=${_token(name, 40)} ')
      ..write('at_ms=${_millis(at)} ms=${_millis(safeDuration)}');
    for (final entry in fields.entries) {
      final value = _formatFieldValue(entry.value);
      if (value == null) continue;
      buffer
        ..write(' ')
        ..write(_token(entry.key, 32))
        ..write('=')
        ..write(value);
    }
    var line = buffer.toString();
    if (line.length > maxLineLength) {
      line = '${line.substring(0, maxLineLength - 3)}...';
    }
    _emittedLines++;
    _logger.info(line);
  }
}

/// A stage start captured from a [TurnStageTrace].
class TurnStageWatch {
  TurnStageWatch._(this._trace, this._startedAt);

  final TurnStageTrace _trace;
  final Duration _startedAt;

  TurnStageTrace get trace => _trace;
  Duration get elapsed => _trace.elapsed(this);
}

String _millis(Duration duration) =>
    (duration.inMicroseconds / 1000).toStringAsFixed(2);

String _token(String input, int max) {
  final trimmed = input.trim();
  final sanitized = trimmed.replaceAll(RegExp(r'[^A-Za-z0-9_.:@+\-]'), '_');
  final effective = sanitized.isEmpty ? '-' : sanitized;
  return effective.length <= max ? effective : effective.substring(0, max);
}

String? _formatFieldValue(Object? value) {
  if (value == null) return null;
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) return value.toString();
  if (value is double) return value.isFinite ? value.toString() : 'nan';
  if (value is Duration) return _millis(value);
  if (value is Enum) return _token(value.name, 64);
  return _token(value.toString(), 64);
}
