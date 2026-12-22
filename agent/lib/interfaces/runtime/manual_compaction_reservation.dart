import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';

/// One exact manual compaction reservation: the identity Stop invalidates and
/// the seam the terminal settles. It is not an `ActiveRun` and owns no turn.
class ManualCompactionReservation {
  /// Plan 619a: one manual scope keyed by the compaction id. The reservation
  /// owns it, so it closes it on every exit.
  ManualCompactionReservation({
    required this.sessionId,
    required this.compactionId,
    required this.requestId,
    DateTime? startedAt,
  }) : startedAt = startedAt ?? DateTime.now().toUtc(),
       cancellationScope = RunCancellationScope(
         sessionId: sessionId,
         runId: compactionId,
         workItemId: null,
         generation: 0,
       );

  /// Test seam: a reservation shaped exactly like an admitted manual owner.
  ManualCompactionReservation.debugBarrier(String sessionId)
    : this(
        sessionId: sessionId,
        compactionId: 'debug-barrier',
        requestId: 'debug-barrier',
      );

  final String sessionId;
  final String compactionId;
  final String requestId;
  final DateTime startedAt;
  final RunCancellationScope cancellationScope;

  bool _stopping = false;
  bool _settled = false;

  /// Stop has not taken it.
  bool get isClaimable => !_stopping && !_settled;

  /// Takes the owner synchronously; a later claim is refused.
  bool requestStop() {
    if (!isClaimable) return false;
    _stopping = true;
    cancellationScope.invalidate();
    return true;
  }

  /// The single post-commit release; idempotent against a Stop race.
  bool settle() {
    if (_settled) return false;
    _settled = true;
    return true;
  }
}
