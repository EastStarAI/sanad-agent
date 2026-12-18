import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import '../../evolution/db/agent_state_database.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/session_work_item_repository.dart';
import '../../evolution/db/session_history_revision_repository.dart';
import '../../evolution/db/session_message_repository.dart';
import '../history_healer.dart';

/// Result of one guarded history-heal transaction.
class HistoryHealRepairResult {
  final bool applied;
  final bool conflict;
  final int? historyRevision;
  final List<Message> messages;
  final int insertedToolResults;

  const HistoryHealRepairResult({
    required this.applied,
    required this.conflict,
    required this.historyRevision,
    required this.messages,
    required this.insertedToolResults,
  });

  const HistoryHealRepairResult.conflict()
    : applied = false,
      conflict = true,
      historyRevision = null,
      messages = const [],
      insertedToolResults = 0;
}

/// Persists a previously computed heal plan only under the exact current
/// execution owner and expected history revision.
///
/// Protection sets (suspended checkpoints, deferred launcher results and
/// currently executing tools) are re-read inside the same transaction so a
/// snapshot taken before the transaction can never synthesize a cancellation
/// for a call that gained an authoritative owner. A Stop, owner change or
/// revision conflict rolls back with no history write.
class HistoryHealRepairCoordinator {
  final AgentStateDatabase _state;
  final PersistedRuntimeStateRepository _persistedState;
  final SessionMessageRepository _messages;
  final SessionWorkItemRepository _workItems;
  final SessionHistoryRevisionRepository _revisions;

  HistoryHealRepairCoordinator({
    required AgentStateDatabase state,
    required PersistedRuntimeStateRepository persistedState,
  }) : _state = state,
       _persistedState = persistedState,
       _messages = SessionMessageRepository(state),
       _workItems = SessionWorkItemRepository(state),
       _revisions = SessionHistoryRevisionRepository(state);

  HistoryHealRepairResult repairIfNeeded({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required int expectedHistoryRevision,
    bool Function()? isOwnerCurrent,
  }) {
    final result = _state.transaction((tx) {
      final active = _workItems.findActiveWorkItem(sessionId);
      if (active == null ||
          active.workItemId != workItemId ||
          (active.state != SessionWorkState.running &&
              active.state != SessionWorkState.resuming) ||
          active.continuationMetadata['owner_run_id'] != runId ||
          active.continuationMetadata['owner_generation'] != generation) {
        return const HistoryHealRepairResult.conflict();
      }
      if (isOwnerCurrent != null && !isOwnerCurrent()) {
        return const HistoryHealRepairResult.conflict();
      }
      final currentRevision = _revisions.readInTransaction(tx, sessionId);
      if (currentRevision == null ||
          currentRevision.value != expectedHistoryRevision) {
        return const HistoryHealRepairResult.conflict();
      }

      final workingItems = _persistedState.findAllWorkItems(sessionId);
      final suspended = _suspendedToolCallIds(tx.db, sessionId);
      final deferred = HistoryHealer.deferredToolCallIds(
        workItems: workingItems,
        sessionId: sessionId,
      );
      final activeTools = workingItems
          .where(
            (item) =>
                item.state != SessionWorkState.completed &&
                item.state != SessionWorkState.cancelled,
          )
          .expand(
            (item) => List<String>.from(
              item.continuationMetadata['currently_executing_tools'] as List? ??
                  const [],
            ),
          )
          .toSet();
      final history = _activeMessages(tx.db, sessionId);
      final plan = HistoryHealer.computeHealedMessages(
        history: history,
        sessionId: sessionId,
        suspendedToolCallIds: suspended,
        deferredToolCallIds: deferred,
        activeToolCallIds: activeTools,
      );
      if (!plan.changed) {
        return HistoryHealRepairResult(
          applied: false,
          conflict: false,
          historyRevision: currentRevision.value,
          messages: history,
          insertedToolResults: 0,
        );
      }
      if (isOwnerCurrent != null && !isOwnerCurrent()) {
        return const HistoryHealRepairResult.conflict();
      }
      final committed = _messages.replaceMessagesInTransaction(
        sessionId,
        plan.messages,
        tx,
      );
      final revision = _revisions.readInTransaction(tx, sessionId);
      return HistoryHealRepairResult(
        applied: true,
        conflict: false,
        historyRevision: revision?.value,
        messages: committed,
        insertedToolResults: plan.insertedToolResults,
      );
    });
    return result;
  }

  Set<String> _suspendedToolCallIds(Database db, String sessionId) {
    final rows = db.select(
      '''
      SELECT tool_call_id FROM suspended_checkpoints
      WHERE session_id = ? AND status = 'awaiting_permission'
      ''',
      [sessionId],
    );
    return {
      for (final row in rows)
        if ((row['tool_call_id'] as String?)?.isNotEmpty == true)
          row['tool_call_id'] as String,
    };
  }

  List<Message> _activeMessages(Database db, String sessionId) {
    final rows = db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      ''',
      [sessionId],
    );
    return [for (final row in rows) MessageHistoryIdentity.fromRow(row)];
  }
}
