/// Task 1301 (card 765), round 3 (review 1305) — OpenCode Zen is an
/// instance-only provider with one model-eligibility decision. Synthetic
/// fixtures only; no key, sign-in or paid request.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_config_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_base.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_policy.dart';
import 'package:sanad_agent/core/setup/provider_setup.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/opencode_session_affinity.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_model_projection.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

const _zenBaseUrl = 'https://opencode.ai/inference/openai/v1';
const _zenAnthropicApi = 'https://opencode.ai/inference/anthropic/v1';
const _goBaseUrl = 'https://opencode.ai/inference/go/openai/v1';

ModelsDevService _zenCatalog() {
  final path = p.join(
    Directory.current.path,
    'test',
    'engine',
    'adapters',
    'fixtures',
    'opencode_zen_models_dev.json',
  );
  return ModelsDevService(cacheFilePathOverride: path);
}

Map<String, dynamic> _row(
  String id, {
  String? type = 'chat',
  String? recommendedApi = 'chat-completions',
  String apiBase = _zenBaseUrl,
}) => {
  'value': id,
  'model_metadata': {
    'id': id,
    'type': ?type,
    'recommended_api': ?recommendedApi,
    'api': {
      ?recommendedApi: {'base_url': apiBase},
    },
  },
};

Map<String, dynamic> _catalogEntry({
  String? npm,
  String? api = _zenBaseUrl,
}) => {
  'id': 'm',
  'provider': {
    'npm': ?npm,
    'api': ?api,
  },
};

