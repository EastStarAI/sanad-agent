/// OpenCode Zen (card 765): an instance-only provider that offers Chat
/// Completions models only, through one decision and on one exact address.
/// Synthetic rows and mock transports only; no real key and no live request.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/credential_redirect_client.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_config_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_policy.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/core/setup/provider_setup.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:test/test.dart';

import '../../interfaces/platforms/sanad_gateway/handlers/support/provider_handler_harness.dart';

const _zenBase = 'https://opencode.ai/inference/openai/v1';
const _goBase = 'https://opencode.ai/inference/go/openai/v1';
const _model = 'big-pickle';

Map<String, dynamic> _row(
  String id, {
  String type = 'chat',
  String api = 'chat-completions',
  String base = _zenBase,
}) => {
  'value': id,
  'model_metadata': {
    'type': type,
    'recommended_api': api,
    'api': {
      api: {'base_url': base},
    },
  },
};

final _refused = throwsA(isA<ProviderAbilityException>());

void main() {
  final h = installProviderHandlerHarness();
  final zenProfile = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
  final goProfile = ProviderRegistry.findByNameOrAlias('opencode-go')!;

  /// A ready Zen connection holding [rows] as its cached catalog.
  ProviderInstance readyZen(List<Map<String, dynamic>> rows) {
    final created = h.createInstance(
      templateId: 'opencode-zen',
      displayName: 'Zen',
      defaultModel: 'kimi-k3',
    );
    h.repo.upsertModelCache(
      instanceId: created.id,
      cacheKey: 'models',
      models: rows,
      fetchedAt: DateTime.utc(2026, 12, 31),
      source: 'live',
      configRevision: created.configRevision,
      credentialRevision: created.credentialRevision,
    );
    h.repo.update(created.copyWith(status: InstanceStatus.ready));
    return h.repo.findById(created.id)!;
  }

  String? failoverTo(String model) {
    final go = h.createInstance(
      templateId: 'opencode-go',
      displayName: 'Go',
      defaultModel: model,
    );
    return RuntimeRecoveryService(
          h.repo,
          ProviderRateLimiter(),
          autoFailoverEnabled: true,
        )
        .selectFailoverCandidate(
          failedInstanceId: go.id,
          requestedModelId: model,
          excludedInstanceIds: const {},
        )
        ?.id;
  }

  /// What the two chat surfaces offer: snapshot, then the recents list.
  Future<({Map snapshot, List<Object?> picker, List<Object?> recents})>
  offers() async {
    final snapshot = h.payloadOf(await h.snapshot());
    final recents = h.payloadOf(await h.recentList());
    List<Object?> ids(Object? rows, String key) => [
      for (final row in rows as List) (row as Map)[key],
    ];
    final row = (snapshot['instances'] as List).cast<Map>().firstWhere(
      (row) => row['display_name'] == 'Zen',
    );
    expect(ids(snapshot['recent'], 'model_id'), ids(recents['recent'], 'model_id'));
    return (
      snapshot: {...row, 'default_instance_id': snapshot['default_instance_id']},
      picker: ids(row['models'], 'value'),
      recents: ids(recents['recent'], 'model_id'),
    );
  }

  group('one decision, one row, models.dev unavailable', () {
    test('a cached Chat model goes from picker to an admitted turn', () async {
      final zen = readyZen([
        _row(_model),
        _row('gpt-6-luna', api: 'responses'),
        _row('claude-haiku-5-5', api: 'messages'),
        _row('gemini-4-argon', api: 'interactions'),
        _row('deepseek-v4.1-flash-free'),
        _row('some-image', type: 'image', api: 'images'),
        {'value': 'undeclared'},
      ]);
      expect((await offers()).picker, [_model]);

      h.instances.setDefault(zen.id, defaultModel: _model);
      RecentModelSelectionService(
        h.repo,
      ).selectModel(instanceId: zen.id, modelId: _model);
      final after = await offers();
      expect(after.snapshot['default_model'], _model);
      expect(after.snapshot['default_instance_id'], zen.id);
      expect(after.recents, [_model]);

      expect(failoverTo(_model), zen.id);

      final runtime = AgentRuntimeService(h.config, h.repo);
      final turn = runtime.resolveSignature(providerId: zen.id);
      expect(turn.modelId, _model);
      expect(turn.protocol, ProviderProtocol.openaiCompatible);
      expect(turn.normalizedBaseUrl, _zenBase);
      expect(turn.apiMode, isNull);
      expect(runtime.adapterFor(turn).runtimeType, BaseOpenAIAdapter);
    });

    test('a refresh keeps every row and the policy still decides', () async {
      Map<String, dynamic> live(Map<String, dynamic> row) => {
        'id': row['value'],
        ...row['model_metadata'] as Map<String, dynamic>,
      };
      final zen = readyZen([_row(_model)]);
      h.instances.setDefault(zen.id, defaultModel: _model);
      expect((await offers()).picker, [_model]);

      final modelsDev = ModelsDevService(
        cacheFilePathOverride: '${h.home}/no_models_dev.json',
        client: MockClient((_) async => http.Response('', 503)),
      );
      final runtime = AgentRuntimeService(
        h.config,
        h.repo,
        modelsDevService: modelsDev,
        adapterFactory: (signature) => BaseOpenAIAdapter(
          h.config,
          zenProfile,
          baseUrlOverride: signature.normalizedBaseUrl,
          apiKeyOverride: harnessApiKey,
          defaultModelOverride: signature.modelId,
          modelsDevService: modelsDev,
          client: MockClient((request) async {
            expect(request.url.toString(), '$_zenBase/models');
            return http.Response(
              jsonEncode({
                'data': [
                  live(_row(_model)),
                  live(_row('deepseek-v4-pro')),
                  live(_row('north-mini', api: 'messages')),
                  // Two rows that disagree must both reach the policy.
                  live(_row('split')),
                  live(_row('split', api: 'responses')),
                  {'id': 'undeclared'},
                ],
              }),
              200,
            );
          }),
        ),
      );
      final cache = ProviderModelCacheService(
        h.repo,
        runtime,
        buildDefaultThinkingCapabilityAssembler(),
        modelsDevService: modelsDev,
      );
      addTearDown(cache.dispose);

      final refreshed = await cache.refresh(zen.id, manual: true);
      expect(refreshed.map((m) => m.value), [
        _model,
        'deepseek-v4-pro',
        'north-mini',
        'split',
        'split',
        'undeclared',
      ]);
      expect(h.repo.readModelCache(zen.id, 'models')!['source'], 'live');

      final after = await offers();
      expect(after.picker, [_model, 'deepseek-v4-pro']);
      expect(after.snapshot['default_model'], _model);
      expect(after.snapshot['default_instance_id'], zen.id);
      h.instances.setDefault(zen.id, defaultModel: _model);

      final turn = runtime.resolveSignature(providerId: zen.id);
      expect(turn.modelId, _model);
      expect(turn.normalizedBaseUrl, _zenBase);
      for (final refused in ['north-mini', 'split', 'undeclared']) {
        expect(
          () => runtime.resolveSignature(providerId: zen.id, modelId: refused),
          _refused,
          reason: refused,
        );
      }
    });

    final conflicts = <String, List<Map<String, dynamic>>>{
      'no row': [],
      'Responses wire': [_row(_model, api: 'responses')],
      'Messages wire': [_row(_model, api: 'messages')],
      'image type': [_row(_model, type: 'image')],
      'Go address': [_row(_model, base: _goBase)],
      'foreign address': [_row(_model, base: 'https://evil.example/v1')],
      'two rows that disagree': [_row(_model), _row(_model, api: 'messages')],
    };
    for (final MapEntry(key: name, value: rows) in conflicts.entries) {
      test('$name is refused at every surface', () async {
        final zen = readyZen(rows);
        expect(
          () => h.instances.updateMetadata(zen.id, defaultModel: _model),
          _refused,
        );
        expect(
          () => h.instances.setDefault(zen.id, defaultModel: _model),
          _refused,
        );

        // Old state may already name the model as default and as a recent.
        h.repo.update(zen.copyWith(defaultModel: _model));
        h.repo.setDefault(zen.id);
        RecentModelSelectionService(
          h.repo,
        ).selectModel(instanceId: zen.id, modelId: _model);
        final shown = await offers();
        expect(shown.picker, isEmpty);
        expect(shown.recents, isEmpty);
        expect(shown.snapshot['default_model'], isNull);
        expect(shown.snapshot['default_instance_id'], isNull);
        expect(() => h.instances.setDefault(zen.id), _refused);
        expect(failoverTo(_model), isNull);
        final runtime = AgentRuntimeService(h.config, h.repo);
        expect(() => runtime.resolveSignature(providerId: zen.id), _refused);
        // Reading the catalog chooses no model and still works.
        expect(
          runtime.resolveCatalogSignature(providerId: zen.id).normalizedBaseUrl,
          _zenBase,
        );
      });
    }
  });

  test('models.dev evidence admits Chat and refuses every other wire', () {
    Map<String, dynamic> entry({String? npm, String? api, String out = 'text'}) =>
        {
          'modalities': {
            'output': [out],
          },
          'provider': {'npm': ?npm, 'api': ?api},
        };
    final catalog = <String, Map<String, dynamic>>{
      'plain': {'id': 'plain'},
      'chat': entry(npm: '@ai-sdk/openai-compatible', api: _zenBase),
      'responses': entry(npm: '@ai-sdk/openai', api: _zenBase),
      'messages': entry(npm: '@ai-sdk/anthropic'),
      'google': entry(npm: '@ai-sdk/google'),
      'image': entry(out: 'image'),
      'go-address': entry(api: _goBase),
      'chat-free': entry(npm: '@ai-sdk/openai-compatible'),
      // A preset loses to evidence against it.
      'kimi-k3': entry(npm: '@ai-sdk/anthropic'),
    };
    final service = ProviderInstanceService(
      h.repo,
      modelsDevLookup: (_, model) => catalog[model],
    );
    final zen = service.create(
      templateId: 'opencode-zen',
      displayName: 'Zen',
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'minimax-m3',
    );
    expect(
      catalog.keys.where((id) => service.zen.decide(zen, id).allowed),
      ['plain', 'chat'],
    );
    expect(service.zen.decide(zen, 'chat').wire, ProviderZenPolicy.chatWire);
    // The row and models.dev must agree.
    expect(
      service.zen.offered(zen, [_row('plain'), _row('messages')]),
      [_row('plain')],
    );
    expect(
      () => service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen 2',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'responses',
      ),
      _refused,
    );
  });

  test('only the exact address takes a key, an edit or a turn', () async {
    final zen = readyZen([_row(_model)]);
    for (final base in [
      _goBase,
      'https://opencode.ai/zen/v1',
      'https://opencode.ai/inference',
      'https://opencode.ai/inference/anthropic/v1',
      '$_zenBase/extra',
      '$_zenBase?x=1',
      'http://opencode.ai/inference/openai/v1',
      'https://opencode.ai:8443/inference/openai/v1',
      'https://evil.example/inference/openai/v1',
    ]) {
      expect(
        () => h.instances.create(
          templateId: 'opencode-zen',
          displayName: 'Zen 2',
          authMethod: ProviderAuthMethod.apiKey,
          baseUrl: base,
        ),
        _refused,
        reason: base,
      );
      expect(
        () => h.instances.updateMetadata(zen.id, baseUrl: base),
        _refused,
        reason: base,
      );
      expect(
        () => h.instances.validateMetadataEdit(zen.id, baseUrl: base),
        _refused,
        reason: base,
      );
    }
    expect(
      () => h.instances.updateMetadata(
        zen.id,
        protocol: ProviderProtocol.anthropicCompatible,
      ),
      _refused,
    );
    expect(
      h.instances.updateMetadata(zen.id, baseUrl: '$_zenBase/').baseUrl,
      _zenBase,
    );

    h.repo.update(h.repo.findById(zen.id)!.copyWith(baseUrl: _goBase));
    await expectLater(
      h.credentials.applyApiKeyEdit(
        zen.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      ),
      _refused,
    );
    expect(h.secrets.listIds(), isEmpty);
    final runtime = AgentRuntimeService(h.config, h.repo);
    expect(
      () => runtime.resolveSignature(providerId: zen.id, modelId: _model),
      _refused,
    );
    expect(
      () => runtime.resolveCatalogSignature(providerId: zen.id),
      _refused,
    );
  });

  group('redirects of a request that carries the key', () {
    /// Answers [status] to a redirect on the same origin, then 500. Returns
    /// the addresses that saw the key.
    Future<List<String>> hops(
      bool zen,
      int status,
      Future<void> Function(BaseOpenAIAdapter adapter) call, {
      String location = '/inference/go/openai/v1/elsewhere',
    }) async {
      final seen = <String>[];
      final mock = MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer $harnessApiKey');
        seen.add(request.url.toString());
        return seen.length == 1
            ? http.Response('', status, headers: {'location': location})
            : http.Response('', 500);
      });
      final adapter = BaseOpenAIAdapter(
        h.config,
        zen ? zenProfile : goProfile,
        baseUrlOverride: zen ? _zenBase : _goBase,
        apiKeyOverride: harnessApiKey,
        defaultModelOverride: _model,
        // A guard that follows must not survive around Zen's key.
        client: CredentialRedirectClient(mock),
      );
      try {
        await call(adapter);
      } catch (_) {
        // The provider answer is an error by design; only the hops matter.
      }
      return seen;
    }

    final history = [Message(role: MessageRole.user, content: 'hi')];
    Future<void> list(BaseOpenAIAdapter a) => a.getAvailableModels();
    Future<void> chat(BaseOpenAIAdapter a) => a.generateResponse(history);
    Future<void> stream(BaseOpenAIAdapter a) => a.generateStream(history).drain();

    for (final status in [301, 302, 303, 307, 308]) {
      test('Zen follows no $status, on or off its origin', () async {
        for (final location in [
          '/inference/go/openai/v1/elsewhere',
          '$_zenBase/elsewhere',
          'https://evil.example/v1',
        ]) {
          for (final call in [chat, stream]) {
            expect(await hops(true, status, call, location: location), [
              '$_zenBase/chat/completions',
            ]);
          }
          final listed = await hops(true, status, list, location: location);
          expect(listed.first, '$_zenBase/models');
          expect(listed, everyElement(endsWith('/models')));
        }
      });
    }

    test('Go still follows what it followed', () async {
      const target = 'https://opencode.ai/inference/go/openai/v1/elsewhere';
      expect(await hops(false, 302, list), contains(target));
      expect(await hops(false, 303, chat), ['$_goBase/chat/completions', target]);
      expect(await hops(false, 303, stream), [
        '$_goBase/chat/completions',
        target,
      ]);
      expect(await hops(false, 307, chat), ['$_goBase/chat/completions']);
    });
  });

  test('environment values never give Zen a key, address or model', () async {
    const values = {
      'ACTIVE_PROVIDER': 'opencode-zen',
      'OPENCODE_API_KEY': 'zen-env-key',
      'OPENCODE_ZEN_BASE_URL': _goBase,
      'OPENCODE_ZEN_MODEL': 'gpt-6-luna',
      'LLM_API_KEY': 'generic-go-key',
      'LLM_BASE_URL': _goBase,
      'LLM_MODEL': 'gpt-6-luna',
    };
    final config = Config(environment: values);
    expect(config.apiKeyFor(zenProfile), '');
    expect(config.baseUrlFor(zenProfile), _zenBase);
    expect(config.llmApiKey, '');
    expect(config.llmBaseUrl, _zenBase);
    expect(config.llmModel, 'deepseek-v4.1-flash');
    expect(config.apiKeyFor(goProfile), 'generic-go-key');
    expect(config.baseUrlFor(goProfile), _goBase);

    await h.env.upsert(values);
    expect(
      ProviderCredentialResolver(h.env, h.credStore)
          .resolve('opencode-zen')
          .isReady,
      isFalse,
    );
    final state = ProviderStateService(
      h.env,
      h.credStore,
    ).allStates().firstWhere((s) => s.id == 'opencode-zen');
    expect(state.configured, isFalse);
    expect(state.authenticated, isFalse);
    expect(state.isCurrent, isFalse);
    expect(state.selectedModel, isNull);
    final setup = ProviderSetupManager({...values, 'LLM_BASE_URL': _zenBase});
    expect(setup.isActiveProvider('opencode-zen', _zenBase), isFalse);
    expect(setup.activeModelForProvider('opencode-zen', 'x'), isNull);

    // The legacy writers refuse it and leave every value in place.
    final legacy = ProviderConfigService(h.env, h.credStore);
    for (final write in [
      () => ModelSelectionService(h.env).setDefault(
        providerId: 'opencode-zen',
        model: _model,
        apiKey: harnessApiKey,
      ),
      () => legacy.saveApiKey(providerId: 'opencode-zen', apiKey: harnessApiKey),
      () => legacy.saveCustomEndpoint(
        baseUrl: _zenBase,
        model: _model,
        apiKey: harnessApiKey,
        providerId: 'opencode-zen',
      ),
    ]) {
      await expectLater(write(), throwsArgumentError);
    }
    for (final MapEntry(:key, :value) in values.entries) {
      expect(h.env.get(key), value);
    }
  });

  test('a models.dev-less model list still reads the live rows', () async {
    final adapter = BaseOpenAIAdapter(
      h.config,
      zenProfile,
      baseUrlOverride: _zenBase,
      apiKeyOverride: harnessApiKey,
      client: MockClient((request) async {
        expect(request.url.toString(), '$_zenBase/models');
        final row = _row('kimi-k3')['model_metadata'] as Map;
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'kimi-k3', ...row},
              {'id': 'gpt-6-luna', ...row, 'recommended_api': 'responses'},
            ],
          }),
          200,
        );
      }),
    );
    final zen = readyZen(const []);
    final live = await adapter.getAvailableModels();
    expect(live.map((m) => m.value), ['kimi-k3', 'gpt-6-luna']);
    expect(
      h.instances.zen.offered(zen, live).map((m) => m.value),
      ['kimi-k3'],
    );
  });
}
