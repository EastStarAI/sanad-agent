/// Connects the interactive permission flow to the Agent notification owner.
///
/// One place decides which notification kind an ask carries and tells the
/// dispatcher when the ask is raised and when a resolution withdraws it.
library;

import '../models/delivery/models.dart';
import '../notifications/notification_ask.dart';
import '../notifications/notification_dispatcher.dart';
import '../notifications/notification_kind.dart';
import 'pending_permission_entry.dart';

class PermissionNotificationBridge {
  const PermissionNotificationBridge(this._notifications);

  final NotificationDispatcher? _notifications;

  /// Hands one live suspension to the notification owner.
  ///
  /// The ask is reduced to the excerpt a notification may carry; the full
  /// suspension payload never leaves this method.
  void askCreated({
    required PendingPermissionEntry pending,
    required String eventId,
    required OriginContext? origin,
  }) {
    final notifications = _notifications;
    if (notifications == null) return;
    final isUserInput = pending.isUserQuestion || pending.isSecretRequest;
    notifications.onAskCreated(
      ask: NotificationAsk.fromSuspension(
        sessionId: pending.sessionId,
        requestId: pending.requestId,
        eventId: eventId,
        kind: isUserInput
            ? NotificationKind.userQuestion
            : NotificationKind.permissionRequest,
        payload: pending.payload,
      ),
      origin: origin,
    );
  }

  /// Withdraws the ask of a resolution with the kind the request notified as.
  ///
  /// A restored request has no live ask here, so the withdrawal names the kind
  /// from its tool name; the live dispatcher entry already carries its kind.
  void askResolved({
    required String sessionId,
    required String requestId,
    required String outcome,
    String? toolName,
  }) {
    _notifications?.onAskResolved(
      sessionId: sessionId,
      requestId: requestId,
      reason: outcome == 'already_resolved'
          ? NotificationWithdrawReason.alreadyResolved
          : NotificationWithdrawReason.resolved,
      kind: PendingPermissionEntry.notificationKindForToolName(toolName ?? ''),
    );
  }
}
