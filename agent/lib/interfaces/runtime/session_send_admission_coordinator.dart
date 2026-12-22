import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'blocked_request_replacement_coordinator.dart';
import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_stop_coordinator.dart';

enum QueuedSendOutcome { replaced, enqueued, duplicate, refused }

/// Result of the one Send decision taken under the session chain.
class QueuedSendAdmission {
  final QueuedSendOutcome outcome;

  /// Whether a durable row belongs to this request after the decision.
  final bool durable;

  /// Whether the accepted message was handed to execution (or replaced a
  /// parked owner), so the caller must not treat it as a queued wait.
  final bool handedOff;

  const QueuedSendAdmission._(
    this.outcome, {
    this.durable = true,
    this.handedOff = false,
  });

  QueuedSendAdmission withHandedOff(bool value) =>
      QueuedSendAdmission._(outcome, durable: durable, handedOff: value);

  const QueuedSendAdmission.replaced() : this._(QueuedSendOutcome.replaced);

  const QueuedSendAdmission.refused()
    : this._(QueuedSendOutcome.refused, durable: false);

  const QueuedSendAdmission.enqueued({required bool durable})
    : this._(QueuedSendOutcome.enqueued, durable: durable);

  /// Whether the caller may acknowledge and run this message.
  bool get accepted =>
      outcome == QueuedSendOutcome.replaced ||
      outcome == QueuedSendOutcome.enqueued;

  const QueuedSendAdmission.duplicate()
    : this._(QueuedSendOutcome.duplicate);
}

/// One Send decision under the per-session chain shared with Stop and Retry.
///
/// The chain covers the duplicate lookup, the owner re-read, and either the
/// parked-owner settlement or the ordinary durable enqueue; it is released
/// before provider execution. The body has no await between the owner re-read
/// and the commit, so no other intent can interleave there.
class SessionSendAdmissionCoordinator {
  final SessionStopCoordinator _stopCoordinator;
  final SessionQueueCoordinator _queueCoordinator;
  final BlockedRequestReplacementCoordinator _replacement;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasPendingCancellation;
  final void Function(String sessionId) _drainNextQueuedEvent;

  SessionSendAdmissionCoordinator({
    required SessionStopCoordinator stopCoordinator,
    required SessionQueueCoordinator queueCoordinator,
    required BlockedRequestReplacementCoordinator replacement,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionCommandOutcomePublisher outcomePublisher,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) hasPendingCancellation,
    required void Function(String sessionId) drainNextQueuedEvent,
  }) : _stopCoordinator = stopCoordinator,
       _queueCoordinator = queueCoordinator,
       _replacement = replacement,
       _getPersistedState = getPersistedState,
       _outcomePublisher = outcomePublisher,
       _isSessionBusy = isSessionBusy,
       _hasPendingCancellation = hasPendingCancellation,
       _drainNextQueuedEvent = drainNextQueuedEvent;

  /// [publishAccepted] runs inside the chain for an accepted admission, so no
  /// other intent can observe the released chain before the acknowledgement.
  Future<QueuedSendAdmission> admit({
    required GatewayEvent event,
    required AgentTurnRequest request,
    TurnStageTrace? trace,
    required void Function(QueuedSendAdmission admission) publishAccepted,
  }) {
    final sessionId = event.sessionId;
    return _stopCoordinator.serializeSessionOperation(sessionId, () async {
      final store = _getPersistedState();
      final requestId = request.requestId;
      final existing = requestId == null
          ? null
          : store?.workItems.findByRequestId(sessionId, requestId);
      if (existing != null && requestId != null) {
        final classification = existing.state == SessionWorkState.queued
            ? 'queue'
            : 'think';
        _outcomePublisher.messageClassified(
          event,
          requestId: requestId,
          classification: classification,
        );
        if (!_isSessionBusy(sessionId)) {
          _drainNextQueuedEvent(sessionId);
        }
        return const QueuedSendAdmission.duplicate();
      }
      final owner = store?.findActiveWorkItem(sessionId);
      final notice = store?.findNotice(sessionId);
      if (_replacement.canSettle(
        sessionId: sessionId,
        owner: owner,
        noticeStatus: notice?.status,
      )) {
        final settled = _replacement.settle(
          sessionId: sessionId,
          event: event,
          request: request,
          owner: owner!,
          trace: trace,
        );
        if (settled) {
          const admission = QueuedSendAdmission.replaced();
          publishAccepted(admission);
          _drainNextQueuedEvent(sessionId);
          return admission.withHandedOff(true);
        }
        // Request-correlated refusal: nothing was queued, no stopped event.
        _outcomePublisher.steerRejected(
          event: event,
          requestId: request.requestId,
          code: 'replacement_refused',
          message:
              'The parked request changed before the new message could be '
              'accepted. Nothing was queued; resend the message.',
        );
        return const QueuedSendAdmission.refused();
      }
      // Stop or Retry won the chain and left no parked owner: ordinary
      // admission still runs here so the accepted message starts or hands off
      // the FIFO instead of escaping the chain.
      final queued = _queueCoordinator.enqueue(
        sessionId,
        event,
        request,
        SessionWorkState.queued,
        trace: trace,
      );
      final admission = QueuedSendAdmission.enqueued(durable: queued != null);
      publishAccepted(admission);
      // Hand off only when nothing else owns the session. A run still
      // cancelling keeps it owned: its settlement drains the queue.
      final handedOff =
          !_hasPendingCancellation(sessionId) && !_isSessionBusy(sessionId);
      if (handedOff) _drainNextQueuedEvent(sessionId);
      return admission.withHandedOff(handedOff);
    });
  }
}
