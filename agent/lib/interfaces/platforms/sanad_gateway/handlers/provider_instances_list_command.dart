import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';
import 'provider_page_dictation_reader.dart';

/// `provider.instances.list`: the legacy instance list, plus the Models and
/// Providers page only when the caller opts in with `include_page: true`.
///
/// The opt-in path reuses the instances and per-ability states already read for
/// the list projection, so the page costs one capability read and one dictation
/// snapshot rather than per-instance queries. The legacy path performs none of
/// that page work and answers with the same two keys as before the page.
class ProviderInstancesListCommandHandler {
  ProviderInstancesListCommandHandler({
    required ProviderInstanceService instances,
    required ProviderInstanceRepository repository,
    required ProviderAbilityService abilities,
    required SanadProtocolBridge bridge,
    required Map<String, dynamic> Function(
      ProviderInstance instance, {
      List<ProviderAbilityState>? states,
    })
    projectInstance,
    Config? config,
  }) : _instances = instances,
       _repository = repository,
       _abilities = abilities,
       _bridge = bridge,
       _projectInstance = projectInstance,
       _config = config;

  final ProviderInstanceService _instances;
  final ProviderInstanceRepository _repository;
  final ProviderAbilityService _abilities;
  final SanadProtocolBridge _bridge;
  final Map<String, dynamic> Function(
    ProviderInstance instance, {
    List<ProviderAbilityState>? states,
  })
  _projectInstance;
  final Config? _config;

  Future<Map<String, dynamic>> buildEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final instances = _instances.findAll();
    if (event.payload[kProviderInstancesListIncludePageField] != true) {
      return _envelope({
        'request_id': requestId,
        'instances': [
          for (final instance in instances) _projectInstance(instance),
        ],
      });
    }
    final statesById = _abilities.statesForAll(instances);
    final list = [
      for (final instance in instances)
        _projectInstance(instance, states: statesById[instance.id]),
    ];
    final page = ProviderPageProjection(
      repository: _repository,
      abilities: _abilities,
      config: _config,
      dictationSnapshot: readDictationSettingsSnapshot(),
      instances: instances,
      abilityStates: statesById,
    ).build();
    return _envelope({
      'request_id': requestId,
      'instances': list,
      'page': page,
    });
  }

  Map<String, dynamic> _envelope(Map<String, dynamic> payload) =>
      _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstancesResult,
          payload: payload,
        ),
      );
}
