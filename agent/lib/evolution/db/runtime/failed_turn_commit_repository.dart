import '../../../core/models/message.dart';
import '../../../core/provider_runtime/terminal_failure_record.dart';
import '../../models/session_execution_snapshot.dart';
import '../message_history_identity.dart';
import '../persisted_runtime_state_repository.dart';
import '../session_history_revision_repository.dart';
import 'session_execution_state_coordinator.dart';

enum FailedTurnCommitOutcome { committed, staleOwner, persistenceFailed }

class FailedTurnCommitResult {
  final FailedTurnCommitOutcome outcome;
  final TerminalFailureRecord? record;
  final Message? message;
  final bool hadNotice;
  final SessionExecutionSnapshotChange? executionChange;
  final Object? error;

  const FailedTurnCommitResult({
    required this.outcome,
    this.record,
    this.message,
    this.hadNotice = false,
    this.executionChange,
    this.error,
  });

  static const stale = FailedTurnCommitResult(
    outcome: FailedTurnCommitOutcome.staleOwner,
  );

  static FailedTurnCommitResult failed(Object error) =>
      FailedTurnCommitResult(
        outcome: FailedTurnCommitOutcome.persistenceFailed,
        error: error,
      );
}

/// Owns the single SQLite transaction that closes a turn on a terminal
/// failure: interrupted tool results, work-item `cancelled`, the durable
/// display-only `failed_turn` history row, deletion of that session's recovery
/// notice row, and the execution snapshot/revision recomputation.
///
/// Snapshot publication is deliberately not performed here so the caller can
/// publish notice-cleared first, then the snapshot, then the failed-turn event.
class FailedTurnCommitRepository {
  final PersistedRuntimeStateRepository _store;

  const FailedTurnCommitRepository(this._store);

  FailedTurnCommitResult commit({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required TerminalFailureRecord record,
    Map<String, Map<String, dynamic>> interruptedCheckpointOutputs = const {},
    Map<String, Message> interruptedHistoryMessages = const {},
    bool allowLegacyBlockedOwner = false,
  }) {
    SessionExecutionSnapshotChange? executionChange;
    try {
      return _store.state.transaction((tx) {
        final active = _store.workItems.findActiveWorkItem(sessionId);
        final validState = allowLegacyBlockedOwner
            ? active?.state == SessionWorkState.blocked
            : (active?.state == SessionWorkState.running ||
                  active?.state == SessionWorkState.resuming ||
                  active?.state == SessionWorkState.waiting);
        if (active == null ||
            active.workItemId != workItemId ||
            !validState ||
            active.continuationMetadata['owner_run_id'] != runId ||
            active.continuationMetadata['owner_generation'] != generation) {
          return FailedTurnCommitResult.stale;
        }

        if (interruptedCheckpointOutputs.isNotEmpty ||
            interruptedHistoryMessages.isNotEmpty) {
          final toolCommit = _store.executionState.toolTerminals
              .commitInTransaction(
                tx,
                sessionId: sessionId,
                workItemId: workItemId,
                runId: runId,
                generation: generation,
                checkpointOutputs: interruptedCheckpointOutputs,
                historyMessages: interruptedHistoryMessages,
                additionalToolCallIds: interruptedHistoryMessages.keys.toSet(),
              );
          if (toolCommit.outcome == ToolTerminalCommitOutcome.staleOwner) {
            return FailedTurnCommitResult.stale;
          }
        }

        final rows = tx.db.select(
          '''
          SELECT data, message_id, turn_id, history_status, input_kind,
                 request_id, run_id, superseded_by_turn_id, origin_message_id
          FROM messages
          WHERE session_id = ?
            AND (history_status = 'active' OR history_status IS NULL)
          ORDER BY id ASC
          ''',
          [sessionId],
        );
        Message? root;
        Message? existingFailed;
        for (final row in rows) {
          final message = MessageHistoryIdentity.fromRow(row);
          final requestId = MessageHistoryIdentity.requestIdOf(message);
          if (requestId != record.requestId) continue;
          if (MessageHistoryIdentity.isRootUser(message)) root = message;
          if (MessageHistoryIdentity.isDisplayOnlyFailedTurn(message)) {
            existingFailed = message;
          }
        }
        final rootIdentity = root == null
            ? null
            : MessageHistoryIdentity.read(root);
        final existingFailedIdentity = existingFailed == null
            ? null
            : MessageHistoryIdentity.read(existingFailed);
        final existingRepliesTo = existingFailed
            ?.metadata?['replies_to_message_id']
            ?.toString()
            .trim();
        final resolved = record.copyWith(
          workItemId: workItemId,
          rootMessageId:
              (existingRepliesTo != null && existingRepliesTo.isNotEmpty)
              ? existingRepliesTo
              : (rootIdentity != null && rootIdentity.messageId.isNotEmpty
                    ? rootIdentity.messageId
                    : null),
          turnId:
              (existingFailedIdentity != null &&
                  existingFailedIdentity.turnId.isNotEmpty)
              ? existingFailedIdentity.turnId
              : (rootIdentity != null && rootIdentity.turnId.isNotEmpty
                    ? rootIdentity.turnId
                    : null),
        );

        final noticeRows = tx.db.select(
          'SELECT 1 FROM session_runtime_notices WHERE session_id = ? LIMIT 1',
          [sessionId],
        );
        final hadNotice = noticeRows.isNotEmpty;
        if (hadNotice) {
          tx.db.execute(
            'DELETE FROM session_runtime_notices WHERE session_id = ?',
            [sessionId],
          );
        }

        final metadata = Map<String, dynamic>.from(
          resolved.toMessageMetadata(),
        );
        if (existingFailedIdentity != null &&
            existingFailedIdentity.messageId.isNotEmpty) {
          metadata['message_id'] = existingFailedIdentity.messageId;
        }
        final failedMessage = Message(
          role: MessageRole.assistant,
          content: resolved.message,
          metadata: metadata,
        );
        final persisted = MessageHistoryIdentity.persist(
          tx.db,
          sessionId,
          failedMessage,
        );
        SessionHistoryRevisionRepository.bumpDatabase(tx.db, sessionId);

        _store.workItems.transitionWorkItemState(
          workItemId: workItemId,
          fromState: active.state,
          toState: SessionWorkState.cancelled,
          transaction: tx,
        );
        executionChange = _store.executionState.recomputeCommittedInTransaction(
          sessionId,
          tx,
        );
        return FailedTurnCommitResult(
          outcome: FailedTurnCommitOutcome.committed,
          record: resolved,
          message: persisted,
          hadNotice: hadNotice,
          executionChange: executionChange,
        );
      });
    } catch (error) {
      return FailedTurnCommitResult.failed(error);
    }
  }
}
