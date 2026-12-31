import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/local_provider_routes.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_id.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_base.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_policy.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/base_anthropic_adapter.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/codex_responses_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/missing_provider_adapter.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/ollama_adapter.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/rate_limited_llm_adapter.dart';

/// Immutable identity of a routed LLM request: which provider instance, which
/// template, which protocol, which normalized base URL, which model, and revision.
/// Two turns with the same [RouteSignature] reuse the same cached [LLMAdapter];
/// different signatures build (and cache) distinct adapters, enabling concurrent
/// sessions with different providers (Plan 29 §9.1).
class RouteSignature {
  final String providerInstanceId;
  final String templateId;
  final String protocol;
  final String normalizedBaseUrl;
  final String modelId;
  final int configRevision;
  final int credentialRevision;

  /// Catalog-resolved per-model api mode (Task 120), frozen at resolution.
  /// `null` means the instance's configured wire; when set, [protocol] and
  /// [normalizedBaseUrl] are the model's catalog-declared wire as well.
  final String? apiMode;

  const RouteSignature({
    required this.providerInstanceId,
    required this.templateId,
    required this.protocol,
    required this.normalizedBaseUrl,
    required this.modelId,
    required this.configRevision,
    required this.credentialRevision,
    this.apiMode,
  });

  /// Composite cache key used by [AgentRuntimeService]. Deliberately excludes
  /// credentials so secrets never appear in cache keys or logs.
  String get cacheKey => '$providerInstanceId/$modelId';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RouteSignature &&
          runtimeType == other.runtimeType &&
          providerInstanceId == other.providerInstanceId &&
          templateId == other.templateId &&
          protocol == other.protocol &&
          normalizedBaseUrl == other.normalizedBaseUrl &&
          modelId == other.modelId &&
          configRevision == other.configRevision &&
          credentialRevision == other.credentialRevision &&
          apiMode == other.apiMode;

  @override
  int get hashCode => Object.hash(
    providerInstanceId,
    templateId,
    protocol,
    normalizedBaseUrl,
    modelId,
    configRevision,
    credentialRevision,
    apiMode,
  );

  @override
  String toString() =>
      'RouteSignature($cacheKey, template=$templateId, protocol=$protocol${apiMode == null ? '' : ', apiMode=$apiMode'}, configRev=$configRevision, credRev=$credentialRevision)';
}

/// Owns the composite-keyed [LLMAdapter] cache, replacing the previous
/// process-global singleton adapter. Switching provider/model is a cache
/// lookup/insert — no eviction, no restart, no global mutation — so multiple
/// sessions can use different providers concurrently with full isolation.
///
/// Adapters are built lazily from [RouteSignature] using the same factory
/// logic that lived in `di.dart`, but credentials are now resolved per-profile
/// via [Config.apiKeyFor]/[Config.baseUrlFor] and [ProviderCredentialResolver],
/// so a non-active provider gets its own key.
class AgentRuntimeService {
  final Map<RouteSignature, LLMAdapter> _adapters = {};
  final Map<String, RouteSignature> _sessionSignatures = {};
  final Config _config;
  final ModelsDevService? _modelsDevService;
  final ProviderCredentialResolver? _credentialResolver;
  final ProviderInstanceRepository _instanceRepo;
  final ProviderCredentialService? _credService;
  final ProviderRateLimiter? _rateLimiter;
  final RuntimeRecoveryService? _recoveryService;

  /// Plan 746a: per-ability state. A chat-off instance is refused here — the
  /// one funnel every route resolution passes through, so a pinned session
  /// route or a default fails closed and is never silently rerouted.
  late final ProviderAbilityService _abilities =
      _abilityServiceOverride ?? ProviderAbilityService(_instanceRepo);
  final ProviderAbilityService? _abilityServiceOverride;

  /// Optional adapter factory. Tests that prove provider admission wiring
  /// supply a counting adapter here instead of building a real HTTP client.
  final LLMAdapter Function(RouteSignature signature)? adapterFactory;

