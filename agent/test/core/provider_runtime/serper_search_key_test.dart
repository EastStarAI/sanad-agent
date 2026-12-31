// Plan 746d: which Serper key a web search uses.

import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_provider_secret_store.dart';

void main() {
  const oldKey = 'word-like-old-key';
  const connectionKey = 'word-like-connection-key';

  useIsolatedSanadTestHome();
  late AgentStateDatabase db;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late ProviderCredentialService credentials;

  setUp(() {
    db = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(db.db);
    instances = ProviderInstanceService(repo);
    credentials = ProviderCredentialService(repo, MemoryProviderSecretStore());
  });
  tearDown(() => db.dispose());

  Future<void> saveOldKey() =>
      EnvFileService().upsert({'SERPER_API_KEY': oldKey});

  ProviderInstance addConnection() => instances.create(
    templateId: serperSearchTemplateId,
    displayName: 'My Search',
    authMethod: ProviderAuthMethod.apiKey,
  );

  Future<void> edit(ProviderInstance connection, String action) =>
      credentials.applyApiKeyEdit(
        connection.id,
        action: action,
        newApiKey: action == CredentialAction.replace ? connectionKey : null,
      );

  SerperSearchKey resolver([Map<String, String> environment = const {}]) =>
      SerperSearchKey(Config(environment: environment), repo, credentials);

  test('no key anywhere resolves to none', () {
    final serper = resolver().resolve();
    expect(serper.key, isEmpty);
    expect(serper.connection, isNull);
    expect(serper.origin, SerperKeyOrigin.settings);
  });

  test('an old key alone is used and copied nowhere', () async {
    await saveOldKey();

    final serper = resolver().resolve();

    expect(serper.key, oldKey);
    expect(serper.connection, isNull);
    expect(serper.origin, SerperKeyOrigin.settings);
    expect(repo.findAll(), isEmpty);
  });

  test('a connection wins while it holds a key, then the old key counts again', () async {
    await saveOldKey();
    final key = resolver();
    final connection = addConnection();
    expect(key.resolve().key, oldKey, reason: 'no key stored yet');

    await edit(connection, CredentialAction.replace);
    expect(key.resolve().key, connectionKey);
    expect(key.resolve().connection?.id, connection.id);
    expect(key.resolve().origin, SerperKeyOrigin.connection);

    await edit(connection, CredentialAction.remove);
    expect(key.resolve().key, oldKey);
    expect(key.resolve().connection, isNull);
    expect(key.resolve().origin, SerperKeyOrigin.settings);

    await edit(connection, CredentialAction.replace);
    await credentials.deleteSecret(connection.id);
    instances.delete(connection.id);
    expect(key.resolve().key, oldKey);
    expect(key.resolve().connection, isNull);
  });

  test('a connection with search turned off does not supply the key', () async {
    await saveOldKey();
    final connection = addConnection();
    await edit(connection, CredentialAction.replace);
    ProviderAbilityService(repo).setAbilityEnabled(
      instance: connection,
      ability: ProviderAbility.search,
      enabled: false,
    );

    expect(resolver().resolve().key, oldKey);
  });

  test('a process override wins over a connection and the old key', () async {
    await saveOldKey();
    await edit(addConnection(), CredentialAction.replace);

    final serper = resolver({
      'SERPER_API_KEY': 'word-like-override-key',
    }).resolve();

    expect(serper.key, 'word-like-override-key');
    expect(serper.connection, isNull);
    expect(serper.origin, SerperKeyOrigin.environment);
  });
}
