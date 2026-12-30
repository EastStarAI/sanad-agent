import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/stop_draft_recovery_capture.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';

import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_stop_coordinator.dart';
import 'session_turn_executor.dart';

/// Handles the pending-steer cancel and queued-message delete commands.
///
/// Extracted from the orchestrator to keep its public surface and size guard
/// stable; ownership of active runs, the in-memory queue, and response
/// emission stays with the orchestrator collaborators.
class SessionPendingSteerCommandCoordinator {
  final PersistedRuntimeStateRepository? Function() _persistedState;
  final SessionTurnExecutor _turnExecutor;
  final SessionQueueCoordinator _queueCoordinator;
  final SessionStopCoordinator _stopCoordinator;
  final SessionCommandOutcomePublisher _outcomePublisher;

  SessionPendingSteerCommandCoordinator({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionTurnExecutor turnExecutor,
    required SessionQueueCoordinator queueCoordinator,
    required SessionStopCoordinator stopCoordinator,
    required SessionCommandOutcomePublisher outcomePublisher,
  }) : _persistedState = getPersistedState,
       _turnExecutor = turnExecutor,
       _queueCoordinator = queueCoordinator,
       _stopCoordinator = stopCoordinator,
       _outcomePublisher = outcomePublisher;

  Future<void> cancelPendingSteer({
    required String sessionId,
    required String targetRequestId,
    required String commandRequestId,
    String? recoveryOwnerToken,
  }) {
    return _stopCoordinator.serializeSessionOperation<void>(
      sessionId,
      () async {
        final activeRun = _turnExecutor.getActiveRun(sessionId);
        final store = _persistedState();
        // A stopped session has no live run, but its waiting row still owns
        // its own run/generation identity; Delete must not require a turn.
        final target = store?.pendingInputs.find(sessionId, targetRequestId);
        final ownerRunId = activeRun?.runId ?? target?.runId;
        final ownerGeneration = activeRun?.generation ?? target?.generation;
        final capture =
            store == null ||
                target == null ||
                ownerRunId == null ||
                ownerGeneration == null
            ? const PendingSteerDeleteCapture(
                mutation: PendingSteerMutation(
                  PendingSteerCancelOutcome.notFound,
                  null,
                ),
                recoveryOutcome: null,
              )
            : store.executionState.stopDraftRecovery.capturePendingSteerDelete(
                sessionId: sessionId,
                targetRequestId: targetRequestId,
                commandRequestId: commandRequestId,
                runId: ownerRunId,
                generation: ownerGeneration,
                recoveryOwnerToken: recoveryOwnerToken,
              );
        final mutation = capture.mutation;
        if (mutation.outcome == PendingSteerCancelOutcome.cancelled ||
            mutation.outcome == PendingSteerCancelOutcome.alreadyCancelled) {
          activeRun?.agentRunner.cancelBufferedPendingSteer(targetRequestId);
        }
        _outcomePublisher.pendingSteerChanged(null, mutation.record);
        _outcomePublisher.commandOutcome(
          sessionId: sessionId,
          type: 'session.pending_steer_cancel_result',
          targetRequestId: targetRequestId,
          commandRequestId: commandRequestId,
          outcome: SessionCommandOutcomePublisher.wireName(
            mutation.outcome.name,
          ),
        );
        final recoveryOutcome = capture.recoveryOutcome;
        if (recoveryOutcome != null) {
          _outcomePublisher.stopDraftRecovery(recoveryOutcome);
        }
      },
    );
  }

  void deleteQueuedMessage({
    required String sessionId,
    required String targetRequestId,
    required String commandRequestId,
    String? recoveryOwnerToken,
  }) {
    final store = _persistedState();
    final result = store == null
        ? const QueueMutationResult(QueueMutationOutcome.notFound)
        : store.executionState.deleteQueuedMessage(
            sessionId: sessionId,
            requestId: targetRequestId,
            commandRequestId: commandRequestId,
            recoveryOwnerToken: recoveryOwnerToken,
          );
    if (result.outcome == QueueMutationOutcome.deleted ||
        result.outcome == QueueMutationOutcome.alreadyRemoved) {
      _queueCoordinator.removeQueuedRunByRequestId(sessionId, targetRequestId);
    }
    _outcomePublisher.commandOutcome(
      sessionId: sessionId,
      type: 'session.queued_message_delete_result',
      targetRequestId: targetRequestId,
      commandRequestId: commandRequestId,
      outcome: SessionCommandOutcomePublisher.wireName(result.outcome.name),
    );
    final recoveryOutcome = result.recoveryOutcome;
    if (recoveryOutcome != null) {
      _outcomePublisher.stopDraftRecovery(recoveryOutcome);
    }
  }
}
