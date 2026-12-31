import 'dart:async';

import 'package:logging/logging.dart';

import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_error.dart';
import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_capability_assembler.dart';
import 'package:sanad_agent/engine/adapters/base_anthropic_adapter.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';

import 'package:sanad_agent/engine/adapters/models_dev_service.dart';

/// Bounded concurrency queue helper to limit parallel tasks.
class ConcurrencyLimiter {
  final int maxConcurrency;
  int _activeCount = 0;
  final List<Completer<void>> _queue = [];

  ConcurrencyLimiter(this.maxConcurrency);

  Future<T> run<T>(Future<T> Function() task) async {
    while (_activeCount >= maxConcurrency) {
      final completer = Completer<void>();
      _queue.add(completer);
      await completer.future;
    }
    _activeCount++;
    try {
      return await task();
    } finally {
      _activeCount--;
      if (_queue.isNotEmpty) {
        final next = _queue.removeAt(0);
        next.complete();
      }
    }
  }
}

/// Service that manages the cached list of models for each provider instance,
/// implementing a Stale-While-Revalidate (SWR) cache flow (Plan 29 §10.3).
class ProviderModelCacheService {
  final _logger = Logger('ProviderModelCacheService');
  final ProviderInstanceRepository _repo;
  final AgentRuntimeService _runtime;
  final ThinkingCapabilityAssembler _thinkingAssembler;
  final Config? _config;
  final ModelsDevService? _modelsDevService;
  final ConcurrencyLimiter _limiter;
  final Duration _cooldown;
  final ProviderInstanceService? _instances;
  final bool Function(String instanceId)? _credentialConfigured;

  // Active refreshes map for coalescing
  final Map<String, Future<List<ModelOption>>> _activeRefreshes = {};

  // Broadcast stream for successful cache update events
  final _eventController = StreamController<String>.broadcast();

  ProviderModelCacheService(
    this._repo,
    this._runtime,
    this._thinkingAssembler, {
    Config? config,
    ModelsDevService? modelsDevService,
    ProviderInstanceService? instances,
    bool Function(String instanceId)? credentialConfigured,
    int maxConcurrency = 3,
    Duration cooldown = const Duration(minutes: 5),
  }) : _config = config,
       _modelsDevService = modelsDevService,
       _instances = instances,
       _credentialConfigured = credentialConfigured,
       _limiter = ConcurrencyLimiter(maxConcurrency),
       _cooldown = cooldown;

  /// Emits the instanceId when its model cache is successfully refreshed.
  Stream<String> get onRefreshed => _eventController.stream;

  /// Returns the cached model list if it exists and its revisions match the current instance.
  List<ModelOption>? snapshot(String instanceId) {
    final instance = _repo.findById(instanceId);
    if (instance == null) return null;

    final cached = _repo.readModelCache(instanceId, 'models');
    if (cached == null) return null;

    // Reject cache if config_revision or credential_revision doesn't match
    if (cached['config_revision'] != instance.configRevision ||
        cached['credential_revision'] != instance.credentialRevision) {
      _logger.fine(
        'Snapshot rejected due to revision mismatch for instance $instanceId',
      );
      return null;
    }

    final modelsList = cached['models'] as List<dynamic>?;
    if (modelsList == null) return null;

    return modelsList
        .map((m) => ModelOption.fromJson(Map<String, dynamic>.from(m as Map)))
        .toList();
  }

