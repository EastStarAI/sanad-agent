import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'manual_compaction_reservation.dart';
import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_turn_executor.dart';
import 'session_turn_request_helpers.dart';

/// Owns the non-interrupting steer admission path: pending-row persistence,
/// queue-to-steer promotion, runner lifecycle wiring, and the ordered
/// classified/pending-changed projections.
///
/// Extracted from the orchestrator so its size ratchet keeps shrinking; the
/// orchestrator still decides disposition and ownership before calling here.
class SessionSteerAdmissionCoordinator {
  final PersistedRuntimeStateRepository? Function() _persistedState;
  final SessionQueueCoordinator _queueCoordinator;
  final SessionTurnExecutor _turnExecutor;
  final SessionCommandOutcomePublisher _outcomePublisher;

  SessionSteerAdmissionCoordinator({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionQueueCoordinator queueCoordinator,
    required SessionTurnExecutor turnExecutor,
    required SessionCommandOutcomePublisher outcomePublisher,
  }) : _persistedState = getPersistedState,
       _queueCoordinator = queueCoordinator,
       _turnExecutor = turnExecutor,
       _outcomePublisher = outcomePublisher;

  /// Resolves the ordered attachment ids a steer carries for admission.
  ///
  /// Queue promotions retain the original event metadata on their queued work
  /// item; direct steers read attachment ids from the turn request metadata.
  List<String> attachmentIdsFor(
    GatewayEvent event,
    AgentTurnRequest turnRequest,
  ) {
    final commandRequestId =
        (event.metadata['payload'] as Map?)?['command_request_id']
            ?.toString()
            .trim();
    final isQueuePromotion =
        commandRequestId != null && commandRequestId.isNotEmpty;
    final requestId = turnRequest.requestId ?? requestIdForEvent(event);
    final work = isQueuePromotion && requestId != null
        ? _persistedState()?.workItems.findByRequestId(
            event.sessionId,
            requestId,
          )
        : null;
    return steerFiles(work, turnRequest);
  }

