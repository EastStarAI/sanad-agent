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

  // Task 1301 round 3: Zen has no env path at all; both directions are
  // proven through intercepted requests, and non-Zen parsing stays main's.
  group('OpenCode Zen env isolation and live eligibility', () {
    List<http.BaseRequest> captured = [];

    ModelOptionsService zenService(EnvFileService env) {
      captured = [];
      final credStore = ProviderCredentialStore(
        storePath: '${tempSanadHome.path}/provider_auth.json',
      );
      return ModelOptionsService(
        env,
        ProviderCredentialResolver(env, credStore),
        clientFactory: () => _MockClient((request) async {
          captured.add(request);
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': 'deepseek-v4.1-flash',
                  'type': 'chat',
                  'recommended_api': 'chat-completions',
                },
                {
                  'id': 'gpt-6-luna',
                  'type': 'chat',
                  'recommended_api': 'responses',
                },
                {
                  'id': 'deepseek-v4.1-flash-free',
                  'type': 'chat',
                  'recommended_api': 'chat-completions',
                },
                {
                  'id': 'some-image-model',
                  'type': 'image',
                  'recommended_api': 'images',
                },
              ],
            }),
            200,
          );
        }),
      );
    }

    test('Go-only env: no Go key is sent to the Zen endpoint', () async {
      final env = envWith('''
ACTIVE_PROVIDER=opencode-go
OPENCODE_GO_API_KEY=go-secret
LLM_API_KEY=go-secret
LLM_BASE_URL=https://opencode.ai/inference/go/openai/v1
''');
      final result = await zenService(env).optionsFor(
        'opencode-zen',
        fetchLive: true,
      );

      expect(captured, hasLength(1));
      expect(
        captured.single.url.toString(),
        'https://opencode.ai/inference/openai/v1/models',
      );
      expect(captured.single.headers['Authorization'], isNot(contains('go-secret')));
      expect(result.authenticated, isFalse);
      // Cold catalog (no wire evidence service here): chat-completions only.
      expect(result.models, ['deepseek-v4.1-flash']);
    });

    test('Zen env fields are ignored; Zen key is never sent to Go', () async {
      final env = envWith('''
ACTIVE_PROVIDER=opencode-zen
LLM_BASE_URL=https://opencode.ai/inference/go/openai/v1
OPENCODE_API_KEY=zen-secret
OPENCODE_ZEN_BASE_URL=https://opencode.ai/inference/go/openai/v1
OPENCODE_ZEN_MODEL=gpt-image-2.5-sunburst
''');
      final result = await zenService(env).optionsFor(
        'opencode-zen',
        fetchLive: true,
      );
      expect(captured, hasLength(1));
      expect(
        captured.single.url.toString(),
        'https://opencode.ai/inference/openai/v1/models',
      );
      expect(captured.single.headers.containsKey('Authorization'), isFalse);
      expect(result.selectedModel, isNull);
      expect(result.models, ['deepseek-v4.1-flash']);

      // Direction two: the Zen key from env never reaches a Go request.
      final goEnv = envWith('''
OPENCODE_API_KEY=zen-secret
OPENCODE_ZEN_BASE_URL=https://opencode.ai/inference/go/openai/v1
OPENCODE_ZEN_MODEL=gpt-image-2.5-sunburst
LLM_BASE_URL=https://opencode.ai/inference/go/openai/v1
''');
      captured = [];
      final goService = ModelOptionsService(
        goEnv,
        ProviderCredentialResolver(
          goEnv,
          ProviderCredentialStore(
            storePath: '${tempSanadHome.path}/provider_auth.json',
          ),
        ),
        clientFactory: () => _MockClient((request) async {
          captured.add(request);
          return http.Response(
            jsonEncode({'data': [{'id': 'kimi-k3'}]}),
            200,
          );
        }),
      );
      await goService.optionsFor('opencode-go', fetchLive: true);
      expect(captured, hasLength(1));
      expect(
        captured.single.url.toString(),
        'https://opencode.ai/inference/go/openai/v1/models',
      );
      expect(captured.single.headers.containsKey('Authorization'), isFalse);
    });

    test('presets are chat-completions only when live fetch is off', () async {
      final env = envWith('OPENCODE_API_KEY=zen-secret\n');
      final result = await zenService(env).optionsFor(
        'opencode-zen',
        fetchLive: false,
      );
      expect(result.models, [
        'deepseek-v4.1-flash',
        'kimi-k3',
        'minimax-m3',
      ]);
    });

    test('malformed non-Zen live list keeps main parse and fallback', () async {
      final env = envWith('ANTHROPIC_API_KEY=sk-anthropic-test\n');
      final service = ModelOptionsService(
        env,
        ProviderCredentialResolver(
          env,
          ProviderCredentialStore(
            storePath: '${tempSanadHome.path}/provider_auth.json',
          ),
        ),
        clientFactory: () => _MockClient((request) async {
          return http.Response(
            jsonEncode({
              'data': [null, {'id': 'valid'}],
            }),
            200,
          );
        }),
      );
      final result = await service.optionsFor('anthropic', fetchLive: true);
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
