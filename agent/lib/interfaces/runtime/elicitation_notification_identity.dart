import 'package:logging/logging.dart';

import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';

import 'pending_permission_entry.dart';
import 'suspended_checkpoint_store.dart';

/// Deletes the durable notification identities left by an interrupted Agent.
///
/// An MCP ask interrupted by a stop is dead after a restart, and the owner
/// decided its old notification is removed by hand, so one bounded pass sends
/// no withdrawal and waits for no transport. A second start finds no row.
Future<void> discardNotificationLeftovers({
  required SuspendedCheckpointStore store,
}) async {
  for (final checkpoint in await store.listNotificationPending()) {
    await store.deleteByRequestId(checkpoint.requestId);
  }
}

/// Keeps the withdrawal identity of an MCP elicitation while it is presented.
///
/// An elicitation request lives only in memory, so after a restart the
/// per-conversation switch would have nothing to withdraw. Only the identity
/// (session id, request id, tool name) is stored, in the existing suspended
/// checkpoints, marked [SuspendedCheckpoint.notificationPendingStatus]:
/// recovery never lists that status, so the interrupted MCP call cannot be
/// answered from it. The form itself is never stored, and the row is deleted
/// when the ask ends.
class ElicitationNotificationIdentity {
  ElicitationNotificationIdentity({SuspendedCheckpointStore? store})
    : _store = store;

  final SuspendedCheckpointStore? _store;

  static final Logger _logger = Logger('ElicitationNotificationIdentity');

  /// Stores the identity of [pending] when it is an elicitation.
  ///
  /// Returns whether the ask may be notified: always true when there is
  /// nothing to track, and false when the identity could not be stored, so a
  /// notification that could not be withdrawn after a restart is never sent.
  /// The ask itself stays usable either way.
  Future<bool> store(PendingPermissionEntry pending) async {
    final store = _store;
    if (store == null || !pending.isElicitationRequest) return true;
    final now = DateTime.now();
    try {
      await store.save(
        SuspendedCheckpoint(
          checkpointId: 'notification-${pending.requestId}',
          sessionId: pending.sessionId,
          requestId: pending.requestId,
          toolCallId:
              pending.payload['tool_call_id']?.toString() ?? pending.requestId,
          toolName: pending.toolName,
          status: SuspendedCheckpoint.notificationPendingStatus,
          toolArguments: const <String, dynamic>{},
          permissionPayload: <String, dynamic>{
            'request_id': pending.requestId,
            'session_id': pending.sessionId,
            'tool_name': pending.toolName,
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      return true;
    } on Object catch (error) {
      _logger.warning(
        'Elicitation notification identity was not stored: '
        '${error.runtimeType}',
      );
      return false;
    }
  }

  /// Deletes the identity of [pending] when it is an elicitation.
  ///
  /// A missing row is the normal case after a restart, where the switch
  /// already withdrew the notification and deleted it.
  Future<void> delete(PendingPermissionEntry pending) async {
    final store = _store;
    if (store == null || !pending.isElicitationRequest) return;
    try {
      await store.deleteByRequestId(pending.requestId);
    } on Object catch (error) {
      _logger.warning(
        'Elicitation notification identity was not deleted: '
        '${error.runtimeType}',
      );
    }
  }
}
