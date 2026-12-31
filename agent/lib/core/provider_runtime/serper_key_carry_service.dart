import 'dart:convert';

import 'package:logging/logging.dart';

import '../../engine/adapters/provider_registry.dart';
import '../config.dart';
import '../sanad_home/sanad_home_bootstrap.dart';
import 'env_file_service.dart';
import 'provider_credential_service.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_instance_service.dart';
import 'provider_protocol_constants.dart';
import 'secret_store.dart';
import 'serper_search_key.dart';

/// What one carry attempt did.
enum SerperKeyCarryOutcome {
  /// The legacy key was stored into a new, verified Serper connection.
  carried,

  /// The carry was already complete, or a verified connection already exists.
  alreadyComplete,

  /// The Home has no legacy key, so the keyless default stays in effect.
  nothingToCarry,

  /// A nonempty process environment override owns the key; nothing is copied.
  externallyManaged,

  /// The carry failed; the legacy `.env` path stays in use and the next start
  /// retries.
  failed,
}

/// Plan 746d G1: moves the existing `.env` `SERPER_API_KEY` once into a Serper
/// provider connection whose credential lives in the secret owner.
///
/// The legacy value is read where it lives today and stays readable so an
/// older Agent and a downgrade keep working. The stored credential is read
/// back before the carry is marked complete; a failed carry removes the
/// partial connection so today's search path keeps working and nothing is
/// lost. A completed carry writes no secret to the marker.
class SerperKeyCarryService {
  SerperKeyCarryService({
    required Config config,
    required EnvFileService envFile,
    required ProviderInstanceRepository repository,
    required ProviderInstanceService instances,
    required ProviderCredentialService credentials,
    required SecretStore secrets,
  }) : _config = config,
       _envFile = envFile,
       _repository = repository,
       _instances = instances,
       _credentials = credentials,
       _secrets = secrets;

  /// Home marker recording that the one-time carry completed.
  static const String markerFileName = 'serper_key_carry.json';

  final _logger = Logger('SerperKeyCarry');
  final Config _config;
  final EnvFileService _envFile;
  final ProviderInstanceRepository _repository;
  final ProviderInstanceService _instances;
  final ProviderCredentialService _credentials;
  final SecretStore _secrets;

  Future<SerperKeyCarryOutcome> run() async {
    try {
      if (_markerComplete()) return SerperKeyCarryOutcome.alreadyComplete;
      if (_config.isProcessManaged(serperLegacyApiKeyName)) {
        return SerperKeyCarryOutcome.externallyManaged;
      }
      final legacyKey = _envFile.get(serperLegacyApiKeyName).trim();
      if (legacyKey.isEmpty) return SerperKeyCarryOutcome.nothingToCarry;

      final existing = _serperConnections();
      if (existing.isNotEmpty) {
        if (_hasStoredCredential(existing)) {
          await _markComplete(existing.first.id);
          return SerperKeyCarryOutcome.alreadyComplete;
        }
        _logger.warning(
          'Serper key carry skipped: a Serper connection exists without a '
          'stored credential; the existing search key path stays in use.',
        );
        return SerperKeyCarryOutcome.failed;
      }

      final profile = ProviderRegistry.findByNameOrAlias(
        serperSearchTemplateId,
      );
      if (profile == null) {
        throw StateError('The Serper template is not registered.');
      }

      ProviderInstance? created;
      try {
        created = _instances.create(
          templateId: serperSearchTemplateId,
          displayName: _instances.suggestName(profile),
          authMethod: ProviderAuthMethod.apiKey,
        );
        await _credentials.applyApiKeyEdit(
          created.id,
          action: CredentialAction.replace,
          newApiKey: legacyKey,
        );
        final stored = _secrets.read(created.id)?.apiKey?.trim() ?? '';
        if (stored != legacyKey) {
          throw StateError('The stored Serper credential did not read back.');
        }
        _instances.applyConnectionOutcome(
          created.id,
          null,
          credentialConfigured: true,
        );
      } catch (error) {
        await _rollback(created?.id);
        _logger.warning(
          'Serper key carry failed (${error.runtimeType}); the existing '
          'search key path stays in use.',
        );
        return SerperKeyCarryOutcome.failed;
      }

      await _markComplete(created.id);
      _logger.info('Carried the Serper key into a Serper connection.');
      return SerperKeyCarryOutcome.carried;
    } catch (error) {
      _logger.warning(
        'Serper key carry failed (${error.runtimeType}); the existing search '
        'key path stays in use.',
      );
      return SerperKeyCarryOutcome.failed;
    }
  }

  List<ProviderInstance> _serperConnections() => _repository
      .findAll()
      .where((instance) => instance.templateId == serperSearchTemplateId)
      .toList(growable: false);

  bool _hasStoredCredential(List<ProviderInstance> connections) {
    for (final connection in connections) {
      final key = _secrets.read(connection.id)?.apiKey?.trim() ?? '';
      if (key.isNotEmpty) return true;
    }
    return false;
  }

  bool _markerComplete() {
    try {
      return SanadHomeBootstrap.exists(markerFileName);
    } on Object {
      return false;
    }
  }

  Future<void> _markComplete(String instanceId) =>
      SanadHomeBootstrap.writeConfig(
        markerFileName,
        jsonEncode({'completed': true, 'instance_id': instanceId}),
      );

  Future<void> _rollback(String? instanceId) async {
    if (instanceId == null) return;
    try {
      await _secrets.remove(instanceId);
    } on Object {
      // A removal failure must not hide the original carry failure.
    }
    try {
      _instances.delete(instanceId);
    } on Object {
      // The next start sees the partial row and never stores a second copy.
    }
  }
}
