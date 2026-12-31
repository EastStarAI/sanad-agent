import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_capability_assembler.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_cache_resolver.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';

/// Resolved provider and model identities ready for gateway transmission.
class ResolvedModelProvider {
  final String providerId;
  final String providerName;
  final String modelName;

  /// Thinking level the turn carries. Null keeps the route's provider default,
  /// which is what an untouched app conversation sends.
  final String? thinkingMode;

  const ResolvedModelProvider({
    required this.providerId,
    required this.providerName,
    required this.modelName,
    this.thinkingMode,
  });

  @override
  String toString() => '$providerName ($providerId) : $modelName';
}

/// Result of model and provider resolution.
class ModelProviderResolutionResult {
  final ResolvedModelProvider? resolved;
  final String? errorMessage;
  final String? hintMessage;

  bool get isSuccess => resolved != null;

  const ModelProviderResolutionResult.success(this.resolved)
    : errorMessage = null,
      hintMessage = null;

  const ModelProviderResolutionResult.failure({
    required this.errorMessage,
    this.hintMessage,
  }) : resolved = null;
}

/// Centralized resolver for AI providers and models across all CLI entry points.
///
/// Follows DRY and ensures predictable provider routing:
/// 1. Accepts human-friendly names (e.g. 'ChatGPT', 'OpenCode Go', 'openai-codex') or UUIDs.
/// 2. If no provider specified, defaults to current active session provider or default configured provider.
/// 3. Validates that the requested model belongs to the target provider.
/// 4. If model belongs to a different provider, fails cleanly with an actionable hint instead of guessing.
class ModelProviderResolver {
  final ProviderInstanceRepository? _repositoryOverride;
  final bool allowFallback;

  const ModelProviderResolver({
    ProviderInstanceRepository? repositoryOverride,
    this.allowFallback = false,
  }) : _repositoryOverride = repositoryOverride;

