import '../../models/pending_steer_record.dart';
import '../../models/session_execution_snapshot.dart';
import '../../models/stop_recovery_outcome.dart';
import '../agent_state_database.dart';
import '../persisted_runtime_state_repository.dart';
import 'pending_input_repository.dart';
import 'session_work_item_repository.dart';

/// Outcome of a queued-message mutation.
enum QueueMutationOutcome {
  promoted,
  deleted,
  alreadyProcessed,
  alreadyRemoved,
  staleOwner,
  notFound,
}

class QueueMutationResult {
  final QueueMutationOutcome outcome;
  final PendingSteerRecord? pendingSteer;
  final SessionExecutionSnapshotChange? execution;

  /// The durable draft-recovery outcome captured by a token-owned queued
  /// delete, when it deleted a still-queued ordinary message.
  final StopRecoveryOutcome? recoveryOutcome;

  const QueueMutationResult(
    this.outcome, {
    this.pendingSteer,
    this.execution,
    this.recoveryOutcome,
  });
}

/// Promotes one queued work item into a pending steer in one transaction.
///
/// The pending row keeps the ordered attachment ids of the original queued
/// admission so a promoted steer keeps its files.
QueueMutationResult promoteQueuedWorkItemToPendingSteer({
  required AgentStateDatabase state,
  required SessionWorkItemRepository workItems,
  required PendingInputRepository? pendingInputs,
  required SessionExecutionSnapshotChange Function(
    String sessionId,
    AgentStateTransaction transaction,
  )
  recomputeExecution,
  required void Function(SessionExecutionSnapshotChange change)
  publishExecution,
  required String sessionId,
  required String requestId,
  required String runId,
  required int generation,
  required String text,
  required DateTime receivedAt,
  List<String> attachmentIds = const [],
  bool runCommandTurn = false,
}) {
  if (pendingInputs == null) {
    return const QueueMutationResult(QueueMutationOutcome.notFound);
  }
  final result = state.transaction((tx) {
    final target = workItems.findByRequestId(
      sessionId,
      requestId,
      transaction: tx,
    );
    if (target == null) {
      return const QueueMutationResult(QueueMutationOutcome.notFound);
    }
    if (target.state == SessionWorkState.cancelled) {
      final existing = pendingInputs.find(
        sessionId,
        requestId,
        transaction: tx,
      );
      return QueueMutationResult(
        existing == null
            ? QueueMutationOutcome.alreadyRemoved
            : QueueMutationOutcome.promoted,
        pendingSteer: existing,
      );
    }
    if (target.state != SessionWorkState.queued) {
      return const QueueMutationResult(QueueMutationOutcome.alreadyProcessed);
    }
    final active = workItems.findActiveWorkItem(sessionId);
    if (active == null ||
        active.continuationMetadata['owner_run_id'] != runId ||
        active.continuationMetadata['owner_generation'] != generation) {
      return const QueueMutationResult(QueueMutationOutcome.staleOwner);
    }
    if (!workItems.cancelQueuedWorkItem(
      sessionId,
      requestId,
      transaction: tx,
    )) {
      return const QueueMutationResult(QueueMutationOutcome.alreadyProcessed);
    }
    final pending = pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      generation: generation,
      text: text,
      receivedAt: receivedAt,
      attachmentIds: attachmentIds,
      runCommandTurn: runCommandTurn,
      transaction: tx,
    );
    final execution = recomputeExecution(sessionId, tx);
    return QueueMutationResult(
      QueueMutationOutcome.promoted,
      pendingSteer: pending,
      execution: execution,
    );
  });
  final execution = result.execution;
  if (execution != null) publishExecution(execution);
  return result;
}