  void admit({
    required GatewayEvent event,
    required ActiveRun activeRun,
    required String? requestId,
    required String text,
    required List<String> attachmentIds,
    required bool isQueuePromotion,
    required String? commandRequestId,
    required SessionManager sessionManager,
  }) {
    if (requestId == null) return;
    if (text.isEmpty && attachmentIds.isEmpty) return;
    final receivedAt = DateTime.now().toUtc();
    final store = _persistedState();
    var pending = store?.pendingInputs.find(event.sessionId, requestId);
    final existingWork = store?.workItems.findByRequestId(
      event.sessionId,
      requestId,
    );
    if (isQueuePromotion) {
      final promotedIds = attachmentIds.isNotEmpty
          ? attachmentIds
          : queuedSteerAttachmentIds(existingWork?.payload);
      final promoted = store!.executionState.promoteQueuedToPendingSteer(
        sessionId: event.sessionId,
        requestId: requestId,
        runId: activeRun.runId,
        generation: activeRun.generation,
        text: text,
        receivedAt: receivedAt,
        attachmentIds: promotedIds,
      );
      if (promoted.outcome != QueueMutationOutcome.promoted) {
        _outcomePublisher.commandOutcome(
          sessionId: event.sessionId,
          type: 'session.queued_message_steer_result',
          targetRequestId: requestId,
          commandRequestId: commandRequestId ?? requestId,
          outcome: SessionCommandOutcomePublisher.wireName(
            promoted.outcome.name,
          ),
        );
        _outcomePublisher.messageClassified(
          event,
          requestId: requestId,
          classification: 'queue',
        );
        return;
      }
      pending = promoted.pendingSteer;
      _queueCoordinator.removeQueuedRunByRequestId(event.sessionId, requestId);
    } else if (existingWork != null) {
      _outcomePublisher.messageClassified(
        event,
        requestId: requestId,
        classification: existingWork.state == SessionWorkState.completed
            ? 'think'
            : 'queue',
      );
      return;
    } else {
      pending ??= store?.pendingInputs.insertPending(
        sessionId: event.sessionId,
        requestId: requestId,
        runId: activeRun.runId,
        generation: activeRun.generation,
        text: text,
        receivedAt: receivedAt,
        attachmentIds: attachmentIds,
      );
    }
    pending ??= store == null
        ? PendingSteerRecord(
            sessionId: event.sessionId,
            requestId: requestId,
            runId: activeRun.runId,
            generation: activeRun.generation,
            text: text,
            receivedAt: receivedAt,
            state: PendingSteerState.pending,
            revision: 1,
            updatedAt: receivedAt,
            attachmentIds: attachmentIds,
          )
        : null;
    if (pending == null ||
        pending.runId != activeRun.runId ||
        pending.generation != activeRun.generation ||
        pending.state.name != 'pending') {
      _outcomePublisher.pendingSteerChanged(event.platformId, pending);
      return;
    }
    if (!_sameOrderedAttachmentIds(pending.attachmentIds, attachmentIds)) {
      _outcomePublisher.steerRejected(
        event: event,
        requestId: requestId,
        code: 'request_conflict',
        message:
            'Pending steer $requestId already reserves a different ordered '
            'attachment list.',
      );
      return;
    }
    if (store != null) {
      activeRun.agentRunner.configurePendingSteerLifecycle(
        runId: activeRun.runId,
        generation: activeRun.generation,
        onChanged: (record) =>
            _publishPendingSteerChanged(event.platformId, record, activeRun),
        onCommitDelivery: (history, placements) =>
            _turnExecutor.commitPendingSteerDelivery(
              owner: activeRun,
              history: history,
              placements: placements,
            ),
      );
    }
    activeRun.agentRunner.steerEvent(
      text,
      requestId: requestId,
      receivedAt: receivedAt,
      messageId: pending.messageId,
      turnId: activeRun.turnId,
      attachmentIds: pending.attachmentIds,
    );
    sessionManager.recordCanonicalUserMessageAccepted(
      event.sessionId,
      receivedAt,
    );
    _outcomePublisher.pendingSteerChanged(event.platformId, pending);
    if (isQueuePromotion) {
      _outcomePublisher.commandOutcome(
        sessionId: event.sessionId,
        type: 'session.queued_message_steer_result',
        targetRequestId: requestId,
        commandRequestId: commandRequestId ?? requestId,
        outcome: 'promoted',
      );
    }
    _outcomePublisher.messageClassified(
      event,
      requestId: requestId,
      classification: 'steer',
    );
  }

  /// Admits one Auto message under a live manual reservation, returning false
  /// and mutating nothing otherwise.
  ///
  /// A waiting notice is honoured only when it belongs to the reservation; a
  /// generic parked turn or another owner's notice keeps its state untouched.
  bool admitAutoUnderManualOwner({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required ManualCompactionReservation? owner,
    required RuntimeNotice? notice,
  }) {
    final commandRequestId =
        (event.metadata['payload'] as Map?)?['command_request_id']
            ?.toString()
            .trim();
    final queuePromotion =
        commandRequestId != null && commandRequestId.isNotEmpty;
    if (owner == null ||
        !owner.isClaimable ||
        queuePromotion ||
        event.type != 'steer' ||
        turnRequest.deliveryIntent != MessageDeliveryIntent.auto) {
      return false;
    }
    final requestId = turnRequest.requestId ?? requestIdForEvent(event);
    final text = event.message.content?.trim() ?? '';
    final attachmentIds = attachmentIdsFor(event, turnRequest);
    if (requestId == null || (text.isEmpty && attachmentIds.isEmpty)) {
      return false;
    }
    if (notice != null && !_ownsCompactionWait(notice, owner.compactionId)) {
      return false;
    }
    admitUnderOwner(
      event: event,
      requestId: requestId,
      text: text,
      attachmentIds: attachmentIds,
      ownerRunId: owner.compactionId,
      ownerGeneration: owner.cancellationScope.generation,
    );
    return true;
  }

