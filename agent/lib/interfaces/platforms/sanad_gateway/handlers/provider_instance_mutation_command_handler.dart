import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/evolution/db/sqlite_transaction.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';

/// Plan 746c: provider instance create command, including the optional
/// declared-ability payload. Validation runs before any write and the
/// instance plus its abilities commit in one transaction, so a refused command
/// leaves no partial instance, default, or secret behind. Updates live in
/// ProviderInstanceUpdateCommand, which also applies declared abilities.
class ProviderInstanceMutationCommandHandler {
  ProviderInstanceMutationCommandHandler({
    required ProviderInstanceService instances,
    required ProviderInstanceRepository repository,
    required ProviderAbilityService abilities,
    required SanadProtocolBridge bridge,
    required Map<String, dynamic> Function(ProviderInstance instance)
    projectInstanceWithoutCredential,
    required void Function() invalidateRuntimeCache,
    this.serperOwner,
  }) : _instances = instances,
       _repository = repository,
       _abilities = abilities,
       _bridge = bridge,
       _projectInstanceWithoutCredential = projectInstanceWithoutCredential,
       _invalidateRuntimeCache = invalidateRuntimeCache;

  final ProviderInstanceService _instances;
  final ProviderInstanceRepository _repository;
  final ProviderAbilityService _abilities;
  final SanadProtocolBridge _bridge;
  final Map<String, dynamic> Function(ProviderInstance instance)
  _projectInstanceWithoutCredential;
  final void Function() _invalidateRuntimeCache;
  final SerperCredentialOwner? serperOwner;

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
      Future<ProviderInstance> createInstance() async {
        return SqliteTransaction.joinOrRun(_repository.db, () {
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
      }

      final owner = serperOwner;
      final created = templateId == serperSearchTemplateId && owner != null
          ? await owner.runLocked(createInstance)
          : await createInstance();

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

  Map<String, dynamic> _envelope(
    String type,
    Map<String, dynamic> payload,
  ) => _bridge.buildAgentEventEnvelope(
    CanonicalEvent(type: type, payload: payload),
  );
}
