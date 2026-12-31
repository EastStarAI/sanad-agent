import 'package:sanad_agent/core/provider_runtime/provider_discovery_error.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_errors.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';

/// Lightweight readiness result returned by `setup_status` / `runtime_check`.
class ProviderReadiness {
  /// Whether any provider is configured at all.
  final bool hasProvider;

  /// Whether the runtime can resolve a usable credential + model right now.
  final bool runtimeReady;

  /// Active provider instance id (UUID).
  final String? activeProvider;

  /// Active model name, if any.
  final String? activeModel;

  /// Why the runtime is not ready, when [runtimeReady] is false.
  final String? reason;

  /// Sanitized cause of the last failed model discovery for the instance this
  /// readiness verdict is about, when it is the reason the instance is not
  /// ready (issue 339).
  final ProviderDiscoveryError? discoveryError;

  ProviderReadiness({
    required this.hasProvider,
    required this.runtimeReady,
    this.activeProvider,
    this.activeModel,
    this.reason,
    this.discoveryError,
  });

  /// Stable wire shape: every additive nullable field is present as null when
  /// it has no value, so a JSON consumer never guards a missing key
  /// (issue 339 review 2).
  Map<String, dynamic> toMap() => {
    'has_provider': hasProvider,
    'runtime_ready': runtimeReady,
    'active_provider': activeProvider,
    'active_model': activeModel,
    'reason': reason,
    'discovery_error': discoveryError?.toMap(),
    // Task 794 repair: advertised on every readiness read this build
    // answers, so a Client can detect atomic chat-default support BEFORE
    // sending any write. An older Agent omits the key entirely.
    'supports_atomic_chat_default': true,
  };
}

/// The route a new conversation starts on, as the Agent side can know it.
///
/// [thinkingMode] is the level the turn carries: null means the route's
/// provider default (no thinking field). The Client restores its last used
/// level from Client state; that choice is not Agent state, so the Agent-side
/// fallback leaves the route default, exactly as an untouched app conversation.
class NewConversationRoute {
  final ProviderInstance provider;
  final String model;
  final String? thinkingMode;

  const NewConversationRoute({
    required this.provider,
    required this.model,
    this.thinkingMode,
  });
}

/// Implements the readiness gate using the Plan 29 provider instance model.
///
/// `setupStatus` checks metadata and model via [ProviderInstanceRepository].
/// `runtimeCheck` additionally resolves credentials through [SecretStore] to
/// catch expired OAuth tokens and missing API keys.
class ProviderReadinessService {
  final ProviderInstanceRepository _repo;
  final SecretStore _secretStore;

  ProviderReadinessService(this._repo, this._secretStore);

  /// Plan 746a: a chat-off instance is never a usable chat default.
  late final ProviderAbilityService _abilities = ProviderAbilityService(_repo);

  /// The default instance only. Never silently selects the first row when no
  /// default is set — fail-closed so readiness surfaces the missing default
  /// explicitly (Plan 29 §3.10, criterion 24/25).
  ProviderInstance? _resolveInstance() {
    final instance = _repo.findDefault();
    // Task 1277: a transcription-only connection (a template declaring no
    // chat) is never the chat provider, so a Home with only Deepgram
    // connected still reads as having no chat provider here. A chat-off
    // row on a chat template keeps its chat-off readiness answer below.
    if (instance == null || !instance.declaresChat) return null;
    return instance;
  }

  /// The model selected for [instance] in this Home: its stored default model,
  /// never the first entry of a cached model list.
  ///
  /// This is the one source a new conversation's model comes from; the CLI's
  /// implicit route reads it through the same owner instead of guessing.
  static String? selectedModelOf(ProviderInstance instance) {
    final model = instance.defaultModel?.trim();
    return (model == null || model.isEmpty) ? null : model;
  }

  /// The single chat default, or null. Never the first row, and never a
  /// chat-off instance.
  static ProviderInstance? defaultInstance(
    ProviderInstanceRepository repository,
  ) => ProviderAbilityService(repository).chatDefault();

  /// The route a conversation starts on for [instance]: its selected model
  /// and, when [thinking] is supplied, the level the route advertises as its
  /// default. Returns null when no model is selected.
  ///
  /// This is the one decision shared by app-facing readiness and the CLI, so
  /// both read the same provider, model and thinking answer.
  static NewConversationRoute? routeFor(
    ProviderInstance instance, {
    ThinkingSelectionResolver? thinking,
  }) {
    final model = selectedModelOf(instance);
    if (model == null) return null;
    String? thinkingMode;
    if (thinking != null) {
      try {
        final descriptor = thinking
            .resolve(
              providerInstanceId: instance.id,
              modelId: model,
              selectionId: null,
            )
            .descriptor;
        thinkingMode = descriptor.containsOptionId(descriptor.defaultOptionId)
            ? descriptor.defaultOptionId
            : null;
      } on ThinkingSelectionException {
        thinkingMode = null;
      }
    }
    return NewConversationRoute(
      provider: instance,
      model: model,
      thinkingMode: thinkingMode,
    );
  }

