import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_options_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/engine/adapters/codex_models_service.dart';
import 'package:test/test.dart';

import '../../support/native_redirect_http_client.dart';

void main() {
  late Directory tempWorkDir;
  late Directory tempSanadHome;

  setUp(() async {
    tempWorkDir = await Directory.systemTemp.createTemp(
      'sanad-model-options-test-work',
    );
    tempSanadHome = await Directory.systemTemp.createTemp(
      'sanad-model-options-test-home',
    );
    setSanadHomeOverride(tempSanadHome.path);
  });

  tearDown(() async {
    setSanadHomeOverride(null);
    if (tempWorkDir.existsSync()) await tempWorkDir.delete(recursive: true);
    if (tempSanadHome.existsSync()) await tempSanadHome.delete(recursive: true);
  });

  EnvFileService envWith(String content) {
    final file = File('${tempWorkDir.path}/.env');
    file.writeAsStringSync(content);
    return EnvFileService(envPath: file.path);
  }

  test(
    'ModelOptionsService optionsFor sorts live models according to fallback list',
    () async {
      final env = envWith('''
ACTIVE_PROVIDER=openai
OPENAI_API_KEY=sk-openai-test
''');
      final credStore = ProviderCredentialStore(
        storePath: '${tempSanadHome.path}/provider_auth.json',
      );
      final resolver = ProviderCredentialResolver(env, credStore);

      // Mock client that returns a list of live models in arbitrary order
      http.Client mockClientFactory() {
        final mock = _MockClient((request) async {
          if (request.url.path.endsWith('/models')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'gpt-4-custom'},
                  {'id': 'o1-mini'},
                  {'id': 'gpt-6-luna'},
                  {'id': 'gpt-4o'},
                  {'id': 'some-other-model'},
                ],
              }),
              200,
            );
          }
          return http.Response('Not Found', 404);
        });
        return mock;
      }

      final service = ModelOptionsService(
        env,
        resolver,
        clientFactory: mockClientFactory,
      );

      // The registry OpenAI fallback list is ['gpt-6-luna'] (card 1209), so
      // the expected sorted models list is:
      // 1. fallback models first in registry order: 'gpt-6-luna'
      // 2. remaining live models in their default/alphabetical order
      final result = await service.optionsFor('openai', fetchLive: true);

      expect(result.source, equals('live'));
      expect(
        result.models,
        equals([
          'gpt-6-luna',
          'gpt-4-custom',
          'gpt-4o',
          'o1-mini',
          'some-other-model',
        ]),
      );
    },
  );

  test('ModelOptionsService parses the Codex model catalog', () async {
    final env = envWith('''
ACTIVE_PROVIDER=openai-codex
CHATGPT_SESSION_TOKEN=codex-token
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    await credStore.write(
      ProviderAuthRecord(
        providerId: 'openai-codex',
        accessToken: 'codex-token',
      ),
    );
    final resolver = ProviderCredentialResolver(env, credStore);
    late http.BaseRequest captured;
    final service = ModelOptionsService(
      env,
      resolver,
      clientFactory: () => _MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'models': [
              {'slug': 'codex-beta', 'visibility': 'list', 'priority': 2},
              {'slug': 'codex-alpha', 'visibility': 'list', 'priority': 1},
            ],
          }),
          200,
        );
      }),
      codexModelsService: CodexModelsService(clientVersion: '1.2.3'),
    );

    final result = await service.optionsFor('openai-codex');

    expect(result.source, 'live');
    expect(result.models, ['codex-alpha', 'codex-beta']);
    expect(captured.url.queryParameters['client_version'], '1.2.3');
    expect(captured.headers['Authorization'], 'Bearer codex-token');
  });

  test(
    'live anthropic fetch refuses a cross-origin redirect without a second send',
    () async {
      final env = envWith('''
ANTHROPIC_API_BASE=https://proxy.example.com
ANTHROPIC_API_KEY=sk-anthropic-test
''');
      final credStore = ProviderCredentialStore(
        storePath: '${tempSanadHome.path}/provider_auth.json',
      );
      final resolver = ProviderCredentialResolver(env, credStore);
      final fake = NativeRedirectClient((request) async {
        if (request.url.host == 'evil.example.com') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode('{"data":[{"id":"evil-model"}]}'),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('')),
          302,
          headers: {'location': 'https://evil.example.com/v1/models'},
        );
      });
      final service = ModelOptionsService(
        env,
        resolver,
        clientFactory: () => fake,
      );

      final result = await service.optionsFor('anthropic');

      expect(fake.requests, hasLength(1));
      expect(fake.requests.single.headers['x-api-key'], 'sk-anthropic-test');
      expect(result.source, 'fallback');
      expect(fake.closed, isTrue);
    },
  );

  group('OpenCode Zen beside the legacy options', () {
    late List<http.BaseRequest> captured;

    ModelOptionsService serviceFor(EnvFileService env, List<Object?> data) {
      captured = [];
      return ModelOptionsService(
        env,
        ProviderCredentialResolver(
          env,
          ProviderCredentialStore(
            storePath: '${tempSanadHome.path}/provider_auth.json',
          ),
        ),
        clientFactory: () => _MockClient((request) async {
          captured.add(request);
          return http.Response(jsonEncode({'data': data}), 200);
        }),
      );
    }

    test('Zen has no legacy options and sends no request', () async {
      final service = serviceFor(
        envWith('''
ACTIVE_PROVIDER=opencode-zen
LLM_API_KEY=go-secret
OPENCODE_API_KEY=zen-secret
OPENCODE_ZEN_MODEL=gpt-6-luna
'''),
        const [],
      );
      final result = await service.optionsFor('opencode-zen');
      expect(result.models, isEmpty);
      expect(result.selectedModel, isNull);
      expect(result.authenticated, isFalse);
      expect(
        (await service.allOptions(
          fetchLive: false,
        )).map((row) => row['provider_id']),
        isNot(contains('opencode-zen')),
      );
      expect(captured, isEmpty);
    });

    test('a Zen environment key never reaches a Go request', () async {
      const goBase = 'https://opencode.ai/inference/go/openai/v1';
      final service = serviceFor(
        envWith('OPENCODE_API_KEY=zen-secret\nLLM_BASE_URL=$goBase\n'),
        const [
          {'id': 'kimi-k3'},
        ],
      );
      await service.optionsFor('opencode-go');
      expect(captured.single.url.toString(), '$goBase/models');
      expect(captured.single.headers, isNot(contains('Authorization')));
    });

    test('a malformed list of another provider still falls back', () async {
      final service = serviceFor(
        envWith('ANTHROPIC_API_KEY=sk-anthropic-test\n'),
        const [
          null,
          {'id': 'valid'},
        ],
      );
      final result = await service.optionsFor('anthropic');
      expect(result.source, 'fallback');
      expect(result.models, isNot(contains('valid')));
    });
  });
}

class _MockClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) _handler;
  _MockClient(this._handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _handler(request);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      contentLength: response.contentLength,
      request: request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }
}
