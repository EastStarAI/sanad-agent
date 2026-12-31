// Plan 746d G1/G4: the existing Serper key carries over once and safely into a
// Serper connection through the secret owner, and the legacy path keeps
// working when anything fails.

import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_provider.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/provider_runtime/serper_key_carry_service.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

/// A secret owner whose write fails, standing in for an unavailable vault.
class _RefusingSecretStore implements SecretStore {
  @override
  SecretRecord? read(String instanceId) => null;

  @override
  Future<void> write(String instanceId, SecretRecord record) async {
    throw StateError('secret owner refused the write');
  }

  @override
  SecretSummary summary(String instanceId) =>
      SecretSummary.fromRecord(null, instanceId);

  @override
  Future<void> remove(String instanceId) async {}

  @override
  List<String> listIds() => const [];

  @override
  Future<void> pruneOrphans(Set<String> validInstanceIds) async {}
}

/// A secret owner that accepts a write but never reads the value back.
class _AmnesiacSecretStore extends MemoryProviderSecretStore {
  @override
  SecretRecord? read(String instanceId) => null;
}

class _RecordingProvider implements WebSearchProvider {
  _RecordingProvider(this.name, this.calls, {this.configured = true});

  @override
  final String name;
  final List<String> calls;
  final bool configured;

  @override
  bool get isConfigured => configured;

  @override
  Future<WebSearchResult> search(
    String query, {
    List<String>? allowedDomains,
    int? limit,
  }) async {
    calls.add(name);
    throw StateError('Continue to fallback');
  }
}

