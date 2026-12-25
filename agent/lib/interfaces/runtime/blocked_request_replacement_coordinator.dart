import 'package:logging/logging.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/engine/runtime/transient_retry_ladder.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'background_result_delivery.dart';
import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_run_orchestrator.dart' show SuspendedRun;
import 'session_stop_coordinator.dart';
import 'session_turn_executor.dart';

/// Settles a parked provider-failure request when the user sends a new
/// message (O2).
///
/// The caller owns the per-session chain and calls [canSettle] then [settle]
/// without awaiting in between. One transaction fences the exact parked owner,
/// commits its required tool call/result pairs, cancels it, deletes its notice
/// and checkpoints, and inserts the new queued row through the ordinary queue
/// writer. Memory and events follow only after that commit; a rolled-back
/// settlement changes nothing. Messages queued before the failure keep their
/// FIFO order (O2a).
class BlockedRequestReplacementCoordinator {
  static final Logger _logger = Logger('BlockedRequestReplacement');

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

  /// Whether this Send may settle the session's owner. Pure re-read: the
  /// settlement transaction re-verifies the exact durable fences.
  ///
  /// Two owners are settleable. A parked blocked/fatal request has a suspended
  /// run and no live run. A ladder-owned automatic-retry wait
  /// ([TransientRetryLadder.budgetFor]) may have its own live run; usage-window
  /// and rate-limit waits are excluded, so they keep wake-and-resume.
  bool canSettle({
    required String sessionId,
    SessionWorkItem? owner,
    String? noticeStatus,
  }) {
    if (owner == null || noticeStatus == null) return false;
    if (_resumeInFlight(sessionId)) return false;
    final active = _getRecovery()?.activeNotice(sessionId);
    if (owner.state == SessionWorkState.waiting) {
      if (noticeStatus != RuntimeNoticeStatus.waiting.name) return false;
      if (active == null || active.status != RuntimeNoticeStatus.waiting) {
        return false;
      }
      if (active.waitKind == RuntimeNotice.waitKindUsageWindowReset) {
        return false;
      }
      if (active.retryAttempt == null ||
          TransientRetryLadder.budgetFor(active.reason) == null) {
        return false;
      }
      final activeRun = _turnExecutor.getActiveRun(sessionId);
      return activeRun == null || activeRun.runId == active.runId;
    }
    if (!_suspendedEvents.containsKey(sessionId)) return false;
    if (_turnExecutor.getActiveRun(sessionId) != null) return false;
    if (noticeStatus != RuntimeNoticeStatus.blocked.name &&
        noticeStatus != RuntimeNoticeStatus.fatal.name) {
      return false;
    }
    return active == null ||
        active.status == RuntimeNoticeStatus.blocked ||
        active.status == RuntimeNoticeStatus.fatal;
  }

  /// Whether a refused settlement left the same ladder wait in place.
  ///
  /// A rolled-back transaction changes nothing, so the Send must be refused
  /// instead of waking the wait it could not replace. When the countdown won,
  /// the owner already moved on and the message is queued instead.
  bool waitingRetryIntact(String sessionId) {
    final owner = _getPersistedState()?.findActiveWorkItem(sessionId);
    return owner?.state == SessionWorkState.waiting &&
        _getRecovery()?.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.waiting;
  }

