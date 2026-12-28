import 'dart:convert';

import '../../../core/models/message.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../persisted_runtime_state_repository.dart';
import '../session_history_revision_repository.dart';
import '../suspended_checkpoint_repository.dart';
import 'session_work_item_repository.dart';

/// Terminal outcome of one checked tool-terminal commit.
enum ToolTerminalCommitOutcome { committed, noChange, staleOwner }

/// Result of [ToolTerminalCommitCoordinator.commitInTransaction]: the outcome
/// plus the exact tool call ids the commit accepted.
class ToolTerminalCommitResult {
  final ToolTerminalCommitOutcome outcome;
  final List<String> committedToolCallIds;

  const ToolTerminalCommitResult({
    required this.outcome,
    this.committedToolCallIds = const [],
  });
}

/// Owns the durable cancelled-tool-terminal commit for the exact active run
/// owner. Extracted from `SessionExecutionStateCoordinator` so the atomic
/// send-now promotion transaction can compose the same checked commit on its
/// own transaction boundary.
class ToolTerminalCommitCoordinator {
  final AgentStateDatabase _state;
  final SessionWorkItemRepository _workItems;

  ToolTerminalCommitCoordinator({
    required AgentStateDatabase state,
    required SessionWorkItemRepository workItems,
  }) : _state = state,
       _workItems = workItems;

  ToolTerminalCommitResult commit({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Map<String, Map<String, dynamic>> checkpointOutputs,
    required Map<String, Message> historyMessages,
  }) {
    return _state.transaction(
      (tx) => commitInTransaction(
        tx,
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        checkpointOutputs: checkpointOutputs,
        historyMessages: historyMessages,
      ),
    );
  }

