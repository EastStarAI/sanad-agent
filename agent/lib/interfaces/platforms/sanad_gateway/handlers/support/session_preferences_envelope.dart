import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_errors.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_mutation_coordinator.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../../sanad_protocol_bridge.dart';
import 'session_notification_preference.dart';

/// Builds a `session_updated` envelope restating durable session authority.
typedef SessionUpdatedEnvelopeBuilder = Map<String, dynamic>? Function(
  String sessionId, {
  required String? requestId,
  Map<String, dynamic> partial,
});

/// Applies `update_session_preferences` (notifications switch, route-scoped
/// thinking selection, and provider/model updates) and returns the response
/// envelope.
///
/// A changed route with a coordinator event emits
/// `session_preferences_updated` to the client family; every other applied
/// update delegates to [buildSessionUpdatedEnvelope] so the stored authority is
/// restated from storage.
Map<String, dynamic>? buildSessionPreferencesEnvelope({
  required CanonicalEvent event,
  required SessionManager sessionManager,
  required SanadProtocolBridge bridge,
  required SessionUpdatedEnvelopeBuilder buildSessionUpdatedEnvelope,
  SessionRouteMutationCoordinator? routeCoordinator,
  ThinkingSelectionResolver? thinkingSelectionResolver,
  ThinkingRouteSessionSync? thinkingRouteSessionSync,
  NotificationDispatcher? notifications,
}) {
  final sessionId = event.sessionId;
  final model = event.payload['model'] as String?;
  final requestedProvider =
      (event.payload['provider_instance_id'] ?? event.payload['provider_id'])
          as String?;
  final thinkingMode = event.payload['thinking_mode'] as String?;
  final hasThinkingModeKey = event.payload.containsKey('thinking_mode');
  final notificationsEnabled = event.payload['notifications_enabled'];
  final requestId = event.payload['request_id'] as String?;

  if (sessionId == null) {
    return null;
  }
  if (model == null &&
      !hasThinkingModeKey &&
      requestedProvider == null &&
      notificationsEnabled is! bool) {
    return null;
  }

  final session = sessionManager.getSession(sessionId);
  if (session == null) {
    return null;
  }

  if (notificationsEnabled is bool) {
    applySessionNotificationPreference(
      sessionManager: sessionManager,
      notifications: notifications,
      sessionId: sessionId,
      enabled: notificationsEnabled,
    );
  }

  String? effectiveThinkingMode;
  if (hasThinkingModeKey) {
    final normalizedThinking = thinkingMode?.trim();
    final clearThinking =
        normalizedThinking == null || normalizedThinking.isEmpty;
    effectiveThinkingMode = clearThinking ? null : normalizedThinking;
    // The choice applies to the route this request leaves the session on.
    final routeProvider = (requestedProvider ?? session.providerId)?.trim();
    final routeModel = (model ?? session.model).trim();
    final hasRoute =
        routeProvider != null &&
        routeProvider.isNotEmpty &&
        routeModel.isNotEmpty;
    if (thinkingRouteSessionSync != null &&
        hasRoute &&
        (clearThinking ||
            _routeOffersThinkingSelection(
              resolver: thinkingSelectionResolver,
              providerInstanceId: routeProvider,
              modelId: routeModel,
              selectionId: effectiveThinkingMode!,
            ))) {
      // Explicit client sets and clears are route-scoped: record them in the
      // route preference store so neither the next turn nor a later route
      // round trip restores an older stored choice for this route.
      effectiveThinkingMode = thinkingRouteSessionSync
          .revalidateAndApplySession(
            sessionId: sessionId,
            providerInstanceId: routeProvider,
            modelId: routeModel,
            selectionId: effectiveThinkingMode,
            restorePreserved: false,
          )
          .selectionId;
    } else {
      // No route-scoped sync, or an option the route does not offer: keep the
      // row-only write so turn admission validates and corrects it as before.
      sessionManager.updateSessionModeling(
        sessionId,
        thinkingMode: effectiveThinkingMode,
        clearThinkingMode: clearThinking,
      );
    }
  }

  final provider = requestedProvider ?? session.providerId;
  if (model != null &&
      routeCoordinator != null &&
      provider != null &&
      provider.isNotEmpty) {
    final route = routeCoordinator.mutate(
      sessionId: sessionId,
      providerInstanceId: provider,
      model: model,
      source: SessionRouteSource.user,
      reason: 'preferences_updated',
      requestId: requestId,
    );
    if (route.changed && route.eventId != null) {
      final payload = <String, dynamic>{
        ...route.toPayload(),
        if (hasThinkingModeKey) 'thinking_mode': effectiveThinkingMode,
      };
      if (notificationsEnabled is bool) {
        // This event is the command's only answer, so it restates the same
        // conversation projection session_updated owns; otherwise a switch
        // changed in the same update would be lost (Clients project
        // `metadata.notifications_enabled` from it). Route fields stay as
        // written, and a route-only update keeps its exact payload.
        final updated = buildSessionUpdatedEnvelope(
          sessionId,
          requestId: requestId,
          partial: const <String, dynamic>{},
        );
        final projection = updated?['payload'];
        if (projection is Map) {
          payload.addAll({
            for (final entry in projection.entries)
              if (!payload.containsKey(entry.key)) entry.key: entry.value,
          });
        }
      }
      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.sessionPreferencesUpdated,
          sessionId: sessionId,
          payload: payload,
          eventId: route.eventId!,
          delivery: const DeliveryPolicy.platformFamily(
            PlatformFamily.sanadClient,
          ),
        ),
      );
    }
  } else {
    if (model != null) {
      sessionManager.updateSessionModel(sessionId, model);
    }
    if (requestedProvider != null) {
      sessionManager.updateSessionProviderId(sessionId, requestedProvider);
    }
  }

  return buildSessionUpdatedEnvelope(
    sessionId,
    requestId: requestId,
    partial: {
      'model': ?model,
      'provider_id': ?requestedProvider,
      'provider_instance_id': ?requestedProvider,
      if (hasThinkingModeKey) 'thinking_mode': effectiveThinkingMode,
    },
  );
}

bool _routeOffersThinkingSelection({
  required ThinkingSelectionResolver? resolver,
  required String providerInstanceId,
  required String modelId,
  required String selectionId,
}) {
  if (resolver == null) return false;
  try {
    resolver.resolve(
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      selectionId: selectionId,
    );
    return true;
  } on ThinkingSelectionException {
    return false;
  }
}
