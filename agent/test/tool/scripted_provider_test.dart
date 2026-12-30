import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/scripted_provider.dart';

void main() {
  late ScriptedProviderFixture fixture;

  setUp(() async {
    fixture = await ScriptedProviderFixture.start(rateLimitSummary: true);
  });

  tearDown(() => fixture.stop());

  Future<int> postSummary(HttpClient client) async {
    final request = await client.postUrl(
      Uri.parse('${fixture.baseUrl}/chat/completions'),
    );
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'model': 'scripted-model',
        'messages': [
          {
            'role': 'user',
            'content':
                'Summarize this span. $summaryMarker. Use exactly these keys.',
          },
        ],
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  }

  Map<String, dynamic> toolWire(String name) => {
    'type': 'function',
    'function': {
      'name': name,
      'description': 'scripted tool',
      'parameters': {'type': 'object'},
    },
  };

  Future<({int status, String body})> postChat(
    ScriptedProviderFixture target,
    HttpClient client, {
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    bool stream = false,
  }) async {
    final request = await client.postUrl(
      Uri.parse('${target.baseUrl}/chat/completions'),
    );
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'model': 'scripted-model',
        'stream': stream,
        'messages': messages,
        'tools': ?tools,
      }),
    );
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    return (status: response.statusCode, body: body);
  }

  test(
    'a summary is refused with 429 until the rate-limit file is removed',
    () async {
      final client = HttpClient();
      try {
        expect(await postSummary(client), HttpStatus.tooManyRequests);
        expect(fixture.requests.single, contains('rate_limit'));

        fixture.summaryRateLimitFile.deleteSync();

        expect(await postSummary(client), HttpStatus.ok);
        expect(fixture.requests.last, contains('answered'));
      } finally {
        client.close(force: true);
      }
    },
  );

  test(
    'one tool call prefers a connector tool and answers with tool_calls',
    () async {
      final client = HttpClient();
      try {
        final response = await postChat(
          fixture,
          client,
          messages: [
            {'role': 'user', 'content': 'Call $toolCallMarker'},
          ],
          tools: [
            toolWire('read_file'),
            toolWire('mcp__filesystem__read_file'),
          ],
        );
        expect(response.status, HttpStatus.ok);
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final choice =
            (decoded['choices'] as List).single as Map<String, dynamic>;
        expect(choice['finish_reason'], 'tool_calls');
        final message = choice['message'] as Map<String, dynamic>;
        expect(message['content'], isNull);
        expect(message['tool_calls'], [
          {
            'id': 'call_scripted_1',
            'type': 'function',
            'function': {
              'name': 'mcp__filesystem__read_file',
              'arguments': '{}',
            },
          },
        ]);
        expect(fixture.requests.first, contains('tool_call messages=1'));
        expect(fixture.requests.last, contains('answered'));
      } finally {
        client.close(force: true);
      }
    },
  );

  test('two tool calls are streamed back to back', () async {
    final client = HttpClient();
    try {
      final response = await postChat(
        fixture,
        client,
        messages: [
          {'role': 'user', 'content': 'Call two $twoToolCallsMarker'},
        ],
        tools: [
          toolWire('read_file'),
          toolWire('mcp__a__one'),
          toolWire('mcp__b__two'),
        ],
        stream: true,
      );
      expect(response.status, HttpStatus.ok);
      expect(response.body, contains('"finish_reason":"tool_calls"'));
      expect(response.body, contains('"index":0'));
      expect(response.body, contains('"index":1'));
      expect(response.body, contains('"name":"mcp__a__one"'));
      expect(response.body, contains('"name":"mcp__b__two"'));
      expect(response.body, contains('data: [DONE]'));
      expect(fixture.requests.first, contains('tool_calls messages=1'));
    } finally {
      client.close(force: true);
    }
  });

  test('after a tool result the fixture answers normally', () async {
    final client = HttpClient();
    try {
      final response = await postChat(
        fixture,
        client,
        messages: [
          {'role': 'user', 'content': 'Call $toolCallMarker'},
          {
            'role': 'assistant',
            'content': null,
            'tool_calls': [
              {
                'id': 'call_scripted_1',
                'type': 'function',
                'function': {
                  'name': 'mcp__filesystem__read_file',
                  'arguments': '{}',
                },
              },
            ],
          },
          {
            'role': 'tool',
            'tool_call_id': 'call_scripted_1',
            'content': 'tool result',
          },
        ],
        tools: [toolWire('mcp__filesystem__read_file')],
      );
      expect(response.status, HttpStatus.ok);
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choice =
          (decoded['choices'] as List).single as Map<String, dynamic>;
      expect(choice['finish_reason'], 'stop');
      expect(
        (choice['message'] as Map<String, dynamic>)['content'],
        ordinaryAnswer,
      );
      expect(fixture.requests.first, contains('ordinary messages=3'));
    } finally {
      client.close(force: true);
    }
  });

  test('a system note after a tool result does not repeat the call', () async {
    final client = HttpClient();
    try {
      final response = await postChat(
        fixture,
        client,
        messages: [
          {'role': 'user', 'content': 'Call $toolCallMarker'},
          {
            'role': 'assistant',
            'content': null,
            'tool_calls': [
              {
                'id': 'call_scripted_1',
                'type': 'function',
                'function': {
                  'name': 'mcp__filesystem__read_file',
                  'arguments': '{}',
                },
              },
            ],
          },
          {
            'role': 'tool',
            'tool_call_id': 'call_scripted_1',
            'content': 'tool result',
          },
          {'role': 'system', 'content': 'note from the runtime'},
        ],
        tools: [toolWire('mcp__filesystem__read_file')],
      );
      expect(response.status, HttpStatus.ok);
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choice =
          (decoded['choices'] as List).single as Map<String, dynamic>;
      expect(choice['finish_reason'], 'stop');
      expect(
        (choice['message'] as Map<String, dynamic>)['content'],
        ordinaryAnswer,
      );
      expect(fixture.requests.first, contains('ordinary messages=4'));
    } finally {
      client.close(force: true);
    }
  });

  test('tool name and arguments can be forced from the fixture', () async {
    final forced = await ScriptedProviderFixture.start(
      toolName: 'mcp__custom__echo',
      toolArguments: {'q': 'hi'},
    );
    addTearDown(forced.stop);
    final client = HttpClient();
    try {
      final response = await postChat(
        forced,
        client,
        messages: [
          {'role': 'user', 'content': 'Call $toolCallMarker'},
        ],
        tools: [toolWire('read_file')],
      );
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choice =
          (decoded['choices'] as List).single as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;
      expect(message['tool_calls'], [
        {
          'id': 'call_scripted_1',
          'type': 'function',
          'function': {'name': 'mcp__custom__echo', 'arguments': '{"q":"hi"}'},
        },
      ]);
    } finally {
      client.close(force: true);
    }
  });

  test('max life stops the fixture loudly with a reason', () async {
    final stopped = Completer<String>();
    final shortLived = await ScriptedProviderFixture.start(
      maxLife: const Duration(milliseconds: 50),
      onStop: stopped.complete,
    );
    final reason = await stopped.future.timeout(const Duration(seconds: 5));
    expect(reason, 'max-life after 50ms');
    expect(shortLived.stopped, isTrue);
    expect(shortLived.stopReason, reason);
  });
}
