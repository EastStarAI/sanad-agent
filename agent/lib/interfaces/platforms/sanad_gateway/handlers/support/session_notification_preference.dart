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
    notifications?.onNotificationsDisabled(
      sessionId,
      unresolvedAsks: unresolvedAsks(sessionManager, sessionId),
    );
  }
}

/// The asks of [sessionId] that durable storage still records as awaiting an
/// answer.
///
/// A restart empties the dispatcher's in-memory map, but an unresolved ask
/// keeps its suspended checkpoint, so the notification identity is derived
/// from `(session_id, request_id)` and the kind from the stored tool name and
/// payload. No notification table is added: the checkpoint already is the
/// durable record of a pending ask.
Iterable<NotificationAsk> unresolvedAsks(
  SessionManager sessionManager,
  String sessionId,
) sync* {
  for (final checkpoint in sessionManager.listSuspendedCheckpoints(
    status: 'awaiting_permission',
  )) {
    if (checkpoint.sessionId != sessionId) continue;
    yield NotificationAsk(
      sessionId: sessionId,
      requestId: checkpoint.requestId,
      eventId: NotificationAsk.eventIdFor(sessionId, checkpoint.requestId),
      kind: _askKind(checkpoint.toolName, checkpoint.permissionPayload),
      excerpt: '',
    );
  }
}

/// The kind the live suspension was notified as.
///
/// Mirrors the platform bridge: a question tool, a secret form, or a payload
/// carrying questions is a user-input ask; every other blocking tool is a
/// permission request.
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
