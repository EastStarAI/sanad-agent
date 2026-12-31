/// OpenCode Zen (cards 765, 828): an instance-only provider that offers Chat,
/// Responses and Messages models through one decision, each wire on one exact
/// address.
/// Synthetic rows and mock transports only; no real key and no live request.
library;

import 'dart:convert';

import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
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
import 'package:sanad_agent/core/provider_thinking/native_thinking_directive.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_cache_resolver.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/core/setup/provider_setup.dart';
import 'package:sanad_agent/engine/adapters/base_anthropic_adapter.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/codex_responses_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:test/test.dart';

import '../../interfaces/platforms/sanad_gateway/handlers/support/provider_handler_harness.dart';

const _zenBase = 'https://opencode.ai/inference/openai/v1';
const _goBase = 'https://opencode.ai/inference/go/openai/v1';
const _messagesBase = 'https://opencode.ai/inference/anthropic/v1';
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
        _row('claude-haiku-5-5', api: 'messages', base: _messagesBase),
        _row('gemini-4-argon', api: 'interactions'),
        _row('deepseek-v4.1-flash-free'),
        _row('gpt-6-luna-free', api: 'responses'),
        _row('claude-free', api: 'messages', base: _messagesBase),
        _row('some-image', type: 'image', api: 'images'),
        _row('gpt-image', type: 'image', api: 'responses'),
        {'value': 'undeclared'},
      ]);
      expect((await offers()).picker, [
        _model,
        'gpt-6-luna',
        'claude-haiku-5-5',
      ]);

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
      'unknown wire': [_row(_model, api: 'interactions')],
      'Responses on the Messages address': [
        _row(_model, api: 'responses', base: _messagesBase),
      ],
      'Messages on the Chat address': [_row(_model, api: 'messages')],
      'Messages on the Go address': [
        _row(
          _model,
          api: 'messages',
          base: 'https://opencode.ai/inference/go/anthropic/v1',
        ),
      ],
      'two wires and no recommendation': [
        {
          'value': _model,
          'model_metadata': {
            'type': 'chat',
            'api': {'responses': {}, 'messages': {}},
          },
        },
      ],
      'image type': [_row(_model, type: 'image')],
      'Go address': [_row(_model, base: _goBase)],
      'foreign address': [_row(_model, base: 'https://evil.example/v1')],
      'two rows that disagree': [
        _row(_model),
        _row(_model, api: 'messages', base: _messagesBase),
      ],
      'Responses and Messages rows': [
        _row(_model, api: 'responses'),
        _row(_model, api: 'messages', base: _messagesBase),
      ],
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

  test('models.dev evidence admits three wires and refuses the rest', () {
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
      'messages': entry(npm: '@ai-sdk/anthropic', api: _messagesBase),
      'messages-elsewhere': entry(npm: '@ai-sdk/anthropic', api: _zenBase),
      'responses-free': entry(npm: '@ai-sdk/openai', api: _zenBase),
      'responses-image': entry(npm: '@ai-sdk/openai', out: 'image'),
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
      ['plain', 'chat', 'responses', 'messages'],
    );
    expect(service.zen.decide(zen, 'chat').wire, ProviderZenPolicy.chatWire);
    // The row and models.dev must agree.
    expect(
      service.zen.offered(zen, [
        _row('plain'),
        _row('messages'),
        _row('responses'),
        _row('chat', api: 'responses'),
      ]),
      [_row('plain')],
    );
    expect(
      () => service.create(
        templateId: 'opencode-zen',
        displayName: 'Zen 2',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'google',
      ),
      _refused,
    );
  });

  final wires =
      <
        String,
        ({
          String model,
          String base,
          String url,
          String apiMode,
          Type adapter,
          Map<String, String> auth,
          List<Map<String, dynamic>> events,
        })
      >{
        'responses': (
          model: 'gpt-6-luna',
          base: _zenBase,
          url: '$_zenBase/responses',
          apiMode: 'codex_responses',
          adapter: CodexResponsesAdapter,
          auth: {'authorization': 'Bearer $harnessApiKey'},
          events: [
            {'type': 'response.output_text.delta', 'delta': 'Reading'},
            {
              'type': 'response.completed',
              'response': {
                'status': 'completed',
                'usage': {'input_tokens': 19, 'output_tokens': 7},
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {'type': 'output_text', 'text': 'Reading'},
                    ],
                  },
                  {
                    'type': 'function_call',
                    'id': 'fc_1',
                    'call_id': 'call-1',
                    'name': 'read_file',
                    'arguments': '{"path":"a.txt"}',
                  },
                ],
              },
            },
          ],
        ),
        'messages': (
          model: 'claude-haiku-5-5',
          base: _messagesBase,
          url: '$_messagesBase/messages',
          apiMode: 'anthropic_messages',
          adapter: BaseAnthropicAdapter,
          auth: {'authorization': 'Bearer $harnessApiKey'},
          events: [
            {
              'type': 'message_start',
              'message': {
                'usage': {'input_tokens': 19},
              },
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'text_delta', 'text': 'Reading'},
            },
            {
              'type': 'content_block_start',
              'index': 1,
              'content_block': {
                'type': 'tool_use',
                'id': 'call-1',
                'name': 'read_file',
                'input': {},
              },
            },
            {
              'type': 'content_block_delta',
              'index': 1,
              'delta': {
                'type': 'input_json_delta',
                'partial_json': '{"path":"a.txt"}',
              },
            },
            {'type': 'content_block_stop', 'index': 1},
            {
              'type': 'message_delta',
              'delta': {'stop_reason': 'tool_use'},
              'usage': {'output_tokens': 7},
            },
            {'type': 'message_stop'},
          ],
        ),
      };
  for (final MapEntry(key: api, value: wire) in wires.entries) {
    group('the $api wire', () {
      final tools = [
        ToolSchema(
          name: 'read_file',
          description: 'Reads a file',
          parameters: const {'type': 'object', 'properties': {}},
        ),
      ];
      final history = [Message(role: MessageRole.user, content: 'hi')];
      late ProviderInstance zen;

      setUp(() async {
        zen = readyZen([_row(wire.model, api: api, base: wire.base)]);
        await h.credentials.applyApiKeyEdit(
          zen.id,
          action: CredentialAction.replace,
          newApiKey: harnessApiKey,
        );
      });

      /// The adapter that the runtime itself builds, on a mock transport.
      (LLMAdapter, LLMRequestOptions) turn(http.Client Function() client) {
        final runtime = AgentRuntimeService(
          h.config,
          h.repo,
          credService: h.credentials,
        );
        final route = runtime.resolveSignature(
          providerId: zen.id,
          modelId: wire.model,
        );
        expect(route.normalizedBaseUrl, wire.base);
        expect(route.apiMode, wire.apiMode);
        final adapter = runtime.adapterFor(route);
        expect(adapter.runtimeType, wire.adapter);
        return (
          adapter,
          LLMRequestOptions(
            providerInstanceId: zen.id,
            sessionId: 'session-zen',
            requestClientFactory: client,
          ),
        );
      }

      test('is picked, default, recent and a failover target', () async {
        h.repo.update(
          h.repo.findById(zen.id)!.copyWith(status: InstanceStatus.ready),
        );
        h.instances.setDefault(zen.id, defaultModel: wire.model);
        RecentModelSelectionService(
          h.repo,
        ).selectModel(instanceId: zen.id, modelId: wire.model);
        final shown = await offers();
        expect(shown.picker, [wire.model]);
        expect(shown.recents, [wire.model]);
        expect(shown.snapshot['default_model'], wire.model);
        expect(failoverTo(wire.model), zen.id);
      });

      test('streams text and a tool call, then sends the result', () async {
        final seen = <http.Request>[];
        final (adapter, options) = turn(
          () => MockClient((request) async {
            seen.add(request);
            return http.Response(
              wire.events.map((e) => 'data: ${jsonEncode(e)}\n\n').join(),
              200,
            );
          }),
        );
        final chunks = await adapter
            .generateStream(history, tools: tools, options: options)
            .toList();
        expect(
          chunks.map((c) => c.message.content).join(),
          contains('Reading'),
        );
        expect(
          chunks.last.usage,
          api == 'messages'
              ? containsPair('prompt_tokens', 19)
              : containsPair('input_tokens', 19),
        );
        expect(
          chunks.last.usage,
          api == 'messages'
              ? containsPair('completion_tokens', 7)
              : containsPair('output_tokens', 7),
        );
        final call = chunks
            .expand((c) => c.message.toolCalls ?? const <ToolCall>[])
            .single;
        expect(call.id, 'call-1');
        expect(call.name, 'read_file');
        expect(call.arguments, {'path': 'a.txt'});

        await adapter
            .generateStream(
              [
                ...history,
                Message(
                  role: MessageRole.assistant,
                  content: 'Reading',
                  toolCalls: [call],
                ),
                Message(
                  role: MessageRole.tool,
                  content: 'file body',
                  toolCallId: call.id,
                ),
              ],
              tools: tools,
              options: options,
            )
            .drain<void>();
        expect(seen.map((r) => r.url.toString()), [wire.url, wire.url]);
        for (final request in seen) {
          for (final MapEntry(:key, :value) in wire.auth.entries) {
            expect(request.headers[key], value);
          }
          expect(request.headers['x-api-key'], isNull);
          for (final header in [
            'chatgpt-account-id',
            'openai-beta',
            'originator',
            'session_id',
            'x-client-request-id',
          ]) {
            expect(request.headers[header], isNull, reason: header);
          }
          expect(request.headers['x-opencode-session'], 'session-zen');
          final body = jsonDecode(request.body) as Map;
          expect(body['model'], wire.model);
          expect(body['stream'], isTrue);
          expect(body['tools'], hasLength(1));
        }
        expect(seen.last.body, contains('call-1'));
        expect(seen.last.body, contains('file body'));
      });

      test('reports a server error and follows no redirect', () async {
        for (final (status, location) in [
          (500, null),
          for (final code in [301, 302, 303, 307, 308]) ...[
            (code, '${wire.base}/elsewhere'),
            (code, 'https://evil.example/v1'),
          ],
        ]) {
          final urls = <String>[];
          // A guard that follows must not survive around Zen's key.
          final (adapter, options) = turn(
            () => CredentialRedirectClient(
              MockClient((request) async {
                urls.add(request.url.toString());
                return http.Response(
                  '{"error":{"message":"boom"}}',
                  status,
                  headers: {'location': ?location},
                );
              }),
            ),
          );
          final failure = throwsA(
            location?.contains('evil') ?? false
                ? isA<CrossOriginRedirectException>()
                : isA<LlmHttpException>().having(
                    (e) => e.statusCode,
                    'statusCode',
                    status,
                  ),
          );
          await expectLater(
            adapter.generateResponse(history, options: options),
            failure,
          );
          await expectLater(
            adapter.generateStream(history, options: options).drain<void>(),
            failure,
          );
          expect(urls, [wire.url, wire.url], reason: '$status $location');
        }
      });

      test('a thinking choice follows the wire of the decision', () {
        Map<String, dynamic>? catalog(String _, String model) => {
          'reasoning': true,
          'reasoning_options': [
            {
              'type': 'effort',
              'values': ['low', 'high'],
            },
          ],
          'provider': {
            'npm': api == 'messages' ? '@ai-sdk/anthropic' : '@ai-sdk/openai',
            'api': wire.base,
          },
        };
        final resolved = ThinkingSelectionResolver(
          instances: h.repo,
          cacheResolver: ThinkingControlCacheResolver(h.repo),
          assembler: buildDefaultThinkingCapabilityAssembler(
            modelsDevLookup: catalog,
          ),
          registry: buildProviderThinkingRegistry(),
        ).resolve(
          providerInstanceId: zen.id,
          modelId: wire.model,
          selectionId: 'high',
        );
        expect(
          resolved.directive,
          api == 'messages'
              ? isA<AnthropicAdaptiveDirective>()
              : isA<ResponsesReasoningDirective>(),
        );
      });
    });
  }

  for (final (first, next) in [
    ('responses', 'messages'),
    ('messages', 'responses'),
  ]) {
    test('a turn admitted on $first keeps it when the list moves to $next',
        () async {
      const id = 'moving-model';
      Map<String, dynamic> listed(String api) {
        final row = _row(id, api: api, base: wires[api]!.base);
        (row['model_metadata'] as Map)['thinking_control'] = {
          'status': 'supported',
          'wire': api == 'messages'
              ? 'anthropic_adaptive'
              : 'codex_responses_effort',
          'options': {'high': 'high'},
        };
        return row;
      }

      final zen = readyZen([listed(first)]);
      final seen = <http.Request>[];
      final client = MockClient((request) async {
        seen.add(request);
        final api = request.url.path.endsWith('/messages')
            ? 'messages'
            : 'responses';
        // A plain answer without the tool call, so the turn ends.
        final events = api == 'messages'
            ? [
                wires[api]!.events[1],
                {
                  'type': 'message_delta',
                  'delta': {'stop_reason': 'end_turn'},
                  'usage': {'output_tokens': 1},
                },
                wires[api]!.events.last,
              ]
            : [
                {
                  'type': 'response.completed',
                  'response': {
                    'status': 'completed',
                    'output': [
                      {
                        'type': 'message',
                        'role': 'assistant',
                        'content': [
                          {'type': 'output_text', 'text': 'Reading'},
                        ],
                      },
                    ],
                  },
                },
              ];
        return http.Response(
          events.map((e) => 'data: ${jsonEncode(e)}\n\n').join(),
          200,
        );
      });
      final runtime = AgentRuntimeService(
        h.config,
        h.repo,
        adapterFactory: (route) {
          final profile = zenProfile.withRouteWire(
            apiMode: route.apiMode!,
            protocol: route.protocol,
            baseUrl: route.normalizedBaseUrl,
          );
          return route.apiMode == 'anthropic_messages'
              ? BaseAnthropicAdapter(
                  h.config,
                  profile,
                  baseUrlOverride: route.normalizedBaseUrl,
                  apiKeyOverride: harnessApiKey,
                  defaultModelOverride: route.modelId,
                  client: client,
                )
              : CodexResponsesAdapter(
                  h.config,
                  profile,
                  baseUrlOverride: route.normalizedBaseUrl,
                  apiKeyOverride: harnessApiKey,
                  defaultModelOverride: route.modelId,
                  client: client,
                );
        },
      );
      final services = GetIt.instance;
      services.registerSingleton<AgentRuntimeService>(runtime);
      services.registerSingleton<ProviderInstanceRepository>(h.repo);
      services.registerSingleton<ThinkingSelectionResolver>(
        ThinkingSelectionResolver(
          instances: h.repo,
          cacheResolver: ThinkingControlCacheResolver(h.repo),
          assembler: buildDefaultThinkingCapabilityAssembler(),
          registry: buildProviderThinkingRegistry(),
        ),
      );
      addTearDown(() {
        services.unregister<AgentRuntimeService>();
        services.unregister<ProviderInstanceRepository>();
        services.unregister<ThinkingSelectionResolver>();
      });
      SessionManager.resetForTesting();
      services.registerSingleton<AgentStateDatabase>(h.db);
      addTearDown(() => services.unregister<AgentStateDatabase>());
      final runner = AgentRunner(
        runtime.defaultAdapter(),
        ToolsRegistry(),
        SessionManager(),
      );
      var turn = 0;
      // Between admission and the first send, the list moves the model.
      runner.configureRootMessageCommitted((_) {
        if (++turn != 1) return;
        h.repo.upsertModelCache(
          instanceId: zen.id,
          cacheKey: 'models',
          models: [listed(next)],
          fetchedAt: DateTime.utc(2026, 12, 31),
          source: 'live',
          configRevision: zen.configRevision,
          credentialRevision: zen.credentialRevision,
        );
      });

      Future<void> send() => runner
          .streamMessage('hi', providerId: zen.id, model: id, thinkingMode: 'high')
          .drain<void>();
      await send();
      await send();

      expect(seen.map((r) => r.url.toString()), [
        wires[first]!.url,
        wires[next]!.url,
      ]);
      for (final (request, api) in [(seen.first, first), (seen.last, next)]) {
        final body = jsonDecode(request.body) as Map;
        expect(
          api == 'messages' ? body['output_config'] : body['reasoning'],
          containsPair('effort', 'high'),
          reason: api,
        );
      }
    });
  }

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
              {'id': 'gemini-4-argon', ...row, 'recommended_api': 'google'},
            ],
          }),
          200,
        );
      }),
    );
    final zen = readyZen(const []);
    final live = await adapter.getAvailableModels();
    expect(live.map((m) => m.value), [
      'kimi-k3',
      'gpt-6-luna',
      'gemini-4-argon',
    ]);
    expect(
      h.instances.zen.offered(zen, live).map((m) => m.value),
      ['kimi-k3', 'gpt-6-luna'],
    );
  });
}
