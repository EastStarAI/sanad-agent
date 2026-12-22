import 'dart:async';

import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';

/// Lifecycle of one live manual `/compact` owner.
///
/// Only the phase moves: identity, cancellation scope and the pinned input
/// stay final, so a claim, a Stop decision and the terminal release all compare
/// the same exact owner instead of looking it up again.
enum ManualCompactionPhase { reserved, preparing, running, stopping, settled }

/// One exact manual compaction reservation.
///
/// It is deliberately not an `ActiveRun`: it owns no turn, no work item and no
/// queue, and it never masquerades as a steerable or replaceable turn. It is
/// the identity Stop invalidates and the single seam the terminal settles, so
/// admission never projects a second running owner and never drains on its own.
class ManualCompactionReservation {
  ManualCompactionReservation({
    required this.sessionId,
    required this.compactionId,
    required this.requestId,
    required this.cancellationScope,
    required this.pinnedInput,
  });

  /// A test-only barrier entry that owns no scope and no engine work.
  ManualCompactionReservation.debugBarrier(this.sessionId)
    : compactionId = 'barrier',
      requestId = 'barrier',
      cancellationScope = RunCancellationScope(
        sessionId: sessionId,
        runId: 'barrier',
        workItemId: null,
        generation: 0,
      ),
      pinnedInput = null;

  final String sessionId;
  final String compactionId;
  final String requestId;
  final RunCancellationScope cancellationScope;

  /// The conversation revision the summary input was frozen at.
  final Object? pinnedInput;

  ManualCompactionPhase _phase = ManualCompactionPhase.reserved;
  final Completer<void> _settled = Completer<void>();

  ManualCompactionPhase get phase => _phase;
  bool get isSettled => _phase == ManualCompactionPhase.settled;
  bool get isStopping => _phase == ManualCompactionPhase.stopping;

  /// Completes once, after the terminal committed.
  Future<void> get settled => _settled.future;

  /// The reservation still owns the session: Stop has not taken it.
  bool get isClaimable =>
      _phase == ManualCompactionPhase.reserved ||
      _phase == ManualCompactionPhase.preparing;

  bool beginPreparing() {
    if (_phase != ManualCompactionPhase.reserved) return false;
    _phase = ManualCompactionPhase.preparing;
    return true;
  }

  /// Claims the prepared reservation for execution.
  bool claim() {
    if (_phase != ManualCompactionPhase.preparing) return false;
    _phase = ManualCompactionPhase.running;
    return true;
  }

  /// The Stop decision takes the owner synchronously; a later claim is
  /// refused and publication closes before any await.
  bool requestStop() {
    if (isSettled || _phase == ManualCompactionPhase.stopping) return false;
    _phase = ManualCompactionPhase.stopping;
    cancellationScope.invalidate();
    return true;
  }

  /// The single post-commit release; idempotent so Stop and the terminal
  /// cannot settle the same owner twice.
  bool settle() {
    if (isSettled) return false;
    _phase = ManualCompactionPhase.settled;
    _settled.complete();
    return true;
  }
}
