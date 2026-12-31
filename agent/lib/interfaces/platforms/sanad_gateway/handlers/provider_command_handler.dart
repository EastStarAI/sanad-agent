import 'dart:async';
import 'package:logging/logging.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/model_options_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_auth_session_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_catalog_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_verifier.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import '../sanad_protocol_bridge.dart';
import 'provider_ability_command_handler.dart';
import 'provider_model_projection.dart';
import 'provider_model_snapshot_command_handler.dart';
import 'provider_page_dictation_reader.dart';
import 'provider_usage_command_mapper.dart';

/// Handles provider setup, model selection, credentials, auth, and instance
/// lifecycle commands for the Sanad protocol.
class ProviderCommandHandler {
  final _logger = Logger('ProviderCommandHandler');

  final ProviderCatalogService _catalog;
  final ProviderInstanceService _instanceService;
  final ProviderCredentialService _credentialService;
  final ProviderAuthSessionService _authSession;
  final ProviderModelCacheService _cacheService;
  final ProviderInstanceRepository _repository;
  final RecentModelSelectionService _recentService;
  final ModelOptionsService _modelOptions;
  final ModelSelectionService _modelSelection;
  final ProviderReadinessService _readiness;
  final ProviderStateService _state;
  final SanadProtocolBridge _bridge;
  final Config? _config;
  final AgentRuntimeService? _agentRuntime;
  final ProviderUsageService? _usageService;

  /// "Does this instance actually work?" owner shared by the Test action and
  /// setup verification (issue 339). Built from the handler's own collaborators
  /// when the composition root does not provide one.
  late final ProviderInstanceVerifier _verifier =
      _verifierOverride ??
      ProviderInstanceVerifier(
        cache: _cacheService,
        repository: _repository,
        instances: _instanceService,
        credentials: _credentialService,
        runtime: _agentRuntime,
      );
  final ProviderInstanceVerifier? _verifierOverride;

  /// Plan 746a: per-ability state and the chat off switch.
  late final ProviderAbilityService _abilities = ProviderAbilityService(
    _repository,
  );

  /// Plan 746a: the ability wire command and the model-snapshot projection,
  /// each its own owner so this handler stays inside its size ratchet.
  late final ProviderAbilityCommandHandler _abilityCommands =
      ProviderAbilityCommandHandler(
        abilities: _abilities,
        instances: _instanceService,
        bridge: _bridge,
        projectInstanceWithoutCredential: (instance) =>
            _projectInstance(instance, withCredential: false),
        invalidateRuntimeCache: _invalidateRuntimeCache,
      );

  late final ProviderModelSnapshotCommandHandler _modelSnapshots =
      ProviderModelSnapshotCommandHandler(
        instances: _instanceService,
        repository: _repository,
        recentService: _recentService,
        abilities: _abilities,
        abilityCommands: _abilityCommands,
        bridge: _bridge,
      );

  Future<Map<String, dynamic>> buildAbilitySetEnvelope(CanonicalEvent event) =>
      _abilityCommands.buildSetEnvelope(event);

  /// The envelopes one `provider.ability.set` request produces: its result,
  /// plus the instances-changed broadcast only when the write was accepted.
  /// A refusal changes nothing, so it never broadcasts (Plan 746a).
  Future<List<Map<String, dynamic>>> buildAbilitySetEnvelopes(
    CanonicalEvent event,
  ) async {
    final result = await buildAbilitySetEnvelope(event);
    if (ProviderAbilityCommandHandler.wasRefused(result)) return [result];
    return [result, await buildInstancesChangedBroadcastEnvelope()];
  }

  ProviderCommandHandler({
    required ProviderCatalogService catalog,
    required ProviderInstanceService instanceService,
    required ProviderCredentialService credentialService,
    required ProviderAuthSessionService authSession,
    required ProviderModelCacheService cacheService,
    required ProviderInstanceRepository repository,
    required RecentModelSelectionService recentService,
    required ModelOptionsService modelOptions,
    required ModelSelectionService modelSelection,
    required ProviderReadinessService readiness,
    required ProviderStateService state,
    required SanadProtocolBridge bridge,
    Config? config,
    AgentRuntimeService? agentRuntime,
    ProviderUsageService? usageService,
    ProviderInstanceVerifier? verifier,
  }) : _catalog = catalog,
       _instanceService = instanceService,
       _credentialService = credentialService,
       _authSession = authSession,
       _cacheService = cacheService,
       _repository = repository,
       _recentService = recentService,
       _modelOptions = modelOptions,
       _modelSelection = modelSelection,
       _readiness = readiness,
       _state = state,
       _bridge = bridge,
       _config = config,
       _agentRuntime = agentRuntime,
       _usageService = usageService,
       _verifierOverride = verifier;

