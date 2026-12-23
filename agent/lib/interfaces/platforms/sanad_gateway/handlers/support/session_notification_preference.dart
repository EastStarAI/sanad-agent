import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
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
    notifications?.onNotificationsDisabled(sessionId);
  }
}
