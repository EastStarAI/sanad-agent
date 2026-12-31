import '../config.dart';
import 'provider_instance_repository.dart';
import 'secret_store.dart';

/// Plan 746d: the curated template id of the Serper web search connection.
const String serperSearchTemplateId = 'serper';

/// The legacy Agent Home `.env` key the Serper key lived in before 746d. It
/// stays readable for an older Agent and a downgrade.
const String serperLegacyApiKeyName = 'SERPER_API_KEY';

/// The one place the web search runtime reads the Serper key.
///
/// A Serper connection's stored credential wins; a connection without a
/// stored key answers `''` so the keyless Google option stays unavailable. A
/// Home with no Serper connection keeps the legacy `.env` path so a failed
/// carry, a deleted connection or a downgrade never breaks search.
String resolveSerperSearchApiKey({
  required ProviderInstanceRepository repository,
  required SecretStore secrets,
  required Config config,
}) {
  final connections = repository
      .findAll()
      .where((instance) => instance.templateId == serperSearchTemplateId)
      .toList(growable: false);
  if (connections.isNotEmpty) {
    for (final connection in connections) {
      final key = secrets.read(connection.id)?.apiKey?.trim() ?? '';
      if (key.isNotEmpty) return key;
    }
    return '';
  }
  return config.serperApiKey;
}