  /// The route a new conversation starts on: the default instance, its
  /// selected model, and the thinking level the turn carries. Returns null
  /// when the Home has no default instance or no selected model; callers must
  /// fail plainly instead of guessing another row or a cached model.
  static NewConversationRoute? newConversationRoute(
    ProviderInstanceRepository repository, {
    ThinkingSelectionResolver? thinking,
  }) {
    final instance = defaultInstance(repository);
    if (instance == null) return null;
    return routeFor(instance, thinking: thinking);
  }

  /// Storage-only readiness: checks for a default or any instance with
  /// a resolved model and basic credential check.
  ProviderReadiness setupStatus() {
    final defaultInst = _resolveInstance();
    if (defaultInst == null) {
      return ProviderReadiness(
        hasProvider: false,
        runtimeReady: false,
        reason: 'No provider instance is configured.',
      );
    }
    return _storageReadiness(defaultInst);
  }

  /// The storage half of the readiness decision for one [instance]: chat
  /// enabled, a selected model, and the effective discovery status with the
  /// credential summary's sign-in state.
  ProviderReadiness _storageReadiness(ProviderInstance instance) {
    if (!_abilities.chatEnabled(instance.id)) {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        activeModel: selectedModelOf(instance),
        reason: 'Chat is turned off for the active provider.',
      );
    }
    final model = routeFor(instance)?.model;
    if (model == null) {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        reason: 'No model is selected for the active provider.',
      );
    }
    final summary = _secretStore.summary(instance.id);
    // The typed projection repairs a legacy row and owns the effective status
    // for this read, so readiness never reports `runtime_ready` beside a
    // definitive cause (issue 339 review 3).
    final discovery = ProviderDiscoveryProjection.of(_repo, instance);
    final status = discovery.statusOf(instance);
    if (status == InstanceStatus.needsAuth ||
        summary.status == 'relogin_required') {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        activeModel: model,
        // Readiness text names no account: the label belongs only to the
        // provider list projection, never to a reason a test result carries.
        reason: summary.status == 'relogin_required'
            ? 'Sign in required.'
            : 'Credential missing or expired.',
      );
    }
    return ProviderReadiness(
      hasProvider: true,
      runtimeReady: status == InstanceStatus.ready,
      activeProvider: instance.id,
      activeModel: model,
      reason: status != InstanceStatus.ready
          ? _incompleteReason(instance)
          : null,
      discoveryError: status != InstanceStatus.ready ? discovery.error : null,
    );
  }

  /// The full runtime decision for one [instance]: the storage checks plus
  /// the credential resolution [runtimeCheck] performs, so a stored `ready`
  /// row whose credential now needs a sign-in or is missing reads not ready.
  /// This is the one per-instance answer chat replacement admission and the
  /// picker projection share.
  ProviderReadiness runtimeReadinessOf(ProviderInstance instance) {
    final storage = _storageReadiness(instance);
    if (!storage.runtimeReady) return storage;

    final summary = _secretStore.summary(instance.id);
    if (_isApiKeyRequired(instance) && !summary.configured) {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        activeModel: storage.activeModel,
        reason: 'API key is required but not configured.',
      );
    }
    if (summary.reloginRequired) {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        activeModel: storage.activeModel,
        reason: 'Sign in required for the active provider.',
      );
    }
    if (instance.status != InstanceStatus.ready) {
      return ProviderReadiness(
        hasProvider: true,
        runtimeReady: false,
        activeProvider: instance.id,
        activeModel: storage.activeModel,
        reason: _incompleteReason(instance),
        discoveryError: _discoveryErrorOf(instance),
      );
    }
    return ProviderReadiness(
      hasProvider: true,
      runtimeReady: true,
      activeProvider: instance.id,
      activeModel: storage.activeModel,
    );
  }

  /// Why a stored-but-not-ready instance is not ready. A failed model discovery
  /// names its own sanitized cause instead of exposing the bare status name
  /// (issue 339), so a rejected credential is distinguishable from an instance
  /// that was never configured.
  String _incompleteReason(ProviderInstance instance) =>
      _discoveryErrorOf(instance)?.summary ??
      'Instance status: ${instance.status}';

  ProviderDiscoveryError? _discoveryErrorOf(ProviderInstance instance) =>
      ProviderDiscoveryProjection.of(_repo, instance).error;

  /// Deeper runtime check that resolves credentials via SecretStore.
  ProviderReadiness runtimeCheck() {
    final setup = setupStatus();
    if (!setup.hasProvider || !setup.runtimeReady) return setup;

    final inst = _repo.findById(setup.activeProvider ?? '');
    if (inst == null) {
      return ProviderReadiness(
        hasProvider: false,
        runtimeReady: false,
        reason: 'Provider instance not found.',
      );
    }
    return runtimeReadinessOf(inst);
  }

  bool _isApiKeyRequired(ProviderInstance inst) {
    final template = inst.template;
    if (template == null) return inst.authMethod == ProviderAuthMethod.apiKey;
    return template.apiKeyRequirement == ApiKeyRequirement.required;
  }
}