  AgentRuntimeService(
    this._config,
    this._instanceRepo, {
    ModelsDevService? modelsDevService,
    ProviderCredentialResolver? credentialResolver,
    ProviderCredentialService? credService,
    ProviderRateLimiter? rateLimiter,
    RuntimeRecoveryService? recoveryService,
    this.adapterFactory,
    ProviderAbilityService? abilityService,
  }) : _modelsDevService = modelsDevService,
       _credentialResolver = credentialResolver,
       _credService = credService,
       _rateLimiter = rateLimiter,
       _recoveryService = recoveryService,
       _abilityServiceOverride = abilityService;
  ProviderCredentialService? get credentialService => _credService;

  /// The catalog lookup dispatch reads; Zen decisions use the same evidence.
  ModelWireEntryLookup? get modelWireLookup => _modelsDevService?.modelEntrySync;

  /// Resolves the signature for a given provider instance (by UUID) and model.
  /// Fails closed with a clear error — no fallback to legacy env vars (Plan 29 §3.10).
  /// Resolves the route signature for [providerId]/[modelId].
  ///
  /// This is a chat route: a chat-off instance fails closed here (Plan 746a).
  RouteSignature resolveSignature({String? providerId, String? modelId}) =>
      _resolveSignature(providerId: providerId, modelId: modelId, chatOn: true);

  /// Resolves the route signature for a catalog/connection read.
  ///
  /// Loading the model list or verifying the connection is not a chat route, so
  /// a chat-off instance still resolves here; chat routes stay fail-closed
  /// through [resolveSignature] (Plan 746a).
  RouteSignature resolveCatalogSignature({
    String? providerId,
    String? modelId,
  }) => _resolveSignature(
    providerId: providerId,
    modelId: modelId,
    chatOn: false,
  );

  RouteSignature _resolveSignature({
    required String? providerId,
    required String? modelId,
    required bool chatOn,
  }) {
    ProviderInstance? instance;
    if (providerId != null && providerId.isNotEmpty) {
      instance = _instanceRepo.findById(providerId);
      if (instance == null) {
        throw StateError(
          'Provider instance not found for UUID: $providerId. '
          'Use a valid instance UUID or configure a default provider instance.',
        );
      }
    } else {
      // Fail closed: only an explicitly-set default instance is used for
      // implicit routing. We NEVER silently fall back to the first row —
      // that could route a request through an unrelated account (Plan 29
      // §3.10, criterion 13/24).
      instance = _instanceRepo.findDefault();
      if (instance == null) {
        throw StateError(
          'No default provider instance is set. '
          'Create a provider instance and mark one as default.',
        );
      }
    }

    if (chatOn) _abilities.assertChatEnabled(instance);

    final effModel = (modelId != null && modelId.isNotEmpty)
        ? modelId
        : instance.defaultModel;
    if (effModel == null || effModel.isEmpty) {
      throw StateError(
        'No model selected for provider instance "${instance.displayName}" (${instance.id}). '
        'Set a default model for the instance.',
      );
    }

    final normalizedModel = ProviderModelId.normalize(
      templateId: instance.templateId,
      protocol: instance.protocol,
      rawModelId: effModel,
    );

    final zen = ProviderZenPolicy.isZenProfile(instance.template);
    if (zen) {
      final instanceBase = instance.effectiveBaseUrl ?? '';
      if (!ProviderZenBase.isFixedInstanceBase(instanceBase)) {
        throw StateError(
          'OpenCode Zen uses the fixed base URL ${ProviderZenBase.baseUrl}; '
          'configure that address on the instance.',
        );
      }
      if (!chatOn) {
        // Catalog reads work before any model is chosen and never route
        // through a catalog wire or the one chat eligibility decision.
        return RouteSignature(
          providerInstanceId: instance.id,
          templateId: instance.templateId,
          protocol: instance.protocol,
          normalizedBaseUrl: ProviderEndpointResolver.normalizeBaseUrl(
            instanceBase,
          ),
          modelId: normalizedModel,
          configRevision: instance.configRevision,
          credentialRevision: instance.credentialRevision,
        );
      }
      final decision = ProviderZenPolicy.decide(
        template: instance.template,
        modelId: normalizedModel,
        lookup: _modelsDevService?.modelEntrySync,
      );
      if (!decision.allowed) {
        throw ProviderAbilityException(
          code: 'model_not_chat',
          message:
              'Model "$normalizedModel" cannot be used on OpenCode Zen: '
              '${decision.reason}.',
        );
      }
    }

    // Task 120: a model the catalog serves on another wire is frozen onto
    // that wire here; every other route keeps the configured wire and base.
    final wire = ProviderModelWire.resolve(
      instance,
      normalizedModel,
      lookup: _modelsDevService?.modelEntrySync,
    );
    if (zen && wire != null && !ProviderZenBase.isAllowedCatalogApi(wire.baseUrl)) {
      throw StateError(
        'OpenCode Zen refused a catalog base outside its fixed host.',
      );
    }
    final effBaseUrl = wire?.baseUrl ?? instance.effectiveBaseUrl ?? '';
    final normalizedUrl = ProviderEndpointResolver.normalizeBaseUrl(effBaseUrl);

    return RouteSignature(
      providerInstanceId: instance.id,
      templateId: instance.templateId,
      protocol: wire?.protocol ?? instance.protocol,
      normalizedBaseUrl: normalizedUrl,
      modelId: normalizedModel,
      configRevision: instance.configRevision,
      credentialRevision: instance.credentialRevision,
      apiMode: wire?.apiMode,
    );
  }

