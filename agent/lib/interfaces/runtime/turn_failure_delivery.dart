import '../../core/models/message.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/turn_failure_answer_committer.dart';
import '../../evolution/session_manager.dart';

/// Outcome of an accepted-turn deterministic failure delivery.
enum TurnFailureDeliveryOutcome {
  /// The failure answer was committed with its owner-CAS transaction.
  committed,

  /// Another owner (Stop or newer generation) won; stay silent.
  staleOwner,

  /// No durable work item or root exists (pre-accept refusal).
  notApplicable,

  /// The transaction failed and rolled back; leave accepted work recoverable.
  persistenceFailed,
}

class TurnFailureDelivery {
  final TurnFailureDeliveryOutcome outcome;
  final Message? committedMessage;

  const TurnFailureDelivery(this.outcome, {this.committedMessage});

  const TurnFailureDelivery.notApplicable()
    : outcome = TurnFailureDeliveryOutcome.notApplicable,
      committedMessage = null;

  const TurnFailureDelivery.staleOwner()
    : outcome = TurnFailureDeliveryOutcome.staleOwner,
      committedMessage = null;

  const TurnFailureDelivery.persistenceFailed()
    : outcome = TurnFailureDeliveryOutcome.persistenceFailed,
      committedMessage = null;
}

/// Commits one durable typed failure answer for an already-accepted root.
///
/// Returns [TurnFailureDelivery.notApplicable] when no root was accepted, so
/// pre-accept refusals keep their non-durable typed refusal path.
TurnFailureDelivery deliverTurnFailureAnswer({
  required PersistedRuntimeStateRepository? repo,
  required SessionManager sessionManager,
  required String sessionId,
  required String runId,
  required int generation,
  required String? workItemId,
  required Message? committedRoot,
  required String errorCode,
  required String content,
  required String? requestId,
  Map<String, dynamic>? metadata,
}) {
  if (repo == null || workItemId == null || committedRoot == null) {
    return const TurnFailureDelivery.notApplicable();
  }
  final identity = MessageHistoryIdentity.read(committedRoot);
  final effectiveRequestId =
      requestId ?? identity.requestId ?? '';
  final result = repo.executionState.commitTurnFailureAnswer(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    answer: TurnFailureAnswer(
      errorCode: errorCode,
      content: content,
      requestId: effectiveRequestId,
      rootMessageId: identity.messageId,
      rootTurnId: identity.turnId,
      metadata: metadata,
    ),
  );
  switch (result.outcome) {
    case TurnFailureCommitOutcome.committed:
      sessionManager.invalidateHistorySnapshot(sessionId);
      sessionManager.clearInFlightSnapshot(sessionId);
      final executionChange = result.executionChange;
      if (executionChange != null) {
        try {
          repo.executionState.publishCommittedChange(executionChange);
        } catch (_) {
          // Durable commit already succeeded; publish failure never causes a
          // second commit or a second terminal outcome.
        }
      }
      return TurnFailureDelivery(
        TurnFailureDeliveryOutcome.committed,
        committedMessage: result.message,
      );
    case TurnFailureCommitOutcome.staleOwner:
    case TurnFailureCommitOutcome.recoveryOwnsState:
      return const TurnFailureDelivery.staleOwner();
    case TurnFailureCommitOutcome.persistenceFailed:
      return const TurnFailureDelivery.persistenceFailed();
  }
}
