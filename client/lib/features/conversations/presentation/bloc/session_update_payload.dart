import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';

import 'session_state.dart';

/// Applies one Agent-owned `session_updated` payload to [existing]: the
/// fields the Agent owns (title, model, provider, route, thinking) move to
/// the payload's values, everything else stays, and the notification switch
/// bookkeeping follows the payload's metadata. Extracted from
/// `SessionCubit` so the payload projection has one owner.
Session applySessionUpdatePayload(
  Session existing,
  Map<String, dynamic> payload,
  Map<String, SessionNotificationSwitchState> notificationSwitches,
) {
  final metadata = payload['metadata'];
  if (metadata is Map && metadata.containsKey('notifications_enabled')) {
    notificationSwitches[existing.id]
      ?..confirmed = metadata['notifications_enabled']
      ..hasConfirmed = true;
  }
  final title = payload['title'] as String?;
  final model = payload['model'] as String?;
  final modelProvider =
      payload['model_provider'] as String? ??
      payload['provider_id'] as String? ??
      payload['provider_instance_id'] as String?;
  final routeRevision = payload['route_revision'];
  final correctionRaw = payload['thinking_correction'];
  final hasCorrection = correctionRaw is Map;
  final hasThinkingModeKey = payload.containsKey('thinking_mode');
  final thinkingMode = hasThinkingModeKey ? payload['thinking_mode'] as String? : existing.thinkingMode;
  final thinkingControlRaw = payload['thinking_control'];

  return existing
      .copyWith(
        title: title ?? existing.title,
        model: model ?? existing.model,
        modelProvider: modelProvider ?? existing.modelProvider,
        routeRevision: routeRevision is num ? routeRevision.toInt() : existing.routeRevision,
        thinkingMode: hasCorrection && !hasThinkingModeKey
            ? null
            : (hasThinkingModeKey ? thinkingMode : existing.thinkingMode),
        clearThinkingMode: hasCorrection && !hasThinkingModeKey,
        thinkingControl: thinkingControlRaw is Map
            ? ThinkingControlDescriptorDto.fromJson(
                Map<String, dynamic>.from(thinkingControlRaw),
              )
            : (hasCorrection ? null : existing.thinkingControl),
        clearThinkingControl: hasCorrection && thinkingControlRaw == null,
        updatedAt: DateTime.now(),
      )
      .withOwnedSessionUpdate(payload);
}
