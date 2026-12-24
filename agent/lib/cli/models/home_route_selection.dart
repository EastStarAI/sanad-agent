import 'package:sanad_agent/cli/models/provider_selector.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';

/// The one owner of the route a turn takes when the caller passed no provider
/// or model.
///
/// It reads, in order:
/// 1. the Home's saved selection (`ACTIVE_PROVIDER` plus the provider's model
///    key or `LLM_MODEL`), when it names exactly one configured instance;
/// 2. the default provider instance's selected model, the same source the
///    app's new conversation reads through `ProviderReadinessService`;
/// and otherwise reports a plain error. It never guesses from the first
/// provider row or the first cached model.
class HomeRouteSelection {
  final ProviderInstance? provider;
  final String? model;
  final String? error;

  const HomeRouteSelection._({this.provider, this.model, this.error});

  bool get isResolved => provider != null && (model ?? '').isNotEmpty;

  static HomeRouteSelection resolve({
    required ProviderInstanceRepository repository,
    EnvFileService? env,
  }) {
    final envFile = env ?? EnvFileService();
    final instances = repository.findAll();
    final activeProvider = envFile.get('ACTIVE_PROVIDER').trim();

    if (activeProvider.isNotEmpty) {
      final selector = ProviderSelector.resolve(instances, activeProvider);
      if (selector is ProviderSelectorMatch) {
        final instance = selector.instance;
        final model =
            _savedModel(envFile, activeProvider) ??
            ProviderReadinessService.selectedModelOf(instance);
        if (model != null) {
          return HomeRouteSelection._(provider: instance, model: model);
        }
        return HomeRouteSelection._(
          error:
              'No model is selected for provider "${instance.displayName}".',
        );
      }
      if (selector is ProviderSelectorAmbiguous) {
        return HomeRouteSelection._(
          error:
              'Provider "$activeProvider" selected in this Sanad Home matches '
              'more than one provider instance.',
        );
      }
      return HomeRouteSelection._(
        error:
            'The provider "$activeProvider" selected in this Sanad Home is not '
            'configured.',
      );
    }

    final defaultInstance = repository.findDefault();
    if (defaultInstance == null) {
      return const HomeRouteSelection._(
        error: 'No default provider instance is set.',
      );
    }
    final model = ProviderReadinessService.selectedModelOf(defaultInstance);
    if (model == null) {
      return HomeRouteSelection._(
        error: 'No model is selected for provider "${defaultInstance.displayName}".',
      );
    }
    return HomeRouteSelection._(provider: defaultInstance, model: model);
  }

  static String? _savedModel(EnvFileService env, String activeProvider) {
    final profile = ProviderRegistry.findByNameOrAlias(activeProvider);
    if (profile?.envModelName != null) {
      final specific = env.get(profile!.envModelName!).trim();
      if (specific.isNotEmpty) return specific;
    }
    final generic = env.get('LLM_MODEL').trim();
    return generic.isEmpty ? null : generic;
  }
}
