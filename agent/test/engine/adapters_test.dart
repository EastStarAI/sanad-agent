import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/model_metadata.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/base_anthropic_adapter.dart';
import 'package:sanad_agent/engine/adapters/ollama_adapter.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/provider_payload_decode_exception.dart';
import 'package:sanad_agent/core/provider_thinking/native_thinking_directive.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_wire_vocabulary.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/engine/llm_request_dumper.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';

class MockConfig extends Config {
  /// Pins the context-window policy so an adapter test never reads the
  /// developer's real Sanad Home or depends on it.
  MockConfig({super.modelAwarePolicy});

  @override
  String get llmApiKey => 'test-key';
  @override
  String get llmBaseUrl => 'https://api.test.com';
  @override
  String get llmModel => 'test-model';

  @override
  String apiKeyFor(ProviderProfile profile) => 'test-key';
  @override
  String baseUrlFor(ProviderProfile profile) => 'https://api.test.com';
}

class OpenRouterMockConfig extends MockConfig {
  @override
  String get llmBaseUrl => 'https://openrouter.ai/api/v1';

  @override
  String get llmModel => 'openai/gpt-5.5';

  @override
  String baseUrlFor(ProviderProfile profile) => 'https://openrouter.ai/api/v1';
}

class NvidiaAutoDetectConfig extends Config {
  NvidiaAutoDetectConfig({super.environment});

  @override
  String get activeProvider => '';
}

class StreamingTestClient extends http.BaseClient {
  final http.StreamedResponse Function(http.BaseRequest request) _handler;

  StreamingTestClient(this._handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return _handler(request);
  }
}

String getTempCachePath() {
  final tempDir = Directory.systemTemp.createTempSync('models_dev_test_');
  return p.join(tempDir.path, 'models_dev_cache.json');
}

void _cleanupTempCache(String path) {
  try {
    final file = File(path);
    if (file.existsSync()) {
      file.deleteSync();
    }
    final parent = Directory(p.dirname(path));
    if (parent.existsSync()) {
      parent.deleteSync(recursive: true);
    }
  } catch (_) {}
}