  Map<String, dynamic> buildProviderReadinessEnvelope(
    CanonicalEvent event, {
    required bool isRuntimeCheck,
  }) {
    final result = isRuntimeCheck
        ? _readiness.runtimeCheck()
        : _readiness.setupStatus();
    final requestId = event.payload['request_id'] as String?;
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerReadinessResult,
        payload: {'request_id': requestId, ...result.toMap()},
      ),
    );
  }

  Future<Map<String, dynamic>> buildTemplatesListEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final templates = _catalog.catalogMaps();
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerTemplatesResult,
        payload: {'request_id': requestId, 'templates': templates},
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstancesListEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;

    final instances = _instanceService.findAll();
    final list = instances.map(_projectInstance).toList();

    final page = ProviderPageProjection(
      repository: _repository,
      abilities: _abilities,
      config: _config,
      dictationSnapshot: readDictationSettingsSnapshot(),
    ).build();
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstancesResult,
        payload: {'request_id': requestId, 'instances': list, 'page': page},
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstanceCreateEnvelope(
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
      final created = _instanceService.create(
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

      _invalidateRuntimeCache();

      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceCreated,
          payload: {
            'request_id': requestId,
            'instance': _projectInstance(created, withCredential: false),
          },
        ),
      );
    } catch (e) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceCreated,
          payload: {'request_id': requestId, 'error': e.toString()},
        ),
      );
    }
  }

  Future<Map<String, dynamic>> buildInstanceUpdateEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final displayName = event.payload['display_name'] as String?;
    final defaultModel = event.payload['default_model'] as String?;
    final baseUrl = event.payload['base_url'] as String?;
    final protocol = event.payload['protocol'] as String?;

    var current = _instanceService.findById(instanceId);
    if (current == null) {
      throw StateError('Instance not found: $instanceId');
    }

    if (displayName != null &&
        displayName.trim().isNotEmpty &&
        displayName != current.displayName) {
      current = _instanceService.rename(instanceId, displayName);
    }
    if (baseUrl != null || defaultModel != null || protocol != null) {
      current = _instanceService.updateMetadata(
        instanceId,
        baseUrl: baseUrl,
        defaultModel: defaultModel,
        protocol: protocol,
      );
      final cred = _credentialService.summary(instanceId);
      _instanceService.reconcileStatus(
        instanceId,
        credentialConfigured: cred.configured,
      );
      current = _instanceService.findById(instanceId);
    }
    final requestsPerMinute = event.payload['requests_per_minute'] as int?;
    final allowAutoFailover = event.payload['allow_auto_failover'] as bool?;
    if (requestsPerMinute != null || allowAutoFailover != null) {
      current = _instanceService.updateMetadata(
        instanceId,
        requestsPerMinute: requestsPerMinute,
        allowAutoFailover: allowAutoFailover,
      );
    }

    _invalidateRuntimeCache();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceUpdated,
        payload: {
          'request_id': requestId,
          'instance': _projectInstance(current!, withCredential: false),
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstanceRenameEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final displayName = event.payload['display_name'] as String? ?? '';

    final updated = _instanceService.rename(instanceId, displayName);

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceRenamed,
        payload: {
          'request_id': requestId,
          'instance': _projectInstance(updated, withCredential: false),
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstanceRemoveEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';

    await _credentialService.deleteSecret(instanceId);
    _instanceService.delete(instanceId);

    _invalidateRuntimeCache();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceRemoved,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          'removed': true,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstanceSetDefaultEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';

    if (!_abilities.chatEnabled(instanceId)) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceDefaultChanged,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'is_default': false,
            'error': 'Chat is turned off for this instance.',
            'error_code': 'chat_disabled',
          },
        ),
      );
    }
    _instanceService.setDefault(instanceId);

    _invalidateRuntimeCache();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceDefaultChanged,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          'is_default': true,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstanceTestEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    // Setup gates pass `probe: false`: discovery alone decides, no probe runs.
    final probe = (event.payload['probe'] as bool?) ?? true;
    final verification = await _verifier.verify(instanceId, probe: probe);
    final instance = probe ? _repository.findById(instanceId) : null;
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceTestResult,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          ...verification.toMap(),
          if (instance != null) 'instance': _projectInstance(instance),
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildCredentialUpdateEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final action = event.payload['action'] as String? ?? '';
    final apiKey = event.payload['api_key'] as String?;

    try {
      final summary = await _credentialService.applyApiKeyEdit(
        instanceId,
        action: action,
        newApiKey: apiKey,
      );

      _instanceService.reconcileStatus(
        instanceId,
        credentialConfigured: summary.configured,
      );

      _invalidateRuntimeCache();

      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerCredentialUpdated,
          payload: {
            'request_id': requestId,
            'provider_instance_id': instanceId,
            'credential': summary.toMap(),
          },
        ),
      );
    } catch (e) {
      return _bridge.buildAgentEventEnvelope(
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

  Future<Map<String, dynamic>> buildAuthReconnectEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';

    final instance = _instanceService.findById(instanceId);
    if (instance == null) {
      throw StateError('Instance not found: $instanceId');
    }

    try {
      final start = await _authSession.reconnectForInstance(
        instanceId: instanceId,
        templateId: instance.templateId,
        authMethod: instance.authMethod,
      );
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerAuthStarted,
          payload: {'request_id': requestId, ...start.toMap()},
        ),
      );
    } catch (e) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerAuthStarted,
          payload: {'request_id': requestId, 'error': e.toString()},
        ),
      );
    }
  }

  Future<Map<String, dynamic>> buildAuthDisconnectEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';

    await _authSession.disconnectForInstance(instanceId);
    _instanceService.markNeedsAuth(instanceId);

    _invalidateRuntimeCache();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceUpdated,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          'disconnected': true,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildModelSnapshotEnvelope(
    CanonicalEvent event,
  ) async => _modelSnapshots.buildEnvelope(event);

  Future<void> handleModelRefreshCommand(
    CanonicalEvent event,
    Future<void> Function(Map<String, dynamic> envelope) emitEnvelope,
  ) async {
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final manual = (event.payload['manual'] as bool?) ?? false;
    final requestId = event.payload['request_id'] as String?;

    await emitEnvelope(
      _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.modelCacheUpdated,
          payload: {
            'provider_instance_id': instanceId,
            'status': 'started',
            ...?requestId == null ? null : {'request_id': requestId},
          },
        ),
      ),
    );

    unawaited(
      _completeModelRefresh(
        instanceId: instanceId,
        manual: manual,
        requestId: requestId,
        emitEnvelope: emitEnvelope,
      ),
    );
  }

  Future<void> _completeModelRefresh({
    required String instanceId,
    required bool manual,
    required String? requestId,
    required Future<void> Function(Map<String, dynamic> envelope) emitEnvelope,
  }) async {
    late final CanonicalEvent terminalEvent;
    try {
      await _cacheService.refresh(instanceId, manual: manual);

      final row = _repository.readModelCache(instanceId, 'models');
      final cachedModels = row?['models'] as List<dynamic>? ?? const [];
      terminalEvent = CanonicalEvent(
        type: CanonicalEventTypes.modelCacheUpdated,
        payload: {
          'provider_instance_id': instanceId,
          'status': 'updated',
          'models': cachedModels,
          ...?requestId == null ? null : {'request_id': requestId},
        },
        delivery: const DeliveryPolicy.platformFamily(
          PlatformFamily.sanadClient,
        ),
      );
    } catch (error, stackTrace) {
      _logger.warning('Model cache refresh failed: $error', error, stackTrace);
      terminalEvent = CanonicalEvent(
        type: CanonicalEventTypes.modelCacheUpdated,
        payload: {
          'provider_instance_id': instanceId,
          'status': 'failed',
          'error': error.toString(),
          ...?requestId == null ? null : {'request_id': requestId},
        },
        delivery: const DeliveryPolicy.platformFamily(
          PlatformFamily.sanadClient,
        ),
      );
    }

    try {
      await emitEnvelope(_bridge.buildAgentEventEnvelope(terminalEvent));
    } catch (error, stackTrace) {
      _logger.warning(
        'Failed to emit terminal model cache refresh event: $error',
        error,
        stackTrace,
      );
    }
  }

  Future<Map<String, dynamic>> buildModelRecentListEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    // Plan 746a: a connection with chat off is left out of the recents
    // projection (never deleted from storage), so the picker cannot offer its
    // models again; they return as soon as chat is on.
    final recent = ProviderModelProjection.normalizeRecentSelections(
      recent: _recentService.getRecentSelections(),
      findInstance: _instanceService.findById,
    ).where((entry) {
      final instanceId = entry['instance_id']?.toString() ?? '';
      final instance = _instanceService.findById(instanceId);
      if (instance == null) return true;
      if (!_abilities.chatEnabled(instanceId)) return false;
      return !_isCachedNonChatModel(instance, entry['model_id']?.toString());
    }).toList();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelRecentResult,
        payload: {'request_id': requestId, 'recent': recent},
      ),
    );
  }

  /// Whether [modelId] matches a cached catalog entry the shared rule says is
  /// not a chat choice; an id absent from the cache is kept (Plan 746a).
  bool _isCachedNonChatModel(ProviderInstance instance, String? modelId) {
    if (modelId == null || modelId.isEmpty) return false;
    final cache =
        _repository.readModelCache(instance.id, 'models') ??
        _repository.readModelCache(instance.id, 'all') ??
        _repository.readModelCache(instance.id, 'default');
    final models = cache?['models'];
    if (models is! List) return false;
    for (final entry in models) {
      if (entry is! Map) continue;
      final rawId = (entry['value'] ?? entry['id'] ?? entry['name'] ?? '')
          .toString();
      if (rawId.trim().isEmpty) continue;
      final normalized = ProviderModelProjection.normalizeModelId(
        instance.templateId,
        instance.protocol,
        rawId,
      );
      if (normalized == modelId && !ProviderAbility.mayOfferForChat(entry)) {
        return true;
      }
    }
    return false;
  }

  Future<Map<String, dynamic>> buildModelRecentRecordEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId = event.payload['provider_instance_id'] as String? ?? '';
    final modelId = event.payload['model_id'] as String? ?? '';

    _recentService.selectModel(instanceId: instanceId, modelId: modelId);

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelRecentRecorded,
        payload: {
          'request_id': requestId,
          'provider_instance_id': instanceId,
          'model_id': modelId,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildProviderAuthStartEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final providerId = event.payload['provider_id'] as String? ?? '';
    final instanceId = event.payload['provider_instance_id'] as String?;
    final templateId = event.payload['template_id'] as String? ?? providerId;
    final authMethod =
        event.payload['auth_method'] as String? ??
        ProviderAuthMethod.deviceCode;

    try {
      if (instanceId == null || instanceId.isEmpty) {
        throw StateError(
          'provider_instance_id is required for provider.auth.start.',
        );
      }
      final start = await _authSession.startForInstance(
        instanceId: instanceId,
        templateId: templateId,
        authMethod: authMethod,
      );

      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerAuthStarted,
          payload: {'request_id': requestId, ...start.toMap()},
        ),
      );
    } catch (e) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerAuthStarted,
          payload: {'request_id': requestId, 'error': e.toString()},
        ),
      );
    }
  }

  Future<Map<String, dynamic>> buildProviderAuthPollEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final sessionId = event.payload['session_id'] as String? ?? '';

    final poll = await _authSession.poll(sessionId);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerAuthPolled,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          ...poll.toMap(),
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildProviderAuthSubmitEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final sessionId = event.payload['session_id'] as String? ?? '';
    final code = event.payload['code'] as String? ?? '';

    final poll = await _authSession.submitCode(sessionId, code);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerAuthPolled,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          ...poll.toMap(),
        },
      ),
    );
  }

  Map<String, dynamic> buildProviderAuthCancelEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'] as String?;
    final sessionId = event.payload['session_id'] as String? ?? '';

    _authSession.cancel(sessionId);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerAuthCancelled,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'cancelled': true,
        },
      ),
    );
  }

  Map<String, dynamic> buildProviderAuthStatusEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'] as String?;
    final providerId = event.payload['provider_id'] as String? ?? '';
    final instanceId = event.payload['provider_instance_id'] as String?;

    final status = (instanceId != null && instanceId.isNotEmpty)
        ? _authSession.statusForInstance(instanceId)
        : _authSession.statusFor(providerId);

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerAuthStatusResult,
        payload: {
          'request_id': requestId,
          'provider_id': providerId,
          ...?instanceId == null ? null : {'provider_instance_id': instanceId},
          'status': status,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildModelOptionsEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final providerId = event.payload['provider_id'] as String?;
    final fetchLive = (event.payload['fetch_live'] as bool?) ?? false;

    if (providerId != null) {
      final result = await _modelOptions.optionsFor(
        providerId,
        fetchLive: fetchLive,
      );
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.modelOptionsResult,
          payload: {
            'request_id': requestId,
            'options': [result.toMap()],
          },
        ),
      );
    }
    final all = await _modelOptions.allOptions(fetchLive: fetchLive);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelOptionsResult,
        payload: {'request_id': requestId, 'options': all},
      ),
    );
  }

  Map<String, dynamic> buildModelRecommendedDefaultEnvelope(
    CanonicalEvent event,
  ) {
    final requestId = event.payload['request_id'] as String?;
    final providerId = event.payload['provider_id'] as String? ?? '';

    final model = _modelSelection.recommendedDefault(providerId);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelRecommendedDefaultResult,
        payload: {
          'request_id': requestId,
          'provider_id': providerId,
          'model': model,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildModelSetDefaultEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final providerId = event.payload['provider_id'] as String? ?? '';
    final model = event.payload['model'] as String? ?? '';
    final baseUrl = event.payload['base_url'] as String?;
    final apiKey = event.payload['api_key'] as String?;

    await _modelSelection.setDefault(
      providerId: providerId,
      model: model,
      baseUrl: baseUrl,
      apiKey: apiKey,
    );

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.modelSetDefaultResult,
        payload: {
          'request_id': requestId,
          'provider_id': providerId,
          'model': model,
          'saved': true,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildProviderConfiguredOptionsEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final fetchLive = (event.payload['fetch_live'] as bool?) ?? false;

    final configured = _state.configuredStates();
    final groups = <Map<String, dynamic>>[];
    for (final s in configured) {
      try {
        final result = await _modelOptions.optionsFor(
          s.id,
          fetchLive: fetchLive,
        );
        groups.add({
          'provider_id': s.id,
          'display_name': s.displayName,
          'runtime_ready': s.authenticated,
          'models': result.toMap(),
        });
      } catch (_) {
        groups.add({
          'provider_id': s.id,
          'display_name': s.displayName,
          'runtime_ready': s.authenticated,
          'models': const {},
          'live_fetch_failed': true,
        });
      }
    }

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerConfiguredOptionsResult,
        payload: {'request_id': requestId, 'groups': groups},
      ),
    );
  }

  Future<Map<String, dynamic>> buildCapabilitiesChangedEnvelope(
    CanonicalEvent event,
  ) async {
    final configured = _state.configuredStates();
    final groups = <Map<String, dynamic>>[];
    for (final s in configured) {
      try {
        final result = await _modelOptions.optionsFor(s.id);
        groups.add({
          'provider_id': s.id,
          'display_name': s.displayName,
          'runtime_ready': s.authenticated,
          'models': result.toMap(),
        });
      } catch (_) {
        groups.add({
          'provider_id': s.id,
          'display_name': s.displayName,
          'runtime_ready': s.authenticated,
          'models': const {},
          'live_fetch_failed': true,
        });
      }
    }

    final activeProvider = _state.resolveActiveProviderId();
    final activeModel = _config?.llmModel ?? '';

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.capabilitiesChanged,
        payload: {
          'configured_providers': groups,
          'active_provider': activeProvider,
          'active_model': activeModel,
        },
        delivery: const DeliveryPolicy.platformFamily(
          PlatformFamily.sanadClient,
        ),
      ),
    );
  }

  Future<Map<String, dynamic>> buildInstancesChangedBroadcastEnvelope() async {
    final instances = _instanceService.findAll();
    final list = instances.map(_projectInstance).toList();

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstancesChanged,
        payload: {'instances': list},
        delivery: const DeliveryPolicy.platformFamily(
          PlatformFamily.sanadClient,
        ),
      ),
    );
  }

  /// Instance map every client surface receives, including the sanitized
  /// credential and connection projection (issue 339).
  Map<String, dynamic> _projectInstance(
    ProviderInstance instance, {
    bool withCredential = true,
  }) => {
    ...instance.toMap(),
    if (withCredential)
      'credential': _credentialService.summary(instance.id).toMap(),
    ...ProviderDiscoveryProjection.of(_repository, instance).toMap(instance),
    'abilities': _abilityCommands.statesOf(instance),
  };


  void _invalidateRuntimeCache() {
    _agentRuntime?.invalidate();
  }

  // ── Task 55: Provider account usage limits ─────────────────────────────

  /// Task 55 usage envelopes. The command mapping lives in
  /// [ProviderUsageCommandMapper] so this handler stays inside its size ratchet;
  /// the payload fields and emitted envelopes are unchanged.
  ProviderUsageCommandMapper get _usageEnvelopes => ProviderUsageCommandMapper(
    usageService: _usageService,
    buildEnvelope: _bridge.buildAgentEventEnvelope,
  );

  Future<Map<String, dynamic>> buildUsageGetEnvelope(CanonicalEvent event) =>
      _usageEnvelopes.buildGet(event);

  Future<Map<String, dynamic>> buildUsageResetEnvelope(CanonicalEvent event) =>
      _usageEnvelopes.buildReset(event);

  Future<Map<String, dynamic>> buildUsageSupportEnvelope(CanonicalEvent event) =>
      _usageEnvelopes.buildSupport(event);
}