void main() {
  final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
  final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;

  group('OpenCode Zen template (task 1301)', () {
    test('is an instance-only key template beside Go, pay per use', () {
      expect(zen.name, 'opencode-zen');
      expect(zen.displayName, 'OpenCode Zen');
      expect(zen.description, contains('Pay per use'));
      expect(zen.defaultBaseUrl, _zenBaseUrl);
      // Round 3: no environment or legacy field names exist on Zen at all.
      expect(zen.envApiKeyName, isNull);
      expect(zen.envBaseUrlName, isNull);
      expect(zen.envModelName, isNull);
      expect(zen.genericEnvFallback, isFalse);
      expect(zen.authType, 'api_key');
      expect(zen.requiresApiKey, isTrue);
      expect(zen.effectiveAuthMethods, [ProviderAuthMethod.apiKey]);
      expect(zen.apiMode, 'chat_completions');
      expect(zen.effectiveProtocol, ProviderProtocol.openaiCompatible);
      expect(zen.catalogModelWire, isTrue);
      expect(zen.thinkingPolicyId, 'openai_chat_effort');
      expect(zen.aliases, containsAll(['opencode_zen', 'zen']));
      expect(zen.abilities, [ProviderAbility.chat]);
      expect(
        zen.fallbackModels,
        ['deepseek-v4.1-flash', 'kimi-k3', 'minimax-m3'],
      );
    });

    test('Go template keeps main behaviour and env fields', () {
      expect(go.name, 'opencode-go');
      expect(go.description, '\$10/month subscription for open coding models');
      expect(go.defaultBaseUrl, _goBaseUrl);
      expect(go.legacyBaseUrls, ['https://opencode.ai/zen/go/v1']);
      expect(go.envApiKeyName, 'OPENCODE_GO_API_KEY');
      expect(go.envModelName, 'OPENCODE_GO_MODEL');
      expect(go.envBaseUrlName, 'OPENCODE_GO_BASE_URL');
      expect(go.aliases, ['opencode_go', 'go', 'opencode-go-sub']);
      expect(go.fallbackModels.first, 'kimi-k3');
      expect(go.abilities, [ProviderAbility.chat, ProviderAbility.decisions]);
      expect(go.catalogModelWire, isTrue);
      expect(go.genericEnvFallback, isTrue);
    });
  });

  group('one Zen eligibility function', () {
    final lookup = _zenCatalog().modelEntrySync;

    ZenModelDecision decide(
      String id, {
      Map<String, dynamic>? row,
      ModelWireEntryLookup? wireLookup,
    }) => ProviderZenPolicy.decide(
      template: zen,
      modelId: id,
      cachedEntry: row,
      lookup: wireLookup,
    );

    test('uses dispatch evidence for presets, rows and models.dev', () {
      // Presets work cold; unknown/free/unsupported never do.
      expect(decide('deepseek-v4.1-flash').allowed, isTrue);
      expect(decide('unknown-model').allowed, isFalse);
      expect(decide('deepseek-v4.1-flash-free').allowed, isFalse);
      // Chat-completions row needs chat type and a valid Zen base.
      expect(
        decide(
          'deepseek-v4.1-flash',
          row: _row('deepseek-v4.1-flash'),
        ).allowed,
        isTrue,
      );
      expect(
        decide('some-image', row: _row('some-image', type: 'image')).allowed,
        isFalse,
      );
      expect(
        decide(
          'some-model',
          row: _row('some-model', apiBase: _goBaseUrl),
        ).allowed,
        isFalse,
      );
      expect(
        decide(
          'some-model',
          row: _row('some-model', apiBase: 'https://evil.example/v1'),
        ).allowed,
        isFalse,
      );
      // Responses/Messages require the same models.dev evidence dispatch uses.
      final luna = _row('gpt-6-luna', recommendedApi: 'responses');
      final haiku = _row('claude-haiku-5-5', recommendedApi: 'messages');
      expect(decide('gpt-6-luna', row: luna).allowed, isFalse);
      expect(decide('claude-haiku-5-5', row: haiku).allowed, isFalse);
      expect(
        decide('gpt-6-luna', row: luna, wireLookup: lookup).allowed,
        isTrue,
      );
      expect(
        decide('claude-haiku-5-5', row: haiku, wireLookup: lookup).allowed,
        isTrue,
      );
      // Typed ids use lookup evidence directly, not names or guesses.
      expect(decide('gpt-6-luna', wireLookup: lookup).allowed, isTrue);
      expect(decide('claude-haiku-5-5', wireLookup: lookup).allowed, isTrue);
      expect(decide('gemini-4-argon', wireLookup: lookup).allowed, isFalse);
      expect(decide('gpt-image-2.5-sunburst', wireLookup: lookup).allowed, isFalse);
      // A catalog entry on another host or the Go path is refused.
      expect(
        ProviderZenPolicy.decide(
          template: zen,
          modelId: 'gpt-6-luna',
          lookup: (_, _) => _catalogEntry(npm: '@ai-sdk/openai', api: _goBaseUrl),
        ).allowed,
        isFalse,
      );
      expect(
        ProviderZenPolicy.decide(
          template: zen,
          modelId: 'gpt-6-luna',
          lookup: (_, _) => _catalogEntry(
            npm: '@ai-sdk/openai',
            api: 'https://evil.example/v1',
          ),
        ).allowed,
        isFalse,
      );
    });

    test('other templates keep main classification exactly', () {
      expect(
        ProviderModelProjection.normalizeCachedModels(
          [
            _row('gemini-4-argon', recommendedApi: 'interactions'),
          ],
          templateId: 'opencode-go',
          protocol: ProviderProtocol.openaiCompatible,
        ),
        hasLength(1),
      );
      expect(
        ProviderModelProjection.normalizeCachedModels(
          [
            {
              'value': 'claude-sonnet-5-6',
              'model_metadata': {'type': 'model'},
            },
          ],
          templateId: 'anthropic',
          protocol: ProviderProtocol.anthropicCompatible,
        ),
        hasLength(1),
      );
    });
  });

  group('Zen instance base is fixed', () {
    late AgentStateDatabase state;
    late ProviderInstanceRepository repo;
    late ProviderInstanceService service;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      repo = ProviderInstanceRepository.fromDatabase(state.db);
      service = ProviderInstanceService(
        repo,
        modelWireLookup: _zenCatalog().modelEntrySync,
      );
    });

    tearDown(() => state.dispose());

    test('refuses another host, Go path, or short root before storing', () {
      for (final base in [
        _goBaseUrl,
        'https://opencode.ai/zen/go/v1',
        'https://opencode.ai/inference',
        'https://evil.example/inference/openai/v1',
      ]) {
        expect(
          () => service.create(
            templateId: 'opencode-zen',
            displayName: 'Zen bad base',
            authMethod: ProviderAuthMethod.apiKey,
            baseUrl: base,
            defaultModel: 'deepseek-v4.1-flash',
          ),
          throwsA(isA<ArgumentError>()),
          reason: base,
        );
      }
      expect(repo.findAll(), isEmpty);
      // The fixed base and trailing slash are accepted.
      final ok = service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen fixed',
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: '$_zenBaseUrl/',
        defaultModel: 'deepseek-v4.1-flash',
      );
      expect(ProviderZenBase.isFixedInstanceBase(ok.baseUrl), isTrue);
    });

    test('update refuses invalid base and model before any write', () {
      final created = service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen edit',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
      );
      expect(
        () => service.validateMetadataEdit(
          created.id,
          baseUrl: _goBaseUrl,
          defaultModel: 'deepseek-v4.1-flash-free',
        ),
        throwsA(anything),
      );
      expect(
        () => service.updateMetadata(
          created.id,
          defaultModel: 'deepseek-v4.1-flash-free',
        ),
        throwsA(isA<ProviderAbilityException>()),
      );
      expect(repo.findById(created.id)!.defaultModel, 'deepseek-v4.1-flash');
      expect(repo.findById(created.id)!.baseUrl, _zenBaseUrl);
    });

    test('attaching a key to an invalid Zen base is refused first', () async {
      final created = service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen key',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
      );
      repo.update(created.copyWith(baseUrl: _goBaseUrl));
      final secrets = MemoryProviderSecretStore();
      final credentials = ProviderCredentialService(repo, secrets);
      await expectLater(
        credentials.applyApiKeyEdit(
          created.id,
          action: CredentialAction.replace,
          newApiKey: 'sk-must-not-store',
        ),
        throwsStateError,
      );
      expect(secrets.listIds(), isEmpty);
    });

    test('create refuses ineligible defaults; warm evidence accepts routed model', () {
      expect(
        () => service.create(
          templateId: 'opencode-zen',
          displayName: 'Zen free',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'deepseek-v4.1-flash-free',
        ),
        throwsA(isA<ProviderAbilityException>()),
      );
      // Cold catalog refuses a Responses model.
      final cold = ProviderInstanceService(repo);
      expect(
        () => cold.create(
          templateId: 'opencode-zen',
          displayName: 'Zen cold',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-6-luna',
        ),
        throwsA(isA<ProviderAbilityException>()),
      );
      final warm = service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen warm',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-6-luna',
      );
      expect(warm.defaultModel, 'gpt-6-luna');
    });
  });

  group('no environment or legacy path at all', () {
    late Directory home;
    late EnvFileService env;

    setUp(() {
      home = Directory.systemTemp.createTempSync('sanad_zen_round3_');
      env = EnvFileService(envPath: p.join(home.path, '.env'));
    });

    tearDown(() {
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    test('Config ignores OPENCODE_* and generic LLM_* for Zen', () {
      final config = Config(
        environment: const {
          'ACTIVE_PROVIDER': 'opencode-zen',
          'OPENCODE_API_KEY': 'zen-env-key',
          'OPENCODE_ZEN_BASE_URL': _goBaseUrl,
          'OPENCODE_ZEN_MODEL': 'gpt-image-2.5-sunburst',
          'LLM_API_KEY': 'generic-go-key',
          'LLM_BASE_URL': _goBaseUrl,
          'LLM_MODEL': 'gpt-image-2.5-sunburst',
        },
      );
      expect(config.apiKeyFor(zen), '');
      expect(config.baseUrlFor(zen), _zenBaseUrl);
      expect(config.llmApiKey, '');
      expect(config.llmBaseUrl, _zenBaseUrl);
      expect(config.llmModel, 'deepseek-v4.1-flash');
      // Go keeps the main generic fallback.
      expect(config.apiKeyFor(go), 'generic-go-key');
      expect(config.baseUrlFor(go), _goBaseUrl);
    });

    test('credential resolver, state and legacy writes never use env', () async {
      await env.upsert({
        'ACTIVE_PROVIDER': 'opencode-zen',
        'OPENCODE_API_KEY': 'zen-env-key',
        'OPENCODE_ZEN_BASE_URL': _goBaseUrl,
        'OPENCODE_ZEN_MODEL': 'gpt-image-2.5-sunburst',
        'LLM_API_KEY': 'generic-go-key',
        'LLM_BASE_URL': _goBaseUrl,
        'LLM_MODEL': 'gpt-image-2.5-sunburst',
      });
      final credStore = ProviderCredentialStore(
        storePath: p.join(home.path, 'provider_auth.json'),
      );
      final resolver = ProviderCredentialResolver(env, credStore);
      expect(resolver.resolve('opencode-zen').isReady, isFalse);

      final stateService = ProviderStateService(env, credStore);
      final zenState = stateService.allStates().firstWhere(
        (s) => s.id == 'opencode-zen',
      );
      expect(zenState.configured, isFalse);
      expect(zenState.authenticated, isFalse);
      expect(zenState.isCurrent, isFalse);
      expect(zenState.selectedModel, isNull);
      expect(zenState.keyEnv, isNull);

      final selection = ModelSelectionService(env);
      expect(selection.recommendedDefault('opencode-zen'), 'deepseek-v4.1-flash');
      await expectLater(
        selection.setDefault(
          providerId: 'opencode-zen',
          model: 'gpt-6-luna',
          apiKey: 'sk-must-not-write',
        ),
        throwsA(isA<ArgumentError>()),
      );

      final configService = ProviderConfigService(env, credStore);
      await expectLater(
        configService.saveApiKey(
          providerId: 'opencode-zen',
          apiKey: 'sk-must-not-write',
          baseUrl: _goBaseUrl,
          model: 'gpt-6-luna',
          makeActive: true,
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        configService.saveCustomEndpoint(
          baseUrl: _zenBaseUrl,
          model: 'gpt-6-luna',
          apiKey: 'sk-must-not-write',
          providerId: 'opencode-zen',
          makeActive: true,
        ),
        throwsA(isA<ArgumentError>()),
      );

      expect(env.get('LLM_API_KEY'), 'generic-go-key');
      expect(env.get('LLM_BASE_URL'), _goBaseUrl);
      expect(env.get('LLM_MODEL'), 'gpt-image-2.5-sunburst');
      expect(env.get('ACTIVE_PROVIDER'), 'opencode-zen');
      expect(env.get('OPENCODE_ZEN_BASE_URL'), _goBaseUrl);

      final setup = ProviderSetupManager({
        'ACTIVE_PROVIDER': 'opencode-zen',
        'LLM_BASE_URL': _zenBaseUrl,
        'LLM_API_KEY': 'generic-go-key',
      });
      expect(setup.isActiveProvider('opencode-zen', _zenBaseUrl), isFalse);
      expect(
        setup.activeModelForProvider('opencode-zen', 'deepseek-v4.1-flash'),
        isNull,
      );
    });
  });

  group('per-model wire and catalog reads', () {
    test('maps Zen catalog packages and refuses foreign/Go catalog hosts', () {
      final catalog = _zenCatalog();
      ProviderModelWire? wireFor(
        String model, {
        ModelWireEntryLookup? lookup,
      }) => ProviderModelWire.fromCatalog(
        template: zen,
        entry: lookup != null
            ? lookup('opencode-zen', model)
            : catalog.modelEntrySync('opencode-zen', model),
      );

      final responses = wireFor('gpt-6-luna')!;
      expect(responses.apiMode, 'codex_responses');
      expect(responses.protocol, ProviderProtocol.openaiCompatible);
      expect(responses.baseUrl, _zenBaseUrl);

      final messages = wireFor('claude-haiku-5-5')!;
      expect(messages.apiMode, 'anthropic_messages');
      expect(messages.protocol, ProviderProtocol.anthropicCompatible);
      expect(messages.baseUrl, _zenAnthropicApi);

      expect(wireFor('deepseek-v4.1-flash'), isNull);
      expect(wireFor('gemini-3.7-flash'), isNull);
      expect(wireFor('absent-model'), isNull);
      expect(
        wireFor(
          'gpt-6-luna',
          lookup: (_, _) => _catalogEntry(
            npm: '@ai-sdk/openai',
            api: _goBaseUrl,
          ),
        ),
        isNull,
      );
      expect(
        wireFor(
          'gpt-6-luna',
          lookup: (_, _) => _catalogEntry(
            npm: '@ai-sdk/openai',
            api: 'https://evil.example/v1',
          ),
        ),
        isNull,
      );
      expect(ModelsDevService.providerToModelsDev['opencode-zen'], 'opencode');
    });

    test('catalog signature works before a model is chosen or with bad default', () {
      final state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      final repo = ProviderInstanceRepository.fromDatabase(state.db);
      final instances = ProviderInstanceService(repo);
      final runtime = AgentRuntimeService(
        Config(),
        repo,
        modelsDevService: _zenCatalog(),
      );
      // Repo insert through service is refused for free default, so insert a
      // valid instance then point it at the bad default, as old state might.
      final created = instances.create(
        templateId: 'opencode-zen',
        displayName: 'Zen Catalog',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
      );
      repo.update(created.copyWith(defaultModel: 'deepseek-v4.1-flash-free'));
      final signature = runtime.resolveCatalogSignature(providerId: created.id);
      expect(signature.templateId, 'opencode-zen');
      expect(signature.normalizedBaseUrl, _zenBaseUrl);
      expect(signature.modelId, 'deepseek-v4.1-flash-free');
      // A chat route with the bad default is refused before transport.
      expect(
        () => runtime.resolveSignature(providerId: created.id),
        throwsA(isA<ProviderAbilityException>()),
      );
    });
  });

  group('turn admission uses the one Zen decision', () {
    late AgentStateDatabase state;
    late ProviderInstanceRepository repo;
    late ProviderInstanceService instances;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      repo = ProviderInstanceRepository.fromDatabase(state.db);
      instances = ProviderInstanceService(
        repo,
        modelWireLookup: _zenCatalog().modelEntrySync,
      );
    });

    tearDown(() => state.dispose());

    test('refuses free/unknown/cold-routed/foreign ids; routes warm wires', () async {
      final warm = AgentRuntimeService(
        Config(),
        repo,
        modelsDevService: _zenCatalog(),
        credService: ProviderCredentialService(
          repo,
          MemoryProviderSecretStore(),
        ),
      );
      final cold = AgentRuntimeService(Config(), repo);
      final instance = instances.create(
        templateId: 'opencode-zen',
        displayName: 'Zen Route',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
        makeDefault: true,
      );
      for (final bad in [
        'deepseek-v4.1-flash-free',
        'gpt-image-2.5-sunburst',
        'unknown-model',
      ]) {
        expect(
          () => warm.resolveSignature(providerId: instance.id, modelId: bad),
          throwsA(isA<ProviderAbilityException>()),
          reason: bad,
        );
      }
      expect(
        () => cold.resolveSignature(
          providerId: instance.id,
          modelId: 'gpt-6-luna',
        ),
        throwsA(isA<ProviderAbilityException>()),
      );
      expect(
        () => warm.resolveSignature(
          providerId: instance.id,
          modelId: 'gemini-4-argon',
        ),
        throwsA(isA<ProviderAbilityException>()),
      );
      final luna = warm.resolveSignature(
        providerId: instance.id,
        modelId: 'gpt-6-luna',
      );
      expect(luna.apiMode, 'codex_responses');
      expect(luna.normalizedBaseUrl, _zenBaseUrl);
      final haiku = warm.resolveSignature(
        providerId: instance.id,
        modelId: 'claude-haiku-5-5',
      );
      expect(haiku.apiMode, 'anthropic_messages');
      expect(haiku.protocol, ProviderProtocol.anthropicCompatible);
      expect(haiku.normalizedBaseUrl, _zenAnthropicApi);
    });

    test('refuses a stored Go base before adapter or secret resolution', () {
      final runtime = AgentRuntimeService(
        Config(),
        repo,
        credService: ProviderCredentialService(
          repo,
          MemoryProviderSecretStore(),
        ),
      );
      final created = instances.create(
        templateId: 'opencode-zen',
        displayName: 'Zen Old Base',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
      );
      repo.update(created.copyWith(baseUrl: _goBaseUrl));
      expect(
        () => runtime.resolveSignature(providerId: created.id),
        throwsStateError,
      );
      expect(
        () => runtime.resolveCatalogSignature(providerId: created.id),
        throwsStateError,
      );
    });
  });

  group('decided Go-adjacent places (task 1301 point 4)', () {
    test('session affinity applies to Zen like Go', () {
      final headers = withOpenCodeSessionAffinity(
        headers: const {},
        providerName: 'opencode-zen',
        baseUrl: _zenBaseUrl,
        sessionId: 'ses_zen',
      );
      expect(headers[openCodeSessionHeader], 'ses_zen');
    });
  });
}
