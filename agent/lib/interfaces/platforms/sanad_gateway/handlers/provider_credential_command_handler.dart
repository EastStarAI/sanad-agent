import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_verifier.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';
import 'provider_command_handler.dart' show ProviderCommandHandler;

/// The provider test and credential-edit wire commands, kept out of
/// [ProviderCommandHandler] so the handler stays inside its size ratchet.
///
/// Both envelopes are deliberately account-free: a test result and a
/// mutation reply never carry an account label, name, or key hint. Those
/// fields live only on the provider list projection.
class ProviderCredentialCommandHandler {
  final ProviderCredentialService credentials;
  final ProviderInstanceService instances;
  final ProviderInstanceRepository repository;
  final ProviderInstanceVerifier verifier;
  final SanadProtocolBridge bridge;
  final Map<String, dynamic> Function(
    ProviderInstance instance, {
    bool includeAccountDetails,
  })
  projectInstance;
  final void Function() invalidateRuntimeCache;

  ProviderCredentialCommandHandler({
    required this.credentials,
    required this.instances,
    required this.repository,
    required this.verifier,
    required this.bridge,
    required this.projectInstance,
    required this.invalidateRuntimeCache,
  });

  /// `provider.instance.test`: connection verification without making the
  /// instance default.
  Future<Map<String, dynamic>> buildTestEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    // Setup gates pass `probe: false`: discovery alone decides, no probe runs.
    final probe = (event.payload['probe'] as bool?) ?? true;
    final verification = await verifier.verify(instanceId, probe: probe);
    final instance = probe ? repository.findById(instanceId) : null;
    return bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceTestResult,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          ...verification.toMap(),
          if (instance != null)
            'instance': projectInstance(
              instance,
              includeAccountDetails: false,
            ),
        },
      ),
    );
  }

  /// `provider.credential.update`: keep/replace/remove an instance key.
  Future<Map<String, dynamic>> buildCredentialUpdateEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final action = event.payload['action'] as String? ?? '';
    final apiKey = event.payload['api_key'] as String?;

    try {
      final summary = await credentials.applyApiKeyEdit(
        instanceId,
        action: action,
        newApiKey: apiKey,
      );

      instances.reconcileStatus(
        instanceId,
        credentialConfigured: summary.configured,
      );

      invalidateRuntimeCache();

      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerCredentialUpdated,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'credential': summary.toMap(includeAccountDetails: false),
          },
        ),
      );
    } catch (e) {
      return bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerCredentialUpdated,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'error': e.toString(),
          },
        ),
      );
    }
  }
}
