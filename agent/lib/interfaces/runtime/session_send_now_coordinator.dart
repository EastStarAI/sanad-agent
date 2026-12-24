import 'dart:async';

import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction_enums.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';

import 'manual_compaction_reservation.dart';
import 'background_result_delivery.dart';
import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_stop_coordinator.dart';
import 'session_turn_executor.dart';

/// Orchestrates one Plan 566 pending-steer send-now intent:
///
/// 1. serializes intents per session (never coalescing two request ids);
/// 2. answers receipt/no-op/not-found/conflict outcomes without interrupting;
/// 3. interrupts only the active turn, then commits one atomic promotion
///    transaction (tool terminals, active work cancellation, root user rows,
///    queue-head work items, snapshot, receipt);
/// 4. publishes `stopped` → pending changes → promoted user rows → result →
///    snapshot only after commit, then dispatches the single promoted batch
///    turn ahead of older queued work.
class SessionSendNowCoordinator {
  final SessionTurnExecutor _turnExecutor;
  final SessionStopCoordinator _stopCoordinator;
  final SessionQueueCoordinator _queueCoordinator;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final Set<String> _busySessions;
  final Set<String> _sendNowInFlight;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final void Function(String sessionId) _drainNextQueuedEvent;
  final void Function(String sessionId) _releaseBackgroundQueueHold;

  SessionSendNowCoordinator({
    required SessionTurnExecutor turnExecutor,
    required SessionStopCoordinator stopCoordinator,
    required SessionQueueCoordinator queueCoordinator,
    required SessionCommandOutcomePublisher outcomePublisher,
    required Set<String> busySessions,
    required Set<String> sendNowInFlight,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required void Function(String sessionId) drainNextQueuedEvent,
    void Function(String sessionId)? releaseBackgroundQueueHold,
  }) : _turnExecutor = turnExecutor,
       _stopCoordinator = stopCoordinator,
       _queueCoordinator = queueCoordinator,
       _outcomePublisher = outcomePublisher,
       _busySessions = busySessions,
       _sendNowInFlight = sendNowInFlight,
       _getPersistedState = getPersistedState,
       _drainNextQueuedEvent = drainNextQueuedEvent,
       _releaseBackgroundQueueHold =
           releaseBackgroundQueueHold ?? ((_) {});

