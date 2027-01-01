import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_provider.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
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
    SerperSearchKey? serperKey,
    ImageGenerationProviderSelection? imageGeneration,
  }) : _instances = instances,
       _repository = repository,
       _abilities = abilities,
       _bridge = bridge,
       _projectInstance = projectInstance,
       _config = config,
       _serperKey = serperKey,
       _imageGeneration = imageGeneration;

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
  final SerperSearchKey? _serperKey;
  final ImageGenerationProviderSelection? _imageGeneration;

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
    // Account identity for the page rows rides the credential summaries this
    // same pass already projected; no second per-row credential read.
    final accountIdentities =
        <String, ({String? accountLabel, String? accountName})>{};
    for (final row in list) {
      final credential = row['credential'];
      if (credential is! Map) continue;
      final label = credential['account_label']?.toString();
      final name = credential['account_name']?.toString();
      if (label == null && name == null) continue;
      accountIdentities[row['id'] as String] = (
        accountLabel: label,
        accountName: name,
      );
    }
    final page = ProviderPageProjection(
      repository: _repository,
      abilities: _abilities,
      config: _config,
      dictationSnapshot: readDictationSettingsSnapshot(),
      readAloudSnapshot: readReadAloudSettingsSnapshot(GetIt.instance),
      instances: instances,
      abilityStates: statesById,
      accountIdentities: accountIdentities,
      serperKey: _serperKey,
      imageGeneration: _imageGeneration,
      localReadAloudOffered: currentTtsVoicePackage() != null,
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
