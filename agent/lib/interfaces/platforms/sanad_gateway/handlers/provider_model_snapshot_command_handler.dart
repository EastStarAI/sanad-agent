import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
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

  /// The engine's own capability resolution (Task 1430), answering each
  /// model's `input_kinds` synchronously from the metadata already in the
  /// cached row — no cache re-read, no network. When not injected (the
  /// protocol bridge is at its size ceiling, so it cannot pass one more
  /// constructor argument), the registered resolver is read from GetIt,
  /// the same lazy pattern as the dictation page reader; absent there too,
  /// the snapshot omits the field.
  final RouteCapabilityResolver? routeCapabilities;

  RouteCapabilityResolver? get _routeCapabilities {
    final injected = routeCapabilities;
    if (injected != null) return injected;
    final getIt = GetIt.instance;
    return getIt.isRegistered<RouteCapabilityResolver>()
        ? getIt<RouteCapabilityResolver>()
        : null;
  }

  ProviderModelSnapshotCommandHandler({
    required this.instances,
    required this.repository,
    required this.recentService,
    required this.abilities,
    required this.abilityCommands,
    required this.bridge,
    this.routeCapabilities,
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
    ).where((entry) {
      final instance = instances.findById(entry['instance_id'].toString());
      return instance == null ||
          instances.zen.decide(instance, entry['model_id']?.toString()).allowed;
    }).toList();

    return bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelSnapshotResult,
        payload: {
          'request_id': requestId,
          'instances': list,
          'recent': recent,
          // A chat-off instance or a refused Zen default is never a chat
          // default.
          'default_instance_id':
              defaultInstance != null &&
                  abilities.chatEnabled(defaultInstance.id) &&
                  !_isRefusedZenDefault(defaultInstance)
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
        _isRefusedZenDefault(instance) ? null : instance.defaultModel,
      ),
      'status': instance.status,
      'is_default': instance.isDefault,
      'cache_status': cacheStatus,
      'fetched_at': fetchedAtStr,
      // Sanitized summary; the raw provider body never leaves the daemon
      // (issue 339).
      'warning': discovery.error?.summary,
      'models': ProviderModelProjection.normalizeCachedModels(
        instances.zen.offered(instance, cachedModels),
        templateId: instance.templateId,
        protocol: instance.protocol,
        inputKindsFor: _routeCapabilities == null
            ? null
            : (modelId, metadata) => _routeCapabilities!
                  .resolveInputKindsSync(
                    providerInstanceId: instance.id,
                    modelId: modelId,
                    modelMetadata: metadata,
                  )
                  .toWire(),
      ),
      ...discovery.toMap(instance),
      'abilities': abilityCommands.statesOf(instance),
    };
  }

  bool _isRefusedZenDefault(ProviderInstance instance) =>
      (instance.defaultModel ?? '').isNotEmpty &&
      !instances.zen.decide(instance, instance.defaultModel).allowed;
}