  /// Resolves the provider and model according to explicit user flags and system defaults.
  ModelProviderResolutionResult resolve({
    String? requestedModel,
    String? requestedProvider,
    String? activeSessionProviderId,
    String? activeSessionModel,
  }) {
    final stateHome = getSanadStateHome();
    final dbFile = File(p.join(stateHome, 'state.db'));

    AgentStateDatabase? db;
    try {
      final ProviderInstanceRepository repo;
      if (_repositoryOverride != null) {
        repo = _repositoryOverride;
      } else if (dbFile.existsSync()) {
        db = AgentStateDatabase.atPath(stateHome);
        repo = ProviderInstanceRepository(db);
      } else {
        if (!allowFallback) {
          return const ModelProviderResolutionResult.failure(
            errorMessage: 'No AI providers configured.',
            hintMessage:
                'Run "sanad setup" to add and configure an AI provider.',
          );
        }
        // Injected test paths keep the default/default pass-through.
        final effModel = requestedModel?.trim().isNotEmpty == true
            ? requestedModel!.trim()
            : (activeSessionModel?.trim().isNotEmpty == true
                  ? activeSessionModel!.trim()
                  : 'default');
        final effProv = requestedProvider?.trim().isNotEmpty == true
            ? requestedProvider!.trim()
            : (activeSessionProviderId?.trim().isNotEmpty == true
                  ? activeSessionProviderId!.trim()
                  : 'default');
        return ModelProviderResolutionResult.success(
          ResolvedModelProvider(
            providerId: effProv,
            providerName: effProv,
            modelName: effModel,
          ),
        );
      }

      final instances = repo.findAll();
      if (instances.isEmpty) {
        if (allowFallback) {
          final fallbackProvider = requestedProvider?.trim().isNotEmpty == true
              ? requestedProvider!.trim()
              : (activeSessionProviderId?.trim().isNotEmpty == true
                    ? activeSessionProviderId!.trim()
                    : 'default');
          final fallbackModel = requestedModel?.trim().isNotEmpty == true
              ? requestedModel!.trim()
              : (activeSessionModel?.trim().isNotEmpty == true
                    ? activeSessionModel!.trim()
                    : 'default');
          return ModelProviderResolutionResult.success(
            ResolvedModelProvider(
              providerId: fallbackProvider,
              providerName: fallbackProvider,
              modelName: fallbackModel,
            ),
          );
        }
        return const ModelProviderResolutionResult.failure(
          errorMessage: 'No AI providers configured.',
          hintMessage: 'Run "sanad setup" to add and configure an AI provider.',
        );
      }

      // 1. Resolve the target provider on its own: an explicit flag, then a
      // pinned session's provider, then the route a new conversation uses.
      ProviderInstance? targetProvider;
      String? ownerModel;
      String? ownerThinkingMode;
      final requestedProviderName = requestedProvider?.trim() ?? '';
      if (requestedProviderName.isNotEmpty) {
        final query = requestedProviderName.toLowerCase();
        // Review 1281 after-merge: chat choices only; a transcription-only
        // connection stays in the `setup list` inventory, never here.
        for (final inst in instances.where((i) => i.declaresChat)) {
          if (inst.displayName.toLowerCase() == query ||
              inst.templateId.toLowerCase() == query ||
              inst.id.toLowerCase() == query) {
            targetProvider = inst;
            break;
          }
        }
        if (targetProvider == null && !allowFallback) {
          final availableNames = instances
              .where((i) => i.declaresChat)
              .map((i) => '"${i.displayName}"')
              .join(', ');
          return ModelProviderResolutionResult.failure(
            errorMessage: 'Provider "$requestedProvider" not found.',
            hintMessage: 'Configured providers: [$availableNames]',
          );
        }
      } else {
        if (activeSessionProviderId != null) {
          for (final inst in instances.where((i) => i.declaresChat)) {
            if (inst.id == activeSessionProviderId) {
              targetProvider = inst;
              break;
            }
          }
        }
        if (targetProvider == null) {
          // The same route a new app conversation starts on, including the
          // thinking level that route resolves to. A Home with a default
          // instance but no selected model still names the provider, so a lone
          // --model can resolve against it.
          final owner = ProviderReadinessService.newConversationRoute(
            repo,
            thinking: _thinkingSelectionFor(repo),
          );
          if (owner != null) {
            targetProvider = owner.provider;
            ownerModel = owner.model;
            ownerThinkingMode = owner.thinkingMode;
          } else {
            targetProvider = ProviderReadinessService.defaultInstance(repo);
          }
        }
      }

      if (targetProvider == null) {
        if (!allowFallback) {
          return const ModelProviderResolutionResult.failure(
            errorMessage: 'No default provider instance is set.',
            hintMessage:
                'Create a provider instance and mark one as default, or pass '
                '--provider/--model.',
          );
        }
        final fallbackProvider =
            activeSessionProviderId?.trim().isNotEmpty == true
            ? activeSessionProviderId!.trim()
            : (requestedProviderName.isNotEmpty
                  ? requestedProviderName
                  : 'default');
        final fallbackModel = requestedModel?.trim().isNotEmpty == true
            ? requestedModel!.trim()
            : (activeSessionModel?.trim().isNotEmpty == true
                  ? activeSessionModel!.trim()
                  : 'default');
        return ModelProviderResolutionResult.success(
          ResolvedModelProvider(
            providerId: fallbackProvider,
            providerName: fallbackProvider,
            modelName: fallbackModel,
          ),
        );
      }

      // 2. Resolve the target model on its own: an explicit flag, then the
      // pinned session's model, then the provider's selected model.
      final trimmedModel = requestedModel?.trim() ?? '';
      if (trimmedModel.isEmpty) {
        final sessionModel = activeSessionModel?.trim();
        final effectiveModel =
            (sessionModel != null &&
                sessionModel.isNotEmpty &&
                _isModelAvailable(targetProvider, sessionModel, repo))
            ? sessionModel
            : (ownerModel ??
                  ProviderReadinessService.selectedModelOf(targetProvider));

        if (effectiveModel == null) {
          if (!allowFallback) {
            return ModelProviderResolutionResult.failure(
              errorMessage:
                  'No model is selected for provider "${targetProvider.displayName}".',
              hintMessage:
                  'Select a model in Sanad, run "sanad setup", or pass --model.',
            );
          }
          return ModelProviderResolutionResult.success(
            ResolvedModelProvider(
              providerId: targetProvider.id,
              providerName: targetProvider.displayName,
              modelName: 'default',
            ),
          );
        }

        return ModelProviderResolutionResult.success(
          ResolvedModelProvider(
            providerId: targetProvider.id,
            providerName: targetProvider.displayName,
            modelName: effectiveModel,
            // The route's thinking belongs to the route's model; a pinned
            // session model keeps the daemon's stored mode.
            thinkingMode: effectiveModel == ownerModel
                ? ownerThinkingMode
                : null,
          ),
        );
      }

      // 3. Verify Model Availability on Target Provider
      if (_isModelAvailable(targetProvider, trimmedModel, repo)) {
        return ModelProviderResolutionResult.success(
          ResolvedModelProvider(
            providerId: targetProvider.id,
            providerName: targetProvider.displayName,
            modelName: trimmedModel,
          ),
        );
      }

      // 4. Model not in target provider: Search where it exists to guide the user
      final providersWithModel = <ProviderInstance>[];
      for (final inst in instances) {
        if (inst.id != targetProvider.id &&
            _isModelAvailable(inst, trimmedModel, repo)) {
          providersWithModel.add(inst);
        }
      }

      if (allowFallback) {
        return ModelProviderResolutionResult.success(
          ResolvedModelProvider(
            providerId: targetProvider.id,
            providerName: targetProvider.displayName,
            modelName: trimmedModel,
          ),
        );
      }

      if (providersWithModel.isNotEmpty) {
        final matchingNames = providersWithModel
            .map((p) => '"${p.displayName}"')
            .join(', ');
        final recommendedProvider = providersWithModel.first.displayName;
        return ModelProviderResolutionResult.failure(
          errorMessage:
              'Model "$trimmedModel" is not available under provider "${targetProvider.displayName}".',
          hintMessage:
              'Model "$trimmedModel" is available under: [$matchingNames].\n'
              'To use it, specify:\n'
              '  --provider "$recommendedProvider" --model "$trimmedModel"',
        );
      }

      return ModelProviderResolutionResult.failure(
        errorMessage:
            'Model "$trimmedModel" was not found in any configured provider.',
        hintMessage: 'Run "sanad models" to view all available models.',
      );
    } catch (e) {
      return ModelProviderResolutionResult.failure(
        errorMessage: 'Failed to resolve model and provider: $e',
      );
    } finally {
      db?.dispose();
    }
  }

