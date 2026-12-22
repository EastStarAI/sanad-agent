import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_run_orchestrator.dart' show SuspendedRun;
import 'session_stop_coordinator.dart';
import 'session_turn_executor.dart';

/// Settles a parked provider-failure request when the user sends a new
/// message (O2).
///
/// The caller owns the per-session chain and calls [canSettle] then [settle]
/// without awaiting in between. One transaction writes the new message's
/// queued row, cancels exactly the parked work item, commits the prepared tool
/// terminals, deletes the notice and suspended checkpoints, and recomputes the
/// execution snapshot. Memory and events are updated only after that commit,
/// and the caller drains the new turn. Messages queued before the failure keep
/// their FIFO order (O2a).
class BlockedRequestReplacementCoordinator {
  final SessionStopCoordinator _stopCoordinator;
  final SessionQueueCoordinator _queueCoordinator;
  final SessionTurnExecutor _turnExecutor;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final Set<String> _busySessions;
  final Map<String, SuspendedRun> _suspendedEvents;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final RuntimeRecoveryService? Function() _getRecovery;
  final bool Function(String sessionId) _resumeInFlight;

  BlockedRequestReplacementCoordinator({
    required SessionStopCoordinator stopCoordinator,
    required SessionQueueCoordinator queueCoordinator,
    required SessionTurnExecutor turnExecutor,
    required SessionCommandOutcomePublisher outcomePublisher,
    required Set<String> busySessions,
    required Map<String, SuspendedRun> suspendedEvents,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required RuntimeRecoveryService? Function() getRecovery,
    required bool Function(String sessionId) resumeInFlight,
  }) : _stopCoordinator = stopCoordinator,
       _queueCoordinator = queueCoordinator,
       _turnExecutor = turnExecutor,
       _outcomePublisher = outcomePublisher,
       _busySessions = busySessions,
       _suspendedEvents = suspendedEvents,
       _getPersistedState = getPersistedState,
       _getRecovery = getRecovery,
       _resumeInFlight = resumeInFlight;

  /// Whether this Send may settle the parked owner. Pure re-read: the
  /// settlement transaction re-verifies the exact durable fences.
  bool canSettle({
    required String sessionId,
    SessionWorkItem? owner,
    String? noticeRequestId,
    String? noticeStatus,
  }) {
    if (owner == null || noticeStatus == null) return false;
    if (!_suspendedEvents.containsKey(sessionId)) return false;
    if (_turnExecutor.getActiveRun(sessionId) != null) return false;
    if (_resumeInFlight(sessionId)) return false;
    if (noticeStatus != RuntimeNoticeStatus.blocked.name &&
        noticeStatus != RuntimeNoticeStatus.fatal.name) {
      return false;
    }
    final active = _getRecovery()?.activeNotice(sessionId);
    return active == null ||
        active.status == RuntimeNoticeStatus.blocked ||
        active.status == RuntimeNoticeStatus.fatal;
  }

  /// Durably replaces the parked owner with [event]'s queued row.
  ///
  /// Returns false, changing nothing, when the durable state no longer matches
  /// the parked owner this Send read.
  bool settle({
    required String sessionId,
    required GatewayEvent event,
    required AgentTurnRequest request,
    required SessionWorkItem owner,
    String? noticeRequestId,
    TurnStageTrace? trace,
  }) {
    final store = _getPersistedState();
    if (store == null) return false;
    if (noticeRequestId != null && owner.requestId != noticeRequestId) {
      return false;
    }

    final interruption = _stopCoordinator.prepareInterruption(sessionId);
    final prepared = interruption.preparedToolTerminals;
    final commit = store.state.transaction((tx) {
      final queued = _queueCoordinator.enqueueInTransaction(
        tx,
        sessionId,
        event,
        request,
      );
      store.workItems.cancelActiveWorkItems(
        sessionId,
        [owner.workItemId],
        transaction: tx,
      );
      final toolWorkItemId = interruption.toolWorkItemId;
      final toolRunId = interruption.toolRunId;
      final toolGeneration = interruption.toolGeneration;
      final committedToolCallIds =
          toolWorkItemId != null &&
              toolRunId != null &&
              toolGeneration != null &&
              (prepared.checkpointOutputs.isNotEmpty ||
                  prepared.historyMessages.isNotEmpty)
          ? store.executionState
                .commitToolTerminalsInTransaction(
                  tx,
                  sessionId: sessionId,
                  workItemId: toolWorkItemId,
                  runId: toolRunId,
                  generation: toolGeneration,
                  checkpointOutputs: prepared.checkpointOutputs,
                  historyMessages: prepared.historyMessages,
                )
                .committedToolCallIds
          : const <String>[];
      store.deleteNotice(sessionId);
      store.deleteSuspendedCheckpointsForSession(sessionId);
      return (
        queued: queued,
        committedToolCallIds: committedToolCallIds,
        executionChange: store.executionState.recomputeCommittedInTransaction(
          sessionId,
          tx,
          preserveStopping: false,
        ),
      );
    });

    // Only after the aggregate committed: in-memory projections, notice
    // clearing, terminal events, and the FIFO entry for the queued row.
    _suspendedEvents.remove(sessionId);
    _busySessions.remove(sessionId);
    _turnExecutor.removeActiveRun(sessionId);
    final recovery = _getRecovery();
    if (recovery != null) {
      recovery.abort(sessionId);
      recovery.clear(sessionId, reasonOverride: 'stopped');
    }
    for (final record in ToolTerminalizationService.committedRecords(
      prepared,
      commit.committedToolCallIds,
    )) {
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
      );
    }
    store.executionState.publishCommittedChange(commit.executionChange);
    _queueCoordinator.rememberQueuedRun(
      sessionId,
      event,
      request,
      workItemId: commit.queued.workItemId,
      trace: trace,
    );
    return true;
  }
}
