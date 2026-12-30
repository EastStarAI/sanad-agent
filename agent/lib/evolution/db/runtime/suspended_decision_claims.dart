import 'dart:convert';

import '../../models/session_execution_snapshot.dart';
import '../../models/suspended_checkpoint.dart';
import '../agent_state_database.dart';
import '../persisted_runtime_state_repository.dart';
import 'background_tool_task_repository.dart';
import 'session_work_item_repository.dart';

class SuspendedDecisionClaim {
  final SuspendedCheckpoint checkpoint;

  /// The work item that owned the call, or null when a durable background
  /// task owns it instead.
  final SessionWorkItem? workItem;

  /// The owning background task when [workItem] is null.
  final String? backgroundTaskId;
  final String runId;
  final int generation;

  const SuspendedDecisionClaim({
    required this.checkpoint,
    required this.workItem,
    this.backgroundTaskId,
    required this.runId,
    required this.generation,
  });
}

/// Owns the exactly-once claim of a suspended decision.
///
/// The claim consumes the durable checkpoint and records its owner in one
/// transaction, so a crash observes either the unresolved wait or a complete
/// recoverable decision, never a consumed checkpoint whose owner still waits.
/// A foreground call is claimed through its work item; a moved call is claimed
/// through its durable background task instead.
class SuspendedDecisionClaims {
  SuspendedDecisionClaims({
    required AgentStateDatabase state,
    required SessionWorkItemRepository workItems,
    required SessionExecutionSnapshotChange Function(
      String sessionId,
      AgentStateTransaction transaction,
    )
    recompute,
    required void Function(SessionExecutionSnapshotChange change) publish,
  }) : _state = state,
       _workItems = workItems,
       _recompute = recompute,
       _publish = publish;

  final AgentStateDatabase _state;
  final SessionWorkItemRepository _workItems;
  final SessionExecutionSnapshotChange Function(
    String sessionId,
    AgentStateTransaction transaction,
  )
  _recompute;
  final void Function(SessionExecutionSnapshotChange change) _publish;

