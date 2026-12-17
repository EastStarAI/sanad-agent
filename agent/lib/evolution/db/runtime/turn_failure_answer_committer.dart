import '../../../core/models/message.dart';
import '../agent_state_database.dart';
import '../../models/session_execution_snapshot.dart';
import '../persisted_runtime_state_repository.dart';
import 'session_work_item_repository.dart';
import 'terminal_assistant_persistence.dart';

/// Safe typed failure text and identity for one accepted-turn failure answer.
class TurnFailureAnswer {
  final String errorCode;
  final String content;
  final String requestId;
  final String rootMessageId;
  final String rootTurnId;
  final Map<String, dynamic>? metadata;

  const TurnFailureAnswer({
    required this.errorCode,
    required this.content,
    required this.requestId,
    required this.rootMessageId,
    required this.rootTurnId,
    this.metadata,
  });
}

enum TurnFailureCommitOutcome {
  committed,
  staleOwner,
  recoveryOwnsState,
  persistenceFailed,
}

/// Result of one owner-CAS failure-answer transaction.
class TurnFailureCommitResult {
  final TurnFailureCommitOutcome outcome;
  final Message? message;
  final int? historyRevision;
  final SessionExecutionSnapshotChange? executionChange;

  const TurnFailureCommitResult({
    required this.outcome,
    this.message,
    this.historyRevision,
    this.executionChange,
  });

  bool get committed => outcome == TurnFailureCommitOutcome.committed;
}

/// Owns the one-transaction, owner-CAS durable failure answer.
///
/// Cancels only the exact owned work item, persists the failure answer with
/// its own stable canonical identity, recomputes the execution snapshot in the
/// same transaction, and publishes only after the commit returns. Persistence
/// failure leaves no row, no cache update, no idle publication and no success
/// terminal.
class TurnFailureAnswerCommitter {
  final AgentStateDatabase _state;
  final SessionWorkItemRepository _workItems;
  final SessionExecutionSnapshotChange Function(String, AgentStateTransaction)
  _recomputeInTransaction;
  final void Function(SessionExecutionSnapshotChange) _publish;

  TurnFailureAnswerCommitter({
    required AgentStateDatabase state,
    required SessionWorkItemRepository workItems,
    required SessionExecutionSnapshotChange Function(
      String sessionId,
      AgentStateTransaction transaction,
    )
    recomputeInTransaction,
    required void Function(SessionExecutionSnapshotChange) publish,
  }) : _state = state,
       _workItems = workItems,
       _recomputeInTransaction = recomputeInTransaction,
       _publish = publish;

  TurnFailureCommitResult commit({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required TurnFailureAnswer answer,
  }) {
    int? historyRevision;
    Message? committedMessage;
    SessionExecutionSnapshotChange? change;
    TurnFailureCommitOutcome outcome;
    try {
      outcome = _state.transaction((tx) {
        final active = _workItems.findActiveWorkItem(sessionId);
        if (active == null ||
            active.workItemId != workItemId ||
            active.state != SessionWorkState.running &&
                active.state != SessionWorkState.resuming) {
          if (active != null &&
              active.workItemId == workItemId &&
              (active.state == SessionWorkState.waiting ||
                  active.state == SessionWorkState.blocked)) {
            return TurnFailureCommitOutcome.recoveryOwnsState;
          }
          return TurnFailureCommitOutcome.staleOwner;
        }
        if (active.continuationMetadata['owner_run_id'] != runId ||
            active.continuationMetadata['owner_generation'] != generation) {
          return TurnFailureCommitOutcome.staleOwner;
        }
        final persisted = persistTurnFailureAnswer(
          tx,
          sessionId: sessionId,
          runId: runId,
          requestId: answer.requestId,
          rootMessageId: answer.rootMessageId,
          rootTurnId: answer.rootTurnId,
          errorCode: answer.errorCode,
          content: answer.content,
          metadata: answer.metadata,
        );
        committedMessage = persisted;
        historyRevision =
            (tx.db.select(
                      'SELECT history_revision FROM sessions WHERE session_id = ? LIMIT 1',
                      [sessionId],
                    ).first['history_revision']
                    as num?)
                ?.toInt();
        _workItems.transitionWorkItemState(
          workItemId: workItemId,
          fromState: active.state,
          toState: SessionWorkState.cancelled,
          transaction: tx,
        );
        change = _recomputeInTransaction(sessionId, tx);
        return TurnFailureCommitOutcome.committed;
      });
    } catch (_) {
      return const TurnFailureCommitResult(
        outcome: TurnFailureCommitOutcome.persistenceFailed,
      );
    }
    final committedChange = change;
    if (committedChange != null) {
      try {
        _publish(committedChange);
      } catch (_) {
        // Durable commit already succeeded; publish failure never causes a
        // second commit or a second terminal outcome.
      }
    }
    return TurnFailureCommitResult(
      outcome: outcome,
      message: committedMessage,
      historyRevision: historyRevision,
      executionChange: committedChange,
    );
  }
}
