/// The notification policy constants owned by `docs/product/notification_policy.md` §9.
library;

abstract final class NotificationPolicyConstants {
  /// Presence proof on desktop and web before an interaction expires.
  static const Duration presenceProof = Duration(minutes: 1);

  /// The step to the other devices after the first one was notified.
  static const Duration escalationStep = Duration(seconds: 90);

  /// Longest wait for a generated conversation title.
  static const Duration titleWait = Duration(seconds: 3);

  /// Longest silent visibility query before the first alert. It runs alongside
  /// the title wait, never after it, so a connected Client that already sees
  /// the item can stop the alert without delaying a real one past this bound.
  static const Duration visibilityWait = Duration(seconds: 1);
}

/// Wire names for the additive Client reports that drive the policy.
abstract final class NotificationReport {
  static const String itemSeen = 'notification.item_seen';
  static const String deviceUsed = 'notification.device_used';
  static const String visibilityAnswer = 'notification.visibility_answer';

  static bool isReportCommand(String? command) =>
      command == itemSeen ||
      command == deviceUsed ||
      command == visibilityAnswer;
}
