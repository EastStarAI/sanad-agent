/// The Client side constants owned by `docs/product/notification_policy.md` §9.
abstract final class NotificationPolicyConstants {
  /// How long a desktop or web interaction proves the user is still present.
  static const Duration presenceProof = Duration(minutes: 1);
}

/// Additive Client report command names understood by a policy-capable Agent.
abstract final class NotificationReportCommandsWire {
  static const String itemSeen = 'notification.item_seen';
  static const String deviceUsed = 'notification.device_used';
  static const String visibilityAnswer = 'notification.visibility_answer';
}

/// Additive Agent -> Client policy signals.
abstract final class NotificationPolicyWire {
  static const String lastUsed = 'notification.last_used';
}
