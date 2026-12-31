import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/evolution/db/sqlite_transaction.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';

/// Plan 746c: provider instance create and update commands, including the
/// optional declared-ability payload. Validation runs before any write and the
/// instance plus its abilities commit in one transaction, so a refused command
/// leaves no partial instance, default, or secret behind.
class ProviderInstanceMutationCommandHandler {
  ProviderInstanceMutationCommandHandler({
    required ProviderInstanceService instances,
    required ProviderInstanceRepository repository,
    required ProviderCredentialService credentials,
    required ProviderAbilityService abilities,
    required SanadProtocolBridge bridge,
    required Map<String, dynamic> Function(ProviderInstance instance)
    projectInstanceWithoutCredential,
    required void Function() invalidateRuntimeCache,
  }) : _instances = instances,
       _repository = repository,
       _credentials = credentials,
       _abilities = abilities,
       _bridge = bridge,
       _projectInstanceWithoutCredential = projectInstanceWithoutCredential,
       _invalidateRuntimeCache = invalidateRuntimeCache;

  final ProviderInstanceService _instances;
  final ProviderInstanceRepository _repository;
  final ProviderCredentialService _credentials;
  final ProviderAbilityService _abilities;
  final SanadProtocolBridge _bridge;
  final Map<String, dynamic> Function(ProviderInstance instance)
  _projectInstanceWithoutCredential;
  final void Function() _invalidateRuntimeCache;

  Future<Map<String, dynamic>> buildCreateEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final templateId = event.payload['template_id'] as String? ?? '';
    final displayName = event.payload['display_name'] as String? ?? '';
    final authMethod = event.payload['auth_method'] as String? ?? '';
    final isDefault = event.payload['is_default'] as bool? ?? false;
    final defaultModel = event.payload['default_model'] as String?;
    final baseUrl = event.payload['base_url'] as String?;
    final protocol = event.payload['protocol'] as String?;
    final requestsPerMinute = event.payload['requests_per_minute'] as int?;
    final allowAutoFailover = event.payload['allow_auto_failover'] as bool?;

    try {
      final abilityStates = _abilities.validateDeclaredAbilityStates(
        templateId: templateId,
        raw: event.payload['abilities'],
      );
      final created = SqliteTransaction.joinOrRun(_repository.db, () {
        final instance = _instances.create(
          templateId: templateId,
          displayName: displayName,
          authMethod: authMethod,
          protocol: protocol,
          baseUrl: baseUrl,
          defaultModel: defaultModel,
          requestsPerMinute: requestsPerMinute,
          allowAutoFailover: allowAutoFailover ?? true,
          makeDefault: isDefault,
        );
        if (abilityStates.isNotEmpty) {
          _abilities.applyDeclaredAbilityStates(
            instance: instance,
            states: abilityStates,
          );
        }
        return _instances.findById(instance.id)!;
      });

      _invalidateRuntimeCache();

      return _envelope(CanonicalEventTypes.providerInstanceCreated, {
        'request_id': requestId,
        'instance': _projectInstanceWithoutCredential(created),
      });
    } on ProviderAbilityException catch (e) {
      return _envelope(CanonicalEventTypes.providerInstanceCreated, {
        'request_id': requestId,
        'error_code': e.code,
        'error': e.message,
      });
    } catch (e) {
      return _envelope(CanonicalEventTypes.providerInstanceCreated, {
        'request_id': requestId,
        'error': e.toString(),
      });
    }
  }

  Future<Map<String, dynamic>> buildUpdateEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final displayName = event.payload['display_name'] as String?;
    final defaultModel = event.payload['default_model'] as String?;
    final baseUrl = event.payload['base_url'] as String?;
    final protocol = event.payload['protocol'] as String?;

    var current = _instances.findById(instanceId);
    if (current == null) {
      throw StateError('Instance not found: $instanceId');
    }

    final List<MapEntry<ProviderAbility, bool>> abilityStates;
    try {
      abilityStates = _abilities.validateDeclaredAbilityStates(
        templateId: current.templateId,
        raw: event.payload['abilities'],
      );
    } on ProviderAbilityException catch (e) {
      return _envelope(CanonicalEventTypes.providerInstanceUpdated, {
        'request_id': requestId,
        'error_code': e.code,
        'error': e.message,
      });
    }

    final updated = SqliteTransaction.joinOrRun(_repository.db, () {
      if (displayName != null &&
          displayName.trim().isNotEmpty &&
          displayName != current!.displayName) {
        current = _instances.rename(instanceId, displayName);
      }
      if (baseUrl != null || defaultModel != null || protocol != null) {
        current = _instances.updateMetadata(
          instanceId,
          baseUrl: baseUrl,
          defaultModel: defaultModel,
          protocol: protocol,
        );
        final cred = _credentials.summary(instanceId);
        _instances.reconcileStatus(
          instanceId,
          credentialConfigured: cred.configured,
        );
        current = _instances.findById(instanceId);
      }
      final requestsPerMinute = event.payload['requests_per_minute'] as int?;
      final allowAutoFailover = event.payload['allow_auto_failover'] as bool?;
      if (requestsPerMinute != null || allowAutoFailover != null) {
        current = _instances.updateMetadata(
          instanceId,
          requestsPerMinute: requestsPerMinute,
          allowAutoFailover: allowAutoFailover,
        );
      }
      if (abilityStates.isNotEmpty) {
        _abilities.applyDeclaredAbilityStates(
          instance: current!,
          states: abilityStates,
        );
      }
      return _instances.findById(instanceId)!;
    });

    _invalidateRuntimeCache();

    return _envelope(CanonicalEventTypes.providerInstanceUpdated, {
      'request_id': requestId,
      'instance': _projectInstanceWithoutCredential(updated),
    });
  }

  Map<String, dynamic> _envelope(
    String type,
    Map<String, dynamic> payload,
  ) => _bridge.buildAgentEventEnvelope(
    CanonicalEvent(type: type, payload: payload),
  );
}
