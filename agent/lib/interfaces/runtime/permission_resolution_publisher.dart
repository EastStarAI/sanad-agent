import 'dart:async';

import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import 'permission_notification_bridge.dart';
import 'runtime_event_channel.dart';

/// Publishes permission resolution events for the bridge and owns the delivery
/// policy derived from the answer's origin plus the correlated notification
/// withdrawal. Resolution withdrawal must run even when event delivery fails.
class PermissionResolutionPublisher {
  const PermissionResolutionPublisher({
    required RuntimeEventChannel events,
    required PermissionNotificationBridge notifications,
    required Map<String, OriginContext> sessionOrigins,
  }) : _events = events,
       _notifications = notifications,
       _sessionOrigins = sessionOrigins;

  final RuntimeEventChannel _events;
  final PermissionNotificationBridge _notifications;
  final Map<String, OriginContext> _sessionOrigins;

  DeliveryPolicy deliveryForOrigin(
    OriginContext? origin, {
    required String requestId,
  }) {
    if (origin == null || origin.platformFamily == PlatformFamily.sanadClient) {
      return const DeliveryPolicy.platformFamily(PlatformFamily.sanadClient);
    }
    return DeliveryPolicy.origin(requestId: requestId, routeId: origin.routeId);
  }

  void emitAlreadyResolved(String sessionId, String requestId) {
    final origin = _sessionOrigins[sessionId];
    unawaited(
      emit(
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'already_resolved',
        delivery: deliveryForOrigin(origin, requestId: requestId),
        origin: origin,
      ),
    );
  }

  Future<void> emit({
    required String sessionId,
    required String requestId,
    required String outcome,
    required DeliveryPolicy delivery,
    required OriginContext? origin,
    String? toolName,
  }) async {
    try {
      await _events.emit(
        sessionId: sessionId,
        eventType: CanonicalEventTypes.toolPermissionResolved,
        payload: {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': outcome,
        },
        delivery: delivery,
        origin: origin,
      );
    } finally {
      // Resolution is the only event that ends an ask for good, so the
      // notification is withdrawn here and nowhere else. A late or concurrent
      // response resolves to `already_resolved`; the dispatcher has already
      // retired the ask, so it withdraws nothing twice. Withdrawal must not
      // depend on the resolution event reaching its transport: a failed emit
      // must never leave the escalation timer armed after an answer.
      _notifications.askResolved(
        sessionId: sessionId,
        requestId: requestId,
        outcome: outcome,
        toolName: toolName,
      );
    }
  }
}
