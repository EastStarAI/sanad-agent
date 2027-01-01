/// Connects the interactive permission flow to the Agent notification owner.
///
/// One place decides which notification kind an ask carries and tells the
/// dispatcher when the ask is raised and when a resolution withdraws it.
library;

import '../models/delivery/models.dart';
import '../notifications/notification_ask.dart';
import '../notifications/notification_dispatcher.dart';
import '../notifications/notification_kind.dart';
import '../platforms/sanad_gateway/protocol/canonical_events.dart';
import 'elicitation_notification_identity.dart';
import 'pending_permission_entry.dart';
import 'suspended_checkpoint_store.dart';

class PermissionNotificationBridge {
  PermissionNotificationBridge(
    this._notifications, {
    SuspendedCheckpointStore? checkpointStore,
  }) : _elicitationIdentity = ElicitationNotificationIdentity(
         store: checkpointStore,
       );

  final NotificationDispatcher? _notifications;

  /// Durable identity of an ask whose request lives only in memory.
  final ElicitationNotificationIdentity _elicitationIdentity;

  /// Hands one live suspension to the notification owner.
  ///
  /// The identity is durable before the announcement, so a shown notification
  /// can always be withdrawn after a restart; a failed store keeps the ask
  /// usable in the app but sends no untracked notification. The ask is reduced
  /// to the excerpt a notification may carry; the full suspension payload
  /// never leaves this method.
  Future<void> askCreated({
    required PendingPermissionEntry pending,
    required String eventId,
    required OriginContext? origin,
  }) async {
    final notifications = _notifications;
    if (notifications == null) return;
    if (!await _elicitationIdentity.store(pending)) return;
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

  /// Ends the durable identity of an ask that is over.
  Future<void> askEnded(PendingPermissionEntry pending) =>
      _elicitationIdentity.delete(pending);

  /// Applies an additive notification policy report from a Client.
  ///
  /// Reports are routing facts only: no response is emitted and malformed
  /// reports are ignored. Returns whether the event belonged to this owner.
  bool handleReport(CanonicalEvent event) {
    final notifications = _notifications;
    final clientInstanceId = event.payload['client_instance_id']?.toString();
    switch (event.type) {
      case CanonicalEventTypes.notificationDeviceUsed:
        notifications?.rememberDevicePlatform(
          clientInstanceId,
          clientKind: event.payload['client_kind'],
          platformFamily: event.payload['platform_family'],
        );
        notifications?.onDeviceUsed(
          clientInstanceId,
          announceOnly: event.payload['announce_only'] == true,
        );
        return true;
      case CanonicalEventTypes.notificationItemSeen:
        final sessionId =
            event.sessionId ?? event.payload['session_id']?.toString();
        final requestId = event.payload['request_id']?.toString();
        if (sessionId == null ||
            sessionId.isEmpty ||
            requestId == null ||
            requestId.isEmpty) {
          return true;
        }
        notifications?.rememberDevicePlatform(
          clientInstanceId,
          clientKind: event.payload['client_kind'],
          platformFamily: event.payload['platform_family'],
        );
        notifications?.onItemSeen(
          sessionId: sessionId,
          requestId: requestId,
          seen: event.payload['seen'] == true,
          clientInstanceId: clientInstanceId,
        );
        return true;
      case CanonicalEventTypes.notificationVisibilityAnswer:
        final queryId = event.payload['query_id']?.toString();
        if (queryId == null || queryId.isEmpty) return true;
        notifications?.rememberDevicePlatform(
          clientInstanceId,
          clientKind: event.payload['client_kind'],
          platformFamily: event.payload['platform_family'],
        );
        notifications?.onVisibilityAnswer(
          queryId: queryId,
          clientInstanceId: clientInstanceId,
          seen: event.payload['seen'] == true,
        );
        return true;
      default:
        return false;
    }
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
