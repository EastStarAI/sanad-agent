import '../../models/session_execution_snapshot.dart';
import '../agent_state_database.dart';
import 'session_execution_snapshot_repository.dart';

/// The manual compaction owner as the execution snapshot shows it.
///
/// A manual compaction owns no work item, so the compact request id and the
/// start time are its whole snapshot authority.
typedef ActiveManualOwner = ({String requestId, DateTime startedAt});

/// Projects the manual compaction owner into the session execution snapshot.
///
/// The interfaces layer registers its exact reservation through
/// [findActiveManualOwner]; no work-item row exists for a manual compaction, so
/// this lookup is the only authority the execution aggregate has for it.
class ManualOwnerProjection {
  ActiveManualOwner? Function(String sessionId)? findActiveManualOwner;

  /// Writes the owner projection on the caller's transaction, or returns null
  /// when no manual owner exists.
  SessionExecutionSnapshotChange? update(
    String sessionId,
    AgentStateTransaction transaction,
    SessionExecutionSnapshotRepository snapshots,
  ) {
    final owner = findActiveManualOwner?.call(sessionId);
    if (owner == null) return null;
    return snapshots.updateSnapshot(
      sessionId: sessionId,
      state: SessionExecutionState.running,
      requestId: owner.requestId,
      transaction: transaction,
      turnStartedAt: owner.startedAt,
    );
  }
}
