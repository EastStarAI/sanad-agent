import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'turn_failure_delivery.dart';

/// Cancels active work marked by a failure-answer persistence failure before
/// new input admission or queue drain observes it as runnable.
class SessionFailurePersistenceRelease {
  const SessionFailurePersistenceRelease._();

  static SessionWorkItem? releaseForNewInput({
    required PersistedRuntimeStateRepository? persistedState,
    required String sessionId,
    required SessionWorkItem? activeWork,
    required bool hasActiveRun,
  }) {
    if (hasActiveRun || activeWork == null) return activeWork;
    if (activeWork.continuationMetadata[failurePersistenceRecoveryMarker] !=
        true) {
      return activeWork;
    }
    persistedState?.transitionOwnedWorkItem(
      sessionId: sessionId,
      workItemId: activeWork.workItemId,
      toState: SessionWorkState.cancelled,
    );
    return null;
  }

  static void releaseForDrain({
    required PersistedRuntimeStateRepository? persistedState,
    required String sessionId,
  }) {
    final activeWork = persistedState?.findActiveWorkItem(sessionId);
    if (activeWork == null) return;
    if (activeWork.continuationMetadata[failurePersistenceRecoveryMarker] !=
        true) {
      return;
    }
    persistedState?.transitionOwnedWorkItem(
      sessionId: sessionId,
      workItemId: activeWork.workItemId,
      toState: SessionWorkState.cancelled,
    );
  }
}