void main() {
  final config = MockConfig();

  group('BaseOpenAIAdapter (Standard OpenAI Profile)', () {
    final profile = ProviderRegistry.findByNameOrAlias('openai')!;

    test('should parse successful response', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'Hello from OpenAI',
                },
              },
            ],
          }),
          200,
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ]);

      expect(response.message.content, 'Hello from OpenAI');
    });

    test(
      'returns fallback models instead of throwing on malformed base URL',
      () async {
        final adapter = BaseOpenAIAdapter(
          config,
          profile,
          baseUrlOverride: 'not a url',
        );

        final models = await adapter.getAvailableModels();

        expect(models, isNotEmpty);
        expect(adapter.availableModelsSource, equals('fallback'));
        expect(adapter.lastModelsException, isNotNull);
      },
    );

    test('uses the global cap for a cloud model unknown everywhere', () async {
      final adapter = BaseOpenAIAdapter(config, profile);

      for (final model in [
        'unknown-small-local-model',
        'gpt-6-unlisted-small-variant',
      ]) {
        expect(await adapter.getContextLimit(model), 358000);
      }
    });

    test('keeps the conservative fallback when the cap is disabled', () async {
      final uncapped = MockConfig(
        modelAwarePolicy: ModelAwareRuntimePolicy(
          contextModelLimits: const {},
          maxLimit: 0,
          compaction: ModelAwareRuntimePolicy.defaults.compaction,
        ),
      );
      final adapter = BaseOpenAIAdapter(uncapped, profile);

      for (final model in [
        'unknown-small-local-model',
        'gpt-6-unlisted-small-variant',
      ]) {
        expect(
          await adapter.getContextLimit(model),
          ModelMetadata.unknownContextLimit,
        );
      }
    });

    test('strips copied config prefixes before model discovery', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.toString(), 'https://api.cursor.com/v1/models');
        return http.Response(jsonEncode({'data': []}), 200);
      });
      final adapter = BaseOpenAIAdapter(
        config,
        profile,
        client: mockClient,
        baseUrlOverride: 'url https://api.cursor.com/v1',
      );

      await adapter.getAvailableModels();
    });

    test('should filter models using ModelsDevService', () async {
      final tempCachePath = getTempCachePath();
      addTearDown(() => _cleanupTempCache(tempCachePath));

      final mockRegistryData = {
        'openai': {
          'name': 'OpenAI',
          'models': {
            'gpt-4o': {
              'name': 'GPT-4o',
              'tool_call': true,
              'reasoning': false,
              'limit': {'context': 128000},
            },
            'text-embedding-3-small': {
              'name': 'Text Embedding 3 Small',
              'tool_call': false,
              'reasoning': false,
              'limit': {'context': 8192},
            },
          },
        },
      };

      final mockHttpClient = MockClient((request) async {
        if (request.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'gpt-4o'},
                {'id': 'text-embedding-3-small'},
              ],
            }),
            200,
          );
        }
        return http.Response(jsonEncode(mockRegistryData), 200);
      });

      final modelsDevService = ModelsDevService(
        client: mockHttpClient,
        cacheFilePathOverride: tempCachePath,
      );
      final adapter = BaseOpenAIAdapter(
        config,
        profile,
        client: mockHttpClient,
        modelsDevService: modelsDevService,
      );

      final models = await adapter.getAvailableModels();
      final values = models.map((m) => m.value).toList();

      expect(values, contains('gpt-4o'));
      expect(values, isNot(contains('text-embedding-3-small')));
    });

    test(
      'should keep live family variants when models.dev misses exact GLM ids',
      () async {
        final tempCachePath = getTempCachePath();
        addTearDown(() => _cleanupTempCache(tempCachePath));

        final zaiCodingProfile = ProviderRegistry.findByNameOrAlias(
          'zai-coding',
        )!;
        final mockHttpClient = MockClient((request) async {
          if (request.url.path.endsWith('/models')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'glm-4.5'},
                  {'id': 'glm-4.5-air'},
                  {'id': 'glm-4.6'},
                  {'id': 'glm-4.7'},
                  {'id': 'glm-5'},
                  {'id': 'glm-5-turbo'},
                  {'id': 'glm-5.1'},
                  {'id': 'glm-5.2'},
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'zai-coding-plan': {
                'name': 'Z.AI Coding Plan',
                'models': {
                  'glm-4.5-air': {
                    'tool_call': true,
                    'reasoning': true,
                    'limit': {'context': 131072},
                  },
                  'glm-4.7': {
                    'tool_call': true,
                    'reasoning': true,
                    'limit': {'context': 204800},
                  },
                  'glm-5-turbo': {
                    'tool_call': true,
                    'reasoning': true,
                    'limit': {'context': 200000},
                  },
                  'glm-5.1': {
                    'tool_call': true,
                    'reasoning': true,
                    'limit': {'context': 200000},
                  },
                  'glm-5.2': {
                    'tool_call': true,
                    'reasoning': true,
                    'limit': {'context': 1000000},
                  },
                },
              },
            }),
            200,
          );
        });

        final modelsDevService = ModelsDevService(
          client: mockHttpClient,
          cacheFilePathOverride: tempCachePath,
        );
        final adapter = BaseOpenAIAdapter(
          config,
          zaiCodingProfile,
          client: mockHttpClient,
          modelsDevService: modelsDevService,
        );

        final models = await adapter.getAvailableModels();
        final values = models.map((m) => m.value).toList();

        expect(
          values,
          containsAll([
            'glm-4.5',
            'glm-4.5-air',
            'glm-4.6',
            'glm-4.7',
            'glm-5',
            'glm-5-turbo',
            'glm-5.1',
            'glm-5.2',
          ]),
        );
      },
    );

    test('should extract reasoning from tags', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '<thought>Thinking process</thought>Actual answer',
                },
              },
            ],
          }),
          200,
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([]);

      expect(response.message.reasoning, 'Thinking process');
      expect(response.message.content, 'Actual answer');
    });

    test(
      'uses one request builder for sync and stream reasoning options',
      () async {
        final capturedBodies = <Map<String, dynamic>>[];
        final mockClient = StreamingTestClient((request) {
          final body = jsonDecode((request as http.Request).body);
          capturedBodies.add((body as Map).cast<String, dynamic>());
          final isStream = body['stream'] == true;
          final payload = isStream
              ? [
                  'data: ${jsonEncode({
                    'choices': [
                      {
                        'delta': {'content': 'Hello'},
                        'finish_reason': 'stop',
                      },
                    ],
                  })}',
                  'data: [DONE]',
                ].join('\n')
              : jsonEncode({
                  'choices': [
                    {
                      'message': {'content': 'Hello'},
                      'finish_reason': 'stop',
                    },
                  ],
                });
          return http.StreamedResponse(
            Stream.value(utf8.encode(payload)),
            200,
            headers: {
              'content-type': isStream
                  ? 'text/event-stream'
                  : 'application/json',
            },
          );
        });
        final openRouterProfile = ProviderRegistry.findByNameOrAlias(
          'openrouter',
        )!;
        final adapter = BaseOpenAIAdapter(
          config,
          openRouterProfile,
          client: mockClient,
        );
        const options = LLMRequestOptions(
          thinkingDirective: OpenAiEffortDirective('high'),
          maxOutputTokens: 4096,
        );

        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'o3',
          options: options,
        );
        await adapter
            .generateStream(
              [Message(role: MessageRole.user, content: 'Hi')],
              modelOverride: 'o3',
              options: options,
            )
            .toList();

        expect(capturedBodies, hasLength(2));
        expect(capturedBodies[0]['reasoning'], {
          'enabled': true,
          'effort': 'high',
        });
        expect(capturedBodies[0].containsKey('reasoning_effort'), isFalse);
        expect(capturedBodies[0]['max_completion_tokens'], 4096);
        final streamOnlyKeys = {'stream', 'stream_options'};
        expect(
          Map.of(capturedBodies[1])
            ..removeWhere((key, _) => streamOnlyKeys.contains(key)),
          capturedBodies[0],
        );
      },
    );

    test(
      'uses top-level reasoning_effort for OpenAI Chat sync and stream',
      () async {
        final capturedBodies = <Map<String, dynamic>>[];
        final mockClient = StreamingTestClient((request) {
          final body = jsonDecode((request as http.Request).body);
          capturedBodies.add((body as Map).cast<String, dynamic>());
          final isStream = body['stream'] == true;
          final payload = isStream
              ? [
                  'data: ${jsonEncode({
                    'choices': [
                      {
                        'delta': {'content': 'Hello'},
                        'finish_reason': 'stop',
                      },
                    ],
                  })}',
                  'data: [DONE]',
                ].join('\n')
              : jsonEncode({
                  'choices': [
                    {
                      'message': {'content': 'Hello'},
                      'finish_reason': 'stop',
                    },
                  ],
                });
          return http.StreamedResponse(
            Stream.value(utf8.encode(payload)),
            200,
            headers: {
              'content-type': isStream
                  ? 'text/event-stream'
                  : 'application/json',
            },
          );
        });
        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
        const options = LLMRequestOptions(
          thinkingDirective: OpenAiEffortDirective('medium'),
        );

        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'o3',
          options: options,
        );
        await adapter
            .generateStream(
              [Message(role: MessageRole.user, content: 'Hi')],
              modelOverride: 'o3',
              options: options,
            )
            .toList();

        expect(capturedBodies, hasLength(2));
        expect(capturedBodies[0]['reasoning_effort'], 'medium');
        expect(capturedBodies[0].containsKey('reasoning'), isFalse);
        final streamOnlyKeys = {'stream', 'stream_options'};
        expect(
          Map.of(capturedBodies[1])
            ..removeWhere((key, _) => streamOnlyKeys.contains(key)),
          capturedBodies[0],
        );
      },
    );

    test(
      'uses nested google thinking_config for Gemini profile requests',
      () async {
        late Map<String, dynamic> requestBody;
        final geminiProfile = ProviderRegistry.findByNameOrAlias('gemini')!;
        final mockClient = MockClient((request) async {
          requestBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Hello'},
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
          );
        });
        final adapter = BaseOpenAIAdapter(
          config,
          geminiProfile,
          client: mockClient,
        );

        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'gemini-2.5-flash',
          options: const LLMRequestOptions(
            thinkingDirective: GoogleBudgetDirective(8192),
          ),
        );

        expect(requestBody['extra_body'], {
          'google': {
            'thinking_config': {'thinking_budget': 8192},
          },
        });
        expect(requestBody.containsKey('reasoning_effort'), isFalse);
      },
    );

    test(
      'prefers structured reasoning and preserves guarded provider state',
      () async {
        late Map<String, dynamic> requestBody;
        final reasoningDetails = [
          {
            'type': 'reasoning.encrypted',
            'data': 'opaque',
            'summary': 'Structured thought',
          },
        ];
        final mockClient = MockClient((request) async {
          requestBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': '<thought>tag fallback</thought>Final answer',
                    'reasoning_content': 'Structured thought',
                    'reasoning_details': reasoningDetails,
                  },
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
          );
        });
        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
        const options = LLMRequestOptions(providerInstanceId: 'provider-1');

        final first = await adapter.generateResponse([], options: options);
        expect(first.message.reasoning, 'Structured thought');
        expect(first.message.content, 'Final answer');
        expect(first.finishReason, LLMFinishReason.stop);
        expect(
          first.message.providerState?.data['reasoning_details'],
          reasoningDetails,
        );
        expect(
          first.message.providerState?.data['reasoning_content'],
          'Structured thought',
        );
        expect(
          first.message.providerState?.issuer,
          'provider-1|openai_compatible|https://api.test.com',
        );

        await adapter.generateResponse([first.message], options: options);
        expect(
          (requestBody['messages'] as List).single['reasoning_details'],
          reasoningDetails,
        );
        expect(
          (requestBody['messages'] as List).single['reasoning_content'],
          'Structured thought',
        );

        await adapter.generateResponse([
          first.message,
        ], options: const LLMRequestOptions(providerInstanceId: 'provider-2'));
        expect(
          (requestBody['messages'] as List).single,
          isNot(contains('reasoning_details')),
        );
        expect(
          (requestBody['messages'] as List).single,
          isNot(contains('reasoning_content')),
        );

        final endpointChangedAdapter = BaseOpenAIAdapter(
          config,
          profile,
          client: mockClient,
          baseUrlOverride: 'https://other-endpoint.test/v1/',
        );
        await endpointChangedAdapter.generateResponse([
          first.message,
        ], options: options);
        expect(
          (requestBody['messages'] as List).single,
          isNot(contains('reasoning_details')),
        );
        expect(
          (requestBody['messages'] as List).single,
          isNot(contains('reasoning_content')),
        );
      },
    );

    test(
      'extracts streamed reasoning separately and normalizes terminal state',
      () async {
        final streamEvents = [
          {
            'choices': [
              {
                'delta': {'reasoning_content': 'Think '},
                'finish_reason': null,
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {
                  'reasoning_details': [
                    {'type': 'reasoning.text', 'text': 'carefully'},
                  ],
                },
                'finish_reason': null,
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {'content': 'Answer'},
                'finish_reason': 'length',
              },
            ],
            'usage': {'prompt_tokens': 2, 'completion_tokens': 3},
          },
        ];
        final mockClient = StreamingTestClient(
          (_) => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                [
                  for (final event in streamEvents)
                    'data: ${jsonEncode(event)}',
                  'data: [DONE]',
                ].join('\n'),
              ),
            ),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        );
        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

        final responses = await adapter
            .generateStream(
              [],
              options: const LLMRequestOptions(
                providerInstanceId: 'provider-stream',
              ),
            )
            .toList();

        expect(
          responses
              .map((response) => response.message.reasoning)
              .whereType<String>()
              .join(),
          'Think carefully',
        );
        expect(
          responses
              .map((response) => response.message.content)
              .whereType<String>()
              .join(),
          'Answer',
        );
        expect(
          responses.any(
            (response) => response.finishReason == LLMFinishReason.length,
          ),
          isTrue,
        );
        final state = responses
            .map((response) => response.message.providerState)
            .whereType<LLMProviderState>()
            .single;
        expect(
          state.issuer,
          'provider-stream|openai_compatible|https://api.test.com',
        );
        expect(state.data['reasoning_details'], hasLength(1));
        expect(state.data['reasoning_content'], 'Think ');
      },
    );

    test(
      'preserves empty streamed reasoning content for tool-call replay',
      () async {
        final streamEvent = {
          'choices': [
            {
              'delta': {
                'reasoning_content': '',
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'call-1',
                    'function': {'name': 'test_tool', 'arguments': '{}'},
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ],
        };
        final streamClient = StreamingTestClient(
          (_) => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                ['data: ${jsonEncode(streamEvent)}', 'data: [DONE]'].join('\n'),
              ),
            ),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        );
        final adapter = BaseOpenAIAdapter(
          config,
          profile,
          client: streamClient,
        );
        const options = LLMRequestOptions(
          providerInstanceId: 'provider-stream',
        );

        final responses = await adapter
            .generateStream([], options: options)
            .toList();
        final toolMessage = responses
            .map((response) => response.message)
            .singleWhere((message) => message.toolCalls?.isNotEmpty ?? false);

        expect(toolMessage.providerState, isNotNull);
        expect(
          toolMessage.providerState!.data,
          containsPair('reasoning_content', ''),
        );

        late Map<String, dynamic> replayBody;
        final replayClient = MockClient((request) async {
          replayBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'done'},
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
          );
        });
        final replayAdapter = BaseOpenAIAdapter(
          config,
          profile,
          client: replayClient,
        );

        await replayAdapter.generateResponse([toolMessage], options: options);

        expect(
          (replayBody['messages'] as List).single,
          containsPair('reasoning_content', ''),
        );
      },
    );

    test('uses thought tags only as a streamed reasoning fallback', () async {
      final chunks = ['<tho', 'ught>Fallback', ' thought</thought>Final'];
      final mockClient = StreamingTestClient(
        (_) => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              [
                for (var i = 0; i < chunks.length; i++)
                  'data: ${jsonEncode({
                    'choices': [
                      {
                        'delta': {'content': chunks[i]},
                        'finish_reason': i == chunks.length - 1 ? 'stop' : null,
                      },
                    ],
                  })}',
                'data: [DONE]',
              ].join('\n'),
            ),
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

      final responses = await adapter.generateStream([]).toList();

      expect(
        responses
            .map((response) => response.message.reasoning)
            .whereType<String>()
            .join(),
        'Fallback thought',
      );
      expect(
        responses
            .map((response) => response.message.content)
            .whereType<String>()
            .join(),
        'Final',
      );
    });

    test('extracts split think tags without leaking the closing tag', () async {
      final chunks = [
        '<thi',
        'nk>Hidden reasoning',
        '</thi',
        'nk>Final answer',
      ];
      final mockClient = StreamingTestClient(
        (_) => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              [
                for (var i = 0; i < chunks.length; i++)
                  'data: ${jsonEncode({
                    'choices': [
                      {
                        'delta': {'content': chunks[i]},
                        'finish_reason': i == chunks.length - 1 ? 'stop' : null,
                      },
                    ],
                  })}',
                'data: [DONE]',
              ].join('\n'),
            ),
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

      final responses = await adapter.generateStream([]).toList();

      expect(
        responses
            .map((response) => response.message.reasoning)
            .whereType<String>()
            .join(),
        'Hidden reasoning',
      );
      final visible = responses
          .map((response) => response.message.content)
          .whereType<String>()
          .join();
      expect(visible, 'Final answer');
      expect(visible, isNot(contains('</think>')));
      final reasoningResponseIndex = responses.indexWhere(
        (response) => response.message.reasoning?.isNotEmpty ?? false,
      );
      final contentResponseIndex = responses.indexWhere(
        (response) => response.message.content?.isNotEmpty ?? false,
      );
      expect(
        reasoningResponseIndex,
        lessThan(contentResponseIndex),
        reason: 'tagged reasoning must be emitted before the post-tag answer',
      );
    });

    test('should return curated OpenRouter models in fixed order', () async {
      final mockClient = MockClient((request) async {
        if (request.url.toString() == 'https://openrouter.ai/api/v1/models') {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'google/gemma-4-31b-it', 'context_length': 262144},
                {'id': 'openai/gpt-5.5', 'context_length': 1050000},
                {'id': 'anthropic/claude-opus-4.7', 'context_length': 1000000},
                {
                  'id': '~anthropic/claude-sonnet-latest',
                  'context_length': 1000000,
                },
              ],
            }),
            200,
          );
        }

        return http.Response('{}', 404);
      });

      final orProfile = ProviderRegistry.findByNameOrAlias('openrouter')!;
      final adapter = BaseOpenAIAdapter(
        OpenRouterMockConfig(),
        orProfile,
        client: mockClient,
      );
      final models = await adapter.getAvailableModels();

      expect(
        models.map((m) => m.label).toList(),
        equals([
          'GPT 5.5',
          'Claude Opus 4.7',
          'Claude Sonnet Latest',
          'Gemma 4 31b It',
        ]),
      );
    });

    test('should fall back to curated models when live fetch fails', () async {
      final codexProfile = ProviderRegistry.findByNameOrAlias('openai-codex')!;
      final mockClient = MockClient(
        (request) async => http.Response('{}', 404),
      );

      final adapter = BaseOpenAIAdapter(
        MockConfig(),
        codexProfile,
        client: mockClient,
        defaultModelOverride: 'gpt-5.5',
      );
      final models = await adapter.getAvailableModels();

      expect(models.length, greaterThan(3));
      expect(models.first.value, equals('gpt-5.5'));
      expect(models.map((m) => m.value), contains('gpt-5.4'));
      expect(models.map((m) => m.value), contains('gpt-4o'));
    });

    test(
      'should retry custom openai-compatible model fetch under /v1/models',
      () async {
        final customProfile = const ProviderProfile(
          name: 'custom',
          displayName: 'Custom Provider',
          authType: 'api_key',
          apiMode: 'chat_completions',
        );
        final mockClient = MockClient((request) async {
          if (request.url.toString() == 'http://localhost:9000/models') {
            return http.Response('{"detail":"Not Found"}', 404);
          }
          if (request.url.toString() == 'http://localhost:9000/v1/models') {
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'claude-sonnet-4.5'},
                  {'id': 'claude-haiku-4.5'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });

        final adapter = BaseOpenAIAdapter(
          MockConfig(),
          customProfile,
          client: mockClient,
          baseUrlOverride: 'http://localhost:9000',
          defaultModelOverride: 'claude-sonnet-4.5',
        );
        final models = await adapter.getAvailableModels();

        expect(models.map((m) => m.value), contains('claude-sonnet-4.5'));
        expect(models.map((m) => m.value), contains('claude-haiku-4.5'));
      },
    );

    test(
      'should keep the full live model list for custom openai-compatible providers',
      () async {
        final customProfile = const ProviderProfile(
          name: 'custom',
          displayName: 'Custom Provider',
          authType: 'api_key',
          authFlow: 'custom_endpoint',
          apiMode: 'chat_completions',
        );
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'auto-kiro'},
                {'id': 'claude-haiku-4.5'},
                {'id': 'claude-opus-4.5'},
                {'id': 'claude-opus-4.6'},
                {'id': 'claude-opus-4.7'},
                {'id': 'claude-sonnet-4'},
                {'id': 'claude-sonnet-4.5'},
                {'id': 'claude-sonnet-4.6'},
                {'id': 'deepseek-3.2'},
                {'id': 'glm-5'},
                {'id': 'minimax-m2.1'},
                {'id': 'minimax-m2.5'},
                {'id': 'qwen3-coder-next'},
              ],
            }),
            200,
          );
        });

        final adapter = BaseOpenAIAdapter(
          MockConfig(),
          customProfile,
          client: mockClient,
          baseUrlOverride: 'http://localhost:9000/v1',
          apiKeyOverride: 'test-key',
        );
        final models = await adapter.getAvailableModels();

        expect(models, hasLength(13));
        expect(models.map((m) => m.value), contains('auto-kiro'));
        expect(models.map((m) => m.value), contains('qwen3-coder-next'));
      },
    );

    test(
      'should accumulate streamed tool call arguments before decoding',
      () async {
        final streamEvents = [
          {
            'choices': [
              {
                'delta': {
                  'reasoning_content': 'Plan the search',
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': 'call_1',
                      'function': {'name': 'search', 'arguments': '{"q":'},
                    },
                  ],
                },
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {
                  'tool_calls': [
                    {
                      'index': 0,
                      'function': {'arguments': '"hello"}'},
                    },
                  ],
                },
              },
            ],
          },
          {
            'choices': [],
            'usage': {
              'prompt_tokens': 10,
              'completion_tokens': 4,
              'total_tokens': 14,
            },
          },
        ];
        final streamedBody = [
          for (final event in streamEvents) 'data: ${jsonEncode(event)}',
          'data: [DONE]',
        ].join('\n');

        final mockClient = StreamingTestClient((request) {
          if (request.method == 'POST' &&
              request.url.toString() ==
                  'https://api.test.com/chat/completions') {
            return http.StreamedResponse(
              Stream.value(utf8.encode(streamedBody)),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          return http.StreamedResponse(Stream.value(utf8.encode('')), 404);
        });

        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
        final responses = await adapter.generateStream([
          Message(role: MessageRole.user, content: 'hi'),
        ]).toList();

        final toolResponse = responses.firstWhere((r) => r.isToolCall);
        expect(toolResponse.message.toolCalls, isNotNull);
        expect(toolResponse.message.toolCalls!.single.name, 'search');
        expect(
          toolResponse.message.toolCalls!.single.arguments,
          equals({'q': 'hello'}),
        );
        expect(
          toolResponse.message.providerState?.data['reasoning_content'],
          'Plan the search',
        );
      },
    );

    test(
      'should type invalid UTF-8 provider bytes as a payload decode failure',
      () async {
        final mockClient = StreamingTestClient(
          (_) => http.StreamedResponse(
            Stream.value([0xff, 0xfe, 0xfd]),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        );
        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

        expect(
          () => adapter.generateStream([
            Message(role: MessageRole.user, content: 'hi'),
          ]).toList(),
          throwsA(isA<ProviderPayloadDecodeException>()),
        );
      },
    );

    test(
      'should keep the stream alive and dump the call when streamed tool arguments are malformed',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'sanad_malformed_tool_',
        );
        setSanadHomeOverride(tempDir.path);
        LLMRequestDumper.environmentOverride = {'DUMP_REQUESTS': 'true'};

        try {
          final dumpPath = await LLMRequestDumper.dumpRequest(
            sessionId: 'test-malformed-tool-session',
            history: [],
            tools: [],
          );
          expect(dumpPath, isNotNull);

          final streamEvents = [
            {
              'choices': [
                {
                  'delta': {
                    'content': 'Attempting tool: ',
                    'tool_calls': [
                      {
                        'index': 0,
                        'id': 'call_bad',
                        'function': {
                          'name': 'calculator',
                          'arguments': '{"invalid": unquoted_val}',
                        },
                      },
                    ],
                  },
                },
              ],
            },
            {
              'choices': [
                {'delta': {}, 'finish_reason': 'tool_calls'},
              ],
            },
          ];
          final streamedBody = [
            for (final event in streamEvents) 'data: ${jsonEncode(event)}',
            'data: [DONE]',
          ].join('\n');

          final mockClient = StreamingTestClient((request) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(streamedBody)),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          });

          final adapter = BaseOpenAIAdapter(
            config,
            profile,
            client: mockClient,
          );

          final responses = await adapter.generateStream([
            Message(role: MessageRole.user, content: 'calc'),
          ]).toList();

          final malformed = responses.last.message.toolCalls!.single;
          expect(malformed.name, 'calculator');
          expect(malformed.arguments, isEmpty);
          expect(
            malformed.argumentParseError,
            contains('Malformed arguments for tool calculator'),
          );
          expect(
            malformed.argumentParseError,
            isNot(contains('unquoted_val')),
            reason: 'the parse error never repeats the arguments',
          );

          final file = File(dumpPath!);
          expect(file.existsSync(), isTrue);

          final fileContent =
              jsonDecode(await file.readAsString()) as Map<String, dynamic>;
          expect(fileContent['response'], isNotNull);
          final responseData = fileContent['response'] as Map<String, dynamic>;
          expect(responseData['status_code'], 200);
          expect(responseData.containsKey('error'), isFalse);
          final dumpedMessage = responseData['message'] as Map<String, dynamic>;
          expect(dumpedMessage['role'], 'assistant');
          expect(dumpedMessage['content'], 'Attempting tool: ');
          final dumpedCalls = dumpedMessage['tool_calls'] as List;
          expect(dumpedCalls.length, 1);
          expect(dumpedCalls.first['name'], 'calculator');
          expect(dumpedCalls.first['arguments'], isEmpty);
        } finally {
          setSanadHomeOverride(null);
          LLMRequestDumper.environmentOverride = null;
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'should carry a parse error on a non-streamed malformed tool call',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'role': 'assistant',
                    'tool_calls': [
                      {
                        'id': 'call_bad',
                        'type': 'function',
                        'function': {
                          'name': 'calculator',
                          'arguments': '{"invalid": unquoted_val}',
                        },
                      },
                    ],
                  },
                  'finish_reason': 'tool_calls',
                },
              ],
            }),
            200,
          );
        });

        final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
        final response = await adapter.generateResponse([
          Message(role: MessageRole.user, content: 'calc'),
        ]);

        final malformed = response.message.toolCalls!.single;
        expect(malformed.name, 'calculator');
        expect(malformed.arguments, isEmpty);
        expect(
          malformed.argumentParseError,
          contains('Malformed arguments for tool calculator'),
        );
        expect(
          malformed.argumentParseError,
          isNot(contains('unquoted_val')),
          reason: 'the parse error never repeats the arguments',
        );
      },
    );

    test('should give id-less tool calls conversation-unique ids', () async {
      final requestBodies = <String>[];
      final mockClient = MockClient((request) async {
        requestBodies.add(request.body);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'tool_calls': [
                    {
                      'id': '',
                      'type': 'function',
                      'function': {'name': 'calculator', 'arguments': '{}'},
                    },
                    {
                      'id': '',
                      'type': 'function',
                      'function': {
                        'name': 'calculator',
                        'arguments': '{"value": 2}',
                      },
                    },
                  ],
                },
                'finish_reason': 'tool_calls',
              },
            ],
          }),
          200,
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'calc twice'),
      ]);

      final calls = response.message.toolCalls!;
      expect(calls, hasLength(2));
      expect(calls.map((call) => call.id), everyElement(isNotEmpty));
      expect(
        calls.map((call) => call.id).toSet(),
        hasLength(2),
        reason: 'result and history dedup must not collapse the two calls',
      );

      // A second round repeats the same id-less calls: their ids must not
      // collide with the first round, or history dedup drops the new results.
      final again = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'calc twice'),
      ]);
      final secondRound = again.message.toolCalls!;
      expect(
        secondRound
            .map((call) => call.id)
            .toSet()
            .intersection(calls.map((call) => call.id).toSet()),
        isEmpty,
        reason: 'a fallback id is unique in the whole conversation',
      );

      // The id is persisted with the call, so a reload replays it unchanged.
      final reloaded = [...calls, ...secondRound]
          .map(
            (call) => ToolCall.fromJson(
              jsonDecode(jsonEncode(call.toJson())) as Map<String, dynamic>,
            ),
          )
          .toList();
      expect(
        reloaded.map((call) => call.id),
        containsAll([...calls, ...secondRound].map((call) => call.id)),
      );

      // After the reload the next request still carries two distinct
      // call/result pairs for the two rounds.
      await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'calc twice'),
        for (final call in reloaded) ...[
          Message(role: MessageRole.assistant, toolCalls: [call]),
          Message(role: MessageRole.tool, toolCallId: call.id, content: 'ok'),
        ],
      ]);
      final wireMessages =
          (jsonDecode(requestBodies.last) as Map<String, dynamic>)['messages']
              as List;
      final wireToolIds = wireMessages
          .where((message) => message['role'] == 'tool')
          .map((message) => message['tool_call_id'])
          .toList();
      expect(
        wireToolIds.toSet(),
        hasLength(4),
        reason: 'both rounds replayed their own id on the wire',
      );
    });

    test('should treat blank Chat arguments as no arguments', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'tool_calls': [
                    {
                      'id': 'call_blank',
                      'type': 'function',
                      'function': {'name': 'calculator', 'arguments': ''},
                    },
                  ],
                },
                'finish_reason': 'tool_calls',
              },
            ],
          }),
          200,
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'no args'),
      ]);

      final call = response.message.toolCalls!.single;
      expect(call.arguments, isEmpty);
      expect(
        call.argumentParseError,
        isNull,
        reason: 'blank is the Chat Completions no-arguments form',
      );
    });

    test('should type an undecodable provider body and SSE line', () async {
      final bodyAdapter = BaseOpenAIAdapter(
        config,
        profile,
        client: MockClient(
          (_) async => http.Response('<html>Gateway Timeout</html>', 200),
        ),
      );
      await expectLater(
        bodyAdapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]),
        throwsA(isA<ProviderPayloadDecodeException>()),
      );

      final streamAdapter = BaseOpenAIAdapter(
        config,
        profile,
        client: StreamingTestClient(
          (request) => http.StreamedResponse(
            Stream.value(utf8.encode('data: not-json\n\n')),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      await expectLater(
        streamAdapter.generateStream([
          Message(role: MessageRole.user, content: 'Hi'),
        ]).toList(),
        throwsA(isA<ProviderPayloadDecodeException>()),
      );
    });

    test('should parse OpenAI HTTP-200 SSE error', () async {
      final sseErrorPayload =
          'data: ${jsonEncode({
            'error': {'type': 'invalid_request_error', 'code': 'invalid_value', 'message': 'Some invalid value'},
          })}\n\n';

      final mockClient = StreamingTestClient((request) {
        return http.StreamedResponse(
          Stream.value(utf8.encode(sseErrorPayload)),
          200,
          headers: {
            'content-type': 'text/event-stream',
            'X-Test-Header': 'val',
          },
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

      expect(
        () => adapter.generateStream([
          Message(role: MessageRole.user, content: 'hi'),
        ]).toList(),
        throwsA(
          isA<LlmHttpException>()
              .having((e) => e.body, 'body', contains('invalid_request_error'))
              .having(
                (e) => e.headers['X-Test-Header'],
                'headers',
                equals('val'),
              ),
        ),
      );
    });

    test('should parse SSE rate limit with Retry-After header', () async {
      final sseErrorPayload =
          'data: ${jsonEncode({
            'error': {'type': 'rate_limit_error', 'code': 'rate_limit_exceeded', 'message': 'Rate limit reached'},
          })}\n\n';

      final mockClient = StreamingTestClient((request) {
        return http.StreamedResponse(
          Stream.value(utf8.encode(sseErrorPayload)),
          200,
          headers: {'content-type': 'text/event-stream', 'retry-after': '45'},
        );
      });

      final adapter = BaseOpenAIAdapter(config, profile, client: mockClient);

      try {
        await adapter.generateStream([
          Message(role: MessageRole.user, content: 'hi'),
        ]).toList();
        fail('Expected LlmHttpException');
      } on LlmHttpException catch (e) {
        expect(e.headers['retry-after'], equals('45'));
        expect(e.retryAfter, equals(const Duration(seconds: 45)));
      }
    });
  });

  group('OllamaAdapter (Ollama Profile)', () {
    final profile = ProviderRegistry.findByNameOrAlias('ollama')!;

    test('should parse successful Ollama response', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'message': {'role': 'assistant', 'content': 'Hello from Ollama'},
            'prompt_eval_count': 10,
            'eval_count': 5,
            'done': true,
          }),
          200,
        );
      });

      final adapter = OllamaAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([]);

      expect(response.message.content, 'Hello from Ollama');
      expect(response.usage?['prompt_tokens'], 10);
      expect(response.usage?['completion_tokens'], 5);
      expect(response.usage, isNot(contains('total_tokens')));
      expect(response.finishReason, LLMFinishReason.stop);
    });

    test(
      'keeps a tool call with non-object arguments as an error call beside its sibling',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'message': {
                'role': 'assistant',
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_bad',
                    'function': {
                      'name': 'search',
                      'arguments': 'not-an-object',
                    },
                  },
                  {
                    'id': 'call_good',
                    'function': {
                      'name': 'search',
                      'arguments': {'q': 'ok'},
                    },
                  },
                ],
              },
              'done': true,
            }),
            200,
          );
        });

        final adapter = OllamaAdapter(config, profile, client: mockClient);
        final response = await adapter.generateResponse([]);

        final calls = response.message.toolCalls!;
        expect(calls, hasLength(2));
        expect(calls[0].arguments, isEmpty);
        expect(calls[0].argumentParseError, isNotNull);
        expect(calls[1].arguments, {'q': 'ok'});
        expect(calls[1].argumentParseError, isNull);
      },
    );

    test('ignores invalid Ollama context metadata and fails closed', () async {
      for (final invalidLimit in ['invalid', 0, -1]) {
        final adapter = OllamaAdapter(
          config,
          profile,
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'model_info': {'llama.context_length': invalidLimit},
              }),
              200,
            ),
          ),
        );

        // A local engine that reports nothing usable gets the local fallback,
        // never a cloud catalog window.
        expect(
          await adapter.getContextLimit('unknown-small-local-model'),
          ContextWindowPolicy.localFallbackLimit,
        );
      }
    });

    test('keeps the local fallback when the global cap is disabled', () async {
      final uncapped = MockConfig(
        modelAwarePolicy: ModelAwareRuntimePolicy(
          contextModelLimits: const {},
          maxLimit: 0,
          compaction: ModelAwareRuntimePolicy.defaults.compaction,
        ),
      );
      final adapter = OllamaAdapter(
        uncapped,
        profile,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'model_info': {'llama.context_length': 'invalid'},
            }),
            200,
          ),
        ),
      );

      expect(
        await adapter.getContextLimit('unknown-small-local-model'),
        ContextWindowPolicy.localFallbackLimit,
      );
    });

    test(
      'prioritizes live /api/show context_length over catalog lookup and caches result',
      () async {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          if (request.url.path.endsWith('/api/show')) {
            return http.Response(
              jsonEncode({
                'model_info': {'gemma4.context_length': 131072},
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });

        final adapter = OllamaAdapter(
          config,
          profile,
          client: mockClient,
          modelContextLimitLookup: (model) => 8192, // Lower stale catalog limit
        );

        // First call probes live /api/show and gets 131072, ignoring the 8192 catalog limit
        final limit1 = await adapter.getContextLimit('gemma4:e2b');
        expect(limit1, 131072);
        expect(callCount, 1);

        // Second call uses in-memory cached probe without network call
        final limit2 = await adapter.getContextLimit('gemma4:e2b');
        expect(limit2, 131072);
        expect(callCount, 1);
      },
    );

    test(
      'falls back to catalog and ModelMetadata when /api/show fails',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response('Internal Server Error', 500);
        });

        // With catalog lookup available
        final adapterWithCatalog = OllamaAdapter(
          config,
          profile,
          client: mockClient,
          modelContextLimitLookup: (model) => 32768,
        );
        expect(await adapterWithCatalog.getContextLimit('some-model'), 32768);

        // Without catalog lookup, falls back to ModelMetadata
        final adapterWithoutCatalog = OllamaAdapter(
          config,
          profile,
          client: mockClient,
        );
        expect(
          await adapterWithoutCatalog.getContextLimit('gemma4:e2b'),
          256000,
        );
      },
    );

    test('maps Ollama length termination to finishReason', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'message': {'role': 'assistant', 'content': 'Truncated'},
            'done': true,
            'done_reason': 'length',
          }),
          200,
        );
      });

      final adapter = OllamaAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([]);

      expect(response.finishReason, LLMFinishReason.length);
    });

    test(
      'keeps Ollama structured reasoning separate from final content',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'message': {
                'role': 'assistant',
                'thinking': 'Inspecting locally',
                'content': 'Finished',
              },
              'done': true,
            }),
            200,
          );
        });

        final adapter = OllamaAdapter(config, profile, client: mockClient);
        final response = await adapter.generateResponse([]);

        expect(response.message.reasoning, 'Inspecting locally');
        expect(response.message.content, 'Finished');
      },
    );

    test('streams Ollama reasoning separately from answer chunks', () async {
      final payload = [
        jsonEncode({
          'message': {'thinking': 'Plan ', 'content': ''},
          'done': false,
        }),
        jsonEncode({
          'message': {'thinking': 'carefully', 'content': ''},
          'done': false,
        }),
        jsonEncode({
          'message': {'content': 'Answer'},
          'done': true,
        }),
      ].join('\n');
      final mockClient = StreamingTestClient(
        (_) => http.StreamedResponse(Stream.value(utf8.encode(payload)), 200),
      );

      final adapter = OllamaAdapter(config, profile, client: mockClient);
      final responses = await adapter.generateStream([]).toList();

      expect(
        responses
            .map((response) => response.message.reasoning)
            .whereType<String>()
            .join(),
        'Plan carefully',
      );
      expect(
        responses
            .map((response) => response.message.content)
            .whereType<String>()
            .join(),
        'Answer',
      );
    });

    test(
      'uses one request builder for sync and stream Ollama think directives',
      () async {
        final capturedBodies = <Map<String, dynamic>>[];
        final mockClient = StreamingTestClient((request) {
          final body = jsonDecode((request as http.Request).body);
          capturedBodies.add((body as Map).cast<String, dynamic>());
          final isStream = body['stream'] == true;
          final payload = isStream
              ? jsonEncode({
                  'message': {'content': 'Hello'},
                  'done': true,
                })
              : jsonEncode({
                  'message': {'content': 'Hello'},
                  'done': true,
                });
          return http.StreamedResponse(Stream.value(utf8.encode(payload)), 200);
        });
        final adapter = OllamaAdapter(config, profile, client: mockClient);
        const options = LLMRequestOptions(
          thinkingDirective: OllamaThinkLevelDirective('medium'),
        );

        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'qwen3:8b',
          options: options,
        );
        await adapter
            .generateStream(
              [Message(role: MessageRole.user, content: 'Hi')],
              modelOverride: 'qwen3:8b',
              options: options,
            )
            .toList();

        expect(capturedBodies, hasLength(2));
        expect(capturedBodies[0]['think'], 'medium');
        expect(capturedBodies[1]['think'], 'medium');
      },
    );
  });

  group('BaseAnthropicAdapter (Native Anthropic)', () {
    final profile = ProviderRegistry.findByNameOrAlias('anthropic')!;

    test('should parse successful Claude responses API format', () async {
      final mockClient = MockClient((request) async {
        expect(request.headers['x-api-key'], 'test-key');
        expect(request.headers['anthropic-version'], '2023-06-01');
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'thinking', 'thinking': 'Inspecting with Claude'},
              {'type': 'text', 'text': 'Hello from Claude'},
            ],
            'usage': {
              'input_tokens': 10,
              'output_tokens': 5,
              'cache_read_input_tokens': 7,
              'cache_creation_input_tokens': 2,
            },
          }),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi Claude'),
      ]);

      expect(response.message.content, 'Hello from Claude');
      expect(response.message.reasoning, 'Inspecting with Claude');
      expect(response.usage?['prompt_tokens'], 10);
      expect(response.usage?['completion_tokens'], 5);
      expect(response.usage?['cache_read_input_tokens'], 7);
      expect(response.usage?['cache_creation_input_tokens'], 2);
      expect(response.usage, isNot(contains('total_tokens')));
    });

    test(
      'uses one request builder for sync and stream manual thinking directives',
      () async {
        final capturedBodies = <Map<String, dynamic>>[];
        final mockClient = StreamingTestClient((request) {
          final body = jsonDecode((request as http.Request).body);
          capturedBodies.add((body as Map).cast<String, dynamic>());
          final isStream = body['stream'] == true;
          final payload = isStream
              ? [
                  'event: message_start\ndata: ${jsonEncode({
                    'type': 'message_start',
                    'message': {
                      'content': [],
                      'usage': {'input_tokens': 1, 'output_tokens': 0},
                    },
                  })}\n',
                  'event: content_block_delta\ndata: ${jsonEncode({
                    'type': 'content_block_delta',
                    'delta': {'type': 'text_delta', 'text': 'Hello'},
                  })}\n',
                  'event: message_stop\ndata: ${jsonEncode({'type': 'message_stop'})}\n',
                ].join()
              : jsonEncode({
                  'content': [
                    {'type': 'text', 'text': 'Hello'},
                  ],
                });
          return http.StreamedResponse(
            Stream.value(utf8.encode(payload)),
            200,
            headers: {
              'content-type': isStream
                  ? 'text/event-stream'
                  : 'application/json',
            },
          );
        });
        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );
        const options = LLMRequestOptions(
          maxOutputTokens: 16384,
          thinkingDirective: AnthropicBudgetDirective(8192),
        );

        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'claude-sonnet-4-5',
          options: options,
        );
        await adapter
            .generateStream(
              [Message(role: MessageRole.user, content: 'Hi')],
              modelOverride: 'claude-sonnet-4-5',
              options: options,
            )
            .toList();

        expect(capturedBodies, hasLength(2));
        expect(capturedBodies[0]['thinking'], {
          'type': 'enabled',
          'budget_tokens': 8192,
        });
        expect(capturedBodies[0].containsKey('output_config'), isFalse);
        expect(Map.of(capturedBodies[1])..remove('stream'), capturedBodies[0]);
      },
    );

    test(
      'uses adaptive thinking shape for opus models without manual budget',
      () async {
        late Map<String, dynamic> requestBody;
        final mockClient = MockClient((request) async {
          requestBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'Hello'},
              ],
            }),
            200,
          );
        });
        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );
        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'claude-opus-4-7',
          options: const LLMRequestOptions(
            thinkingDirective: AnthropicAdaptiveDirective('high'),
          ),
        );

        expect(requestBody['thinking'], {'type': 'adaptive'});
        expect(requestBody['output_config'], {'effort': 'high'});
        expect(requestBody['thinking'], isNot(contains('budget_tokens')));
      },
    );

    test(
      'should fetch live model list from anthropic-compatible /models',
      () async {
        final profile = ProviderRegistry.findByNameOrAlias('anthropic')!;
        final mockClient = MockClient((request) async {
          if (request.url.path.endsWith('/models')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'claude-sonnet-4.5'},
                  {'id': 'claude-haiku-4.5'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
          defaultModelOverride: 'claude-sonnet-4.5',
        );
        final models = await adapter.getAvailableModels();

        expect(models.map((m) => m.value), contains('claude-sonnet-4.5'));
        expect(models.map((m) => m.value), contains('claude-haiku-4.5'));
      },
    );

    test(
      'should retry anthropic-compatible model fetch with bearer auth when x-api-key fails',
      () async {
        final profile = ProviderRegistry.findByNameOrAlias('anthropic')!;
        var requestCount = 0;
        final mockClient = MockClient((request) async {
          requestCount++;
          expect(
            request.url.toString(),
            equals('http://localhost:9000/v1/models'),
          );
          if (requestCount == 1) {
            expect(
              request.headers['content-type'],
              contains('application/json'),
            );
            expect(request.headers['x-api-key'], equals('test-key'));
            expect(request.headers['anthropic-version'], equals('2023-06-01'));
            return http.Response(
              jsonEncode({'detail': 'Invalid or missing API Key'}),
              401,
            );
          }
          expect(request.headers['content-type'], contains('application/json'));
          expect(request.headers['Authorization'], equals('Bearer test-key'));
          expect(request.headers['anthropic-version'], equals('2023-06-01'));
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'claude-sonnet-4.5'},
                {'id': 'claude-opus-4.7'},
              ],
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
          baseUrlOverride: 'http://localhost:9000',
        );
        final models = await adapter.getAvailableModels();

        expect(requestCount, equals(2));
        expect(models.map((m) => m.value), contains('claude-sonnet-4.5'));
        expect(models.map((m) => m.value), contains('claude-opus-4.7'));
        expect(adapter.availableModelsSource, equals('live'));
      },
    );

    test(
      'custom anthropic-compatible profiles send requests to /v1/messages with x-api-key',
      () async {
        final customAnthropicProfile = ProviderProfile(
          name: 'custom',
          displayName: 'Custom Provider',
          authType: 'api_key',
          authFlow: 'custom_endpoint',
          apiMode: 'anthropic_messages',
          protocol: 'anthropic_compatible',
        );

        final mockClient = MockClient((request) async {
          expect(
            request.url.toString(),
            equals('http://localhost:9000/v1/messages'),
          );
          expect(request.headers['x-api-key'], equals('test-key'));
          expect(request.headers['anthropic-version'], equals('2023-06-01'));
          expect(request.headers.containsKey('Authorization'), isFalse);
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'Hello from custom anthropic'},
              ],
              'usage': {'input_tokens': 10, 'output_tokens': 5},
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          customAnthropicProfile,
          client: mockClient,
          baseUrlOverride: 'http://localhost:9000/v1',
        );

        final response = await adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]);

        expect(response.message.content, equals('Hello from custom anthropic'));
      },
    );

    test('streams Anthropic thinking blocks separately from text', () async {
      final events = [
        {
          'type': 'message_start',
          'message': {
            'usage': {'input_tokens': 2},
          },
        },
        {
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'thinking', 'thinking': ''},
        },
        {
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': 'Inspecting'},
        },
        {
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'text', 'text': ''},
        },
        {
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': 'Answer'},
        },
        {
          'type': 'message_delta',
          'delta': {'stop_reason': 'end_turn'},
          'usage': {'output_tokens': 4},
        },
      ];
      final mockClient = StreamingTestClient(
        (_) => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              events.map((event) => 'data: ${jsonEncode(event)}').join('\n'),
            ),
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      final responses = await adapter.generateStream([]).toList();

      expect(
        responses
            .map((response) => response.message.reasoning)
            .whereType<String>()
            .join(),
        'Inspecting',
      );
      expect(
        responses
            .map((response) => response.message.content)
            .whereType<String>()
            .join(),
        'Answer',
      );
    });

    http.StreamedResponse anthropicSse(List<Map<String, dynamic>> events) =>
        http.StreamedResponse(
          Stream.value(
            utf8.encode(
              events.map((event) => 'data: ${jsonEncode(event)}').join('\n'),
            ),
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        );

    test(
      'should keep input carried by the Anthropic tool_use start block',
      () async {
        final mockClient = StreamingTestClient(
          (_) => anthropicSse([
            {
              'type': 'content_block_start',
              'index': 0,
              'content_block': {
                'type': 'tool_use',
                'id': 'tool_seeded',
                'name': 'calculator',
                'input': {'q': 'prefilled'},
              },
            },
            {
              'type': 'message_delta',
              'delta': {'stop_reason': 'tool_use'},
            },
          ]),
        );
        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        final responses = await adapter.generateStream([]).toList();
        final call = responses
            .firstWhere((r) => r.isToolCall)
            .message
            .toolCalls!
            .single;

        expect(call.arguments, equals({'q': 'prefilled'}));
        expect(call.argumentParseError, isNull);
      },
    );

    test('should reject a non-string Anthropic tool input delta', () async {
      final mockClient = StreamingTestClient(
        (_) => anthropicSse([
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {
              'type': 'tool_use',
              'id': 'tool_bad_delta',
              'name': 'calculator',
            },
          },
          {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'input_json_delta', 'partial_json': 42},
          },
          {
            'type': 'message_delta',
            'delta': {'stop_reason': 'tool_use'},
          },
        ]),
      );
      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      final responses = await adapter.generateStream([]).toList();
      final call = responses
          .firstWhere((r) => r.isToolCall)
          .message
          .toolCalls!
          .single;

      expect(call.argumentParseError, isNotNull);
      expect(call.arguments, isEmpty);
    });

    test(
      'should keep an Anthropic tool call without arguments valid',
      () async {
        final mockClient = StreamingTestClient(
          (_) => anthropicSse([
            {
              'type': 'content_block_start',
              'index': 0,
              'content_block': {
                'type': 'tool_use',
                'id': 'tool_no_args',
                'name': 'get_time',
              },
            },
            {
              'type': 'message_delta',
              'delta': {'stop_reason': 'tool_use'},
            },
          ]),
        );
        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        final responses = await adapter.generateStream([]).toList();
        final call = responses
            .firstWhere((r) => r.isToolCall)
            .message
            .toolCalls!
            .single;

        expect(call.arguments, isEmpty);
        expect(call.argumentParseError, isNull);
      },
    );

    test('should parse Anthropic overloaded_error inside SSE', () async {
      final sseErrorPayload =
          'event: error\n'
          'data: ${jsonEncode({
            'type': 'error',
            'error': {'type': 'overloaded_error', 'message': 'Anthropic is overloaded'},
          })}\n\n';

      final mockClient = StreamingTestClient((request) {
        return http.StreamedResponse(
          Stream.value(utf8.encode(sseErrorPayload)),
          200,
          headers: {
            'content-type': 'text/event-stream',
            'X-Test-Header': 'val',
          },
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      expect(
        () => adapter.generateStream([
          Message(role: MessageRole.user, content: 'hi'),
        ]).toList(),
        throwsA(
          isA<LlmHttpException>()
              .having((e) => e.body, 'body', contains('overloaded_error'))
              .having(
                (e) => e.headers['X-Test-Header'],
                'headers',
                equals('val'),
              ),
        ),
      );
    });

    test(
      'sync and stream preserve rich tool ordering pairing and error state',
      () async {
        final richResult = ToolExecutionResult(
          blocks: [
            ToolTextBlock(text: 'before'),
            ToolImageBlock(
              dataBase64: 'AQID',
              mimeType: 'image/webp',
              width: 2,
              height: 1,
              detail: ToolImageDetail.high,
            ),
            ToolTextBlock(text: 'after'),
          ],
        );
        final errorResult = ToolExecutionResult.text(
          'failed safely',
          isError: true,
          errorCode: ToolResultErrorCode.executionFailed,
        );
        final history = [
          Message(role: MessageRole.user, content: 'inspect'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(id: 'tool_image', name: 'view_image', arguments: {}),
              ToolCall(id: 'tool_error', name: 'other', arguments: {}),
            ],
          ),
          Message(
            role: MessageRole.tool,
            content: richResult.displayText,
            toolCallId: 'tool_image',
            toolResult: richResult,
          ),
          Message(
            role: MessageRole.tool,
            content: errorResult.displayText,
            toolCallId: 'tool_error',
            toolResult: errorResult,
          ),
        ];
        late Map<String, dynamic> syncBody;
        final syncAdapter = BaseAnthropicAdapter(
          config,
          profile,
          client: MockClient((request) async {
            syncBody = (jsonDecode(request.body) as Map)
                .cast<String, dynamic>();
            return http.Response(
              jsonEncode({
                'content': [
                  {'type': 'text', 'text': 'ok'},
                ],
                'stop_reason': 'end_turn',
              }),
              200,
            );
          }),
        );
        late Map<String, dynamic> streamBody;
        final streamAdapter = BaseAnthropicAdapter(
          config,
          profile,
          client: StreamingTestClient((request) {
            streamBody = (jsonDecode((request as http.Request).body) as Map)
                .cast<String, dynamic>();
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  'data: ${jsonEncode({
                    'type': 'message_delta',
                    'delta': {'stop_reason': 'end_turn'},
                  })}\n',
                ),
              ),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }),
        );

        const testOptions = LLMRequestOptions(
          routeCapabilityProfile: RouteCapabilityProfile(
            providerInstanceId: 'test-anthropic',
            modelId: 'test-model',
            imageSupport: RouteImageSupport.supported,
            evidenceSource: 'test_fixture',
          ),
        );

        await syncAdapter.generateResponse(history, options: testOptions);
        await streamAdapter
            .generateStream(history, options: testOptions)
            .toList();

        for (final body in [syncBody, streamBody]) {
          final messages = body['messages'] as List;
          final userWithResults = messages.last as Map;
          final results = userWithResults['content'] as List;
          expect(results, hasLength(2));
          expect(results[0], {
            'type': 'tool_result',
            'tool_use_id': 'tool_image',
            'content': [
              {'type': 'text', 'text': 'before'},
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': 'image/webp',
                  'data': 'AQID',
                },
              },
              {'type': 'text', 'text': 'after'},
            ],
          });
          expect(results[1], {
            'type': 'tool_result',
            'tool_use_id': 'tool_error',
            'content': 'failed safely',
            'is_error': true,
          });
        }
        expect(richResult.blocks[1], isA<ToolImageBlock>());
      },
    );

    test(
      'should merge consecutive tool results into one user message',
      () async {
        late Map<String, dynamic> capturedBody;
        final mockClient = MockClient((request) async {
          capturedBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'Done'},
              ],
              'stop_reason': 'end_turn',
              'usage': {'input_tokens': 10, 'output_tokens': 5},
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        // History with one assistant message carrying 2 answered tool_use
        // blocks. Unpaired tool_use is rejected before dispatch instead of
        // being stripped (Task 116 D5; anthropic_thinking_replay_wire_test).
        await adapter.generateResponse(
          [
            Message(role: MessageRole.user, content: 'Search for two things'),
            Message(
              role: MessageRole.assistant,
              content: 'Let me search',
              toolCalls: [
                ToolCall(id: 'tool_1', name: 'search', arguments: {'q': 'a'}),
                ToolCall(id: 'tool_2', name: 'search', arguments: {'q': 'b'}),
              ],
            ),
            Message(
              role: MessageRole.tool,
              toolCallId: 'tool_1',
              content: 'result A',
            ),
            Message(
              role: MessageRole.tool,
              toolCallId: 'tool_2',
              content: 'result B',
            ),
          ],
          options: const LLMRequestOptions(
            maxOutputTokens: 16384,
            thinkingDirective: AnthropicBudgetDirective(8192),
          ),
        );

        final messages = capturedBody['messages'] as List;
        expect(capturedBody['thinking'], {
          'type': 'enabled',
          'budget_tokens': 8192,
        });

        final allToolUseIds = <String>[];
        for (final m in messages) {
          if (m['content'] is List) {
            for (final block in m['content'] as List) {
              if (block is Map && block['type'] == 'tool_use') {
                allToolUseIds.add(block['id'].toString());
              }
            }
          }
        }
        expect(allToolUseIds, ['tool_1', 'tool_2']);

        // Find the user message that contains tool_results.
        // Both tool_result blocks should be in the SAME user message (merged).
        final toolResultUserMessages = messages.where((m) {
          if (m['role'] != 'user' || m['content'] is! List) return false;
          return (m['content'] as List).any(
            (b) => b is Map && b['type'] == 'tool_result',
          );
        }).toList();
        expect(toolResultUserMessages, hasLength(1));
        final toolResults = (toolResultUserMessages.first['content'] as List)
            .where((b) => b is Map && b['type'] == 'tool_result')
            .toList();
        expect(toolResults, hasLength(2));
      },
    );

    test('should respect maxOutputTokens from LLMRequestOptions', () async {
      late Map<String, dynamic> capturedBody;
      final mockClient = MockClient((request) async {
        capturedBody = (jsonDecode(request.body) as Map)
            .cast<String, dynamic>();
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'Done'},
            ],
            'stop_reason': 'end_turn',
          }),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ], options: const LLMRequestOptions(maxOutputTokens: 8192));

      expect(capturedBody['max_tokens'], equals(8192));
    });

    test(
      'rejects an explicit thinking budget the request max_tokens cannot honour',
      () async {
        var requestCount = 0;
        final mockClient = MockClient((request) async {
          requestCount++;
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'Done'},
              ],
              'stop_reason': 'end_turn',
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        await expectLater(
          adapter.generateResponse(
            [Message(role: MessageRole.user, content: 'Hi')],
            modelOverride: 'claude-sonnet-4-5',
            options: const LLMRequestOptions(
              maxOutputTokens: 4096,
              thinkingDirective: AnthropicBudgetDirective(16384),
            ),
          ),
          throwsA(isA<ThinkingWireSerializationException>()),
        );

        // Honest local failure: the explicitly selected budget is never
        // silently replaced, and nothing reaches the provider.
        expect(requestCount, equals(0));
      },
    );

    test(
      'sends an explicitly selected thinking budget unchanged when it fits',
      () async {
        late Map<String, dynamic> capturedBody;
        final mockClient = MockClient((request) async {
          capturedBody = (jsonDecode(request.body) as Map)
              .cast<String, dynamic>();
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'Done'},
              ],
              'stop_reason': 'end_turn',
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );
        await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'Hi')],
          modelOverride: 'claude-sonnet-4-5',
          options: const LLMRequestOptions(
            maxOutputTokens: 32000,
            thinkingDirective: AnthropicBudgetDirective(16384),
          ),
        );

        expect(capturedBody['max_tokens'], equals(32000));
        expect(capturedBody['thinking'], {
          'type': 'enabled',
          'budget_tokens': 16384,
        });
      },
    );

    test('should parse stop_reason into finishReason', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'Done'},
            ],
            'stop_reason': 'max_tokens',
          }),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ]);

      expect(response.finishReason, equals(LLMFinishReason.length));
    });

    test('throws LlmHttpException for an HTTP 200 error object', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'type': 'error',
            'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
          }),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      await expectLater(
        adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]),
        throwsA(
          isA<LlmHttpException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('throws a typed decode error for a non-object body', () async {
      final mockClient = MockClient((request) async {
        return http.Response(jsonEncode(['not', 'an', 'object']), 200);
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      await expectLater(
        adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]),
        throwsA(isA<ProviderPayloadDecodeException>()),
      );
    });

    test('throws a typed decode error when content is missing', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'id': 'msg_1', 'stop_reason': 'end_turn'}),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      await expectLater(
        adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]),
        throwsA(isA<ProviderPayloadDecodeException>()),
      );
    });

    test('returns empty only for a real empty answer', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'content': [], 'stop_reason': 'end_turn'}),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ]);

      expect(response.message.content, equals(''));
    });

    test('parses a plain-text content reply without a type error', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'content': 'plain text done', 'stop_reason': 'end_turn'}),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);

      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ]);

      expect(response.message.content, equals('plain text done'));
    });

    test(
      'parses bare-string and partial blocks without a type error',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'content': [
                'bare text',
                {'type': 'text'},
                {'type': 'thinking', 'thinking': 'pondering'},
              ],
              'stop_reason': 'max_tokens',
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        final response = await adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]);

        expect(response.message.content, equals('bare text'));
        expect(response.message.reasoning, equals('pondering'));
        expect(response.finishReason, equals(LLMFinishReason.length));
      },
    );

    test('maps pause_turn to an incomplete finishReason', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'Partial'},
            ],
            'stop_reason': 'pause_turn',
          }),
          200,
        );
      });

      final adapter = BaseAnthropicAdapter(config, profile, client: mockClient);
      final response = await adapter.generateResponse([
        Message(role: MessageRole.user, content: 'Hi'),
      ]);

      expect(response.finishReason, equals(LLMFinishReason.incomplete));
    });

    test(
      'should parse tool_use stop_reason into toolCalls finishReason',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'call_1',
                  'name': 'search',
                  'input': {'q': 'test'},
                },
              ],
              'stop_reason': 'tool_use',
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        final response = await adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]);

        expect(response.isToolCall, isTrue);
        expect(response.finishReason, equals(LLMFinishReason.toolCalls));
      },
    );

    test(
      'keeps a tool_use with non-object input as an error call beside its sibling',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'call_bad',
                  'name': 'search',
                  'input': ['not', 'an', 'object'],
                },
                {
                  'type': 'tool_use',
                  'id': 'call_good',
                  'name': 'search',
                  'input': {'q': 'ok'},
                },
              ],
              'stop_reason': 'tool_use',
            }),
            200,
          );
        });

        final adapter = BaseAnthropicAdapter(
          config,
          profile,
          client: mockClient,
        );

        final response = await adapter.generateResponse([
          Message(role: MessageRole.user, content: 'Hi'),
        ]);

        final calls = response.message.toolCalls!;
        expect(calls, hasLength(2));
        expect(calls[0].id, 'call_bad');
        expect(calls[0].arguments, isEmpty);
        expect(calls[0].argumentParseError, isNotNull);
        expect(calls[1].id, 'call_good');
        expect(calls[1].argumentParseError, isNull);
        expect(calls[1].arguments, {'q': 'ok'});
      },
    );
  });

  group('NVIDIA NIM Profile', () {
    final profile = ProviderRegistry.findByNameOrAlias('nvidia')!;

    test('should register correctly with default configurations', () {
      expect(profile, isNotNull);
      expect(profile.name, equals('nvidia'));
      expect(profile.displayName, equals('NVIDIA NIM'));
      expect(
        profile.defaultBaseUrl,
        equals('https://integrate.api.nvidia.com/v1'),
      );
      expect(profile.envApiKeyName, equals('NVIDIA_API_KEY'));
      expect(profile.envModelName, equals('NVIDIA_MODEL'));
      expect(profile.envBaseUrlName, equals('NVIDIA_API_BASE'));
      expect(profile.apiMode, equals('chat_completions'));
      expect(profile.fallbackModels, contains('stepfun-ai/step-3.7-flash'));
      expect(profile.fallbackModels, contains('google/gemma-4-31b-it'));
    });

    test('should identify as nvidia from base url', () {
      final config = NvidiaAutoDetectConfig(
        environment: {
          'LLM_BASE_URL': 'https://integrate.api.nvidia.com/v1',
          'LLM_MODEL': 'stepfun-ai/step-3.7-flash',
          'LLM_API_KEY': 'some-key',
        },
      );
      expect(config.resolveProviderName(), equals('nvidia'));
    });
  });

  group('OpenCode Go Profile', () {
    final profile = ProviderRegistry.findByNameOrAlias('opencode-go')!;

    test('should register correctly with default configurations', () {
      expect(profile, isNotNull);
      expect(profile.name, equals('opencode-go'));
      expect(profile.displayName, equals('OpenCode Go'));
      expect(
        profile.defaultBaseUrl,
        equals('https://opencode.ai/inference/go/openai/v1'),
      );
      expect(profile.fallbackModels.first, equals('kimi-k3'));
      expect(profile.envApiKeyName, equals('OPENCODE_GO_API_KEY'));
      expect(profile.envModelName, equals('OPENCODE_GO_MODEL'));
      expect(profile.envBaseUrlName, equals('OPENCODE_GO_BASE_URL'));
      expect(profile.apiMode, equals('chat_completions'));
      expect(profile.thinkingPolicyId, equals('openai_chat_effort'));
      expect(profile.effectiveThinkingPolicyId, equals('openai_chat_effort'));
      expect(profile.aliases, contains('opencode_go'));
      expect(profile.aliases, contains('go'));
      expect(profile.aliases, contains('opencode-go-sub'));
      expect(profile.fallbackModels, contains('kimi-k2.7-code'));
      expect(profile.legacyBaseUrls, contains('https://opencode.ai/zen/go/v1'));
      expect(profile.fallbackModels, contains('glm-5.2'));
    });
  });

  group('ModelsDevService', () {
    final mockRegistryData = {
      'openai': {
        'name': 'OpenAI',
        'models': {
          'gpt-4o': {
            'name': 'GPT-4o',
            'tool_call': true,
            'reasoning': false,
            'limit': {'context': 128000},
          },
          'gpt-4o-mini': {
            'name': 'GPT-4o-mini',
            'tool_call': true,
            'reasoning': false,
            'limit': {'context': 128000},
          },
          'text-embedding-3-small': {
            'name': 'Text Embedding 3 Small',
            'tool_call': false,
            'reasoning': false,
            'limit': {'context': 8192},
          },
        },
      },
      'nvidia': {
        'name': 'NVIDIA',
        'models': {
          'stepfun-ai/step-3.7-flash': {
            'name': 'Step-3.7-Flash',
            'tool_call': true,
            'reasoning': true,
            'limit': {'context': 65536},
          },
        },
      },
    };

    test('should fetch and parse agentic models correctly', () async {
      final tempCachePath = getTempCachePath();
      addTearDown(() => _cleanupTempCache(tempCachePath));

      final mockClient = MockClient((request) async {
        return http.Response(jsonEncode(mockRegistryData), 200);
      });

      final service = ModelsDevService(
        client: mockClient,
        cacheFilePathOverride: tempCachePath,
      );
      final openaiModels = await service.listAgenticModels('openai');

      expect(openaiModels, contains('gpt-4o'));
      expect(openaiModels, contains('gpt-4o-mini'));
      expect(openaiModels, isNot(contains('text-embedding-3-small')));
    });

    test('should map zai-coding to the coding-plan registry catalog', () async {
      final tempCachePath = getTempCachePath();
      addTearDown(() => _cleanupTempCache(tempCachePath));

      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'zai-coding-plan': {
              'name': 'Z.AI Coding Plan',
              'models': {
                'glm-4.5-air': {
                  'tool_call': true,
                  'reasoning': false,
                  'limit': {'context': 128000},
                },
                'glm-4.7': {
                  'tool_call': true,
                  'reasoning': true,
                  'limit': {'context': 128000},
                },
                'glm-5.1': {
                  'tool_call': true,
                  'reasoning': true,
                  'limit': {'context': 256000},
                },
              },
            },
          }),
          200,
        );
      });

      final service = ModelsDevService(
        client: mockClient,
        cacheFilePathOverride: tempCachePath,
      );
      final zaiCodingModels = await service.listAgenticModels('zai-coding');

      expect(
        zaiCodingModels,
        containsAll(['glm-4.5-air', 'glm-4.7', 'glm-5.1']),
      );
    });

    test('should resolve reasoning correctly', () async {
      final tempCachePath = getTempCachePath();
      addTearDown(() => _cleanupTempCache(tempCachePath));

      final mockClient = MockClient((request) async {
        return http.Response(jsonEncode(mockRegistryData), 200);
      });

      final service = ModelsDevService(
        client: mockClient,
        cacheFilePathOverride: tempCachePath,
      );
      expect(
        await service.supportsReasoning('nvidia', 'stepfun-ai/step-3.7-flash'),
        isTrue,
      );
      expect(await service.supportsReasoning('openai', 'gpt-4o'), isFalse);
    });

    test('should resolve context limit correctly', () async {
      final tempCachePath = getTempCachePath();
      addTearDown(() => _cleanupTempCache(tempCachePath));

      final mockClient = MockClient((request) async {
        return http.Response(jsonEncode(mockRegistryData), 200);
      });

      final service = ModelsDevService(
        client: mockClient,
        cacheFilePathOverride: tempCachePath,
      );
      expect(
        await service.getContextLimit('nvidia', 'stepfun-ai/step-3.7-flash'),
        equals(65536),
      );
      expect(await service.getContextLimit('openai', 'gpt-4o'), equals(128000));
    });
  });
}
