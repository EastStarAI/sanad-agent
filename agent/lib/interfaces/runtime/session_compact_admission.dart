import 'dart:async';

import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:uuid/uuid.dart';

import 'manual_compaction_reservation.dart';

/// Runs one session-scoped mutation on the shared Stop chain.
typedef SessionOperationSerializer =
    Future<T> Function<T>(String sessionId, Future<T> Function() action);

/// Admits one manual `/compact` request and reports the typed outcome the
/// command answers with.
///
/// The shared per-session chain holds only the barrier checks and the owner
/// reservation: preparation runs outside it so Send and Stop are served while
/// a compaction prepares. The claim re-enters the chain, rechecks the exact
/// owner and the pinned input, and the accepted reply is answered once, after
/// the durable claim (or the no-op), before any summary I/O.
class SessionCompactAdmission {
  SessionCompactAdmission({
    required Map<String, ManualCompactionReservation> owners,
    required bool Function(String sessionId) isSessionBusy,
    required Object? Function(String sessionId) pinInput,
    required bool Function(String sessionId, Object? pinnedInput)
    isInputCurrent,
    required SessionOperationSerializer serializeOperation,
    required void Function(String sessionId) drainNextQueuedEvent,
    required Future<CompactionEngineRequest?> Function({
      required String sessionId,
      required String compactionId,
      required RunCancellationScope cancellationScope,
    })
    prepare,
    required Future<CompactionOutcome?> Function(
      CompactionEngineRequest request, {
      void Function()? onClaimed,
    })
    runCompaction,
    required bool Function(String sessionId) hasStartedRow,
    required bool Function() isAvailable,
  }) : _owners = owners,
       _isSessionBusy = isSessionBusy,
       _pinInput = pinInput,
       _isInputCurrent = isInputCurrent,
       _serializeOperation = serializeOperation,
       _drainNextQueuedEvent = drainNextQueuedEvent,
       _prepare = prepare,
       _runCompaction = runCompaction,
       _hasStartedRow = hasStartedRow,
       _isAvailable = isAvailable;

  final Map<String, ManualCompactionReservation> _owners;
  final bool Function(String sessionId) _isSessionBusy;
  final Object? Function(String sessionId) _pinInput;
  final bool Function(String sessionId, Object? pinnedInput) _isInputCurrent;
  final SessionOperationSerializer _serializeOperation;
  final void Function(String sessionId) _drainNextQueuedEvent;
  final Future<CompactionEngineRequest?> Function({
    required String sessionId,
    required String compactionId,
    required RunCancellationScope cancellationScope,
  })
  _prepare;
  final Future<CompactionOutcome?> Function(
    CompactionEngineRequest request, {
    void Function()? onClaimed,
  })
  _runCompaction;
  final bool Function(String sessionId) _hasStartedRow;
  final bool Function() _isAvailable;

