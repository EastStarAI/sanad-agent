import 'dart:io';

import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_config_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:test/test.dart';

/// Embedded userinfo is refused at every write boundary that persists a
/// provider address; addresses already stored keep working (read paths are
/// untouched by these tests' setup).
void main() {
  const userinfoAddress = 'https://user:s3cret-fixture@api.example.com/v1';
  late Directory dir;
  late EnvFileService env;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sanad-base-url-write-');
    final file = File('${dir.path}/.env')
      ..writeAsStringSync('LLM_BASE_URL=https://previous.example.com/v1\n');
    env = EnvFileService(envPath: file.path);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  ProviderConfigService configService() => ProviderConfigService(
    env,
    ProviderCredentialStore(storePath: '${dir.path}/provider_auth.json'),
  );

  test('model.set_default refuses a supplied userinfo address', () async {
    final service = ModelSelectionService(env);

    await expectLater(
      service.setDefault(
        providerId: 'openai',
        model: 'gpt-4o',
        baseUrl: userinfoAddress,
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          isNot(contains('s3cret-fixture')),
        ),
      ),
    );
    expect(env.get('LLM_BASE_URL'), 'https://previous.example.com/v1');
    expect(env.get('ACTIVE_PROVIDER'), isNot('openai'));
  });

  test('saving a custom endpoint refuses a userinfo address', () async {
    await expectLater(
      configService().saveCustomEndpoint(
        baseUrl: userinfoAddress,
        model: 'some-model',
      ),
      throwsA(isA<FormatException>()),
    );
    expect(env.get('LLM_BASE_URL'), 'https://previous.example.com/v1');
  });

  test('saving an API key with a userinfo base URL is refused', () async {
    await expectLater(
      configService().saveApiKey(
        providerId: 'openai',
        apiKey: 'sk-fixture',
        baseUrl: userinfoAddress,
      ),
      throwsA(isA<FormatException>()),
    );
    expect(env.get('LLM_BASE_URL'), 'https://previous.example.com/v1');
  });

  test('ordinary addresses still write', () async {
    await ModelSelectionService(
      env,
    ).setDefault(
      providerId: 'openai',
      model: 'gpt-4o',
      baseUrl: 'https://api.openai.com/v1',
    );
    expect(env.get('LLM_BASE_URL'), 'https://api.openai.com/v1');
  });
}
