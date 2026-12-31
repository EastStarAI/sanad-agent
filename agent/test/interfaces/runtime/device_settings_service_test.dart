import 'dart:io';

import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/serper_key_carry_service.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/runtime/device_settings_service.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

class _RefusingSerperStore extends MemoryProviderSecretStore {
  @override
  Future<void> write(String instanceId, SecretRecord record) async {
    throw StateError('Refusal: ${record.apiKey}');
  }
}

void main() {
  late Directory home;
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;
  late ProviderInstanceService instances;
  late EnvFileService envFile;
  late RuntimeRecoveryService recovery;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('sanad-device-settings');
    setSanadHomeOverride(home.path);
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    instances = ProviderInstanceService(repo);
    envFile = EnvFileService(envPath: '${home.path}/.env');
    recovery = RuntimeRecoveryService(
      repo,
      ProviderRateLimiter(),
      autoFailoverEnabled: true,
    );
  });

  tearDown(() async {
    state.dispose();
    setSanadHomeOverride(null);
    await home.delete(recursive: true);
  });

  SerperCredentialOwner owner({Map<String, String>? environment}) =>
      SerperCredentialOwner(
        config: Config(environment: environment ?? const {}),
        envFile: envFile,
        repository: repo,
        secrets: secrets,
        instances: instances,
        credentials: credentials,
      );

  DeviceSettingsService createService({
    Map<String, String>? environment,
    SerperCredentialOwner? serperOwner,
  }) => DeviceSettingsService(
    config: Config(environment: environment ?? const {}),
    envFileService: envFile,
    runtimeRecovery: recovery,
    serperOwner: serperOwner ?? owner(environment: environment),
  );

  test('a Serper vault refusal returns a safe settings error', () async {
    const fakeKey = 'fake-settings-refusal-probe';
    final store = _RefusingSerperStore();
    final keyOwner = SerperCredentialOwner(
      config: Config(environment: const {}),
      envFile: envFile,
      repository: repo,
      secrets: store,
      instances: instances,
      credentials: ProviderCredentialService(repo, store),
    );
    final service = createService(serperOwner: keyOwner);

    await expectLater(
      service.update({'serper_api_key': fakeKey}),
      throwsA(
        predicate<Object>(
          (error) => !error.toString().contains(fakeKey),
          'an error without the supplied credential',
        ),
      ),
    );
  });

  test(
    'updates live settings atomically and never returns the Serper key',
    () async {
      await envFile.upsert({'WEB_SEARCH_PROVIDER': 'ddg'});
      final serperOwner = owner();
      final service = createService(serperOwner: serperOwner);

      final result = await service.update({
        'web_search_provider': 'serper',
        'serper_api_key': 'word-like-legacy-settings-key',
        'provider_auto_failover_enabled': false,
      });

      expect(result.restartRequired, isFalse);
      expect(result.snapshot['web_search']['provider'], 'serper');
      expect(result.snapshot['web_search']['serper_configured'], isTrue);
      expect(result.snapshot.toString(), isNot(contains('word-like-legacy-settings-key')));
      expect(recovery.autoFailoverEnabled, isFalse);
      final connections = repo
          .findAll()
          .where((instance) => instance.templateId == serperSearchTemplateId)
          .toList();
      expect(connections, hasLength(1));
      expect(
        secrets.read(connections.single.id)?.apiKey,
        'word-like-legacy-settings-key',
      );
      expect(serperOwner.effectiveKey, 'word-like-legacy-settings-key');
      // The key lives in the connection; `.env` keeps no copy of the new key.
      expect(await File(envFile.envPath).readAsString(), isNot(contains('SERPER_API_KEY')));
    },
  );

  test(
    'the legacy settings key edit replaces and clears the carried connection',
    () async {
      await envFile.upsert({
        'WEB_SEARCH_PROVIDER': 'serper',
        serperLegacyApiKeyName: 'word-like-legacy-key',
      });
      final serperOwner = owner();
      await SerperKeyCarryService(owner: serperOwner).run();
      final carried = repo.findAll().singleWhere(
        (instance) => instance.templateId == serperSearchTemplateId,
      );
      final service = createService(serperOwner: serperOwner);

      final replaced = await service.update({
        'serper_api_key': 'word-like-replacement-key',
      });
      expect(replaced.snapshot['web_search']['serper_configured'], isTrue);
      expect(
        repo.findAll().where((i) => i.templateId == serperSearchTemplateId),
        hasLength(1),
      );
      expect(secrets.read(carried.id)?.apiKey, 'word-like-replacement-key');
      expect(serperOwner.effectiveKey, 'word-like-replacement-key');
      expect(await File(envFile.envPath).readAsString(), contains('word-like-legacy-key'));

      final cleared = await service.update({'serper_api_key': ''});
      expect(cleared.snapshot['web_search']['serper_configured'], isFalse);
      expect(secrets.read(carried.id), isNull);
      // The removed key never revives from the `.env` rollback copy.
      expect(serperOwner.effectiveKey, isEmpty);
      expect(serperOwner.carryState.phase, SerperCarryPhase.removed);
      expect(await File(envFile.envPath).readAsString(), contains('SERPER_API_KEY=word-like-legacy-key'));
    },
  );

  test(
    'a fresh keyed connection without .env reports configured and clear turns it off',
    () async {
      final connection = instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credentials.applyApiKeyEdit(
        connection.id,
        action: CredentialAction.replace,
        newApiKey: 'word-like-fresh-key',
      );
      final serperOwner = owner();
      final service = createService(serperOwner: serperOwner);

      expect(service.snapshot()['web_search']['serper_configured'], isTrue);
      expect(serperOwner.effectiveKey, 'word-like-fresh-key');

      final cleared = await service.update({'serper_api_key': ''});
      expect(cleared.snapshot['web_search']['serper_configured'], isFalse);
      expect(serperOwner.effectiveKey, isEmpty);
      expect(secrets.read(connection.id), isNull);
    },
  );

  test(
    'validates every change before writing and marks gateway restart',
    () async {
      final env = File('${home.path}/.env');
      await env.writeAsString('ENABLE_GATEWAY=true\nWEB_SEARCH_PROVIDER=ddg\n');
      final service = createService();

      await expectLater(
        service.update({
          'cloud_connection_enabled': false,
          'web_search_provider': 'unsupported',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(await env.readAsString(), contains('ENABLE_GATEWAY=true'));

      final result = await service.update({'cloud_connection_enabled': false});
      expect(result.restartRequired, isTrue);
      expect(result.snapshot['cloud_connection']['enabled'], isFalse);
    },
  );

  test('rejects settings managed by the process environment', () async {
    final service = createService(
      environment: const {'ENABLE_GATEWAY': 'true'},
    );

    expect(
      service.snapshot()['cloud_connection']['managed_externally'],
      isTrue,
    );
    await expectLater(
      service.update({'cloud_connection_enabled': false}),
      throwsA(isA<StateError>()),
    );
  });

  test('an environment override refuses legacy key writes and reports configured', () async {
    final service = createService(
      environment: const {serperLegacyApiKeyName: 'word-like-override-key'},
    );

    expect(service.snapshot()['web_search']['serper_configured'], isTrue);
    expect(
      service.snapshot()['web_search']['serper_key_managed_externally'],
      isTrue,
    );
    await expectLater(
      service.update({'serper_api_key': 'word-like-new-key'}),
      throwsA(isA<StateError>()),
    );
    expect(repo.findAll(), isEmpty);
  });
}
