import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempWorkDir;
  late Directory tempSanadHome;

  setUp(() async {
    tempWorkDir = await Directory.systemTemp.createTemp('sanad-provider-state');
    tempSanadHome = await Directory.systemTemp.createTemp(
      'sanad-provider-home',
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

  test('API key provider saved in .env is configured and current', () {
    final env = envWith('''
ACTIVE_PROVIDER=openrouter
OPENROUTER_API_KEY=sk-or-test
OPENROUTER_MODEL=mistralai/mistral-large-2512
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);

    final openrouter = service.allStates().firstWhere(
      (s) => s.id == 'openrouter',
    );
    expect(openrouter.configured, isTrue);
    expect(openrouter.authenticated, isTrue);
    expect(openrouter.isCurrent, isTrue);
    expect(openrouter.selectedModel, equals('mistralai/mistral-large-2512'));
    expect(openrouter.authStatus, equals('authenticated'));
  });

  test('more than one provider can be saved simultaneously', () {
    final env = envWith('''
ACTIVE_PROVIDER=openrouter
OPENROUTER_API_KEY=sk-or-test
OPENAI_API_KEY=sk-openai-test
OPENAI_MODEL=gpt-4o
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);

    final states = service.allStates();
    final openrouter = states.firstWhere((s) => s.id == 'openrouter');
    final openai = states.firstWhere((s) => s.id == 'openai');

    expect(openrouter.configured, isTrue);
    expect(openrouter.isCurrent, isTrue);
    expect(openai.configured, isTrue);
    expect(openai.isCurrent, isFalse);
    expect(openai.selectedModel, equals('gpt-4o'));
  });

  test('active provider differs from a saved provider', () {
    final env = envWith('''
ACTIVE_PROVIDER=anthropic
ANTHROPIC_API_KEY=sk-anthropic-test
OPENROUTER_API_KEY=sk-or-test
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);

    final states = service.allStates();
    final anthropic = states.firstWhere((s) => s.id == 'anthropic');
    final openrouter = states.firstWhere((s) => s.id == 'openrouter');

    expect(anthropic.isCurrent, isTrue);
    expect(openrouter.isCurrent, isFalse);
    expect(openrouter.configured, isTrue);
  });

  test('OAuth provider saved in credential store is authenticated', () async {
    final env = envWith('ACTIVE_PROVIDER=openai-codex');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    await credStore.write(
      ProviderAuthRecord(
        providerId: 'openai-codex',
        accessToken: 'access-123',
        refreshToken: 'refresh-456',
        expiresAt: DateTime.now()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch,
        status: 'authenticated',
      ),
    );
    final service = ProviderStateService(env, credStore);
    final codex = service.allStates().firstWhere((s) => s.id == 'openai-codex');
    expect(codex.configured, isTrue);
    expect(codex.authenticated, isTrue);
    expect(codex.isCurrent, isTrue);
    expect(codex.authStatus, equals('authenticated'));
  });

  test('legacy .env token without OAuth session is relogin_required', () {
    final env = envWith('''
ACTIVE_PROVIDER=openai-codex
CHATGPT_SESSION_TOKEN=legacy-token
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);
    final codex = service.allStates().firstWhere((s) => s.id == 'openai-codex');
    expect(codex.configured, isTrue);
    expect(codex.authenticated, isFalse);
    expect(codex.authStatus, equals('relogin_required'));
    expect(codex.warning, isNotNull);
  });

  // Repair round 1: env inference must resolve exactly as on the plan
  // branch. This table fails if any card-1209 inference branch returns.
  // Values are the plan-branch results (no ACTIVE_PROVIDER, neutral model);
  // the only allowed difference is the removed dead xai-oauth branch.
  test('env inference matches the plan branch address for address', () {
    const planValues = <String, String>{
      'https://api.z.ai/api/anthropic': 'anthropic',
      'https://api.z.ai/api/paas/v4': 'custom',
      'https://opencode.ai/inference/go/anthropic': 'anthropic',
      'https://api.moonshot.ai/anthropic': 'anthropic',
      'https://api.z.ai/api/coding/paas/v4': 'custom',
      'http://localhost:8080/v1': 'custom',
      'http://localhost:9931/v1': 'custom',
      'https://gateway.example/v1/team1234': 'custom',
      'https://nvidia.example/v1/1234': 'nvidia',
      'https://api.x.ai/v1': 'xai',
      'https://api.grok.com/v1': 'xai',
      'https://api.moonshot.cn/v1': 'custom',
      'https://api.moonshot.ai/v1': 'custom',
      'https://opencode.ai/zen/go/v1': 'custom',
      'https://opencode.ai/inference/go/openai/v1': 'custom',
      'https://x.com/i/api/v1/grok': 'xai',
    };

    for (final entry in planValues.entries) {
      // A competing provider-specific key is present on purpose: inference
      // must ignore it, exactly as on the plan branch.
      final env = envWith('''
LLM_BASE_URL=${entry.key}
LLM_MODEL=neutral-model
ZAI_API_KEY=sk-zai-test
ZAI_CODING_API_KEY=sk-zai-coding-test
KIMI_API_KEY=sk-kimi-test
OPENCODE_GO_API_KEY=sk-go-test
''');
      final credStore = ProviderCredentialStore(
        storePath: '${tempSanadHome.path}/provider_auth.json',
      );
      final service = ProviderStateService(env, credStore);
      expect(
        service.resolveActiveProviderId(),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('stored old opencode-go address counts as current (1209)', () {
    final env = envWith('''
LLM_BASE_URL=https://opencode.ai/zen/go/v1
LLM_MODEL=kimi-k2.7-code
OPENCODE_GO_API_KEY=sk-go-test
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);

    final go = service.allStates().firstWhere((s) => s.id == 'opencode-go');
    expect(go.isCurrent, isTrue);
    expect(go.configured, isTrue);
    expect(go.selectedModel, equals('kimi-k2.7-code'));
  });

  // Task 1301 round 2 (review 1305): the short /inference root belongs to
  // no new provider; Zen is recognised only by its own full base, and the
  // generic key never configures it. Go recognition stays as on main.
  test('stored /inference root is not Zen; generic key does not configure it', () {
    final env = envWith('''
LLM_BASE_URL=https://opencode.ai/inference
LLM_API_KEY=sk-generic-test
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);
    final states = service.allStates();

    final zen = states.firstWhere((s) => s.id == 'opencode-zen');
    expect(zen.isCurrent, isFalse);
    expect(zen.configured, isFalse);
    final go = states.firstWhere((s) => s.id == 'opencode-go');
    expect(go.isCurrent, isTrue);
    expect(go.configured, isTrue);
  });

  test('Zen full stored base with its own key is current and configured', () {
    final env = envWith('''
LLM_BASE_URL=https://opencode.ai/inference/openai/v1
OPENCODE_API_KEY=sk-zen-test
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);
    final zen = service
        .allStates()
        .firstWhere((s) => s.id == 'opencode-zen');
    expect(zen.isCurrent, isTrue);
    expect(zen.configured, isTrue);
  });

  test('providersPayload returns unified contract shape', () {
    final env = envWith('''
ACTIVE_PROVIDER=openrouter
OPENROUTER_API_KEY=sk-or-test
LLM_MODEL=mistralai/mistral-large-2512
''');
    final credStore = ProviderCredentialStore(
      storePath: '${tempSanadHome.path}/provider_auth.json',
    );
    final service = ProviderStateService(env, credStore);
    final payload = service.providersPayload();

    expect(payload['active_provider'], equals('openrouter'));
    expect(payload['active_model'], equals('mistralai/mistral-large-2512'));
    expect(payload['providers'], isA<List>());
  });
}
