import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';

/// Persists the conversation's notification switch and withdraws its shown
/// asks when it turns off.
///
/// Turning it back on never resends an ask, so there is nothing to restore.
void applySessionNotificationPreference({
  required SessionManager sessionManager,
  required NotificationDispatcher? notifications,
  required String sessionId,
  required bool enabled,
}) {
  final metadata = Map<String, dynamic>.from(
    sessionManager.getSessionMetadata(sessionId) ?? const <String, dynamic>{},
  );
  metadata[notificationsEnabledMetadataKey] = enabled;
  sessionManager.saveSessionMetadata(sessionId, metadata);
  if (!enabled) {
    final stored = _notifiableCheckpoints(sessionManager, sessionId);
    notifications?.onNotificationsDisabled(
      sessionId,
      unresolvedAsks: stored.map(_askFor),
    );    // Only retire the notification identity; a live waiter or answerable
    // checkpoint must stay open.
    for (final checkpoint in stored) {
      if (checkpoint.status == SuspendedCheckpoint.notificationPendingStatus) {
        sessionManager.deleteSuspendedCheckpointByRequestId(
          checkpoint.requestId,
        );
      }
    }
  }
}

/// The asks of [sessionId] that durable storage still records as notifiable.
///
/// `awaiting_permission` is an answerable ask. `notification_pending` is the
/// withdrawal identity of an MCP elicitation that is only answerable in memory.
Iterable<NotificationAsk> notifiableSessionAsks(
  SessionManager sessionManager,
  String sessionId,
) => _notifiableCheckpoints(sessionManager, sessionId).map(_askFor);

/// The suspended checkpoints that may still have a notification shown.
List<SuspendedCheckpoint> _notifiableCheckpoints(
  SessionManager sessionManager,
  String sessionId,
) => [
  for (final checkpoint in sessionManager.listSuspendedCheckpoints())
    if (checkpoint.sessionId == sessionId &&
        (checkpoint.status == 'awaiting_permission' ||
            checkpoint.status ==
                SuspendedCheckpoint.notificationPendingStatus))
      checkpoint,
];

NotificationAsk _askFor(SuspendedCheckpoint checkpoint) => NotificationAsk(
  sessionId: checkpoint.sessionId,
  requestId: checkpoint.requestId,
  eventId: NotificationAsk.eventIdFor(
    checkpoint.sessionId,
    checkpoint.requestId,
  ),
  kind: _askKind(checkpoint.toolName, checkpoint.permissionPayload),
  excerpt: '',
);

/// The kind the live suspension was notified as.
///
/// Mirrors the platform bridge: a question tool, a secret form, or a payload
/// carrying questions is a user-input ask; every other blocking tool
/// (including an MCP elicitation) is a permission request.
NotificationKind _askKind(String toolName, Map<String, dynamic> payload) {
  final isUserInput =
      toolName == 'system_ask_user' ||
      toolName == 'system_request_secret' ||
      (payload['questions'] is List &&
          (payload['questions'] as List).isNotEmpty);
  return isUserInput
      ? NotificationKind.userQuestion
      : NotificationKind.permissionRequest;
}
