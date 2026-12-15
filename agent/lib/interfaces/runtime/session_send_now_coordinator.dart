import 'dart:async';

import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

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
///    snapshot only after commit, then dispatches the promoted turns ahead of
///    older queued work.
class SessionSendNowCoordinator {
  final SessionTurnExecutor _turnExecutor;
  final SessionStopCoordinator _stopCoordinator;
  final SessionQueueCoordinator _queueCoordinator;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final Set<String> _busySessions;
  final Set<String> _sendNowInFlight;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final void Function(String sessionId) _drainNextQueuedEvent;
  final Map<String, Future<void>> _serializationTails = {};

  SessionSendNowCoordinator({
    required SessionTurnExecutor turnExecutor,
    required SessionStopCoordinator stopCoordinator,
    required SessionQueueCoordinator queueCoordinator,
    required SessionCommandOutcomePublisher outcomePublisher,
    required Set<String> busySessions,
    required Set<String> sendNowInFlight,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required void Function(String sessionId) drainNextQueuedEvent,
  }) : _turnExecutor = turnExecutor,
       _stopCoordinator = stopCoordinator,
       _queueCoordinator = queueCoordinator,
       _outcomePublisher = outcomePublisher,
       _busySessions = busySessions,
       _sendNowInFlight = sendNowInFlight,
       _getPersistedState = getPersistedState,
       _drainNextQueuedEvent = drainNextQueuedEvent;

  Future<void> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) {
    final previous = _serializationTails[sessionId];
    final completer = Completer<void>();
    final tail = completer.future;
    _serializationTails[sessionId] = tail;
    return () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // A failed earlier intent never blocks the next one.
        }
      }
      try {
        await _execute(
          sessionId: sessionId,
          messageId: messageId,
          requestId: requestId,
        );
      } finally {
        if (identical(_serializationTails[sessionId], tail)) {
          _serializationTails.remove(sessionId);
        }
        completer.complete();
      }
    }();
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
    final dbCoordinator = PendingSteerSendNowCoordinator(
      state: store.state,
      pendingInputs: store.pendingInputs,
      workItems: store.workItems,
      executionState: store.executionState,
    );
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
    var released = false;
    try {
      final interruption = await _stopCoordinator.interruptActiveTurn(
        sessionId: sessionId,
        bufferedSteerRequestIds: bufferedRequestIds,
      );
      final prepared = interruption.preparedToolTerminals;
      final commit = dbCoordinator.promote(
        sessionId: sessionId,
        messageId: messageId,
        commandRequestId: requestId,
        activeWorkItemIds: interruption.activeWorkItemIds,
        interruptedTurnId: interruption.turnId,
        toolWorkItemId: interruption.toolWorkItemId,
        toolRunId: interruption.toolRunId,
        toolGeneration: interruption.toolGeneration,
        checkpointOutputs: prepared.checkpointOutputs,
        toolHistoryMessages: prepared.historyMessages,
      );
      if (!commit.promoted) {
        _outcomePublisher.pendingSteerSendNowResult(commit.result);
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
      _queueCoordinator.prependQueuedRuns(
        sessionId,
        commit.promotedTurns
            .map((turn) => _queuedRunFor(sessionId, turn))
            .toList(growable: false),
      );
      _drainNextQueuedEvent(sessionId);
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
    if (interruption.hadActiveTurn) {
      _outcomePublisher.stopped(
        sessionId: sessionId,
        runId: interruption.runId,
        turnId: interruption.turnId,
        modelStepId: interruption.modelStepId,
      );
    }
    for (final record in commit.promotedRecords) {
      _outcomePublisher.pendingSteerChanged(null, record);
    }
    for (final turn in commit.promotedTurns) {
      _outcomePublisher.promotedUserMessage(
        sessionId: sessionId,
        message: turn.rootMessage,
        turnId: turn.entry.turnId,
        requestId: turn.entry.requestId,
      );
    }
    _outcomePublisher.pendingSteerSendNowResult(commit.result);
  }

  QueuedRun _queuedRunFor(String sessionId, PromotedSteerTurn turn) {
    final authority = CommandAuthority.current;
    // Only turn flags belong here: `AgentTurnRequest.toMetadata()` is merged
    // into the assistant terminal metadata, so root identity fields
    // (`message_id`/`turn_id`/`input_kind`) must stay out of request metadata
    // or the next assistant row would inherit the root's durable identity.
    final requestMetadata = CommandAuthority.stampTurnMetadata({
      'root_precommitted': true,
      'received_at': turn.receivedAt.toUtc().toIso8601String(),
    }, authority);
    final request = AgentTurnRequest(
      sessionId: sessionId,
      message: turn.text,
      workspaceId: turn.workspaceId,
      providerInstanceId: turn.providerInstanceId,
      model: turn.modelId,
      thinkingMode: turn.thinkingMode,
      requestId: turn.requestId,
      metadata: requestMetadata,
    );
    final eventMetadata = <String, dynamic>{
      ...turn.eventMetadata,
      CommandAuthority.payloadKey: authority.value,
    };
    final event = GatewayEvent(
      sessionId: sessionId,
      platformId: '',
      message: Message(role: MessageRole.user, content: turn.text),
      metadata: eventMetadata,
      turnRequest: request,
    );
    return QueuedRun(
      event: event,
      request: request,
      workItemId: turn.workItemId,
    );
  }
}
