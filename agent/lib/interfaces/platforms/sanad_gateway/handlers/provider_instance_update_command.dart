import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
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
    this.abilities,
    this.serperOwner,
  });

  final ProviderInstanceService instanceService;
  final ProviderCredentialService credentialService;

  /// Plan 746c: optional declared-ability payload applied with the metadata
  /// edit. Null keeps the older update behaviour for direct callers.
  final ProviderAbilityService? abilities;
  final SerperCredentialOwner? serperOwner;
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

    // Plan 746c: validate the optional declared abilities before any write,
    // so a refused payload leaves metadata, credential, and abilities intact.
    final List<MapEntry<ProviderAbility, bool>> abilityStates;
    final abilityService = abilities;
    if (abilityService != null) {
      try {
        abilityStates = abilityService.validateDeclaredAbilityStates(
          templateId: current.templateId,
          raw: event.payload['abilities'],
        );
      } on ProviderAbilityException catch (e) {
        return bridge.buildAgentEventEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.providerInstanceUpdated,
            payload: {
              'request_id': requestId,
              'error_code': e.code,
              'error': e.message,
            },
          ),
        );
      }
    } else {
      abilityStates = const [];
    }

    // Validate the whole command before anything is written: credential
    // action shape, base URL parse, rename uniqueness, and metadata rules.
    // A failure here leaves address, key, and revisions exactly as they were.
    if (credentialAction != null &&
        credentialAction != CredentialAction.keep &&
        credentialAction != CredentialAction.replace &&
        credentialAction != CredentialAction.remove) {
      throw ArgumentError('Unknown credential action: $credentialAction');
    }
    final replacesKey =
        credentialAction == CredentialAction.replace ||
        (apiKey != null && apiKey.isNotEmpty);
    if (credentialAction == CredentialAction.replace &&
        (apiKey == null || apiKey.isEmpty)) {
      throw ArgumentError('replace requires a non-empty API key.');
    }
    final removesKey = credentialAction == CredentialAction.remove;
    // A supplied address is about to be persisted below (alone or with its
    // replacement key), so embedded credentials are refused at this write
    // boundary before anything is snapshotted or written. This mirrors the
    // create/metadata guards in ProviderInstanceService._normalizeBaseUrl.
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      ProviderEndpointResolver.assertWritableBaseUrl(baseUrl);
    }
    final newBaseUri = baseUrl == null
        ? null
        : ProviderEndpointResolver.parseHttpBaseUrl(baseUrl);
    final trimmedName = displayName?.trim();
    final renames =
        trimmedName != null &&
        trimmedName.isNotEmpty &&
        trimmedName != current.displayName;
    if (renames &&
        instanceService.isDisplayNameTaken(
          trimmedName,
          excludeId: instanceId,
        )) {
      throw ArgumentError('Display name "$trimmedName" is already in use.');
    }
    instanceService.validateMetadataEdit(
      instanceId,
      baseUrl: baseUrl,
      defaultModel: defaultModel,
      protocol: protocol,
    );

    if (newBaseUri != null) {
      final originChanged =
          _originOfUri(newBaseUri) != _originOf(current.baseUrl);
      final hasStoredCredential =
          credentialService.summary(instanceId).configured;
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
    }

    // Write address and credential as one step: snapshot first, and any
    // storage failure below restores the exact pre-command instance row and
    // secret before the error propagates.
    final instanceSnapshot = current;
    final secretSnapshot = credentialService.secretSnapshot(instanceId);
    final requestsPerMinute = event.payload['requests_per_minute'] as int?;
    final allowAutoFailover = event.payload['allow_auto_failover'] as bool?;
    try {
      final owner = serperOwner;
      final isSerper = current.templateId == serperSearchTemplateId;
      if (replacesKey) {
        if (owner != null && isSerper) {
          await owner.updateConnectionCredential(
            instanceId,
            action: CredentialAction.replace,
            newApiKey: apiKey,
          );
        } else {
          await credentialService.applyApiKeyEdit(
            instanceId,
            action: CredentialAction.replace,
            newApiKey: apiKey,
          );
        }
      } else if (removesKey) {
        if (owner != null && isSerper) {
          await owner.updateConnectionCredential(
            instanceId,
            action: CredentialAction.remove,
          );
        } else {
          await credentialService.applyApiKeyEdit(
            instanceId,
            action: CredentialAction.remove,
          );
        }
      }

      if (renames) {
        current = instanceService.rename(instanceId, trimmedName);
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
      if (requestsPerMinute != null || allowAutoFailover != null) {
        current = instanceService.updateMetadata(
          instanceId,
          requestsPerMinute: requestsPerMinute,
          allowAutoFailover: allowAutoFailover,
        );
      }
      if (abilityService != null && abilityStates.isNotEmpty) {
        abilityService.applyDeclaredAbilityStates(
          instance: instanceService.findById(instanceId)!,
          states: abilityStates,
        );
        current = instanceService.findById(instanceId)!;
      }
    } catch (_) {
      try {
        await credentialService.restoreSecret(instanceId, secretSnapshot);
      } catch (_) {}
      try {
        instanceService.restoreInstance(instanceSnapshot);
      } catch (_) {}
      rethrow;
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

  String _originOfUri(Uri uri) =>
      '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';

  String? _originOf(String? baseUrl) {
    if (baseUrl == null) return null;
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) return null;
    try {
      return _originOfUri(ProviderEndpointResolver.parseHttpBaseUrl(trimmed));
    } catch (_) {
      return null;
    }
  }
}
