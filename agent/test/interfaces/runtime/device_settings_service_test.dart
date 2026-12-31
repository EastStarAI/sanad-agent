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
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/runtime/device_settings_service.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

void main() {
  late Directory home;
  late AgentStateDatabase state;
  late RuntimeRecoveryService recovery;
  late ProviderInstanceRepository repo;
  late ProviderCredentialService credentials;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('sanad-device-settings');
    setSanadHomeOverride(home.path);
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    credentials = ProviderCredentialService(repo, MemoryProviderSecretStore());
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

  DeviceSettingsService createService({Map<String, String>? environment}) {
    final envPath = '${home.path}/.env';
    final config = Config(environment: environment ?? const {});
    return DeviceSettingsService(
      config: config,
      envFileService: EnvFileService(envPath: envPath),
      runtimeRecovery: recovery,
      serperKey: SerperSearchKey(config, repo, credentials),
    );
  }

  test(
    'updates live settings atomically and never returns the Serper key',
    () async {
      final env = File('${home.path}/.env');
      await env.writeAsString('WEB_SEARCH_PROVIDER=ddg\n');
      final service = createService();

      final result = await service.update({
        'web_search_provider': 'serper',
        'serper_api_key': 'secret-value',
        'provider_auto_failover_enabled': false,
      });

      expect(result.restartRequired, isFalse);
      expect(result.snapshot['web_search']['provider'], 'serper');
      expect(result.snapshot['web_search']['serper_configured'], isTrue);
      expect(result.snapshot.toString(), isNot(contains('secret-value')));
      expect(recovery.autoFailoverEnabled, isFalse);
      expect(await env.readAsString(), contains('SERPER_API_KEY=secret-value'));
    },
  );

  test('stores and clears the chosen image generation connection id', () async {
    final env = File('${home.path}/.env');
    await env.writeAsString('');
    final service = createService();

    await service.update({
      'image_generation_provider': '  openai-instance-1  ',
    });
    expect(
      await env.readAsString(),
      contains('IMAGE_GENERATION_PROVIDER=openai-instance-1'),
    );

    final saved = await env.readAsString();
    for (final invalid in [7, 'openai-instance-1\n# not a provider id']) {
      await expectLater(
        service.update({'image_generation_provider': invalid}),
        throwsA(isA<FormatException>()),
      );
    }
    expect(await env.readAsString(), saved);

    await service.update({'image_generation_provider': ''});
    expect(await env.readAsString(), isNot(contains('openai-instance-1')));
  });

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

  // Plan 746d: the settings call owns the `.env` key only; the snapshot tells
  // which source search really uses.
  test('the settings key call never touches a Serper connection', () async {
    final env = File('${home.path}/.env');
    await env.writeAsString('SERPER_API_KEY=word-like-old-key\n');
    final service = createService();
    Map<String, dynamic> webSearch(Map<String, dynamic> snapshot) =>
        snapshot['web_search'] as Map<String, dynamic>;

    expect(webSearch(service.snapshot())['serper_configured'], isTrue);
    expect(webSearch(service.snapshot())['serper_key_available'], isTrue);
    expect(webSearch(service.snapshot())['serper_connection_name'], isNull);

    final connection = ProviderInstanceService(repo).create(
      templateId: serperSearchTemplateId,
      displayName: 'My Search',
      authMethod: ProviderAuthMethod.apiKey,
    );
    await credentials.applyApiKeyEdit(
      connection.id,
      action: CredentialAction.replace,
      newApiKey: 'word-like-connection-key',
    );
    final cleared = await service.update({'serper_api_key': ''});

    // Cleared here, yet search still has the connection's key.
    expect(webSearch(cleared.snapshot)['serper_configured'], isFalse);
    expect(webSearch(cleared.snapshot)['serper_key_available'], isTrue);
    expect(webSearch(cleared.snapshot)['serper_connection_name'], 'My Search');
    expect(cleared.snapshot.toString(), isNot(contains('word-like')));
    expect(await env.readAsString(), isNot(contains('word-like-old-key')));
    expect(
      credentials.rawForResolver(connection.id)?.apiKey,
      'word-like-connection-key',
    );

    await credentials.applyApiKeyEdit(
      connection.id,
      action: CredentialAction.remove,
    );
    expect(webSearch(service.snapshot())['serper_configured'], isFalse);
    expect(webSearch(service.snapshot())['serper_key_available'], isFalse);
  });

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
}
