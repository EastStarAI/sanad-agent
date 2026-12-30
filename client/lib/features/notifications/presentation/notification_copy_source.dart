import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Maps the notification taxonomy to localized copy.
///
/// The Agent renders the copy that ships in a payload and it always wins. This
/// exists for the two cases where the Client must speak for itself: a payload
/// whose copy was emptied, and the labels the macOS notification category fixes
/// when it is registered at startup.
class NotificationCopySource {
  const NotificationCopySource(this._localizations);

  final AppLocalizations _localizations;

  /// Neutral stand-in for the ask sentence when a payload arrives without copy.
  String get _askFallback => _localizations.notificationsAskFallback;

  /// Buttons offered with an approval ask, in the order the OS shows them.
  Map<NotificationActionIntent, String> get approvalActionLabels =>
      <NotificationActionIntent, String>{
        NotificationActionIntent.allowOnce: _localizations.notificationActionAllowOnce,
        NotificationActionIntent.allowSession: _localizations.notificationActionAllowSession,
        NotificationActionIntent.deny: _localizations.notificationActionDeny,
        NotificationActionIntent.open: _localizations.notificationActionOpen,
      };

  NotificationCopy copyFor(NotificationKind kind) => NotificationCopy(
        title: _title(kind),
        body: _body(kind),
        actionLabels: approvalActionLabels,
      );

  /// Copy for the user-pressed test notification.
  ///
  /// It says what it is, so a probe can never be mistaken for an Agent decision,
  /// and it offers no buttons because there is nothing to answer.
  NotificationCopy get testNotificationCopy => NotificationCopy(
        title: _localizations.notificationsTestNotificationTitle,
        body: _localizations.notificationsTestNotificationBody,
        actionLabels: const <NotificationActionIntent, String>{},
      );

  String _title(NotificationKind kind) => switch (kind) {
        NotificationKind.permissionRequest =>
          _localizations.notificationPermissionRequestTitle,
        NotificationKind.userQuestion =>
          _localizations.notificationUserQuestionTitle,
        NotificationKind.completed => _localizations.notificationCompletedTitle,
        NotificationKind.failed => _localizations.notificationFailedTitle,
        NotificationKind.scheduledResult =>
          _localizations.notificationScheduledResultTitle,
        NotificationKind.backgroundTaskDone =>
          _localizations.notificationBackgroundTaskDoneTitle,
      };

  String _body(NotificationKind kind) => switch (kind) {
        NotificationKind.permissionRequest => _localizations
            .notificationPermissionRequestBody(_askFallback),
        NotificationKind.userQuestion =>
          _localizations.notificationUserQuestionBody(_askFallback),
        NotificationKind.completed => _localizations.notificationCompletedBody,
        NotificationKind.failed => _localizations.notificationFailedBody,
        NotificationKind.scheduledResult =>
          _localizations.notificationScheduledResultBody,
        NotificationKind.backgroundTaskDone =>
          _localizations.notificationBackgroundTaskDoneBody,
      };

  /// The localized label for one kind, used by the per-kind Settings switches
  /// and as the Android channel name for that kind.
  String labelFor(NotificationKind kind) => switch (kind) {
        NotificationKind.permissionRequest =>
          _localizations.notificationsKindPermissionRequest,
        NotificationKind.userQuestion =>
          _localizations.notificationsKindUserQuestion,
        NotificationKind.completed => _localizations.notificationsKindCompleted,
        NotificationKind.failed => _localizations.notificationsKindFailed,
        NotificationKind.scheduledResult =>
          _localizations.notificationsKindScheduledResult,
        NotificationKind.backgroundTaskDone =>
          _localizations.notificationsKindBackgroundTaskDone,
      };

  /// Channel names for every kind, keyed by kind.
  ///
  /// Android fixes a channel name when the channel is created and shows it in
  /// the system settings, so the name is taken from the same localized copy the
  /// rest of the surface uses.
  Map<NotificationKind, String> get kindLabels => <NotificationKind, String>{
        for (final kind in NotificationKind.values) kind: labelFor(kind),
      };
}