  static bool _ownsCompactionWait(
    RuntimeNotice notice,
    String compactionId,
  ) =>
      notice.status == RuntimeNoticeStatus.waiting &&
      (notice.runId == compactionId ||
          notice.requestId == 'compaction:$compactionId');

  /// Reserves one Auto steer under a live manual compaction reservation.
  ///
  /// The reservation owns no turn, work item or runner, so this only persists
  /// the durable pending row with the reservation's compaction id/generation
  /// and publishes the same projections an ordinary steer does. Delivery is
  /// later owned by Send now or by the terminal passive handoff.
  PendingSteerRecord? admitUnderOwner({
    required GatewayEvent event,
    required String requestId,
    required String text,
    required List<String> attachmentIds,
    required String ownerRunId,
    required int ownerGeneration,
  }) {
    final receivedAt = DateTime.now().toUtc();
    final store = _persistedState();
    var pending = store?.pendingInputs.find(event.sessionId, requestId);
    pending ??= store?.pendingInputs.insertPending(
      sessionId: event.sessionId,
      requestId: requestId,
      runId: ownerRunId,
      generation: ownerGeneration,
      text: text,
      receivedAt: receivedAt,
      attachmentIds: attachmentIds,
    );
    if (pending == null ||
        pending.runId != ownerRunId ||
        pending.generation != ownerGeneration ||
        pending.state.name != 'pending') {
      _outcomePublisher.pendingSteerChanged(event.platformId, pending);
      return pending;
    }
    if (!_sameOrderedAttachmentIds(pending.attachmentIds, attachmentIds)) {
      _outcomePublisher.steerRejected(
        event: event,
        requestId: requestId,
        code: 'request_conflict',
        message:
            'Pending steer $requestId already reserves a different ordered '
            'attachment list.',
      );
      return pending;
    }
    _outcomePublisher.pendingSteerChanged(event.platformId, pending);
    _outcomePublisher.messageClassified(
      event,
      requestId: requestId,
      classification: 'steer',
    );
    return pending;
  }

  static bool _sameOrderedAttachmentIds(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  /// Reports a queue promotion whose owner changed before it could promote.
  void rejectStaleQueuePromotion({
    required GatewayEvent event,
    required String targetRequestId,
    required String commandRequestId,
  }) {
    _outcomePublisher.commandOutcome(
      sessionId: event.sessionId,
      type: 'session.queued_message_steer_result',
      targetRequestId: targetRequestId,
      commandRequestId: commandRequestId,
      outcome: 'stale_owner',
    );
    _outcomePublisher.messageClassified(
      event,
      requestId: targetRequestId,
      classification: 'queue',
    );
  }

  /// Publishes the pending lifecycle update and, for a normal steer that just
  /// committed a separate root row, the matching canonical user row after the
  /// durable transaction succeeded.
  void _publishPendingSteerChanged(
    String platformId,
    PendingSteerRecord? record,
    ActiveRun activeRun,
  ) {
    _outcomePublisher.pendingSteerChanged(platformId, record);
    if (record == null ||
        record.state != PendingSteerState.delivered ||
        record.deliveryMode != 'user_row') {
      return;
    }
    final messageId = record.messageId;
    if (messageId == null || messageId.isEmpty) return;
    Message? root;
    for (final message in activeRun.agentRunner.history.reversed) {
      if (message.role == MessageRole.user &&
          message.metadata?['message_id']?.toString() == messageId) {
        root = message;
        break;
      }
    }
    if (root == null) return;
    final historyRevision = record.historyRevision;
    final published = root.copyWith(
      metadata: {
        ...?root.metadata,
        'input_kind': 'root_turn',
        'replay_eligible': true,
        'history_revision': ?historyRevision,
      },
    );
    _outcomePublisher.promotedUserMessage(
      sessionId: record.sessionId,
      platformId: platformId,
      message: published,
      turnId:
          record.turnId ??
          root.metadata?['turn_id']?.toString() ??
          activeRun.turnId ??
          '',
      runId: record.runId,
      requestId: record.requestId,
    );
  }
}
