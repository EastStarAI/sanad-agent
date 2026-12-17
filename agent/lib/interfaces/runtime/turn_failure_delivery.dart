import '../../core/models/message.dart';
import '../../engine/agent_runner.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/turn_failure_answer_committer.dart';
import '../../evolution/session_manager.dart';
import '../models/agent_turn_request.dart';
import '../models/gateway_event.dart';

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

/// Marks accepted work whose failure answer could not be persisted.
///
/// The item stays non-terminal for startup classification; the orchestrator
/// releases it only when a live event/drain needs the session slot, preserving
/// the immutable root acceptance evidence for duplicate detection.
const String failurePersistenceRecoveryMarker =
    'failure_persistence_recovery_pending';

/// Emits the recoverable persistence failure response and marks the exact
/// active work item before releasing the orchestrator busy mark and draining.
void emitFailurePersistenceFailure({
  required void Function(GatewayResponse) emitResponse,
  required GatewayEvent event,
  required AgentTurnRequest turnRequest,
  required AgentRunner agentRunner,
  required String runId,
  required String? turnId,
  required String? workItemId,
  required SessionManager sessionManager,
  required PersistedRuntimeStateRepository? repo,
  required String errorCode,
  bool thinkingSelection = false,
  Map<String, dynamic>? contextUsage,
  int? contextTokens,
  int? runtimeMs,
}) {
  sessionManager.clearInFlightSnapshot(event.sessionId);
  emitResponse(
    GatewayResponse(
      sessionId: event.sessionId,
      platformId: event.platformId,
      message: Message(
        role: MessageRole.assistant,
        content:
            'Error: The final response could not be saved safely. The request remains recoverable.',
        metadata: {
          'error_code': errorCode,
          if (thinkingSelection) 'thinking_selection_error': true,
        },
      ),
      isComplete: true,
      runId: runId,
      turnId: turnId,
      requestId: turnRequest.requestId,
      modelStepId: agentRunner.currentModelStepId,
      usage: agentRunner.lastUsage,
      contextUsage: contextUsage,
      runtimeMs: runtimeMs,
      model: agentRunner.activeModel,
      modelDisplay: agentRunner.activeModelDisplay,
      provider: agentRunner.activeProvider,
      contextTokens: contextTokens,
    ),
  );
  if (repo == null || workItemId == null) return;
  final active = repo.findActiveWorkItem(event.sessionId);
  if (active == null || active.workItemId != workItemId) return;
  repo.workItems.updateWorkItem(
    active.copyWith(
      continuationMetadata: {
        ...active.continuationMetadata,
        failurePersistenceRecoveryMarker: true,
      },
    ),
  );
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
  final effectiveRequestId = requestId ?? identity.requestId ?? '';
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