  /// Refreshes the models list from the live provider endpoint.
  /// Coalesces concurrent calls for the same instance and applies cooldown checks.
  Future<List<ModelOption>> refresh(String instanceId, {bool manual = false}) {
    final instance = _repo.findById(instanceId);
    if (instance == null) {
      return Future.error(StateError('Instance not found: $instanceId'));
    }
    // Task 1277: a transcription-only template has no chat model list to
    // discover; never resolve a chat adapter or write a discovery outcome
    // for it.
    if (!instance.declaresChat) {
      return Future.value(const <ModelOption>[]);
    }

    // Check cooldown unless manual refresh is requested
    if (!manual) {
      final cached = _repo.readModelCache(instanceId, 'models');
      if (cached != null &&
          cached['config_revision'] == instance.configRevision &&
          cached['credential_revision'] == instance.credentialRevision) {
        final fetchedAtStr = cached['fetched_at'] as String?;
        if (fetchedAtStr != null) {
          final fetchedAt = DateTime.parse(fetchedAtStr);
          if (DateTime.now().difference(fetchedAt) < _cooldown) {
            _logger.fine(
              'Refresh skipped: cooldown active for instance $instanceId',
            );
            final modelsList = cached['models'] as List<dynamic>;
            return Future.value(
              modelsList
                  .map(
                    (m) => ModelOption.fromJson(
                      Map<String, dynamic>.from(m as Map),
                    ),
                  )
                  .toList(),
            );
          }
        }
      }
    }

    // Coalesce concurrent refreshes for the same instance
    var active = _activeRefreshes[instanceId];
    if (active != null) {
      _logger.fine('Coalescing refresh for instance $instanceId');
      return active;
    }

    active = _runTrackedRefresh(instance, manual: manual);
    _activeRefreshes[instanceId] = active;
    return active;
  }

  Future<List<ModelOption>> _runTrackedRefresh(
    ProviderInstance instance, {
    bool manual = false,
  }) async {
    try {
      return await _limiter.run(() => _doLiveRefresh(instance, manual: manual));
    } finally {
      _activeRefreshes.remove(instance.id);
    }
  }

  Future<List<ModelOption>> _doLiveRefresh(
    ProviderInstance instance, {
    bool manual = false,
  }) async {
    final instanceId = instance.id;
    final configRev = instance.configRevision;
    final credRev = instance.credentialRevision;

    try {
      try {
        _config?.reloadModelAwarePolicy();
      } catch (e) {
        _logger.warning('Failed to reload model capability policy from config.yaml: ${e.runtimeType}');
      }
      try {
        await _modelsDevService?.ensureLoaded(forceRefresh: manual);
      } catch (e) {
        _logger.warning('Failed to hydrate models.dev catalog: ${e.runtimeType}');
      }

      // Model list fetches do not require a user-selected model; use a
      // placeholder so the adapter can be resolved for the instance.
      // The catalog is not a chat route: a chat-off connection still refreshes.
      final signature = _runtime.resolveCatalogSignature(
        providerId: instanceId,
        modelId: instance.defaultModel ?? '_model_list_fetch_',
      );
      final adapter = _runtime.adapterFor(signature);

      final liveModels = await adapter.getAvailableModels();
      final fetchedAt = DateTime.now().toUtc();
      final source = switch (adapter) {
        BaseOpenAIAdapter adapter => adapter.availableModelsSource,
        BaseAnthropicAdapter adapter => adapter.availableModelsSource,
        _ => 'live',
      };
      final enrichedModels = _thinkingAssembler.enrichAll(
        instance: instance,
        models: liveModels,
        observedAt: fetchedAt,
      );

      if (enrichedModels.isEmpty) {
        throw StateError('Empty model list returned from provider');
      }

      String? lastError;
      ProviderDiscoveryError? discoveryError;
      if (source == 'fallback') {
        Object? failure;
        if (adapter is BaseOpenAIAdapter) {
          failure = adapter.lastModelsException;
        } else if (adapter is BaseAnthropicAdapter) {
          failure = adapter.lastModelsException;
        }
        discoveryError =
            ProviderDiscoveryError.capture(
              failure,
              endpoint: _modelsEndpoint(instance),
            );
        if (failure == null) {
          discoveryError = ProviderDiscoveryError.fallbackPresets(
            endpoint: _modelsEndpoint(instance),
          );
        }
        lastError = discoveryError.summary;
      }

      // Atomic update
      _repo.upsertModelCache(
        instanceId: instanceId,
        cacheKey: 'models',
        models: enrichedModels.map((m) => m.toJson()).toList(),
        fetchedAt: DateTime.now(),
        source: source,
        configRevision: configRev,
        credentialRevision: credRev,
        lastError: lastError,
        lastErrorDetail: discoveryError?.toJson(),
      );

      _logger.info(
        'Live model cache refresh succeeded for instance $instanceId',
      );
      _applyDiscoveryOutcome(instanceId, discoveryError);
      _eventController.add(instanceId);
      return enrichedModels;
    } catch (e) {
      _logger.warning('Failed to refresh models for instance $instanceId: $e');
      final discoveryError = ProviderDiscoveryError.capture(
        e,
        endpoint: _modelsEndpoint(instance),
      );

      // Keep previous model ids but mark thinking controls unknown until a live
      // probe succeeds again (Task 43 Gate B).
      final cached = _repo.readModelCache(instanceId, 'models');
      final cachedModels = cached?['models'] as List<dynamic>?;
      if (cached != null && cachedModels != null && cachedModels.isNotEmpty) {
        final staleModels = cachedModels
            .map(
              (m) => ModelOption.fromJson(Map<String, dynamic>.from(m as Map)),
            )
            .toList(growable: false);
        final probeFailedModels = _thinkingAssembler.markProbeFailed(
          instance: instance,
          models: staleModels,
        );

        _repo.upsertModelCache(
          instanceId: instanceId,
          cacheKey: 'models',
          models: probeFailedModels.map((m) => m.toJson()).toList(),
          fetchedAt: cached['fetched_at'] != null
              ? DateTime.parse(cached['fetched_at'] as String)
              : DateTime.now(),
          source: 'cache_stale',
          configRevision: cached['config_revision'] as int? ?? configRev,
          credentialRevision: cached['credential_revision'] as int? ?? credRev,
          lastError: discoveryError.summary,
          lastErrorDetail: discoveryError.toJson(),
        );

        _applyDiscoveryOutcome(instanceId, discoveryError);
        return probeFailedModels;
      }

      _repo.upsertModelCache(
        instanceId: instanceId,
        cacheKey: 'models',
        models: const [],
        fetchedAt: DateTime.now(),
        source: 'failed',
        configRevision: configRev,
        credentialRevision: credRev,
        lastError: discoveryError.summary,
        lastErrorDetail: discoveryError.toJson(),
      );
      _applyDiscoveryOutcome(instanceId, discoveryError);
      rethrow;
    }
  }

