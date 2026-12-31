import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';
import 'provider_command_handler.dart' show ProviderCommandHandler;

/// Plan 746a: the provider ability wire command and its per-ability state
/// projection, kept out of [ProviderCommandHandler] so the handler stays
/// inside its size ratchet.
class ProviderAbilityCommandHandler {
  final ProviderAbilityService abilities;
  final ProviderInstanceService instances;
  final SanadProtocolBridge bridge;
  final Map<String, dynamic> Function(ProviderInstance instance)
  projectInstanceWithoutCredential;
  final void Function() invalidateRuntimeCache;

  ProviderAbilityCommandHandler({
    required this.abilities,
    required this.instances,
    required this.bridge,
    required this.projectInstanceWithoutCredential,
    required this.invalidateRuntimeCache,
  });

  /// The additive ability state every instance projection carries.
  List<Map<String, dynamic>> statesOf(ProviderInstance instance) =>
      abilities.statesFor(instance).map((state) => state.toMap()).toList();

  /// Whether an already-built `provider.ability.result` envelope is a refusal.
  ///
  /// A refusal changes nothing, so the caller never follows it with the
  /// instances-changed broadcast.
  static bool wasRefused(Map<String, dynamic> envelope) {
    final payload = envelope['payload'];
    return payload is Map && payload['error_code'] != null;
  }

  /// `provider.ability.set`: the one ability write. A command without an
  /// ability is served as chat; `enabled` is required and must be a boolean;
  /// an unknown ability or invalid payload is a typed refusal with no partial
  /// write.
  Future<Map<String, dynamic>> buildSetEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final instance = instances.findById(instanceId);
    if (instance == null) {
      return _refusal(
        requestId,
        instanceId,
        'instance_not_found',
        'Provider instance not found: $instanceId',
      );
    }
    final enabled = event.payload['enabled'];
    if (enabled is! bool) {
      return _refusal(
        requestId,
        instanceId,
        'invalid_enabled',
        'The "enabled" field is required and must be true or false.',
      );
    }
    try {
      final result = abilities.setAbilityEnabled(
        instance: instance,
        ability: resolveRequestedAbility(event.payload['ability']),
        enabled: enabled,
        replacementInstanceId:
            event.payload['replacement_instance_id'] as String?,
      );
      invalidateRuntimeCache();
      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerAbilityResult,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'ability': result.ability.wireName,
            'enabled': result.enabled,
            'chat_unassigned': result.chatUnassigned,
            'instance': projectInstanceWithoutCredential(
              instances.findById(instanceId)!,
            ),
          },
        ),
      );
    } on ProviderAbilityException catch (error) {
      return _refusal(requestId, instanceId, error.code, error.message);
    }
  }

  Map<String, dynamic> _refusal(
    String? requestId,
    String instanceId,
    String code,
    String message,
  ) => bridge.buildAgentEventEnvelope(
    CanonicalEvent(
      type: CanonicalEventTypes.providerAbilityResult,
      payload: {
        'request_id': requestId,
        'provider_instance_id': instanceId,
        'error_code': code,
        'error': message,
      },
    ),
  );
}
