import '../../models/session_execution_snapshot.dart';
import '../persisted_runtime_state_repository.dart';

/// The durable turn-owner transitions of a provider admission wait.
///
/// A wait parks exactly the turn owner it was admitted under and later wakes
/// that same owner. Both transitions are one transaction that compares the
/// supplied owner with the active work item before changing its state, and
/// publishes the resulting execution snapshot only after the commit.
extension ProviderAdmissionWait on PersistedRuntimeStateRepository {
  /// Parks the exact [workItemId] owner in `waiting` when it is active for
  /// [sessionId] and still owned by [runId]/[generation] in
  /// `running`/`resuming`.
  bool parkAdmissionWait({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    String? requestId,
  }) => _transitionAdmissionWait(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    requestId: requestId,
    from: const {SessionWorkState.running, SessionWorkState.resuming},
    to: SessionWorkState.waiting,
  );

  /// Wakes the same exact owner from `waiting` back to `resuming`.
  bool wakeAdmissionWait({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    String? requestId,
  }) => _transitionAdmissionWait(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    requestId: requestId,
    from: const {SessionWorkState.waiting},
    to: SessionWorkState.resuming,
  );

  bool _transitionAdmissionWait({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required String? requestId,
    required Set<SessionWorkState> from,
    required SessionWorkState to,
  }) {
    final change = state.transaction<SessionExecutionSnapshotChange?>((tx) {
      final active = workItems.findActiveWorkItem(sessionId);
      if (active == null ||
          active.workItemId != workItemId ||
          !from.contains(active.state) ||
          active.continuationMetadata['owner_run_id'] != runId ||
          active.continuationMetadata['owner_generation'] != generation ||
          (requestId != null && active.requestId != requestId)) {
        return null;
      }
      workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: active.state,
        toState: to,
        transaction: tx,
      );
      return executionState.recomputeCommittedInTransaction(sessionId, tx);
    });
    if (change == null) return false;
    executionState.publishCommittedChange(change);
    return true;
  }
}