  /// The models endpoint this instance's discovery probes, sanitized later by
  /// [ProviderDiscoveryError]. An unparseable base URL is not fatal here; the
  /// discovery failure itself already carries that cause.
  Uri? _modelsEndpoint(ProviderInstance instance) {
    final baseUrl = instance.effectiveBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) return null;
    try {
      return ProviderEndpointResolver.resolveModelsEndpoint(
        baseUrl,
        instance.protocol,
      );
    } catch (_) {
      return null;
    }
  }

  /// Persists the cause of one connection check (discovery or probe) on the
  /// stored row, so a demotion or a warning is explainable after a restart.
  ///
  /// Passing null clears it, which is what a passing probe does. The cached
  /// models and their verification state are never touched here.
  void recordVerificationCause(
    String instanceId,
    ProviderDiscoveryError? failure,
  ) {
    _repo.recordVerificationCause(
      instanceId: instanceId,
      cacheKey: 'models',
      lastError: failure?.summary,
      lastErrorDetail: failure?.toJson(),
    );
  }

  /// Applies the discovery result to the instance lifecycle when the
  /// composition root wired the owning service (issue 339): a rejected
  /// credential becomes `needs_auth`, and a verified list returns the instance
  /// to `ready` even when discovery ran in the background.
  void _applyDiscoveryOutcome(
    String instanceId,
    ProviderDiscoveryError? failure,
  ) {
    final instances = _instances;
    if (instances == null) return;
    instances.applyConnectionOutcome(
      instanceId,
      failure,
      credentialConfigured: _credentialConfigured?.call(instanceId) ?? true,
    );
  }

  void dispose() {
    _eventController.close();
  }
}
