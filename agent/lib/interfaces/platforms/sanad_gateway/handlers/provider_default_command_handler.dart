import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';

/// `provider.instance.set_default` and the atomic chat default write, kept out
/// of `ProviderCommandHandler` so that handler stays inside its size ratchet.
class ProviderDefaultCommandHandler {
  final ProviderInstanceService instances;
  final ProviderInstanceRepository repository;
  final ProviderAbilityService abilities;
  final SanadProtocolBridge bridge;
  final void Function() invalidateRuntimeCache;

  ProviderDefaultCommandHandler({
    required this.instances,
    required this.repository,
    required this.abilities,
    required this.bridge,
    required this.invalidateRuntimeCache,
  });

  Future<Map<String, dynamic>> buildSetDefaultEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final rawDefaultModel = event.payload['default_model'];
    if (rawDefaultModel != null &&
        (rawDefaultModel is! String || rawDefaultModel.trim().isEmpty)) {
      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceDefaultChanged,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'is_default': false,
            'error': 'default_model must be a model id.',
            'error_code': 'invalid_model',
          },
        ),
      );
    }
    final defaultModel = (rawDefaultModel as String?)?.trim();

    if (!abilities.chatEnabled(instanceId)) {
      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceDefaultChanged,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'is_default': false,
            'error': 'Chat is turned off for this instance.',
            'error_code': 'chat_disabled',
          },
        ),
      );
    }
    instances.setDefault(instanceId, defaultModel: defaultModel);

    invalidateRuntimeCache();

    return bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceDefaultChanged,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          'is_default': true,
          if (defaultModel != null)
            'default_model':
                repository.findById(instanceId)?.defaultModel ?? defaultModel,
        },
      ),
    );
  }
}