  /// Atomically accepts a suspended Ask User or permission decision together
  /// with the exact durable work-owner transition. A crash can therefore
  /// observe either the unresolved wait or a complete recoverable decision,
  /// never a consumed checkpoint whose work item is still waiting.
  SuspendedDecisionClaim? claim({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) {
    SessionExecutionSnapshotChange? publishedChange;
    final claim = _state.transaction((tx) {
      final rows = tx.db.select(
        'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
        [checkpoint.requestId],
      );
      if (rows.isEmpty) return null;
      final durableCheckpoint = SuspendedCheckpoint.fromRow(
        Map<String, Object?>.from(rows.first),
      );
      if (durableCheckpoint.sessionId != checkpoint.sessionId ||
          durableCheckpoint.toolCallId != checkpoint.toolCallId) {
        return null;
      }
      final expectedStatus = reclaimPersistedDecision
          ? 'decision_ready'
          : 'awaiting_permission';
      if (durableCheckpoint.status != expectedStatus) return null;
      // A fresh claim never overwrites a stored decision (a timeout
      // settlement on an awaiting row): the first settlement owns the row.
      if (!reclaimPersistedDecision &&
          durableCheckpoint.resolvedDecision != null) {
        return null;
      }
      final resolvedDecision = reclaimPersistedDecision
          ? durableCheckpoint.resolvedDecision
          : decision;
      if (resolvedDecision == null) return null;

      final active = _workItems.findActiveWorkItem(checkpoint.sessionId);
      if (active == null ||
          (active.state != SessionWorkState.waiting &&
              active.state != SessionWorkState.blocked)) {
        return null;
      }
      final executingTools = List<String>.from(
        active.continuationMetadata['currently_executing_tools'] as List? ??
            const [],
      );
      final runId = active.continuationMetadata['owner_run_id']?.toString();
      final generationRaw = active.continuationMetadata['owner_generation'];
      final generation = switch (generationRaw) {
        int() => generationRaw,
        String() => int.tryParse(generationRaw),
        _ => null,
      };
      if (!executingTools.contains(checkpoint.toolCallId) ||
          runId == null ||
          runId.isEmpty ||
          generation == null) {
        return null;
      }

      tx.db.execute(
        '''
        UPDATE suspended_checkpoints
        SET status = 'decision_ready', resolved_decision = ?, updated_at = ?
        WHERE request_id = ? AND status = ?
        ''',
        [
          jsonEncode(resolvedDecision),
          DateTime.now().toUtc().toIso8601String(),
          checkpoint.requestId,
          expectedStatus,
        ],
      );
      if (tx.db.updatedRows != 1) return null;
      _workItems.transitionWorkItemState(
        workItemId: active.workItemId,
        fromState: active.state,
        toState: SessionWorkState.resuming,
        transaction: tx,
      );
      final claimedWork = _workItems.findWorkItem(active.workItemId);
      if (claimedWork == null) {
        throw StateError('Suspended decision claim lost its work item.');
      }
      final claimedCheckpointRows = tx.db.select(
        'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
        [checkpoint.requestId],
      );
      if (claimedCheckpointRows.isEmpty) {
        throw StateError('Suspended decision claim lost its checkpoint.');
      }
      publishedChange = _recompute(checkpoint.sessionId, tx);
      return SuspendedDecisionClaim(
        checkpoint: SuspendedCheckpoint.fromRow(
          Map<String, Object?>.from(claimedCheckpointRows.first),
        ),
        workItem: claimedWork,
        runId: runId,
        generation: generation,
      );
    });
    if (publishedChange != null) _publish(publishedChange!);
    return claim;
  }

  /// Atomically accepts a suspended decision for a call owned by a durable
  /// background task.
  ///
  /// A moved call has left its work item's executing tools and its turn may
  /// be gone after a restart, so the `background_tool_tasks` row that owns the
  /// call authorizes the claim instead of a work item. The checkpoint is
  /// consumed exactly once, and an ended task can no longer be answered. No
  /// work-item transition is written here; the owning recovery settles the
  /// background record after the tool returns.
  SuspendedDecisionClaim? claimBackground({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) {
    return _state.transaction((tx) {
      final rows = tx.db.select(
        'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
        [checkpoint.requestId],
      );
      if (rows.isEmpty) return null;
      final durableCheckpoint = SuspendedCheckpoint.fromRow(
        Map<String, Object?>.from(rows.first),
      );
      if (durableCheckpoint.sessionId != checkpoint.sessionId ||
          durableCheckpoint.toolCallId != checkpoint.toolCallId) {
        return null;
      }
      final expectedStatus = reclaimPersistedDecision
          ? 'decision_ready'
          : 'awaiting_permission';
      if (durableCheckpoint.status != expectedStatus) return null;
      // A fresh claim never overwrites a stored decision (a timeout
      // settlement on an awaiting row): the first settlement owns the row.
      if (!reclaimPersistedDecision &&
          durableCheckpoint.resolvedDecision != null) {
        return null;
      }
      final resolvedDecision = reclaimPersistedDecision
          ? durableCheckpoint.resolvedDecision
          : decision;
      if (resolvedDecision == null) return null;

      final taskRows = tx.db.select(
        '''
        SELECT * FROM background_tool_tasks
        WHERE session_id = ? AND tool_call_id = ?
        ORDER BY created_at DESC LIMIT 1
        ''',
        [checkpoint.sessionId, checkpoint.toolCallId],
      );
      if (taskRows.isEmpty) return null;
      final task = BackgroundToolTaskRecord.fromRow(
        Map<String, Object?>.from(taskRows.first),
      );
      if (task.status.isTerminal) return null;

      tx.db.execute(
        '''
        UPDATE suspended_checkpoints
        SET status = 'decision_ready', resolved_decision = ?, updated_at = ?
        WHERE request_id = ? AND status = ?
        ''',
        [
          jsonEncode(resolvedDecision),
          DateTime.now().toUtc().toIso8601String(),
          checkpoint.requestId,
          expectedStatus,
        ],
      );
      if (tx.db.updatedRows != 1) return null;
      final claimedCheckpointRows = tx.db.select(
        'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
        [checkpoint.requestId],
      );
      if (claimedCheckpointRows.isEmpty) {
        throw StateError('Suspended decision claim lost its checkpoint.');
      }
      return SuspendedDecisionClaim(
        checkpoint: SuspendedCheckpoint.fromRow(
          Map<String, Object?>.from(claimedCheckpointRows.first),
        ),
        workItem: null,
        backgroundTaskId: task.taskId,
        runId: task.runId,
        generation: task.generation,
      );
    });
  }
}
