import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';
import 'provider_ability_command_handler.dart';
import 'provider_model_projection.dart';

/// `model.snapshot`: the cached-model projection every chat picker reads.
///
/// Kept out of `ProviderCommandHandler` (Plan 746a SRP split) so the handler
/// stays inside its size ratchet; the payload fields are unchanged except the
/// additive per-ability state and the chat-aware default instance id.
class ProviderModelSnapshotCommandHandler {
  final ProviderInstanceService instances;
  final ProviderInstanceRepository repository;
  final RecentModelSelectionService recentService;
  final ProviderAbilityService abilities;
  final ProviderAbilityCommandHandler abilityCommands;
  final SanadProtocolBridge bridge;

  /// Catalog wire evidence for strict-template (Zen) offers; null is cold.
  final ModelWireEntryLookup? modelWireLookup;

  ProviderModelSnapshotCommandHandler({
    required this.instances,
    required this.repository,
    required this.recentService,
    required this.abilities,
    required this.abilityCommands,
    required this.bridge,
    this.modelWireLookup,
  });

  Future<Map<String, dynamic>> buildEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    // Review 1281 point 5: declared-no-chat instances never enter the chat
    // snapshot, so even an older Client cannot pick them as chat providers.
    final list = instances
        .findAll()
        .where((instance) => instance.declaresChat)
        .map(_projectInstance)
        .toList();
    final defaultInstance = instances.findDefault();
    final recent = ProviderModelProjection.normalizeRecentSelections(
      recent: recentService.getRecentSelections(),
      findInstance: instances.findById,
    ).toList();

    return bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelSnapshotResult,
        payload: {
          'request_id': requestId,
          'instances': list,
          'recent': recent,
          // A chat-off instance is never a chat default.
          'default_instance_id':
              defaultInstance != null &&
                  abilities.chatEnabled(defaultInstance.id)
              ? defaultInstance.id
              : null,
        },
      ),
    );
  }

  Map<String, dynamic> _projectInstance(ProviderInstance instance) {
    final row = repository.readModelCache(instance.id, 'models');
    final discovery = ProviderDiscoveryProjection.of(repository, instance);
    String cacheStatus = 'empty';
    String? fetchedAtStr;
    List<dynamic> cachedModels = [];

    if (row != null) {
      final configMatch = row['config_revision'] == instance.configRevision;
      final credentialMatch =
          row['credential_revision'] == instance.credentialRevision;

      cacheStatus = (!configMatch || !credentialMatch) ? 'stale' : 'ready';

      final fetchedAt = row['fetched_at'];
      if (fetchedAt is String) {
        fetchedAtStr = fetchedAt;
      } else if (fetchedAt is int) {
        fetchedAtStr = DateTime.fromMillisecondsSinceEpoch(
          fetchedAt,
        ).toIso8601String();
      }

      if (row['last_error'] != null) {
        final models = row['models'] as List?;
        if (models == null || models.isEmpty) {
          cacheStatus = 'error';
        }
      }

      final modelsList = row['models'] as List?;
      if (modelsList != null) {
        cachedModels = modelsList;
      }
    }

    return {
      'id': instance.id,
      'display_name': instance.displayName,
      'default_model': ProviderModelProjection.normalizeModelId(
        instance.templateId,
        instance.protocol,
        instance.defaultModel,
      ),
      'status': instance.status,
      'is_default': instance.isDefault,
      'cache_status': cacheStatus,
      'fetched_at': fetchedAtStr,
      // Sanitized summary; the raw provider body never leaves the daemon
      // (issue 339).
      'warning': discovery.error?.summary,
      'models': ProviderModelProjection.normalizeCachedModels(
        cachedModels,
        templateId: instance.templateId,
        protocol: instance.protocol,
        modelWireLookup: modelWireLookup,
      ),
      ...discovery.toMap(instance),
      'abilities': abilityCommands.statesOf(instance),
    };
  }
}
