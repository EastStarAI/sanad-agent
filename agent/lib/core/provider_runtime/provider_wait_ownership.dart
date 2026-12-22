import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';

/// The durable side of one provider-admission wait.
///
/// A wait parks its owned work item in `waiting` for crash safety, then must
/// hand it back to `resuming` before the request is admitted. This owner
/// captures the parked identity once, at park time, and claims exactly that
/// identity back, so a stop, a newer generation, or a replaced run still wins
/// and is never adopted by an older wait.
class ProviderWaitOwnership {
  ProviderWaitOwnership({
    required PersistedRuntimeStateRepository? Function() store,
    required bool Function(String sessionId, {String? runId}) isStopped,
    required void Function(String sessionId, ParkedWaitOwner owner) onResumed,
  }) : _store = store,
       _isStopped = isStopped,
       _onResumed = onResumed;

  final PersistedRuntimeStateRepository? Function() _store;
  final bool Function(String sessionId, {String? runId}) _isStopped;
  final void Function(String sessionId, ParkedWaitOwner owner) _onResumed;

  /// Captures the owner the wait just parked, or null when no owned work item
  /// is `waiting` or the caller's run/request does not match it.
  ///
  /// Only the identity read here is ever claimed: reading the active row again
  /// at wake would let an older wait adopt a newer owner.
  ParkedWaitOwner? capture(
    String sessionId, {
    String? runId,
    String? requestId,
  }) {
    final store = _store();
    if (store == null) return null;
    final active = store.findActiveWorkItem(sessionId);
    if (active == null || active.state != SessionWorkState.waiting) {
      return null;
    }
    final ownerRunId = active.continuationMetadata['owner_run_id']?.toString();
    final generationRaw = active.continuationMetadata['owner_generation'];
    final generation = generationRaw is int
        ? generationRaw
        : int.tryParse('$generationRaw');
    if (ownerRunId == null || ownerRunId.isEmpty || generation == null) {
      return null;
    }
    // A wait that does not belong to the parked owner captures nothing: it
    // must never claim that owner at wake.
    if (runId != null && ownerRunId != runId) return null;
    if (requestId != null &&
        active.requestId != null &&
        active.requestId != requestId) {
      return null;
    }
    return (
      workItemId: active.workItemId,
      runId: ownerRunId,
      generation: generation,
      requestId: active.requestId,
    );
  }

  /// Claims the captured owner back to `resuming`.
  ///
  /// Returns true when there was nothing to restore or the exact claim
  /// succeeded, and false when the captured owner was lost or the session was
  /// stopped: the caller must not admit the request.
  bool complete(String sessionId, ParkedWaitOwner? parked) {
    // No durable owner was parked, so there is nothing to restore.
    if (parked == null) return true;
    // A stop that landed between the permit and this callback still wins.
    if (_isStopped(sessionId, runId: parked.runId)) return false;
    final store = _store();
    if (store == null) return true;
    final claimed = store.claimOwnedAutomaticRetry(
      sessionId: sessionId,
      workItemId: parked.workItemId,
      runId: parked.runId,
      generation: parked.generation,
      requestId: parked.requestId,
    );
    if (!claimed) return false;
    _onResumed(sessionId, parked);
    return true;
  }
}
