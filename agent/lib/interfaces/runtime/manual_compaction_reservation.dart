import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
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

  bool _claimed = false;
  bool _stopping = false;
  bool _settled = false;

  /// Stop has not taken it.
  bool get isClaimable => !_stopping && !_settled;

  /// Only a claimed reservation is a running owner that may own steers.
  bool get isClaimed => _claimed;
  void markClaimed() => _claimed = true;

  /// Whether [notice] belongs to this exact reservation: none, or a waiting
  /// notice naming its compaction id. Another owner's wait stays untouched.
  bool ownsNotice(RuntimeNotice? notice) =>
      notice == null ||
      (notice.status == RuntimeNoticeStatus.waiting &&
          (notice.runId == compactionId ||
              notice.requestId == 'compaction:$compactionId'));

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