  /// Durably replaces the session's owner with [event]'s queued row.
  ///
  /// Returns false, changing nothing, when the durable state no longer matches
  /// the owner this Send read or when a required tool terminal cannot be
  /// committed. A waiting owner's live run is stopped only after the commit.
  Future<bool> settle({
    required String sessionId,
    required GatewayEvent event,
    required AgentTurnRequest request,
    required SessionWorkItem owner,
    TurnStageTrace? trace,
  }) async {
    final store = _getPersistedState();
    if (store == null) return false;
    final activeRun = _turnExecutor.getActiveRun(sessionId);
    final ownerRunId = owner.continuationMetadata['owner_run_id']?.toString();
    // A waiting-retry replacement starts ahead of older queued FIFO work. A
    // parked blocked request keeps O2a: messages queued before the failure run
    // first.
    final aheadOfQueue = owner.state == SessionWorkState.waiting;
    final prepared = _stopCoordinator.prepareOwnerToolTerminals(
      sessionId,
      owner,
    );
    _SettlementCommit? commit;
    try {
      commit = store.state.transaction<_SettlementCommit?>((tx) {
        final ownerRow = store.workItems.findWorkItem(
          owner.workItemId,
          transaction: tx,
        );
        if (ownerRow == null ||
            (ownerRow.state != SessionWorkState.blocked &&
                ownerRow.state != SessionWorkState.waiting)) {
          return null;
        }
        final metadata = ownerRow.continuationMetadata;
        final ownerRunId = metadata['owner_run_id']?.toString();
        final ownerGeneration = switch (metadata['owner_generation']) {
          int() => metadata['owner_generation'] as int,
          _ => int.tryParse('${metadata['owner_generation'] ?? ''}'),
        };
        final noticeRow = store.findNotice(sessionId, transaction: tx);
        if (noticeRow == null ||
            ownerRow.requestId == null ||
            noticeRow.requestId != ownerRow.requestId ||
            noticeRow.runId != ownerRunId) {
          return null;
        }
        if (prepared.checkpointOutputs.isNotEmpty &&
            (ownerRunId == null || ownerGeneration == null)) {
          return null;
        }
        final terminal = prepared.checkpointOutputs.isEmpty
            ? null
            : store.executionState.commitToolTerminalsInTransaction(
                tx,
                sessionId: sessionId,
                workItemId: ownerRow.workItemId,
                runId: ownerRunId!,
                generation: ownerGeneration!,
                checkpointOutputs: prepared.checkpointOutputs,
                historyMessages: prepared.historyMessages,
                allowParkedOwner: true,
              );
        if (prepared.checkpointOutputs.isNotEmpty &&
            (terminal == null ||
                terminal.outcome == ToolTerminalCommitOutcome.staleOwner ||
                terminal.committedToolCallIds.length !=
                    prepared.checkpointOutputs.length)) {
          // A stale or uncommitted required terminal aborts the aggregate.
          return null;
        }
        store.workItems.cancelActiveWorkItems(sessionId, [
          ownerRow.workItemId,
        ], transaction: tx);
        store.deleteNotice(sessionId);
        final keptRequestIds = store.deleteSuspendedCheckpointsForSession(
          sessionId,
        );
        final queued = _queueCoordinator.enqueue(
          sessionId,
          event,
          request,
          SessionWorkState.queued,
          trace: trace,
          transaction: tx,
          // The replacement starts at once, ahead of messages queued before
          // the failure; those follow in their own FIFO order.
          aheadOfQueue: aheadOfQueue,
        );
        return (
          queued: queued!,
          committedToolCallIds:
              terminal?.committedToolCallIds ?? const <String>[],
          keptRequestIds: keptRequestIds,
          executionChange: store.executionState.recomputeCommittedInTransaction(
            sessionId,
            tx,
            preserveStopping: false,
          ),
        );
      });
    } catch (error, stackTrace) {
      // One rollback path: nothing was written, so the Sender is refused.
      _logger.warning('Replacement settlement rolled back', error, stackTrace);
      return false;
    }
    if (commit == null) return false;

    // Only after the aggregate committed: memory, events, and the FIFO entry.
    _suspendedEvents.remove(sessionId);
    _busySessions.remove(sessionId);
    final recovery = _getRecovery();
    if (recovery != null) {
      recovery.abort(sessionId);
      // The clear is already durable: this publishes memory and the event.
      recovery.clear(sessionId, reasonOverride: 'stopped', persist: false);
    }
    // A live waiting run exits on the cleared, aborted wait; stopping it here
    // keeps a late wake from parking the session the new message now owns.
    if (activeRun != null &&
        ownerRunId != null &&
        activeRun.runId == ownerRunId) {
      await _stopCoordinator.stopRunForReplacement(sessionId, activeRun);
    }
    for (final record in ToolTerminalizationService.committedRecords(
      prepared,
      commit.committedToolCallIds,
    )) {
      _outcomePublisher.toolTerminalCancelled(
        sessionId: sessionId,
        record: record,
      );
    }
    _outcomePublisher.stopped(
      sessionId: sessionId,
      keptRequestIds: commit.keptRequestIds,
    );
    store.executionState.publishCommittedChange(commit.executionChange);
    _queueCoordinator.rememberQueuedRun(
      sessionId,
      event,
      request,
      workItemId: commit.queued.workItemId,
      trace: trace,
      aheadOfQueue: aheadOfQueue,
    );
    BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
    return true;
  }
}

typedef _SettlementCommit = ({
  SessionWorkItem queued,
  List<String> committedToolCallIds,
  Set<String> keptRequestIds,
  SessionExecutionSnapshotChange executionChange,
});
