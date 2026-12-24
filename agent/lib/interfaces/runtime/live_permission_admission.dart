import 'package:logging/logging.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';

import 'pending_permission_entry.dart';
import 'permission_decision_validation.dart';
import 'suspended_checkpoint_store.dart';

/// Admits live answers against the same checkpoint row Cancel removes.
///
/// One owner keeps the status-checked claim, the Cancel memory and the
/// already-resolved / not-found split in one place, so the bridge never
/// consumes a pending waiter, writes a secret or completes a tool for a wait
/// that already ended.
class LivePermissionAdmission {
  LivePermissionAdmission({required ToolBackgroundRegistry? registry})
    : _registry = registry;

  final ToolBackgroundRegistry? _registry;
  static final Logger _logger = Logger('LivePermissionAdmission');

  /// Records that a call started waiting for the user.
  void markWaiting(PendingPermissionEntry pending) {
    final toolCallId = pending.payload['tool_call_id']?.toString() ?? '';
    if (toolCallId.isEmpty) return;
    _registry?.markAwaitingUserForCall(pending.sessionId, toolCallId);
  }

  /// Claims the live wait's checkpoint row before the answer consumes it,
  /// storing the sanitized resolved decision in the same status-checked write.
  ///
  /// The checkpoint's status-checked claim and Cancel's status-checked delete
  /// contend on the same row, so exactly one wins. A live answer that loses
  /// returns the ordinary already-resolved failure and changes nothing.
  Future<PermissionDecisionOutcome?> admitLive(
    PendingPermissionEntry pending, {
    required bool Function() isStillWaiting,
    required Map<String, dynamic> decision,
  }) async {
    final cancelledSession = _registry?.cancelledWaitSessionFor(
      pending.requestId,
    );
    if (cancelledSession != null && cancelledSession == pending.sessionId) {
      return alreadyResolved(pending.requestId);
    }
    if (getIt.isRegistered<SuspendedCheckpointStore>()) {
      final store = getIt<SuspendedCheckpointStore>();
      if (!isStillWaiting()) return alreadyResolved(pending.requestId);
      final checkpoint = await store.getByRequestId(pending.requestId);
      if (checkpoint != null) {
        if (checkpoint.sessionId != pending.sessionId) {
          _logger.warning(
            'Cross-session suspended permission response rejected: request '
            '${pending.requestId} belongs to ${checkpoint.sessionId}, got '
            '${pending.sessionId}',
          );
          return PermissionDecisionOutcome.failure(
            outcome: 'cross_session_mismatch',
            errorCode: 'CROSS_SESSION_MISMATCH',
            errorMessage:
                'Request ${pending.requestId} belongs to session '
                '${checkpoint.sessionId}, not ${pending.sessionId}.',
          );
        }
        final claimed = await store.claimDecision(
          requestId: pending.requestId,
          status: 'decision_ready',
          resolvedDecision: decision,
        );
        if (!claimed) {
          _logger.info(
            'Answer for request ${pending.requestId} lost the wait admission; '
            'it was already resolved.',
          );
          return alreadyResolved(pending.requestId);
        }
        if (!isStillWaiting()) {
          // A cancellation or Stop removed the live waiter while the claim
          // was being written. Its wait ended, so do not leave a claimed row
          // behind for a later resume.
          await store.deleteByRequestId(pending.requestId);
          return alreadyResolved(pending.requestId);
        }
      }
    }
    if (!isStillWaiting()) return alreadyResolved(pending.requestId);
    return null;
  }

  /// Moves a claimed decision to `stored` only after its vault commit
  /// succeeded, so a crash before that commit never claims a stored secret.
  Future<void> persistClaimedDecision(
    String requestId,
    Map<String, dynamic> decision,
  ) async {
    if (!getIt.isRegistered<SuspendedCheckpointStore>()) return;
    await getIt<SuspendedCheckpointStore>().updateResolvedDecision(
      requestId: requestId,
      resolvedDecision: decision,
    );
  }

  /// Records that one call's wait was answered.
  ///
  /// [runsTool] is true only when the answer lets the call run: a later Cancel
  /// then stops that running call through its ordinary scope. Every other
  /// answer keeps the call settling, so Cancel writes nothing until the result
  /// commits.
  void markAnswered(PendingPermissionEntry pending, {required bool runsTool}) {
    final toolCallId = pending.payload['tool_call_id']?.toString() ?? '';
    if (toolCallId.isEmpty) return;
    _registry?.markWaitAnswered(
      pending.sessionId,
      toolCallId,
      runsTool: runsTool,
    );
  }

  static PermissionDecisionOutcome alreadyResolved(String requestId) =>
      PermissionDecisionOutcome.failure(
        outcome: 'already_resolved',
        errorCode: 'ALREADY_RESOLVED',
        errorMessage: 'Request $requestId has already been resolved.',
      );

  /// The answer is for a wait already gone. A wait this daemon ended by Cancel
  /// answers like any later answer to an ended wait; an unknown id stays
  /// not-found.
  PermissionDecisionOutcome waitGone({
    required String sessionId,
    required String requestId,
    required void Function(String sessionId, String requestId)
    emitAlreadyResolved,
  }) {
    final cancelledSession = _registry?.cancelledWaitSessionFor(requestId);
    if (cancelledSession == null) {
      return PermissionDecisionOutcome.failure(
        outcome: 'not_found',
        errorCode: 'REQUEST_NOT_FOUND',
        errorMessage: 'No pending request found with id $requestId.',
      );
    }
    if (cancelledSession != sessionId) {
      _logger.warning(
        'Cross-session cancelled wait response rejected: request $requestId '
        'belongs to $cancelledSession, got $sessionId',
      );
      return PermissionDecisionOutcome.failure(
        outcome: 'cross_session_mismatch',
        errorCode: 'CROSS_SESSION_MISMATCH',
        errorMessage:
            'Request $requestId belongs to session $cancelledSession, not $sessionId.',
      );
    }
    emitAlreadyResolved(sessionId, requestId);
    return alreadyResolved(requestId);
  }
}