void main() {
  late Directory tempHome;
  late EnvFileService envFile;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late ProviderCredentialService credentials;
  late MemoryProviderSecretStore secrets;
  late List<String> logLines;

  const legacyKey = 'word-like-legacy-serper-key';
  const storedKey = 'word-like-stored-serper-key';

  setUp(() {
    tempHome = Directory.systemTemp.createTempSync('sanad-serper-carry-');
    setSanadHomeOverride(tempHome.path);
    setSanadStateHomeOverride(tempHome.path);
    envFile = EnvFileService();
    repo = ProviderInstanceRepository.inMemory();
    instances = ProviderInstanceService(repo);
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    logLines = <String>[];
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen((record) {
      logLines.add('${record.message} ${record.error ?? ''}');
    });
    addTearDown(subscription.cancel);
  });

  tearDown(() {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  SerperKeyCarryService carry({
    Config? config,
    SecretStore? store,
    ProviderCredentialService? credentialService,
  }) => SerperKeyCarryService(
    config: config ?? Config(environment: const {}),
    envFile: envFile,
    repository: repo,
    instances: instances,
    credentials: credentialService ?? credentials,
    secrets: store ?? secrets,
  );

  Future<void> seedLegacyEnv({String provider = 'serper'}) => envFile.upsert({
    'WEB_SEARCH_PROVIDER': provider,
    serperLegacyApiKeyName: legacyKey,
  });

  List<ProviderInstance> serperInstances() => repo
      .findAll()
      .where((instance) => instance.templateId == serperSearchTemplateId)
      .toList();

  String markerPath() =>
      '${tempHome.path}/${SerperKeyCarryService.markerFileName}';

  test('stores the key once in the secret owner and marks the carry complete',
      () async {
    await seedLegacyEnv();

    final outcome = await carry().run();

    expect(outcome, SerperKeyCarryOutcome.carried);
    final connections = serperInstances();
    expect(connections, hasLength(1));
    expect(connections.single.status, InstanceStatus.ready);
    expect(secrets.read(connections.single.id)?.apiKey, legacyKey);
    expect(File(markerPath()).existsSync(), isTrue);
    final marker = File(markerPath()).readAsStringSync();
    expect(marker, contains(connections.single.id));
    expect(marker, isNot(contains(legacyKey)));
    // The original value stays readable and the present choice is unchanged.
    expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    expect(envFile.get('WEB_SEARCH_PROVIDER'), 'serper');
    // The key never reaches a log line or a credential summary.
    expect(logLines.join('\n'), isNot(contains(legacyKey)));
    expect(
      credentials.summary(connections.single.id).toMap().toString(),
      isNot(contains(legacyKey)),
    );
  });

  test('a second start makes no duplicate and a deleted connection stays gone',
      () async {
    await seedLegacyEnv();
    expect(await carry().run(), SerperKeyCarryOutcome.carried);
    final carriedId = serperInstances().single.id;

    expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
    expect(serperInstances(), hasLength(1));
    expect(secrets.listIds(), [carriedId]);
    expect(secrets.read(carriedId)?.apiKey, legacyKey);

    instances.delete(carriedId);
    await credentials.deleteSecret(carriedId);
    expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
    expect(serperInstances(), isEmpty);
  });

  test('a failed credential write keeps today\'s key path working', () async {
    await seedLegacyEnv();
    final refusing = _RefusingSecretStore();

    final outcome = await carry(
      store: refusing,
      credentialService: ProviderCredentialService(repo, refusing),
    ).run();

    expect(outcome, SerperKeyCarryOutcome.failed);
    expect(serperInstances(), isEmpty);
    expect(File(markerPath()).existsSync(), isFalse);
    expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    expect(
      resolveSerperSearchApiKey(
        repository: repo,
        secrets: secrets,
        config: Config(environment: const {}),
      ),
      legacyKey,
    );
    expect(logLines.join('\n'), isNot(contains(legacyKey)));
  });

  test('a stored credential that does not read back fails the carry', () async {
    await seedLegacyEnv();
    final amnesiac = _AmnesiacSecretStore();

    final outcome = await carry(
      store: amnesiac,
      credentialService: ProviderCredentialService(repo, amnesiac),
    ).run();

    expect(outcome, SerperKeyCarryOutcome.failed);
    expect(serperInstances(), isEmpty);
    expect(File(markerPath()).existsSync(), isFalse);
    expect(envFile.get(serperLegacyApiKeyName), legacyKey);
  });

  test('a rerun after a failed carry completes once the owner works', () async {
    await seedLegacyEnv();
    final refusing = _RefusingSecretStore();

    expect(
      await carry(
        store: refusing,
        credentialService: ProviderCredentialService(repo, refusing),
      ).run(),
      SerperKeyCarryOutcome.failed,
    );
    expect(await carry().run(), SerperKeyCarryOutcome.carried);
    expect(serperInstances(), hasLength(1));
    expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
    expect(serperInstances(), hasLength(1));
  });

  test('an environment override is not copied into a connection', () async {
    await seedLegacyEnv();

    final outcome = await carry(
      config: Config(environment: const {serperLegacyApiKeyName: 'env-override-word'}),
    ).run();

    expect(outcome, SerperKeyCarryOutcome.externallyManaged);
    expect(serperInstances(), isEmpty);
    expect(File(markerPath()).existsSync(), isFalse);
    expect(envFile.get(serperLegacyApiKeyName), legacyKey);
  });

  test('a Home without a key stays on DuckDuckGo', () async {
    await envFile.upsert({'WEB_SEARCH_PROVIDER': 'ddg'});

    final outcome = await carry().run();

    expect(outcome, SerperKeyCarryOutcome.nothingToCarry);
    expect(serperInstances(), isEmpty);
    expect(File(markerPath()).existsSync(), isFalse);
    expect(
      resolveSerperSearchApiKey(
        repository: repo,
        secrets: secrets,
        config: Config(environment: const {}),
      ),
      isEmpty,
    );
  });

  test('an existing Serper connection is never duplicated or overwritten',
      () async {
    await seedLegacyEnv();
    final existing = instances.create(
      templateId: serperSearchTemplateId,
      displayName: 'Serper',
      authMethod: ProviderAuthMethod.apiKey,
    );
    await credentials.applyApiKeyEdit(
      existing.id,
      action: CredentialAction.replace,
      newApiKey: storedKey,
    );

    final outcome = await carry().run();

    expect(outcome, SerperKeyCarryOutcome.alreadyComplete);
    expect(serperInstances(), hasLength(1));
    expect(secrets.read(existing.id)?.apiKey, storedKey);
    expect(File(markerPath()).existsSync(), isTrue);
  });

  test('the search key resolver prefers the connection and keeps the legacy '
      'path as fallback', () async {
    await seedLegacyEnv();
    final config = Config(environment: const {});

    expect(
      resolveSerperSearchApiKey(
        repository: repo,
        secrets: secrets,
        config: config,
      ),
      legacyKey,
    );

    await carry().run();
    final connection = serperInstances().single;
    await credentials.applyApiKeyEdit(
      connection.id,
      action: CredentialAction.replace,
      newApiKey: storedKey,
    );

    expect(
      resolveSerperSearchApiKey(
        repository: repo,
        secrets: secrets,
        config: config,
      ),
      storedKey,
    );
  });

  test('carried connection answers the page projection key state', () async {
    await seedLegacyEnv();
    await carry().run();
    final abilities = ProviderAbilityService(repo);
    final page = ProviderPageProjection(
      repository: repo,
      abilities: abilities,
      config: Config(environment: const {'WEB_SEARCH_PROVIDER': 'serper'}),
    ).build();

    final search = (page['search'] as Map);
    expect(search['provider'], 'serper');
    expect(search['has_key'], isTrue);
    expect(page.toString(), isNot(contains(legacyKey)));
  });

  test('DuckDuckGo never falls through to Serper', () async {
    final calls = <String>[];
    final service = WebSearchService(
      providers: [
        _RecordingProvider('serper', calls),
        _RecordingProvider('ddg', calls),
      ],
      preferredProviderResolver: () => 'ddg',
    );

    await service.search('query');

    expect(calls, ['ddg']);
  });

  test('a chosen Serper still tries Serper before the free fallback',
      () async {
    final calls = <String>[];
    final service = WebSearchService(
      providers: [
        _RecordingProvider('ddg', calls),
        _RecordingProvider('serper', calls),
      ],
      preferredProviderResolver: () => 'serper',
    );

    await service.search('query');

    expect(calls, ['serper', 'ddg']);
  });

  test('a keyless Serper leaves DuckDuckGo effective', () async {
    final calls = <String>[];
    final service = WebSearchService(
      providers: [
        _RecordingProvider('serper', calls, configured: false),
        _RecordingProvider('ddg', calls),
      ],
      preferredProviderResolver: () => 'serper',
    );

    await service.search('query');

    expect(calls, ['ddg']);
  });

  test('the carry marker holds no secret and the env file stays intact',
      () async {
    await seedLegacyEnv();
    await carry().run();

    final envText = File(envFile.envPath).readAsStringSync();
    expect(envText, contains('$serperLegacyApiKeyName=$legacyKey'));
    expect(envText, contains('WEB_SEARCH_PROVIDER=serper'));
    final marker = jsonDecode(File(markerPath()).readAsStringSync()) as Map;
    expect(marker['completed'], isTrue);
    expect(marker.values.join(' '), isNot(contains(legacyKey)));
  });
}