  /// Returns the cached adapter for [signature], building and caching it on
  /// miss. Throws on build failure without disturbing existing cache entries.
  LLMAdapter adapterFor(RouteSignature signature) {
    final cached = _adapters[signature];
    if (cached != null) {
      return cached;
    }
    final built = _buildAdapter(signature);
    _adapters[signature] = built;
    return built;
  }

  /// Plan 30: returns a turn-scoped adapter that wraps the cached adapter with
  /// a [RateLimitedLLMAdapter] whenever admission is wired, at any configured
  /// rate limit (including 0). The wrapper is wired to the
  /// [RuntimeRecoveryService] so a rate-limit wait parks the turn owner it was
  /// admitted under and broadcasts a `session.runtime_notice`, and to the
  /// session's cancel token so `session.runtime_stop` / provider change aborts
  /// the wait.
  ///
  /// The turn owner is the identity the caller already holds for this turn
  /// ([workItemId], [runId], [generation]). Without it the request still waits
  /// on the same limiter but never parks, wakes, or claims a turn.
  ///
  /// [compactionId] marks the one caller that is a standalone compaction: its
  /// reservation id owns the wait, its notice is attributed to that
  /// reservation and is not persisted, and its cancellation is the
  /// reservation scope alone. It is never inferred from a partial turn owner,
  /// so a run-scoped wait that is not a compaction keeps the session's stop
  /// token.
  ///
  /// When no rate limiter or recovery service is configured (e.g. isolated
  /// unit tests), this returns the raw cached adapter unchanged.
  LLMAdapter adapterForTurn(
    RouteSignature signature, {
    required String sessionId,
    String? requestId,
    String? runId,
    String? workItemId,
    int? generation,
    String? compactionId,
  }) {
    final inner = adapterFor(signature);
    final limiter = _rateLimiter;
    final recovery = _recoveryService;
    if (limiter == null || recovery == null) {
      return inner;
    }
    final owner = switch ((workItemId, runId, generation)) {
      (final String workItemId, final String runId, final int generation) => (
        workItemId: workItemId,
        runId: runId,
        generation: generation,
      ),
      _ => null,
    };
    // Resolve the instance to read its configured rate limit. The wrapper is
    // retained even at RPM 0: a durable provider usage-window hold is enforced
    // at admission regardless of local throughput, and the no-hold unlimited
    // fast path lives inside the wrapper.
    final instance = _instanceRepo.findById(signature.providerInstanceId);
    final rpm = instance?.requestsPerMinute ?? 0;
    return RateLimitedLLMAdapter(
      inner,
      providerInstanceId: signature.providerInstanceId,
      requestsPerMinute: rpm,
      limiter: limiter,
      // Cancellation is not ownership: an unowned request still observes the
      // session's stop/provider change, but never parks or wakes a turn.
      // A compaction wait is cancelled by its reservation scope alone.
      cancelToken: compactionId == null
          ? () => recovery.cancelToken(sessionId, runId: runId)
          : null,
      onRateLimited: owner == null && compactionId == null
          ? null
          : ({
              required providerInstanceId,
              required retryAfter,
              int? limit,
              DateTime? usageHoldUntil,
            }) => recovery.reportRateLimitWait(
              sessionId: sessionId,
              providerInstanceId: providerInstanceId,
              retryAfter: retryAfter,
              limit: limit,
              usageHoldUntil: usageHoldUntil,
              requestId: requestId,
              owner: owner,
              compactionId: compactionId,
            ),
      // The wait ended in-process: the exact parked owner is claimed back to
      // `resuming`; a refused claim cancels before the provider call.
      onWaitCompleted: owner == null
          ? null
          : () => recovery.completeRateLimitWait(
              sessionId: sessionId,
              owner: owner,
              requestId: requestId,
            ),
    );
  }

