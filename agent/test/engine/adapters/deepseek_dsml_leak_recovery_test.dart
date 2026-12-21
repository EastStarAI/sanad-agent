/// Issue #644 — leaked tool-call text recovery across chat and Codex routes.
///
/// The DSML fixture is an explicit reconstruction from the Issue excerpt, not a
/// recorded wire capture. All other payloads are synthetic; no live provider,
/// credential, or Home is involved.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/codex_responses_adapter.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:test/test.dart';

import 'projection_fixtures.dart';

const _causeKey = 'incomplete_cause';
const _causeValue = 'tool_call_leak';

String _fixtureText() {
  final raw = File(
    'test/engine/adapters/fixtures/deepseek_dsml_leaked_tool_call.json',
  ).readAsStringSync();
  return (jsonDecode(raw) as Map<String, dynamic>)['text'] as String;
}

http.Response _utf8Response(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

String _chatCompletionBody(String content, {String finishReason = 'stop'}) =>
    jsonEncode({
      'choices': [
        {
          'message': {'role': 'assistant', 'content': content},
          'finish_reason': finishReason,
        },
      ],
    });

String _chatSse(
  List<String> chunks, {
  String finishReason = 'stop',
  List<Map<String, dynamic>> extraEvents = const [],
}) {
  final events = <Map<String, dynamic>>[
    for (final chunk in chunks)
      {
        'choices': [
          {
            'delta': {'content': chunk},
          },
        ],
      },
    ...extraEvents,
    {
      'choices': [
        {'delta': <String, dynamic>{}, 'finish_reason': finishReason},
      ],
    },
  ];
  return sse(events);
}

BaseOpenAIAdapter _chatAdapter(http.Client client) => goAdapter(
  client,
  modelsDev: fixtureModelsDev(),
);

List<String> _hostileChunks(String text) {
  // Cut inside the fullwidth delimiters and tags.
  const sizes = [4, 3, 7, 5, 11, 2, 9, 3, 6];
  final chunks = <String>[];
  var offset = 0;
  var index = 0;
  while (offset < text.length) {
    final size = sizes[index++ % sizes.length];
    final end = (offset + size).clamp(0, text.length);
    chunks.add(text.substring(offset, end));
    offset = end;
  }
  return chunks;
}

String _codexSse(Map<String, dynamic> event) =>
    'data: ${jsonEncode(event)}\n\n';

CodexResponsesAdapter _codexAdapter(http.Client client) => CodexResponsesAdapter(
  Config(
    environment: const {
      'ACTIVE_PROVIDER': 'openai-codex',
      'LLM_API_KEY': 'test-codex-key',
      'LLM_MODEL': 'gpt-5.4',
      'LLM_BASE_URL': 'https://chatgpt.com/backend-api/codex',
    },
  ),
  const ProviderProfile(
    name: 'openai-codex',
    defaultBaseUrl: 'https://chatgpt.com/backend-api/codex',
    fallbackModels: ['gpt-5.4'],
    apiMode: 'codex_responses',
  ),
  client: client,
  apiKeyOverride: 'test-codex-key',
);

void main() {
  group('chat completions leak recovery', () {
    test('non-stream DSML fixture is incomplete and clears visible text', () async {
      final fixture = _fixtureText();
      final adapter = _chatAdapter(
        MockClient(
          (_) async => _utf8Response(_chatCompletionBody(fixture)),
        ),
      );

      final response = await adapter.generateResponse(
        [Message(role: MessageRole.user, content: 'list files')],
        modelOverride: deepseek,
      );

      expect(response.finishReason, LLMFinishReason.incomplete);
      expect(response.message.content ?? '', isEmpty);
      expect(response.message.toolCalls, isNull);
      expect(response.message.metadata?[_causeKey], _causeValue);
    });

    test('streamed DSML split across deltas never reaches the consumer', () async {
      final fixture = _fixtureText();
      final chunks = <String>[
        'Sure, I will list the files.\n',
        ..._hostileChunks(fixture),
      ];
      final adapter = _chatAdapter(
        MockClient((_) async => _utf8Response(_chatSse(chunks))),
      );

      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'list files')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(emitted.contains('<｜DSML｜'), isFalse);
      expect(emitted.contains('</｜DSML｜'), isFalse);
      expect(emitted.contains('invoke'), isFalse);
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isTrue,
      );
      expect(responses.last.finishReason, LLMFinishReason.incomplete);
      expect(
        responses.expand((response) => response.message.toolCalls ?? const []),
        isEmpty,
      );
    });

    test('fenced, inline, and quoted mentions pass unchanged', () async {
      final fixture = _fixtureText();
      final cases = <String>[
        'Here is the reported shape:\n```\n$fixture\n```\nThat is all.',
        'The markup opens with `<｜DSML｜ invoke name="shell_command" string="true">` '
            'and then continues as text.',
        'The model printed "<｜DSML｜ invoke name=\\"shell_command\\" string=\\"true\\">" once.',
        'The serialized form was “ to=functions.read_file ”.',
        'The serialized form was " to=functions.read_file ".',
        'The serialized form was ‘ to=functions.read_file ’.',
        'The serialized form was “<｜DSML｜ invoke name="shell_command" string="true">”.',
        'The serialized form was "<｜DSML｜ invoke name=\\"shell_command\\" string=\\"true\\">".',
        '> to=functions.read_file\n> <｜DSML｜ invoke name="shell_command" string="true">',
        '  > “ to=functions.read_file ”',
        '<｜DSML｜ invoke is an opening marker; attributes such as name= '
            'are documented separately.',
        '<｜DSML｜ invoke-example name="demo">',
        '<｜DSML｜ invoke data-name="demo">',
        'The identifier is to=functionsXread_file.',
        'The payload is {"cmd": "ls -la", "description": "List workspace"}.',
      ];
      for (final content in cases) {
        final adapter = _chatAdapter(
          MockClient(
            (_) async => _utf8Response(_chatCompletionBody(content)),
          ),
        );
        final response = await adapter.generateResponse(
          [Message(role: MessageRole.user, content: 'explain')],
          modelOverride: deepseek,
        );
        expect(response.finishReason, LLMFinishReason.stop, reason: content);
        expect(response.message.content, content);
        expect(response.message.metadata?[_causeKey], isNot(_causeValue));
      }
    });

    test('streamed quoted and blockquoted mentions emit unchanged content', () async {
      const full = 'A quoted “ to=functions.read_file ” and\n'
          '> to=functions.read_file\nend.';
      final chunks = _hostileChunks(full);
      final adapter = _chatAdapter(
        MockClient((_) async => _utf8Response(_chatSse(chunks))),
      );

      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'explain')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(emitted, full);
      expect(responses.last.finishReason, LLMFinishReason.stop);
    });

    test('streamed non-dot Harmony lookalike emits unchanged content', () async {
      const full = 'The identifier is to=functionsXread_file.';
      final chunks = _hostileChunks(full);
      final adapter = _chatAdapter(
        MockClient((_) async => _utf8Response(_chatSse(chunks))),
      );

      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'explain')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(emitted, full);
      expect(responses.last.finishReason, LLMFinishReason.stop);
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isFalse,
      );
    });

    test('split fenced stream mentioning DSML emits unchanged content', () async {
      final fixture = _fixtureText();
      final full = 'Explain:\n```\n$fixture\n```\nDone.';
      final chunks = _hostileChunks(full);
      final adapter = _chatAdapter(
        MockClient((_) async => _utf8Response(_chatSse(chunks))),
      );

      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'explain')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(emitted, full);
      expect(responses.last.finishReason, LLMFinishReason.stop);
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isFalse,
      );
    });

    test('shell-JSON leak requires an action lead-in line', () async {
      final adapter = _chatAdapter(
        MockClient(
          (_) async => _utf8Response(
            _chatCompletionBody('Creating the script now.\n{"cmd": "echo hi"}'),
          ),
        ),
      );

      final response = await adapter.generateResponse(
        [Message(role: MessageRole.user, content: 'make a script')],
        modelOverride: deepseek,
      );

      expect(response.finishReason, LLMFinishReason.incomplete);
      expect(response.message.content ?? '', isEmpty);
      expect(response.message.metadata?[_causeKey], _causeValue);
    });

    test('streamed shell-JSON leak stages arbitrary JSON whitespace after brace', () async {
      final variants = <List<String>>[
        ['Creating the script now.\n', '{', ' ', ' ', '"cmd": "echo hi"}'],
        ['Creating the script now.\n', '{', '\n', '  "cmd": "echo hi"\n}'],
      ];
      for (final chunks in variants) {
        final adapter = _chatAdapter(
          MockClient((_) async => _utf8Response(_chatSse(chunks))),
        );
        final responses = await adapter
            .generateStream(
              [Message(role: MessageRole.user, content: 'make a script')],
              modelOverride: deepseek,
            )
            .toList();
        final emitted = responses
            .map((response) => response.message.content ?? '')
            .join();

        expect(emitted.contains('"cmd"'), isFalse, reason: chunks.join('|'));
        expect(emitted.contains('{'), isFalse, reason: chunks.join('|'));
        expect(responses.last.finishReason, LLMFinishReason.incomplete);
        expect(
          responses.any(
            (response) =>
                response.message.metadata?[_causeKey] == _causeValue,
          ),
          isTrue,
        );
      }
    });

    test('bare line-start JSON without action lead-in streams unchanged', () async {
      final chunks = <String>[
        'Here is JSON:\n',
        '{',
        '\n',
        '  "cmd": "echo hi"\n}',
      ];
      final adapter = _chatAdapter(
        MockClient((_) async => _utf8Response(_chatSse(chunks))),
      );
      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'show json')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(emitted, chunks.join());
      expect(responses.last.finishReason, LLMFinishReason.stop);
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isFalse,
      );
    });

    test('late real wire call retains speculative text and executes wire call', () async {
      final fixture = _fixtureText();
      final chunks = <String>['Note first.\n', ..._hostileChunks(fixture)];
      final adapter = _chatAdapter(
        MockClient(
          (_) async => _utf8Response(
            _chatSse(
              chunks,
              finishReason: 'tool_calls',
              extraEvents: [
                {
                  'choices': [
                    {
                      'delta': {
                        'tool_calls': [
                          {
                            'index': 0,
                            'id': 'call-1',
                            'type': 'function',
                            'function': {
                              'name': 'read_file',
                              'arguments': '{"path":"a.txt"}',
                            },
                          },
                        ],
                      },
                    },
                  ],
                },
              ],
            ),
          ),
        ),
      );

      final responses = await adapter
          .generateStream(
            [Message(role: MessageRole.user, content: 'read it')],
            modelOverride: deepseek,
          )
          .toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();
      final calls = responses
          .expand((response) => response.message.toolCalls ?? const [])
          .toList();

      expect(emitted, 'Note first.\n$fixture');
      expect(calls, hasLength(1));
      expect(calls.single.name, 'read_file');
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isFalse,
      );
      expect(
        responses.any(
          (response) => response.finishReason == LLMFinishReason.incomplete,
        ),
        isFalse,
      );
    });
  });

  group('codex responses streamed leak regression', () {
    test('streamed textual leak is withheld and marked incomplete', () async {
      const leaked = 'assistant to=functions.read_file {"path":"a.txt"}';
      final body =
          _codexSse({
            'type': 'response.output_text.delta',
            'output_index': 0,
            'content_index': 0,
            'delta': 'assistant to=func',
          }) +
          _codexSse({
            'type': 'response.output_text.delta',
            'output_index': 0,
            'content_index': 0,
            'delta': 'tions.read_file {"path":"a.txt"}',
          }) +
          _codexSse({
            'type': 'response.completed',
            'response': {'status': 'completed', 'model': 'gpt-5.4'},
          });
      final adapter = _codexAdapter(
        MockClient.streaming(
          (_, _) async =>
              http.StreamedResponse(Stream.value(utf8.encode(body)), 200),
        ),
      );

      final responses = await adapter.generateStream([]).toList();
      final emitted = responses
          .map((response) => response.message.content ?? '')
          .join();

      expect(leaked.contains('to=functions'), isTrue);
      expect(emitted.contains('to=functions'), isFalse);
      expect(responses.last.finishReason, LLMFinishReason.incomplete);
      expect(
        responses.any(
          (response) => response.message.metadata?[_causeKey] == _causeValue,
        ),
        isTrue,
      );
    });
  });
}
