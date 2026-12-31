import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';

/// Owns `provider.instance.update`: metadata edits plus the credential gate for
/// an address change.
///
/// A stored credential is bound to the address it was stored for. When the
/// scheme, host or port changes, the same command must name what happens to
/// the credential (`api_key` for a replacement, or `credential_action=remove`);
/// otherwise the update is refused with `credential_required` and nothing is
/// written, so no Client can move a stored key to a new host silently.
class ProviderInstanceUpdateCommand {
  ProviderInstanceUpdateCommand({
    required this.instanceService,
    required this.credentialService,
    required this.bridge,
    required this.projectInstance,
    required this.invalidateRuntimeCache,
  });

  final ProviderInstanceService instanceService;
  final ProviderCredentialService credentialService;
  final SanadProtocolBridge bridge;
  final Map<String, dynamic> Function(
    ProviderInstance instance, {
    bool withCredential,
  })
  projectInstance;
  final void Function() invalidateRuntimeCache;

  Future<Map<String, dynamic>> buildEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final displayName = event.payload['display_name'] as String?;
    final defaultModel = event.payload['default_model'] as String?;
    final baseUrl = event.payload['base_url'] as String?;
    final protocol = event.payload['protocol'] as String?;
    final apiKey = (event.payload['api_key'] as String?)?.trim();
    final credentialAction = event.payload['credential_action'] as String?;

    var current = instanceService.findById(instanceId);
    if (current == null) {
      throw StateError('Instance not found: $instanceId');
    }

    if (baseUrl != null) {
      final originChanged = _originChanged(current.baseUrl, baseUrl);
      final hasStoredCredential =
          credentialService.summary(instanceId).configured;
      final replacesKey =
          credentialAction == CredentialAction.replace ||
          (apiKey != null && apiKey.isNotEmpty);
      final removesKey = credentialAction == CredentialAction.remove;
      if (originChanged && hasStoredCredential && !replacesKey && !removesKey) {
        return bridge.buildAgentEventEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.providerInstanceUpdated,
            payload: {
              'request_id': requestId,
              'error_code': 'credential_required',
              'error':
                  'The saved credential is not sent to a new address. Enter '
                  'the key again or remove it with the address change.',
            },
          ),
        );
      }
      if (replacesKey) {
        await credentialService.applyApiKeyEdit(
          instanceId,
          action: CredentialAction.replace,
          newApiKey: apiKey,
        );
      } else if (removesKey) {
        await credentialService.applyApiKeyEdit(
          instanceId,
          action: CredentialAction.remove,
        );
      }
    } else if (credentialAction == CredentialAction.replace ||
        (apiKey != null && apiKey.isNotEmpty)) {
      await credentialService.applyApiKeyEdit(
        instanceId,
        action: CredentialAction.replace,
        newApiKey: apiKey,
      );
    } else if (credentialAction == CredentialAction.remove) {
      await credentialService.applyApiKeyEdit(
        instanceId,
        action: CredentialAction.remove,
      );
    }

    if (displayName != null &&
        displayName.trim().isNotEmpty &&
        displayName != current.displayName) {
      current = instanceService.rename(instanceId, displayName);
    }

    if (baseUrl != null || defaultModel != null || protocol != null) {
      current = instanceService.updateMetadata(
        instanceId,
        baseUrl: baseUrl,
        defaultModel: defaultModel,
        protocol: protocol,
      );
      final cred = credentialService.summary(instanceId);
      instanceService.reconcileStatus(
        instanceId,
        credentialConfigured: cred.configured,
      );
      current = instanceService.findById(instanceId)!;
    }
    final requestsPerMinute = event.payload['requests_per_minute'] as int?;
    final allowAutoFailover = event.payload['allow_auto_failover'] as bool?;
    if (requestsPerMinute != null || allowAutoFailover != null) {
      current = instanceService.updateMetadata(
        instanceId,
        requestsPerMinute: requestsPerMinute,
        allowAutoFailover: allowAutoFailover,
      );
    }

    invalidateRuntimeCache();

    return bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceUpdated,
        payload: {
          'request_id': requestId,
          'instance': projectInstance(current, withCredential: false),
        },
      ),
    );
  }

  bool _originChanged(String? oldBaseUrl, String? newBaseUrl) {
    final newOrigin = _originOf(newBaseUrl);
    // An unparsable URL is rejected by updateMetadata before any write.
    if (newOrigin == null) return false;
    return newOrigin != _originOf(oldBaseUrl);
  }

  String? _originOf(String? baseUrl) {
    if (baseUrl == null) return null;
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) return null;
    try {
      final uri = ProviderEndpointResolver.parseHttpBaseUrl(trimmed);
      return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';
    } catch (_) {
      return null;
    }
  }
}