  /// Returns the adapter a background metadata request (a conversation title)
  /// must use: the same cached provider adapter, gated by the same per-instance
  /// [ProviderRateLimiter] permit as a turn so it can never jump the queue.
  ///
  /// It deliberately carries neither the turn's cancellation token nor its
  /// runtime-notice callback: a title must not be cancelled by the turn it runs
  /// beside, and must not publish rate-limit notices for it. It is still
  /// admitted through the limiter at RPM 0 so a durable provider usage hold
  /// also stops a title request. Without a limiter this returns the raw cached
  /// adapter.
  LLMAdapter titleAdapterFor(RouteSignature signature) {
    final inner = adapterFor(signature);
    final limiter = _rateLimiter;
    if (limiter == null) return inner;
    final rpm =
        _instanceRepo
            .findById(signature.providerInstanceId)
            ?.requestsPerMinute ??
        0;
    return RateLimitedLLMAdapter(
      inner,
      providerInstanceId: signature.providerInstanceId,
      requestsPerMinute: rpm,
      limiter: limiter,
    );
  }

  /// Returns the default adapter derived from the current default instance.
  LLMAdapter defaultAdapter() {
    try {
      return adapterFor(resolveSignature());
    } catch (error) {
      return missingProviderAdapter(error);
    }
  }

  /// Returns an adapter that fails lazily with a user-facing provider error
  /// instead of crashing dependency resolution or daemon startup.
  LLMAdapter missingProviderAdapter([Object? error]) {
    return MissingProviderAdapter(message: _missingProviderMessage(error));
  }

  /// Records the last signature used for a session (for metrics/observability
  /// only; routing is always derived from the message, not from this map).
  void rememberSessionSignature(String sessionId, RouteSignature signature) {
    _sessionSignatures[sessionId] = signature;
  }

  /// The last signature recorded for [sessionId], or null.
  RouteSignature? sessionSignature(String sessionId) =>
      _sessionSignatures[sessionId];

  /// Clears the entire adapter cache.
  void invalidate() {
    _adapters.clear();
  }

  /// Clears only the adapters whose provider instance matches [providerInstanceId].
  void invalidateProvider(String providerInstanceId) {
    _adapters.removeWhere(
      (sig, _) => sig.providerInstanceId == providerInstanceId,
    );
  }

