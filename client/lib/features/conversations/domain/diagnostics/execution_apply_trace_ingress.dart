import '../stores/session_execution_registry.dart';
import 'conversation_latency_trace.dart';

/// Trace-side ingress for authoritative execution snapshots.
///
/// Centralizes the pre-apply retained-state check and disposition recording so
/// the store's snapshot ingress stays behavior-only. While diagnostics are
/// disabled the retained-state check performs no registry lookup.
class ExecutionApplyTraceIngress {
  const ExecutionApplyTraceIngress(this._trace);

  final ConversationLatencyTrace _trace;

  bool get enabled => _trace.enabled;

  /// Captures a wire arrival timestamp before parse/apply work; returns null
  /// without reading the clock when diagnostics are disabled.
  int? captureArrival() => _trace.captureArrivalMicros();

  /// Whether the session had retained execution state before this apply.
  /// Returns false without querying the registry while diagnostics are off.
  bool hadRetainedState(SessionExecutionRegistry registry, String sessionId) {
    if (!_trace.enabled) return false;
    final previous = registry.snapshotFor(sessionId);
    return previous.revision > 0 || previous.updatedAt != null;
  }

  /// Records the apply disposition and completion attribution for [result].
  void record(
    SessionExecutionApplyResult result, {
    required ExecutionApplySource source,
    int? arrivedAtMicros,
    required bool hadRetainedState,
  }) {
    _trace.recordExecutionApply(
      result,
      arrivedAtMicros: arrivedAtMicros,
      source: source,
      hadRetainedState: hadRetainedState,
    );
  }
}
