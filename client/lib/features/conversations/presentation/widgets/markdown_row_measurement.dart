import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

/// Compile-time collection opt-in for assistant Markdown row aggregates.
///
/// Reuses the established T1 `SANAD_LATENCY_TRACE=true` trace opt-in, defaults
/// off, and is forced off in release builds.
const bool markdownRowProbeCollectionEnabled =
    !kReleaseMode && bool.fromEnvironment('SANAD_LATENCY_TRACE');

/// Creates the Home-scoped probe shared by both rendering arms when collection
/// is compiled in; returns null in normal and release builds.
MarkdownRenderProbe? createMarkdownHomeProbe() =>
    markdownRowProbeCollectionEnabled ? MarkdownRenderProbe() : null;

/// Per-row aggregate collector for one assistant Markdown row.
///
/// Counters are recorded locally and forwarded to the shared scope probe. When
/// the row finishes, one bounded aggregate counters/timing line is emitted
/// through the existing trace channel.
class MarkdownRowMeasurement {
  factory MarkdownRowMeasurement({
    required MarkdownRenderProbe rootProbe,
    required bool lockedArm,
    MonotonicMicros? monotonicMicros,
  }) {
    return MarkdownRowMeasurement._(
      MarkdownRenderProbe(sink: rootProbe),
      lockedArm ? 'before' : 'after',
      monotonicMicros ?? _startStopwatch(),
    );
  }

  MarkdownRowMeasurement._(this.probe, this._arm, this._monotonicMicros) {
    _startedMicros = _monotonicMicros();
  }

  final MarkdownRenderProbe probe;
  final String _arm;
  final MonotonicMicros _monotonicMicros;
  late final int _startedMicros;
  bool _finished = false;

  bool get isFinished => _finished;

  void finish() {
    if (_finished) return;
    _finished = true;
    final now = _monotonicMicros();
    final elapsedMicros = now >= _startedMicros ? now - _startedMicros : 0;
    final p = probe;
    ConversationLatencyTrace.instance.recordMarkdownRowFinished(
      arm: _arm,
      elapsedMs: elapsedMicros ~/ 1000,
      parseCalls: p.parseCalls,
      parsedSourceUnits: p.parsedSourceUnits,
      buildCalls: p.buildCalls,
      builtSourceUnits: p.builtSourceUnits,
      materializationReads: p.materializationReads,
      materializedSourceUnits: p.materializedSourceUnits,
      directionScans: p.directionScans,
      fallbackRevisions: p.fallbackRevisions,
      cacheHits: p.cacheHits,
      cacheMisses: p.cacheMisses,
      promotions: p.promotions,
      completedBlockBuilds: p.completedBlockBuilds,
      tailBuilds: p.tailBuilds,
    );
  }

  static MonotonicMicros _startStopwatch() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsedMicroseconds;
  }
}