  LLMAdapter _buildAdapter(RouteSignature signature) {
    final factory = adapterFactory;
    if (factory != null) return factory(signature);
    String? resolvedApiKey;
    if (_credService != null &&
        !signature.providerInstanceId.startsWith('fallback-')) {
      final rawSecret = _credService.rawForResolver(
        signature.providerInstanceId,
      );
      if (rawSecret != null) {
        resolvedApiKey = rawSecret.apiKey ?? rawSecret.accessToken;
      }
    }

    final registeredProfile = _profileForSignature(signature);
    final routeApiMode = signature.apiMode;
    final profile = routeApiMode == null
        ? registeredProfile
        : registeredProfile.withRouteWire(
            apiMode: routeApiMode,
            protocol: signature.protocol,
            baseUrl: signature.normalizedBaseUrl,
          );
    int? modelContextLimitLookup(String modelId) =>
        _catalogContextLimit(signature, modelId);

    if (_credentialResolver != null) {
      _credentialResolver.resolve(profile.name);
    }

    if (signature.protocol == ProviderProtocol.anthropicCompatible) {
      return BaseAnthropicAdapter(
        _config,
        profile,
        providerInstanceId: signature.providerInstanceId,
        modelContextLimitLookup: modelContextLimitLookup,
        baseUrlOverride: signature.normalizedBaseUrl,
        apiKeyOverride: resolvedApiKey,
        defaultModelOverride: signature.modelId,
      );
    } else {
      if (profile.apiMode == 'codex_responses') {
        return CodexResponsesAdapter(
          _config,
          profile,
          providerInstanceId: signature.providerInstanceId,
          modelsDevService: _modelsDevService,
          modelContextLimitLookup: modelContextLimitLookup,
          baseUrlOverride: signature.normalizedBaseUrl,
          apiKeyOverride: resolvedApiKey,
          defaultModelOverride: signature.modelId,
        );
      } else if (profile.apiMode == 'ollama') {
        return OllamaAdapter(
          _config,
          profile,
          providerInstanceId: signature.providerInstanceId,
          modelsDevService: _modelsDevService,
          modelContextLimitLookup: modelContextLimitLookup,
          baseUrlOverride: signature.normalizedBaseUrl,
          apiKeyOverride: resolvedApiKey,
          defaultModelOverride: signature.modelId,
        );
      } else {
        return BaseOpenAIAdapter(
          _config,
          profile,
          providerInstanceId: signature.providerInstanceId,
          modelsDevService: _modelsDevService,
          modelContextLimitLookup: modelContextLimitLookup,
          baseUrlOverride: signature.normalizedBaseUrl,
          apiKeyOverride: resolvedApiKey,
          defaultModelOverride: signature.modelId,
        );
      }
    }
  }

  /// The window to use when no adapter evidence resolved at all (the adapter
  /// threw, or no adapter exists): the global cap for a cloud route, the local
  /// fallback for a local/self-hosted route, and [unknownCloudFallback] only
  /// when the cap is disabled.
  ///
  /// This keeps manual compaction and overflow recovery inside the same window
  /// decision as normal turns instead of falling back to a literal.
  ///
  /// It runs on failure paths, so it never throws: a route that cannot even be
  /// resolved still gets the policy decision without route-local knowledge.
  ContextWindowResolution resolveUnresolvedContextWindow({
    required String? providerId,
    required String? modelId,
    required int unknownCloudFallback,
  }) {
    try {
      final signature = resolveSignature(
        providerId: providerId,
        modelId: modelId,
      );
      return _config.resolveContextWindow(
        modelId: signature.modelId,
        providerEvidence: null,
        localProvider: LocalProviderRoutes.isLocalRoute(
          templateId: signature.templateId,
          baseUrl: signature.normalizedBaseUrl,
        ),
        unknownCloudFallback: unknownCloudFallback,
      );
    } catch (_) {
      return _config.resolveContextWindow(
        modelId: modelId ?? '',
        providerEvidence: null,
        unknownCloudFallback: unknownCloudFallback,
      );
    }
  }