  /// Resolves the route for a turn, honoring the stored route of a pinned
  /// session.
  ///
  /// A pinned [sessionId] already owns its route: for every dimension the
  /// caller did not pass explicitly, the stored session route seeds the
  /// resolver. A stored route that cannot be honored is a failure naming it,
  /// never a silent switch to the Home default; thinking mode is not resolved
  /// here, so the daemon keeps the session's mode. Without a pinned session
  /// this is [resolve].
  ModelProviderResolutionResult resolveForSession({
    String? sessionId,
    String? requestedModel,
    String? requestedProvider,
  }) {
    final pinnedSessionId = sessionId?.trim() ?? '';
    final hasProvider = requestedProvider?.trim().isNotEmpty == true;
    final hasModel = requestedModel?.trim().isNotEmpty == true;
    if (pinnedSessionId.isEmpty || (hasProvider && hasModel)) {
      return resolve(
        requestedModel: requestedModel,
        requestedProvider: requestedProvider,
      );
    }

    final stateHome = getSanadStateHome();
    String? sessionProviderId;
    String? sessionModel;
    AgentStateDatabase? db;
    try {
      if (File(p.join(stateHome, 'state.db')).existsSync()) {
        db = AgentStateDatabase.atPath(stateHome);
        final record = SessionRepository(db).getSessionRecord(pinnedSessionId);
        sessionProviderId = record?.providerId;
        sessionModel = record?.model;
      }
    } catch (e) {
      return ModelProviderResolutionResult.failure(
        errorMessage:
            'Failed to read the stored route of session "$pinnedSessionId": $e',
        hintMessage: 'Pass --provider/--model to choose a route explicitly.',
      );
    } finally {
      db?.dispose();
    }

    final resolution = resolve(
      requestedModel: requestedModel,
      requestedProvider: requestedProvider,
      activeSessionProviderId: hasProvider ? null : sessionProviderId,
      activeSessionModel: hasModel ? null : sessionModel,
    );
    if (!resolution.isSuccess) return resolution;

    final resolved = resolution.resolved!;
    final storedProvider = sessionProviderId?.trim();
    if (!hasProvider &&
        storedProvider != null &&
        storedProvider.isNotEmpty &&
        resolved.providerId != storedProvider) {
      return ModelProviderResolutionResult.failure(
        errorMessage:
            'The stored route of session "$pinnedSessionId" names provider '
            '"$storedProvider", which is no longer configured.',
        hintMessage:
            'Pass --provider/--model to switch this session explicitly, or '
            'restore the provider.',
      );
    }
    final storedModel = sessionModel?.trim();
    if (!hasModel &&
        storedModel != null &&
        storedModel.isNotEmpty &&
        resolved.modelName.toLowerCase() != storedModel.toLowerCase()) {
      return ModelProviderResolutionResult.failure(
        errorMessage:
            'The stored route of session "$pinnedSessionId" names model '
            '"$storedModel", which is not available on provider '
            '"${resolved.providerName}".',
        hintMessage: 'Pass --model to switch this session explicitly.',
      );
    }
    return resolution;
  }

  /// The thinking answer for a route, resolved by the same rules the app
  /// uses: cached capability metadata first, then the provider's policy.
  ThinkingSelectionResolver _thinkingSelectionFor(
    ProviderInstanceRepository repo,
  ) {
    final registry = buildProviderThinkingRegistry();
    return ThinkingSelectionResolver(
      instances: repo,
      cacheResolver: ThinkingControlCacheResolver(repo),
      assembler: ThinkingCapabilityAssembler(
        registry,
        Config(),
        ModelsDevService().modelEntrySync,
      ),
      registry: registry,
    );
  }

  /// Checks if [modelName] is available in [instance], either as default or in model cache.
  bool _isModelAvailable(
    ProviderInstance instance,
    String modelName,
    ProviderInstanceRepository repo,
  ) {
    if (instance.defaultModel != null &&
        instance.defaultModel!.toLowerCase() == modelName.toLowerCase()) {
      return true;
    }

    final cache =
        repo.readModelCache(instance.id, 'models') ??
        repo.readModelCache(instance.id, 'all') ??
        repo.readModelCache(instance.id, 'default');

    if (cache != null && cache['models'] is List) {
      for (final m in cache['models'] as List) {
        if (m is Map) {
          final val = m['value'] ?? m['id'] ?? m['name'] ?? '';
          if (val.toString().toLowerCase() == modelName.toLowerCase()) {
            return true;
          }
        } else if (m.toString().toLowerCase() == modelName.toLowerCase()) {
          return true;
        }
      }
    }

    return false;
  }
}