  /// The transaction-aware core of [commit].
  ///
  /// Checkpoint outputs and their history messages are written in the caller's
  /// transaction. A completed tool, stale run/generation, or repeated call is a
  /// no-op, so cancellation can never replace another terminal outcome or emit
  /// a second revision.
  ToolTerminalCommitResult commitInTransaction(
    AgentStateTransaction tx, {
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Map<String, Map<String, dynamic>> checkpointOutputs,
    required Map<String, Message> historyMessages,
    Set<String> additionalToolCallIds = const {},
    bool allowParkedOwner = false,
  }) {
    final active = _findActiveWorkItemInTransaction(tx, sessionId);
    if (active == null || active.workItemId != workItemId) {
      return const ToolTerminalCommitResult(
        outcome: ToolTerminalCommitOutcome.staleOwner,
      );
    }
    // The ordinary path owns a live run. The parked-owner variant is opt-in and
    // requires the exact blocked owner, so a settlement can never commit into
    // a waiting or unrelated row.
    final ownerStateAllowed = allowParkedOwner
        ? active.state == SessionWorkState.blocked
        : active.state == SessionWorkState.running ||
              active.state == SessionWorkState.resuming;
    if (!ownerStateAllowed ||
        active.continuationMetadata['owner_run_id'] != runId ||
        active.continuationMetadata['owner_generation'] != generation) {
      return const ToolTerminalCommitResult(
        outcome: ToolTerminalCommitOutcome.staleOwner,
      );
    }

    final metadata = Map<String, dynamic>.from(active.continuationMetadata);
    final executing = List<String>.from(
      metadata['currently_executing_tools'] as List? ?? const [],
    ).toSet();
    final completedResults = Map<String, dynamic>.from(
      metadata['completed_tool_results'] as Map? ?? const {},
    );
    final completedOutputs = Map<String, dynamic>.from(
      metadata['completed_tool_outputs'] as Map? ?? const {},
    );
    final toolStartedAt = Map<String, dynamic>.from(
      metadata['tool_started_at'] as Map? ?? const {},
    );
    final executingProgress = Map<String, dynamic>.from(
      metadata['executing_tool_progress'] as Map? ?? const {},
    );
    final toolBackgroundMove = Map<String, dynamic>.from(
      metadata['tool_background_move'] as Map? ?? const {},
    );
    final persistedToolIds = <String>{};
    final persistedToolArguments = <String, Map<String, dynamic>>{};
    final rows = tx.db.select(
      '''
      SELECT data FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      ''',
      [sessionId],
    );
    for (final row in rows) {
      final decoded = jsonDecode(row['data'] as String);
      if (decoded is! Map) continue;
      final message = Message.fromJson(Map<String, dynamic>.from(decoded));
      for (final toolCall in message.toolCalls ?? const []) {
        persistedToolArguments[toolCall.id] = toolCall.arguments;
      }
      if (message.role == MessageRole.tool && message.toolCallId != null) {
        persistedToolIds.add(message.toolCallId!);
      }
    }

    final committedIds = <String>[];
    for (final entry in checkpointOutputs.entries) {
      final toolCallId = entry.key;
      final output = Map<String, dynamic>.from(entry.value);
      if ((!executing.contains(toolCallId) &&
              !additionalToolCallIds.contains(toolCallId)) ||
          completedResults.containsKey(toolCallId) ||
          completedOutputs.containsKey(toolCallId) ||
          persistedToolIds.contains(toolCallId) ||
          output['session_id'] != sessionId ||
          output['tool_call_id'] != toolCallId ||
          output['run_id'] != runId ||
          output['generation'] != generation ||
          output['status'] == 'running') {
        continue;
      }
      final historyMessage = historyMessages[toolCallId];
      if (historyMessage == null ||
          historyMessage.role != MessageRole.tool ||
          historyMessage.toolCallId != toolCallId) {
        continue;
      }

      // Startup recovery constructs the terminal record from the durable
      // process snapshot. Recover the arguments from the persisted assistant
      // call so the provider receives one faithful tool-use/result pair.
      final originalArguments = persistedToolArguments[toolCallId];
      if (originalArguments != null) {
        output['arguments'] = originalArguments;
      }

      completedResults[toolCallId] = output['result']?.toString() ?? '';
      completedOutputs[toolCallId] = output;
      executing.remove(toolCallId);
      toolStartedAt.remove(toolCallId);
      executingProgress.remove(toolCallId);
      toolBackgroundMove.remove(toolCallId);
      MessageHistoryIdentity.persist(tx.db, sessionId, historyMessage);
      SessionHistoryRevisionRepository.bumpDatabase(tx.db, sessionId);
      SuspendedCheckpointRepository.deleteByToolCallId(tx.db, toolCallId);
      committedIds.add(toolCallId);
    }

    if (committedIds.isEmpty) {
      return const ToolTerminalCommitResult(
        outcome: ToolTerminalCommitOutcome.noChange,
      );
    }

    metadata['completed_tool_results'] = completedResults;
    metadata['completed_tool_outputs'] = completedOutputs;
    metadata['checkpoint_kind'] = 'after_tool_result';
    final restartTerminalizedToolIds = <String>{
      ...List<String>.from(
        metadata['restart_terminalized_tool_ids'] as List? ?? const [],
      ),
      ...committedIds,
    };
    metadata['restart_terminalized_tool_ids'] = restartTerminalizedToolIds
        .toList();
    if (executing.isEmpty) {
      metadata.remove('currently_executing_tools');
      metadata.remove('tool_started_at');
      metadata.remove('executing_tool_progress');
      metadata.remove('tool_background_move');
    } else {
      metadata['currently_executing_tools'] = executing.toList();
      metadata['tool_started_at'] = toolStartedAt;
      if (toolBackgroundMove.isEmpty) {
        metadata.remove('tool_background_move');
      } else {
        metadata['tool_background_move'] = toolBackgroundMove;
      }
      if (executingProgress.isEmpty) {
        metadata.remove('executing_tool_progress');
      } else {
        metadata['executing_tool_progress'] = executingProgress;
      }
    }
    _workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: active.state,
      toState: active.state,
      continuationMetadata: metadata,
      transaction: tx,
    );
    return ToolTerminalCommitResult(
      outcome: ToolTerminalCommitOutcome.committed,
      committedToolCallIds: committedIds,
    );
  }

  SessionWorkItem? _findActiveWorkItemInTransaction(
    AgentStateTransaction tx,
    String sessionId,
  ) {
    final rows = tx.db.select(
      '''
      SELECT * FROM session_work_items
      WHERE session_id = ?
        AND state IN ('running', 'resuming', 'waiting', 'blocked')
      LIMIT 1
      ''',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    return SessionWorkItem.fromRow(rows.first);
  }
}
