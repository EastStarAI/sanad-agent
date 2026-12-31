import '../config.dart';
import 'provider_abilities.dart';
import 'provider_ability_service.dart';
import 'provider_credential_service.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_protocol_constants.dart';

/// Decides which Serper key a web search uses, on every read (Plan 746d).
///
/// Order: the process environment override, the key of a stored Serper
/// connection whose search ability is on, then the `.env` key of the device
/// settings. Nothing is copied, moved or deleted between them.
class SerperSearchKey {
  SerperSearchKey(this._config, this._repository, this._credentials);

  final Config _config;
  final ProviderInstanceRepository _repository;
  final ProviderCredentialService _credentials;
  late final _abilities = ProviderAbilityService(_repository);

  /// The effective key (empty when there is none) and the connection that
  /// supplies it, or null for the override and the `.env` key.
  ({String key, ProviderInstance? connection}) resolve() {
    if (!_config.isProcessManaged('SERPER_API_KEY')) {
      for (final instance in _repository.findByTemplate(
        serperSearchTemplateId,
      )) {
        final searchOn = _abilities
            .statesFor(instance)
            .any((s) => s.ability == ProviderAbility.search && s.enabled);
        if (!searchOn) continue;
        final key =
            _credentials.rawForResolver(instance.id)?.apiKey?.trim() ?? '';
        if (key.isNotEmpty) return (key: key, connection: instance);
      }
    }
    return (key: _config.serperApiKey, connection: null);
  }
}
