import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

class SuspendedCheckpointStore {
  SuspendedCheckpointStore({SessionManager? sessionManager})
    : _sessionManager = sessionManager;

  SessionManager? _sessionManager;

  SessionManager get _manager => _sessionManager ??= SessionManager();

  Future<void> save(SuspendedCheckpoint checkpoint) async {
    _manager.saveSuspendedCheckpoint(checkpoint);
  }

  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async {
    return _manager.getSuspendedCheckpointByRequestId(requestId);
  }

  Future<List<SuspendedCheckpoint>> listAwaitingPermission() async {
    return _manager.listSuspendedCheckpoints(status: 'awaiting_permission');
  }

  Future<List<SuspendedCheckpoint>> listRecoverable() async {
    return _manager
        .listSuspendedCheckpoints()
        .where(
          (checkpoint) =>
              checkpoint.status == 'awaiting_permission' ||
              checkpoint.status == 'decision_ready' ||
              checkpoint.status == 'executing_tool',
        )
        .toList(growable: false);
  }

  /// Identities a crashed run left behind; retired once at Agent start.
  Future<List<SuspendedCheckpoint>> listNotificationPending() async {
    return _manager.listSuspendedCheckpoints(
      status: SuspendedCheckpoint.notificationPendingStatus,
    );
  }

  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {
    _manager.updateSuspendedCheckpointStatus(
      requestId: requestId,
      status: status,
    );
  }

  Future<bool> claimDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) async {
    return _manager.claimSuspendedCheckpointDecision(
      requestId: requestId,
      status: status,
      resolvedDecision: resolvedDecision,
    );
  }

  Future<void> updateResolvedDecision({
    required String requestId,
    required Map<String, dynamic> resolvedDecision,
  }) async {
    final manager = _sessionManager;
    if (manager != null) {
      manager.updateSuspendedCheckpointResolvedDecision(
        requestId: requestId,
        resolvedDecision: resolvedDecision,
      );
      return;
    }
    final checkpoint = await getByRequestId(requestId);
    if (checkpoint != null) {
      await save(
        checkpoint.copyWith(
          resolvedDecision: resolvedDecision,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }
  }

  Future<void> deleteByRequestId(String requestId) async {
    _manager.deleteSuspendedCheckpointByRequestId(requestId);
  }

  /// Deletes a wait only while it is still unresolved; an answered wait's
  /// decision survives until its result transaction removes the checkpoint.
  Future<void> deleteUnresolvedByRequestId(String requestId) async {
    final manager = _sessionManager;
    if (manager != null) {
      manager.deleteUnresolvedSuspendedCheckpointByRequestId(requestId);
      return;
    }
    final checkpoint = await getByRequestId(requestId);
    if (checkpoint != null &&
        checkpoint.status == 'awaiting_permission' &&
        checkpoint.resolvedDecision == null) {
      await deleteByRequestId(requestId);
    }
  }
}