  int? _catalogContextLimit(RouteSignature signature, String rawModelId) {
    final cached = _instanceRepo.readModelCache(
      signature.providerInstanceId,
      'models',
    );
    if (cached == null ||
        cached['config_revision'] != signature.configRevision ||
        cached['credential_revision'] != signature.credentialRevision) {
      return null;
    }

    final requestedModel = ProviderModelId.normalize(
      templateId: signature.templateId,
      protocol: signature.protocol,
      rawModelId: rawModelId,
    ).toLowerCase();
    final models = cached['models'];
    if (requestedModel.isEmpty || models is! List) return null;

    for (final entry in models) {
      if (entry is! Map) continue;
      final cachedModel = ProviderModelId.normalize(
        templateId: signature.templateId,
        protocol: signature.protocol,
        rawModelId: entry['value']?.toString() ?? '',
      ).toLowerCase();
      if (cachedModel != requestedModel) continue;

      // The catalog stores the effective window plus the provider's raw value as
      // internal evidence. Evidence must be the raw value: resolving an already
      // capped number is how a second, competing window would appear.
      final rawWindow = entry['context_window_raw'];
      if (rawWindow is num && rawWindow > 0) {
        return rawWindow.toInt();
      }
      final contextWindow = entry['context_window'];
      if (contextWindow is num && contextWindow > 0) {
        return contextWindow.toInt();
      }
      return null;
    }
    return null;
  }

  ProviderProfile _profileForSignature(RouteSignature signature) {
    final registered = ProviderRegistry.findByNameOrAlias(signature.templateId);
    if (registered == null) {
      return ProviderProfile(
        name: signature.templateId,
        displayName: 'Custom Provider',
        authType: 'api_key',
        authFlow: 'custom_endpoint',
        apiMode: signature.protocol == ProviderProtocol.anthropicCompatible
            ? 'anthropic_messages'
            : 'chat_completions',
        protocol: signature.protocol,
        fallbackModels:
            signature.protocol == ProviderProtocol.anthropicCompatible
            ? (ProviderRegistry.findByNameOrAlias(
                    'anthropic',
                  )?.fallbackModels ??
                  const [])
            : const [],
      );
    }

    if (!registered.isCustom) {
      return registered;
    }

    return ProviderProfile(
      name: registered.name,
      displayName: registered.displayName,
      description: registered.description,
      defaultBaseUrl: registered.defaultBaseUrl,
      envApiKeyName: registered.envApiKeyName,
      envModelName: registered.envModelName,
      envBaseUrlName: registered.envBaseUrlName,
      defaultHeaders: registered.defaultHeaders,
      authType: registered.authType,
      authFlow: registered.authFlow,
      apiMode: signature.protocol == ProviderProtocol.anthropicCompatible
          ? 'anthropic_messages'
          : 'chat_completions',
      aliases: registered.aliases,
      fallbackModels: signature.protocol == ProviderProtocol.anthropicCompatible
          ? (ProviderRegistry.findByNameOrAlias('anthropic')?.fallbackModels ??
                const [])
          : registered.fallbackModels,
      docsUrl: registered.docsUrl,
      supportsModelFetch: registered.supportsModelFetch,
      disconnectable: registered.disconnectable,
      protocol: signature.protocol,
      apiKeyRequirement: registered.apiKeyRequirement,
      authMethods: registered.authMethods,
      supportsMultipleInstances: registered.supportsMultipleInstances,
      defaultRequestsPerMinute: registered.defaultRequestsPerMinute,
    );
  }

  String _missingProviderMessage(Object? error) {
    if (error == null) {
      return 'No ready provider is configured for this device. Open Provider Setup or skip setup for now.';
    }
    // A typed ability refusal already carries the sentence a person reads;
    // never show its class name or internal error code.
    final message = (error is ProviderAbilityException
            ? error.message
            : error.toString())
        .trim();
    if (message.isEmpty) {
      return 'No ready provider is configured for this device. Open Provider Setup or skip setup for now.';
    }
    return message;
  }
}