  /// The legacy no-change reply: no boundary moved and no new token is added.
  static Map<String, dynamic> _noOp(String sessionId, String requestId) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': 'no_op',
  };

  static Map<String, dynamic> _busy(String sessionId, String requestId) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': CompactionFailureReason.sessionBusy.wireValue,
    'failure_reason': CompactionFailureReason.sessionBusy.wireValue,
    'failure_stage': CompactionFailureStage.preparation,
    'failure_cause': CompactionFailureCause.sessionBusy,
  };

  static Map<String, dynamic> _inProgress(String sessionId, String requestId) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': CompactionFailureReason.compactionInProgress.wireValue,
    'failure_reason': CompactionFailureReason.compactionInProgress.wireValue,
    'failure_stage': CompactionFailureStage.preparation,
    'failure_cause': CompactionFailureCause.compactionInProgress,
  };

  static Map<String, dynamic> _unavailable(String sessionId, String requestId) =>
      {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'unavailable',
        'failure_reason': 'unavailable',
        'failure_stage': CompactionFailureStage.preparation,
        'failure_cause': CompactionFailureCause.unavailable,
      };

  /// Manual `/compact` admission.
  ///
  /// Exactly one admission result is returned: a rejection before the
  /// reservation, a no-op when Stop took the owner before the durable claim, or
  /// an accepted compaction id that is already claimed and therefore
  /// guaranteed a terminal.
  Future<Map<String, dynamic>> admit({
    required String sessionId,
    required String requestId,
  }) async {
    // Only checks and the reservation are under the chain.
    final reserved = await _serializeOperation<Object>(
      sessionId,
      () async {
        if (_isSessionBusy(sessionId)) {
          return _busy(sessionId, requestId);
        }
        if (_owners.containsKey(sessionId)) {
          return _inProgress(sessionId, requestId);
        }
        if (_hasStartedRow(sessionId)) {
          return _inProgress(sessionId, requestId);
        }
        if (!_isAvailable()) {
          return _unavailable(sessionId, requestId);
        }
        final compactionId = const Uuid().v4();
        final reservation = ManualCompactionReservation(
          sessionId: sessionId,
          compactionId: compactionId,
          requestId: requestId,
          // Plan 619a: one manual scope keyed by the compaction id. This
          // reservation owns it, so it closes it on every exit; a borrowed
          // turn scope is never closed here.
          cancellationScope: RunCancellationScope(
            sessionId: sessionId,
            runId: compactionId,
            workItemId: null,
            generation: 0,
          ),
          pinnedInput: _pinInput(sessionId),
        );
        _owners[sessionId] = reservation;
        return reservation;
      },
    );
    if (reserved is! ManualCompactionReservation) {
      return reserved as Map<String, dynamic>;
    }
    final reservation = reserved;

    final CompactionEngineRequest? engineRequest;
    try {
      engineRequest = await _prepare(
        sessionId: sessionId,
        compactionId: reservation.compactionId,
        cancellationScope: reservation.cancellationScope,
      );
    } on CompactionCancelled {
      // The terminal travels on the lifecycle event only; the correlated reply
      // keeps its legacy shape.
      return _settle(reservation, requestId, _noOp(sessionId, requestId));
    } catch (error) {
      final diagnostics = CompactionDiagnostics.classify(
        error,
        stageHint: CompactionFailureStage.preparation,
      );
      return _settle(
        reservation,
        requestId,
        {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': 'failed',
          'failure_reason': diagnostics.failureReason.wireValue,
          'failure_stage': diagnostics.stage,
          'failure_cause': diagnostics.cause,
        },
      );
    }
    if (engineRequest == null) {
      return _settle(
        reservation,
        requestId,
        {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': 'invalid_request',
          'failure_reason': 'invalid_request',
          'failure_stage': CompactionFailureStage.preparation,
          'failure_cause': CompactionFailureCause.invalidRequest,
        },
      );
    }
    if (!reservation.beginPreparing()) {
      // Stop took the owner while preparation ran; no row was written.
      return _settle(reservation, requestId, _noOp(sessionId, requestId));
    }

    // Claim under the chain: the exact owner and the pinned input.
    final claim = await _serializeOperation<_ManualClaim>(
      sessionId,
      () async {
        if (!identical(_owners[sessionId], reservation) ||
            !reservation.isClaimable) {
          return _ManualClaim.stopped;
        }
        if (_isSessionBusy(sessionId)) return _ManualClaim.busy;
        if (!_isInputCurrent(sessionId, reservation.pinnedInput)) {
          return _ManualClaim.inputChanged;
        }
        return reservation.claim()
            ? _ManualClaim.claimed
            : _ManualClaim.stopped;
      },
    );
    switch (claim) {
      case _ManualClaim.claimed:
        break;
      case _ManualClaim.busy:
        return _settle(reservation, requestId, _busy(sessionId, requestId));
      case _ManualClaim.inputChanged:
        return _settle(reservation, requestId, _noOp(sessionId, requestId));
      case _ManualClaim.stopped:
        return _settle(reservation, requestId, _noOp(sessionId, requestId));
    }

    final claimed = Completer<void>();
    final execution = _execute(reservation, engineRequest, claimed);
    // The first of claim/terminal decides the reply: a Stop that won before the
    // durable claim answers no-op instead of an id the CLI would wait on.
    await Future.any<Object?>([
      claimed.future,
      execution,
    ]);
    if (!claimed.isCompleted) {
      final result = await execution;
      final error = result.error;
      if (error == null) {
        return _outcomeReply(
          sessionId,
          requestId,
          reservation.compactionId,
          result.outcome,
        );
      }
      final diagnostics = CompactionDiagnostics.classify(error);
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'failed',
        'failure_reason': diagnostics.failureReason.wireValue,
        'compaction_id': reservation.compactionId,
        'failure_stage': diagnostics.stage,
        'failure_cause': diagnostics.cause,
      };
    }
    return {
      'session_id': sessionId,
      'request_id': requestId,
      'outcome': 'accepted',
      'compaction_id': reservation.compactionId,
    };
  }

  /// Runs the summary after the accepted reply and releases the owner at its
  /// terminal. A pre-claim error still answers the correlated reply; after the
  /// claim it belongs to the lifecycle event only.
  Future<({CompactionOutcome? outcome, Object? error})> _execute(
    ManualCompactionReservation reservation,
    CompactionEngineRequest request,
    Completer<void> claimed,
  ) async {
    try {
      final outcome = await _runCompaction(
        request,
        onClaimed: () {
          if (!claimed.isCompleted) claimed.complete();
        },
      );
      return (outcome: outcome, error: null);
    } catch (error) {
      return (outcome: null, error: error);
    } finally {
      await reservation.cancellationScope.cancel();
      _release(reservation);
    }
  }

  Map<String, dynamic> _outcomeReply(
    String sessionId,
    String requestId,
    String compactionId,
    CompactionOutcome? outcome,
  ) {
    if (outcome == null || outcome.status == CompactionStatus.cancelled) {
      return _noOp(sessionId, requestId);
    }
    if (outcome.status == CompactionStatus.completed) {
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'accepted',
        'compaction_id': outcome.compactionId,
      };
    }
    return {
      'session_id': sessionId,
      'request_id': requestId,
      'outcome': 'failed',
      'failure_reason': outcome.failureReason?.wireValue,
      'compaction_id': outcome.compactionId,
      if (outcome.failureStage != null) 'failure_stage': outcome.failureStage,
      if (outcome.failureCause != null) 'failure_cause': outcome.failureCause,
    };
  }

  /// Answers one rejection and releases the owner it reserved.
  Map<String, dynamic> _settle(
    ManualCompactionReservation reservation,
    String requestId,
    Map<String, dynamic> reply,
  ) {
    _release(reservation);
    return reply;
  }

  /// The one post-commit release seam: removes only the matching owner and
  /// drains once, and only when this call settled it.
  void _release(ManualCompactionReservation reservation) {
    if (!identical(_owners[reservation.sessionId], reservation)) return;
    _owners.remove(reservation.sessionId);
    if (reservation.settle()) {
      _drainNextQueuedEvent(reservation.sessionId);
    }
  }
}

enum _ManualClaim { claimed, busy, inputChanged, stopped }
