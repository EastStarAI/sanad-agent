import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';

import 'session_command_outcome_publisher.dart';
import 'session_run_orchestrator.dart' show SuspendedRun;
import 'session_stop_coordinator.dart';
import 'session_turn_executor.dart';

/// Replaces a parked provider-failure request when the user sends a new
/// message (O2).
///
/// The failed request is cancelled through the shared interruption owner
/// exactly once, its notice and suspended run are cleared, and the already
/// queued new message is drained as a new turn. The failed user message stays
/// in history, so the carrying request includes it. Messages queued before the
/// failure keep their FIFO order (O2a).
///
/// This never runs for a request that is still owned by an automatic wait or
/// by an in-flight Retry: those keep their existing wake/queue semantics.
class BlockedRequestReplacementCoordinator {
  final SessionStopCoordinator _stopCoordinator;
  final SessionTurnExecutor _turnExecutor;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final Set<String> _busySessions;
  final Map<String, SuspendedRun> _suspendedEvents;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final RuntimeRecoveryService? Function() _getRecovery;
  final bool Function(String sessionId) _resumeInFlight;
  final void Function(String sessionId) _drainNextQueuedEvent;

  BlockedRequestReplacementCoordinator({
    required SessionStopCoordinator stopCoordinator,
    required SessionTurnExecutor turnExecutor,
    required SessionCommandOutcomePublisher outcomePublisher,
    required Set<String> busySessions,
    required Map<String, SuspendedRun> suspendedEvents,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required RuntimeRecoveryService? Function() getRecovery,
    required bool Function(String sessionId) resumeInFlight,
    required void Function(String sessionId) drainNextQueuedEvent,
  }) : _stopCoordinator = stopCoordinator,
       _turnExecutor = turnExecutor,
       _outcomePublisher = outcomePublisher,
       _busySessions = busySessions,
       _suspendedEvents = suspendedEvents,
       _getPersistedState = getPersistedState,
       _getRecovery = getRecovery,
       _resumeInFlight = resumeInFlight,
       _drainNextQueuedEvent = drainNextQueuedEvent;

  /// Cancels the parked request behind the new message and drains it at once.
  ///
  /// Returns true when this call replaced the parked request.
  Future<bool> replaceForNewMessage({required String sessionId}) async {
    if (!_isParked(sessionId)) return false;
    if (!_suspendedEvents.containsKey(sessionId)) return false;
    var replaced = false;
    await _stopCoordinator.serializeSessionOperation<void>(sessionId, () async {
      // Re-read under the per-session chain: Stop, Retry, or an earlier new
      // message may have changed the state while this call waited its turn.
      if (!_isParked(sessionId)) return;
      if (!_suspendedEvents.containsKey(sessionId)) return;
      if (_turnExecutor.getActiveRun(sessionId) != null) return;
      if (_resumeInFlight(sessionId)) return;
      final store = _getPersistedState();
      final interruption = await _stopCoordinator
          .interruptActiveTurnUnserialized(sessionId: sessionId);
      final prepared = interruption.preparedToolTerminals;
      final finalization = store == null
          ? null
          : PendingSteerSendNowCoordinator(
              state: store.state,
              pendingInputs: store.pendingInputs,
              workItems: store.workItems,
              executionState: store.executionState,
              attachmentStore: store.attachmentStore,
            ).finalizeInterruption(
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
        );
      }
      if (finalization != null) {
        store!.executionState.publishCommittedChange(
          finalization.executionChange,
        );
      }
      _busySessions.remove(sessionId);
      _turnExecutor.removeActiveRun(sessionId);
      replaced = true;
    });
    if (replaced) _drainNextQueuedEvent(sessionId);
    return replaced;
  }

  bool _isParked(String sessionId) {
    final notice = _getRecovery()?.activeNotice(sessionId);
    final status =
        notice?.status.name ??
        _getPersistedState()?.findNotice(sessionId)?.status;
    return status == RuntimeNoticeStatus.blocked.name ||
        status == RuntimeNoticeStatus.fatal.name;
  }
}