  Future<void> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) {
    return _stopCoordinator.serializeSessionOperation<void>(
      sessionId,
      () => _execute(
        sessionId: sessionId,
        messageId: messageId,
        requestId: requestId,
      ),
    );
  }

  Future<void> _execute({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) async {
    final store = _getPersistedState();
    if (store == null) {
      _outcomePublisher.pendingSteerSendNowResult(
        PendingSteerSendNowResult(
          requestId: requestId,
          sessionId: sessionId,
          targetMessageId: messageId,
          outcome: PendingSteerSendNowOutcome.error,
          errorCode: PendingSteerSendNowErrorCodes.pendingSteerUnsupported,
          errorMessage:
              'This agent runtime cannot persist pending-steer send-now.',
        ),
      );
      return;
    }
    final dbCoordinator = _dbCoordinatorFor(store);
    final precheck = dbCoordinator.precheck(
      sessionId: sessionId,
      messageId: messageId,
      requestId: requestId,
    );
    if (!precheck.canProceed) {
      _outcomePublisher.pendingSteerSendNowResult(precheck.terminalResult!);
      return;
    }

    final bufferedRequestIds = store.pendingInputs
        .findForSession(sessionId)
        .where((record) => record.state == PendingSteerState.pending)
        .map((record) => record.requestId)
        .toList(growable: false);

    final addedBusy = _busySessions.add(sessionId);
    _sendNowInFlight.add(sessionId);
    // Send now releases a background task's queue hold; the task itself keeps
    // running and still delivers its second entry.
    _releaseBackgroundQueueHold(sessionId);
    var released = false;
    try {
      // 619a's started row is the fence: if it is still started after the
      // synchronous invalidation, cancellation won and the promoted batch is
      // marked for first-step continuation; a committed boundary is kept.
      final boundaries = getIt.isRegistered<CompactionBoundaryRepository>()
          ? getIt<CompactionBoundaryRepository>()
          : null;
      final startedCompaction = boundaries?.findStartedForSession(sessionId);
      final interruption = await _stopCoordinator
          .interruptActiveTurnUnserialized(
            sessionId: sessionId,
            bufferedSteerRequestIds: bufferedRequestIds,
          );
      // The row's real status decides, not the fact that a stop was requested:
      // a committed boundary is kept, a cancelled or still-started one means
      // the promoted batch must not immediately compact again.
      final finalStatus = startedCompaction == null
          ? null
          : boundaries?.findById(startedCompaction.compactionId)?.status;
      final compactionCancelled =
          finalStatus == CompactionStatus.cancelled ||
          finalStatus == CompactionStatus.started;
      final prepared = interruption.preparedToolTerminals;
      final commit = dbCoordinator.promote(
        sessionId: sessionId,
        messageId: messageId,
        commandRequestId: requestId,
        activeWorkItemIds: interruption.activeWorkItemIds,
        interruptedTurnId: interruption.turnId,
        compactionCancelled: compactionCancelled,
        toolWorkItemId: interruption.toolWorkItemId,
        toolRunId: interruption.toolRunId,
        toolGeneration: interruption.toolGeneration,
        checkpointOutputs: prepared.checkpointOutputs,
        toolHistoryMessages: prepared.historyMessages,
      );
      if (!commit.promoted) {
        _finalizeInterruptedWork(
          sessionId: sessionId,
          dbCoordinator: dbCoordinator,
          store: store,
          interruption: interruption,
          prepared: prepared,
        );
        _outcomePublisher.pendingSteerSendNowResult(commit.result);
        _releaseAfterNonPromotedInterruption(sessionId);
        released = true;
        return;
      }
      if (getIt.isRegistered<SessionManager>()) {
        getIt<SessionManager>().invalidateHistorySnapshot(sessionId);
      }
      _publishPromoted(
        sessionId: sessionId,
        interruption: interruption,
        prepared: prepared,
        commit: commit,
      );
      final snapshotChange = commit.executionChange;
      if (snapshotChange != null) {
        store.executionState.publishCommittedChange(snapshotChange);
      }
      released = true;
      _sendNowInFlight.remove(sessionId);
      _busySessions.remove(sessionId);
      _turnExecutor.removeActiveRun(sessionId);
      final dispatch = commit.dispatch;
      if (dispatch != null) {
        _queueCoordinator.prependQueuedRuns(sessionId, [
          _queuedRunFor(sessionId, dispatch),
        ]);
      }
      _drainNextQueuedEvent(sessionId);
      BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
    } finally {
      _sendNowInFlight.remove(sessionId);
      if (!released &&
          addedBusy &&
          store.findActiveWorkItem(sessionId) == null) {
        _busySessions.remove(sessionId);
      }
    }
  }

  void _publishPromoted({
    required String sessionId,
    required ActiveTurnInterruption interruption,
    required PreparedToolTerminals prepared,
    required SendNowPromotionCommit commit,
  }) {
    final committedTerminals = ToolTerminalizationService.committedRecords(
      prepared,
      commit.committedToolCallIds,
    );
    for (final record in committedTerminals) {
      _outcomePublisher.toolTerminalCancelled(
        sessionId: sessionId,
        record: record,
        turnId: interruption.turnId,
        modelStepId: interruption.modelStepId,
      );
    }
    if (interruption.hadWork) {
      _outcomePublisher.stopped(
        sessionId: sessionId,
        runId: interruption.runId,
        turnId: interruption.turnId,
        modelStepId: interruption.modelStepId,
        keptRequestIds: interruption.keptRequestIds,
      );
    }
    _publishPromotedRows(sessionId, commit);
    _outcomePublisher.pendingSteerSendNowResult(commit.result);
  }

  /// Publishes one committed promoted batch: its pending rows and their roots.
  void _publishPromotedRows(
    String sessionId,
    SendNowPromotionCommit commit,
  ) {
    for (final record in commit.promotedRecords) {
      _outcomePublisher.pendingSteerChanged(null, record);
    }
    for (final row in commit.publicationRows) {
      _outcomePublisher.promotedUserMessage(
        sessionId: sessionId,
        message: row.rootMessage,
        turnId: row.entry.turnId,
        requestId: row.entry.requestId,
      );
    }
  }

  void _finalizeInterruptedWork({
    required String sessionId,
    required PendingSteerSendNowCoordinator dbCoordinator,
    required PersistedRuntimeStateRepository store,
    required ActiveTurnInterruption interruption,
    required PreparedToolTerminals prepared,
  }) {
    final finalization = dbCoordinator.finalizeInterruption(
      sessionId: sessionId,
      activeWorkItemIds: interruption.activeWorkItemIds,
      toolWorkItemId: interruption.toolWorkItemId,
      toolRunId: interruption.toolRunId,
      toolGeneration: interruption.toolGeneration,
      checkpointOutputs: prepared.checkpointOutputs,
      toolHistoryMessages: prepared.historyMessages,
    );
    final committedTerminals = ToolTerminalizationService.committedRecords(
      prepared,
      finalization?.committedToolCallIds ?? const <String>[],
    );
    for (final record in committedTerminals) {
      _outcomePublisher.toolTerminalCancelled(
        sessionId: sessionId,
        record: record,
        turnId: interruption.turnId,
        modelStepId: interruption.modelStepId,
      );
    }
    if (interruption.hadWork) {
      _outcomePublisher.stopped(
        sessionId: sessionId,
        runId: interruption.runId,
        turnId: interruption.turnId,
        modelStepId: interruption.modelStepId,
        keptRequestIds: interruption.keptRequestIds,
      );
    }
    if (finalization != null) {
      store.executionState.publishCommittedChange(
        finalization.executionChange,
      );
    }
  }

  void _releaseAfterNonPromotedInterruption(String sessionId) {
    _sendNowInFlight.remove(sessionId);
    _busySessions.remove(sessionId);
    _turnExecutor.removeActiveRun(sessionId);
    _drainNextQueuedEvent(sessionId);
    BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
  }

  PendingSteerSendNowCoordinator _dbCoordinatorFor(
    PersistedRuntimeStateRepository store,
  ) => PendingSteerSendNowCoordinator(
    state: store.state,
    pendingInputs: store.pendingInputs,
    workItems: store.workItems,
    executionState: store.executionState,
    attachmentStore:
        store.attachmentStore ??
        (getIt.isRegistered<AttachmentStore>()
            ? getIt<AttachmentStore>()
            : null),
  );

  /// Hands off a manual reservation's still-pending rows after a terminal that
  /// Send now or Stop did not take.
  ///
  /// Reuses the durable batch/root/attachment commit and the ordinary queue
  /// claim: no Send now command, receipt or stopped event, and the batch keeps
  /// its normal FIFO position instead of the Send now priority.
  void handOffManualPending(ManualCompactionReservation reservation) {
    final store = _getPersistedState();
    if (store == null) return;
    final batch = _dbCoordinatorFor(store).handOff(
      sessionId: reservation.sessionId,
      ownerRunId: reservation.compactionId,
    );
    final dispatch = batch?.dispatch;
    if (batch == null || dispatch == null) return;
    _publishPromotedRows(reservation.sessionId, batch);
    final change = batch.executionChange;
    if (change != null) {
      store.executionState.publishCommittedChange(change);
    }
    final run = _queuedRunFor(reservation.sessionId, dispatch);
    _queueCoordinator.rememberQueuedRun(
      reservation.sessionId,
      run.event,
      run.request,
      workItemId: run.workItemId,
    );
  }

  QueuedRun _queuedRunFor(String sessionId, PromotedSteerDispatch dispatch) {
    final authority = CommandAuthority.current;
    // Only turn flags belong here: `AgentTurnRequest.toMetadata()` is merged
    // into the assistant terminal metadata, so root identity fields
    // (`message_id`/`turn_id`/`input_kind`) must stay out of request metadata
    // or the next assistant row would inherit the root's durable identity.
    final requestMetadata = CommandAuthority.stampTurnMetadata({
      'root_precommitted': true,
      'received_at': dispatch.receivedAt.toUtc().toIso8601String(),
      if (dispatch.attachmentIds.isNotEmpty)
        'attachment_ids': dispatch.attachmentIds,
      if (runCommandMarkerInEventMetadata(dispatch.eventMetadata))
        runCommandTurnMetadataKey: true,
    }, authority);
    final request = AgentTurnRequest(
      sessionId: sessionId,
      message: dispatch.text,
      workspaceId: dispatch.workspaceId,
      providerInstanceId: dispatch.providerInstanceId,
      model: dispatch.modelId,
      thinkingMode: dispatch.thinkingMode,
      requestId: dispatch.requestId,
      metadata: requestMetadata,
    );
    final eventMetadata = <String, dynamic>{
      ...dispatch.eventMetadata,
      CommandAuthority.payloadKey: authority.value,
    };
    final event = GatewayEvent(
      sessionId: sessionId,
      platformId: '',
      message: Message(role: MessageRole.user, content: dispatch.text),
      metadata: eventMetadata,
      turnRequest: request,
    );
    return QueuedRun(
      event: event,
      request: request,
      workItemId: dispatch.workItemId,
    );
  }
}
