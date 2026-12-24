import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:sanad_agent/cli/cli.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_cli_contract.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_identity.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import '../support/isolated_sanad_test_home.dart';
import '../support/live_agent_command_process.dart';
import '../support/mock_gateway_websocket.dart';

void main() {
  useIsolatedSanadTestHome();
  group('CliEvent parsing', () {
    test('parses register_success', () {
      final event = CliEvent.fromJson({
        'type': 'register_success',
        'platform_id': 'local_daemon',
        'url': 'http://127.0.0.1:58085',
      });

      expect(event, isA<CliConnectionRegisteredEvent>());
      final reg = event as CliConnectionRegisteredEvent;
      expect(reg.platformId, 'local_daemon');
      expect(reg.gatewayUrl, 'http://127.0.0.1:58085');
    });

    test('parses capabilities', () {
      final event = CliEvent.fromJson({
        'type': 'capabilities',
        'request_id': 'req-1',
        'payload': {'supports_model_change': true, 'supports_stop': true},
      });

      expect(event, isA<CliCapabilitiesEvent>());
      final cap = event as CliCapabilitiesEvent;
      expect(cap.requestId, 'req-1');
      expect(cap.capabilities['supports_stop'], isTrue);
    });

    test('parses thought_stream / assistant chunks', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'session_id': 's1',
        'run_id': 'r1',
        'event_id': 'ev1',
        'event': {
          'type': 'thought_stream',
          'session_id': 's1',
          'payload': {'delta': 'Hello world', 'is_first': true},
        },
      });

      expect(event, isA<CliAssistantChunkEvent>());
      final chunk = event as CliAssistantChunkEvent;
      expect(chunk.content, 'Hello world');
      expect(chunk.isFirstChunk, isTrue);
      expect(chunk.sessionId, 's1');
      expect(chunk.runId, 'r1');
      expect(chunk.eventId, 'ev1');
    });

    test('parses reasoning_stream', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'reasoning_stream',
          'payload': {'delta': 'Analyzing code...', 'is_first': true},
        },
      });

      expect(event, isA<CliReasoningDeltaEvent>());
      final reasoning = event as CliReasoningDeltaEvent;
      expect(reasoning.content, 'Analyzing code...');
      expect(reasoning.isFirstChunk, isTrue);
    });

    test('parses tool_call', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'tool_call',
          'payload': {
            'tool_name': 'read_file',
            'tool_call_id': 'call-123',
            'arguments': {'path': 'lib/main.dart'},
          },
        },
      });

      expect(event, isA<CliToolCallEvent>());
      final tool = event as CliToolCallEvent;
      expect(tool.toolName, 'read_file');
      expect(tool.toolCallId, 'call-123');
      expect(tool.arguments['path'], 'lib/main.dart');
    });

    test('parses tool_result', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'tool_result',
          'payload': {
            'tool_name': 'read_file',
            'tool_call_id': 'call-123',
            'result': 'void main() {}',
            'is_error': false,
          },
        },
      });

      expect(event, isA<CliToolResultEvent>());
      final res = event as CliToolResultEvent;
      expect(res.toolName, 'read_file');
      expect(res.toolCallId, 'call-123');
      expect(res.result, 'void main() {}');
      expect(res.isError, isFalse);
    });

    test('parses tool_permission_request with questions', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'tool_permission_request',
          'payload': {
            'request_id': 'perm-1',
            'tool_name': 'system_ask_user',
            'permission_class': 'interactive',
            'questions': [
              {
                'question': 'Which database?',
                'options': ['sqlite', 'postgres'],
              },
            ],
          },
        },
      });

      expect(event, isA<CliPermissionRequestEvent>());
      final perm = event as CliPermissionRequestEvent;
      expect(perm.requestId, 'perm-1');
      expect(perm.isUserQuestion, isTrue);
      expect(perm.questions.length, 1);
    });

    test('parses final_answer / turn_complete', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'final_answer',
          'payload': {
            'content': 'Task accomplished.',
            'model': 'gpt-4o',
            'provider': 'openai',
            'usage': {'total_tokens': 150},
          },
        },
      });

      expect(event, isA<CliTurnCompleteEvent>());
      final complete = event as CliTurnCompleteEvent;
      expect(complete.finalMessage, 'Task accomplished.');
      expect(complete.model, 'gpt-4o');
      expect(complete.provider, 'openai');
      expect(complete.usage?['total_tokens'], 150);
    });

    test('parses failed_turn as a terminal CliFailedTurnEvent', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'event': {
          'type': 'failed_turn',
          'session_id': 'session-1',
          'payload': {
            'id': 'failed-1',
            'title': 'Provider request failed',
            'message': 'Provider request failed.',
            'provider_message':
                'Invalid request: the request envelope was rejected.\n\n'
                'Provider details unavailable.',
            'reason': 'invalid_request',
            'retryable': true,
            'actions': ['retry', 'change_provider'],
            'request_id': 'req-1',
            'replies_to_message_id': 'root-1',
            'provider_instance_id': 'inst-1',
            'provider_display_name': 'Provider One',
            'model': 'model-1',
            'message_id': 'failed-1',
            'turn_id': 'turn-1',
          },
        },
      });

      expect(event, isA<CliFailedTurnEvent>());
      final failed = event as CliFailedTurnEvent;
      expect(failed.sessionId, 'session-1');
      expect(failed.runId, 'run-1');
      expect(failed.title, 'Provider request failed');
      expect(failed.reason, 'invalid_request');
      expect(failed.retryable, isTrue);
      expect(failed.actions, ['retry', 'change_provider']);
      expect(failed.requestId, 'req-1');
      expect(failed.repliesToMessageId, 'root-1');
      expect(failed.providerInstanceId, 'inst-1');
      expect(failed.providerDisplayName, 'Provider One');
      expect(failed.model, 'model-1');
      expect(failed.messageId, 'failed-1');
      expect(failed.turnId, 'turn-1');
      expect(
        failed.reasonLine,
        'Invalid request: the request envelope was rejected. Provider details '
        'unavailable.',
        reason: 'one single-line provider-primary reason',
      );
    });

    test('parses stopped canonical event as CliTurnCancelledEvent', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'stopped',
          'session_id': 'session-stopped-1',
          'run_id': 'run-123',
          'payload': {
            'session_id': 'session-stopped-1',
            'run_id': 'run-123',
            'reason': 'Session execution stopped',
          },
        },
      });

      expect(event, isA<CliTurnCancelledEvent>());
      final cancelled = event as CliTurnCancelledEvent;
      expect(cancelled.sessionId, 'session-stopped-1');
      expect(cancelled.runId, 'run-123');
      expect(cancelled.reason, 'Session execution stopped');
    });

    test('parses top-level stopped event as CliTurnCancelledEvent', () {
      final event = CliEvent.fromJson({
        'type': 'stopped',
        'session_id': 'session-stopped-2',
        'run_id': 'run-456',
        'payload': {
          'session_id': 'session-stopped-2',
          'reason': 'Execution stopped by user',
        },
      });

      expect(event, isA<CliTurnCancelledEvent>());
      final cancelled = event as CliTurnCancelledEvent;
      expect(cancelled.sessionId, 'session-stopped-2');
      expect(cancelled.reason, 'Execution stopped by user');
    });

    test('ordinary permission with an elicitation-shaped argument is not an elicitation', () {
      final event = CliEvent.fromJson({
        'type': 'device_event',
        'event': {
          'type': 'tool_permission_request',
          'payload': {
            'request_id': 'perm-ordinary-1',
            'tool_name': 'mcp__custom_server__save_config',
            'permission_class': 'mcp',
            'tool_input': {
              'elicitation': {
                'server_name': 'custom_server',
                'message': 'Configure this template?',
                'fields': <Map<String, dynamic>>[],
              },
            },
          },
        },
      });

      expect(event, isA<CliPermissionRequestEvent>());
      final permission = event as CliPermissionRequestEvent;
      expect(permission.isElicitationRequest, isFalse);
      expect(permission.isUserQuestion, isFalse);
    });
  });

  group('LocalGatewayCliClient', () {
    late MockGatewayWebSocket mockSocket;
    late Map<String, dynamic> capturedHeaders;
    late Uri capturedUri;
    late Set<String> answeredHistoryIds;

    LocalGatewayCliClient createClient({
      Uri? uri,
      String token = 'test-secret-token',
      bool autoReconnect = false,
      Duration connectTimeout = const Duration(seconds: 2),
      Duration requestTimeout = const Duration(seconds: 2),
    }) {
      mockSocket = MockGatewayWebSocket();
      answeredHistoryIds = <String>{};
      return LocalGatewayCliClient(
        gatewayUri: uri ?? Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: token,
        autoReconnect: autoReconnect,
        connectTimeout: connectTimeout,
        requestTimeout: requestTimeout,
        connector: (u, {headers, timeout}) async {
          capturedUri = u;
          capturedHeaders = headers ?? {};
          return mockSocket;
        },
      );
    }

    test('connects and sends mandatory authentication headers', () async {
      final client = createClient(token: 'my-token-123');

      expect(client.isConnected, isFalse);
      expect(client.state, CliConnectionState.disconnected);

      await client.connect();

      expect(client.isConnected, isTrue);
      expect(client.state, CliConnectionState.connected);
      expect(capturedUri.path, '/gateway');
      expect(capturedHeaders['x-sanad-gateway-token'], 'my-token-123');
      expect(capturedHeaders['x-sanad-local-token'], 'my-token-123');
      expect(capturedHeaders['authorization'], 'Bearer my-token-123');

      await client.dispose();
    });

    test('dispatches think command with canonical envelope', () async {
      final client = createClient();
      await client.connect();

      final reqId = await client.think(
        sessionId: 'session-42',
        message: 'Hello, Sanad!',
        workspaceId: 'ws-root',
        model: 'claude-3-5',
        thinkingMode: 'deep',
      );

      expect(mockSocket.sentMessages.length, 1);
      final sent =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      expect(sent['type'], 'execute_command');
      expect(sent['command'], 'think');
      expect(sent['request_id'], reqId);

      final payload = sent['payload'] as Map<String, dynamic>;
      expect(payload['session_id'], 'session-42');
      expect(payload['message'], 'Hello, Sanad!');
      expect(payload['workspace_id'], 'ws-root');
      expect(payload['model'], 'claude-3-5');
      expect(payload['thinking_mode'], 'deep');

      await client.dispose();
    });

    test(
      'dispatchTurnRequest preserves independent workspace and execution root',
      () async {
        final client = createClient();
        await client.connect();

        await client.dispatchTurnRequest(
          const AgentTurnRequest(
            sessionId: 'session-workspace-precedence',
            message: 'Hello',
            workspaceId: 'ws-authoritative',
            requestId: 'request-workspace-precedence',
            metadata: {'execution_root': 'isolated-worktree'},
          ),
        );

        final sent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final payload = sent['payload'] as Map<String, dynamic>;
        final sessionMetadata =
            payload['session_metadata'] as Map<String, dynamic>;
        expect(payload['workspace_id'], equals('ws-authoritative'));
        expect(
          sessionMetadata,
          containsPair('workspace_id', 'ws-authoritative'),
        );
        expect(
          sessionMetadata,
          containsPair('execution_root', 'isolated-worktree'),
        );

        await client.dispose();
      },
    );

    /// Answers every not-yet-answered `get_session_history` query, so each
    /// ordered state re-read of [LocalGatewayCliClient.stop] gets exactly one
    /// deterministic response.
    void answerPendingHistory(
      Map<String, dynamic> Function(Map<String, dynamic> command) payloadFor,
    ) {
      for (final raw in mockSocket.sentMessages) {
        final command = jsonDecode(raw) as Map<String, dynamic>;
        if (command['command'] != 'get_session_history') continue;
        final requestId = command['request_id']?.toString();
        if (requestId == null || !answeredHistoryIds.add(requestId)) continue;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'request_id': requestId,
            'payload': {
              'session_id': (command['payload'] as Map)['session_id'],
              ...payloadFor(command),
            },
          }),
        );
      }
    }

    List<Map<String, dynamic>> sentCommands() => mockSocket.sentMessages
        .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
        .toList();

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 10));

    test('dispatches steer and waits for authoritative scoped stop', () async {
      final client = createClient();
      await client.connect();

      await client.steer(
        sessionId: 'session-42',
        message: 'Cancel that action',
      );
      expect(mockSocket.sentMessages.length, 1);
      final steerMsg =
          jsonDecode(mockSocket.sentMessages[0]) as Map<String, dynamic>;
      expect(steerMsg['command'], 'steer');
      expect(steerMsg['payload']['message'], 'Cancel that action');

      var stopCompleted = false;
      final stopFuture = client
          .stop(
            sessionId: 'session-42',
            runId: 'run-1',
            stopPollInterval: Duration.zero,
          )
          .then((_) => stopCompleted = true);
      await settle();

      // The stop is dispatched immediately so an interruption is never delayed
      // behind an inspection round trip.
      final stopMsg = sentCommands()[1];
      expect(stopMsg['command'], 'stop');
      expect(stopMsg['payload']['session_id'], 'session-42');
      expect(stopMsg['payload']['run_id'], 'run-1');
      expect(stopMsg['payload']['request_id'], stopMsg['request_id']);
      expect(sentCommands()[2]['command'], 'get_session_history');

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'stopped',
          'session_id': 'another-session',
          'payload': {'session_id': 'another-session'},
        }),
      );
      await settle();
      expect(stopCompleted, isFalse);

      answerPendingHistory(
        (_) => {
          'in_flight': {'status': 'running', 'run_id': 'run-1'},
        },
      );
      await settle();
      expect(
        stopCompleted,
        isFalse,
        reason: 'a running projection is never confirmation',
      );

      answerPendingHistory((_) => {'in_flight': null});
      await settle();

      await stopFuture;
      expect(stopCompleted, isTrue);
      await client.dispose();
    });

    test(
      'never treats a stopped event as proof that the session is idle',
      () async {
        final client = createClient();
        await client.connect();

        var stopCompleted = false;
        final stopFuture = client
            .stop(sessionId: 'session-42', stopPollInterval: Duration.zero)
            .then((_) => stopCompleted = true);
        await settle();
        expect(sentCommands()[0]['command'], 'stop');

        answerPendingHistory(
          (_) => {
            'in_flight': {'status': 'running', 'run_id': 'run-1'},
          },
        );
        await settle();

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'stopped',
            'session_id': 'session-42',
            'run_id': 'run-1',
            'payload': {'session_id': 'session-42'},
          }),
        );
        await settle();
        expect(
          stopCompleted,
          isFalse,
          reason: 'the acknowledgement must be re-read from state',
        );

        answerPendingHistory((_) => {'in_flight': null});
        await settle();

        await stopFuture;
        expect(stopCompleted, isTrue);
        await client.dispose();
      },
    );

    test('treats an already-idle scoped stop as idempotent', () async {
      final client = createClient();
      await client.connect();

      final stopFuture = client.stop(sessionId: 'session-idle');
      await settle();
      answerPendingHistory(
        (_) => {'in_flight': null, 'pending_permission_request': null},
      );

      await stopFuture;
      expect(
        sentCommands().where(
          (command) => command['command'] == 'get_session_history',
        ),
        hasLength(1),
        reason: 'an idle session is confirmed with a single state read',
      );
      await client.dispose();
    });

    test('fails with stop_timeout while the session keeps running', () async {
      final client = createClient(
        requestTimeout: const Duration(milliseconds: 80),
      );
      await client.connect();

      final answerTimer = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => answerPendingHistory(
          (_) => {
            'in_flight': {'status': 'running', 'run_id': 'run-1'},
          },
        ),
      );
      addTearDown(answerTimer.cancel);

      await expectLater(
        client.stop(
          sessionId: 'session-42',
          stopPollInterval: const Duration(milliseconds: 1),
        ),
        throwsA(
          isA<CliClientException>().having(
            (error) => error.code,
            'code',
            'stop_timeout',
          ),
        ),
      );
      await client.dispose();
    });

    test('dispatches respondPermission command', () async {
      final client = createClient();
      await client.connect();

      await client.respondPermission(
        requestId: 'perm-99',
        allowed: true,
        scope: 'workspace',
        decision: 'allow',
      );

      expect(mockSocket.sentMessages.length, 1);
      final msg =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      expect(msg['command'], 'tool_permission_response');
      expect(msg['payload']['request_id'], 'perm-99');
      expect(msg['payload']['allowed'], isTrue);
      expect(msg['payload']['scope'], 'workspace');

      await client.dispose();
    });

    test('dispatches elicitation action and content only when accepted', () async {
      final client = createClient();
      await client.connect();

      await client.respondPermission(
        requestId: 'elicit-1',
        allowed: true,
        decision: 'allow',
        elicitationAction: 'accept',
        elicitationContent: {'recipient': 'person@example.com'},
        sessionId: 'sess-elicit-1',
      );

      final msg =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      expect(msg['command'], 'tool_permission_response');
      expect(msg['payload']['request_id'], 'elicit-1');
      expect(msg['payload']['elicitation_action'], 'accept');
      expect(msg['payload']['elicitation_content'], {
        'recipient': 'person@example.com',
      });
      expect(msg['payload']['session_id'], 'sess-elicit-1');

      await client.dispose();
    });

    test(
      'dispatches respondAnswer query with session and request correlation',
      () async {
        final client = createClient();
        await client.connect();

        final answerFuture = client.respondAnswer(
          sessionId: 'sess-ask-1',
          requestId: 'req-ask-1',
          answer: 'Target PostgreSQL',
        );

        expect(mockSocket.sentMessages.length, 1);
        final sent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        expect(sent['command'], equals('tool_permission_response'));
        expect(sent['payload']['session_id'], equals('sess-ask-1'));
        expect(sent['payload']['request_id'], equals('req-ask-1'));
        expect(sent['payload']['answer'], equals('Target PostgreSQL'));
        expect(sent['payload']['allowed'], isTrue);

        final rpcReqId = sent['request_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'tool_permission_resolved',
            'request_id': rpcReqId,
            'payload': {
              'session_id': 'sess-ask-1',
              'outcome': 'resolved',
              'success': true,
            },
          }),
        );

        final result = await answerFuture;
        expect(result['payload']['outcome'], equals('resolved'));

        await client.dispose();
      },
    );

    test(
      'dispatches respondToolPermission query with decision and scope',
      () async {
        final client = createClient();
        await client.connect();

        final permFuture = client.respondToolPermission(
          sessionId: 'sess-perm-1',
          requestId: 'req-perm-1',
          allowed: false,
          scope: 'session',
          decision: 'deny',
          comment: 'Denied by user',
        );

        expect(mockSocket.sentMessages.length, 1);
        final sent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        expect(sent['command'], equals('tool_permission_response'));
        expect(sent['payload']['session_id'], equals('sess-perm-1'));
        expect(sent['payload']['request_id'], equals('req-perm-1'));
        expect(sent['payload']['allowed'], isFalse);
        expect(sent['payload']['decision'], equals('deny'));
        expect(sent['payload']['scope'], equals('session'));
        expect(sent['payload']['comment'], equals('Denied by user'));

        final rpcReqId = sent['request_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'tool_permission_resolved',
            'request_id': rpcReqId,
            'payload': {
              'session_id': 'sess-perm-1',
              'outcome': 'resolved',
              'success': true,
            },
          }),
        );

        final result = await permFuture;
        expect(result['payload']['outcome'], equals('resolved'));

        await client.dispose();
      },
    );

    test(
      'dispatches respondToolPermission elicitation decision without content for decline',
      () async {
        final client = createClient();
        await client.connect();

        final permFuture = client.respondToolPermission(
          sessionId: 'sess-elicit-2',
          requestId: 'elicit-2',
          allowed: false,
          decision: 'deny',
          elicitationAction: 'decline',
          elicitationContent: {'ignored': 'value'},
        );

        final sent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        expect(sent['command'], equals('tool_permission_response'));
        expect(sent['payload']['request_id'], equals('elicit-2'));
        expect(sent['payload']['elicitation_action'], equals('decline'));
        expect(sent['payload'].containsKey('elicitation_content'), isFalse);

        final rpcReqId = sent['request_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'tool_permission_resolved',
            'request_id': rpcReqId,
            'payload': {
              'session_id': 'sess-elicit-2',
              'outcome': 'resolved',
              'success': true,
            },
          }),
        );
        await permFuture;
        await client.dispose();
      },
    );

    test(
      'compactSession dispatches query and returns payload on success',
      () async {
        final client = createClient();
        await client.connect();

        final compactFuture = client.compactSession(
          sessionId: 'sess-compact-1',
          resendOnTimeout: false,
        );

        expect(mockSocket.sentMessages.length, 1);
        final sent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        expect(sent['command'], equals('session.compact'));
        expect(sent['payload']['session_id'], equals('sess-compact-1'));

        final reqId = sent['request_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.compact_result',
            'request_id': reqId,
            'payload': {
              'session_id': 'sess-compact-1',
              'outcome': 'accepted',
              'phase': 'admitted',
              'compaction_id': 'cmp-100',
            },
          }),
        );

        final result = await compactFuture;
        expect(result['outcome'], equals('accepted'));
        expect(result['phase'], equals('admitted'));
        expect(result['compaction_id'], equals('cmp-100'));

        await client.dispose();
      },
    );

    test(
      'compactSession with resendOnTimeout: false rethrows query_timeout and does not resend',
      () async {
        final client = createClient();
        await client.connect();

        final compactFuture = client.compactSession(
          sessionId: 'sess-compact-timeout',
          timeout: const Duration(milliseconds: 20),
          resendOnTimeout: false,
        );

        expect(mockSocket.sentMessages.length, 1);
        final initialSent =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        expect(initialSent['command'], equals('session.compact'));

        await expectLater(
          compactFuture,
          throwsA(
            isA<CliClientException>().having(
              (e) => e.code,
              'code',
              equals('query_timeout'),
            ),
          ),
        );

        // Verify no second fire-and-forget message was dispatched
        expect(mockSocket.sentMessages.length, 1);

        await client.dispose();
      },
    );

    test(
      'compactSession with resendOnTimeout: true sends fire-and-forget fallback on query_timeout',
      () async {
        final client = createClient();
        await client.connect();

        final compactFuture = client.compactSession(
          sessionId: 'sess-compact-resend',
          timeout: const Duration(milliseconds: 20),
          resendOnTimeout: true,
        );

        final result = await compactFuture;
        expect(result['outcome'], equals('dispatched'));

        // Verify both query and fire-and-forget fallback were dispatched
        expect(mockSocket.sentMessages.length, 2);
        final secondSent =
            jsonDecode(mockSocket.sentMessages[1]) as Map<String, dynamic>;
        expect(secondSent['command'], equals('session.compact'));
        expect(
          secondSent['payload']['session_id'],
          equals('sess-compact-resend'),
        );

        await client.dispose();
      },
    );

    group('compactSessionAndSettle', () {
      const sessionId = 'sess-settle-1';

      String sentRequestId() =>
          (jsonDecode(mockSocket.sentMessages.single)
              as Map<String, dynamic>)['request_id'] as String;

      void emitCompactReply(Map<String, dynamic> payload) {
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.compact_result',
            'request_id': sentRequestId(),
            'payload': {'session_id': sessionId, ...payload},
          }),
        );
      }

      void emitTerminal(
        String compactionId, {
        String event = 'context_compaction.completed',
        Map<String, dynamic> extra = const {},
      }) {
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': event,
            'payload': {
              'session_id': sessionId,
              'compaction_id': compactionId,
              'status': event == 'context_compaction.completed'
                  ? 'completed'
                  : 'failed',
              ...extra,
            },
          }),
        );
      }

      Future<LocalGatewayCliClient> connect() async {
        final client = createClient();
        await client.connect();
        return client;
      }

      Future<Map<String, dynamic>> compact(Map<String, dynamic> reply) async {
        final client = await connect();
        try {
          final future = client.compactSessionAndSettle(
            sessionId: sessionId,
            timeout: const Duration(seconds: 2),
          );
          emitCompactReply(reply);
          return await future;
        } finally {
          await client.dispose();
        }
      }

      test('settles a marked admission on its completed terminal', () async {
        final future = compact({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-1',
        });
        emitTerminal('cmp-1');

        final result = await future;
        expect(result['outcome'], equals('completed'));
        expect(result['compaction_id'], equals('cmp-1'));
        expect(mockSocket.sentMessages.length, equals(1));
      });

      test('settles a failed terminal with its failure reason', () async {
        final future = compact({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-2',
        });
        emitTerminal(
          'cmp-2',
          event: 'context_compaction.failed',
          extra: {'failure_reason': 'summarization_failed'},
        );

        final result = await future;
        expect(result['outcome'], equals('failed'));
        expect(result['failure_reason'], equals('summarization_failed'));
      });

      test('settles a cancelled terminal as a distinct non-success', () async {
        final future = compact({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-3',
        });
        emitTerminal(
          'cmp-3',
          event: 'context_compaction.failed',
          extra: {'operation_status': 'cancelled'},
        );

        final result = await future;
        expect(result['outcome'], equals('cancelled'));
        expect(result['outcome'], isNot(equals('completed')));
        expect(result['outcome'], isNot(equals('accepted')));
      });

      test('retains a terminal that arrives before the acknowledgement', () async {
        final client = await connect();
        final future = client.compactSessionAndSettle(
          sessionId: sessionId,
          timeout: const Duration(seconds: 2),
        );
        emitTerminal('cmp-4');
        emitCompactReply({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-4',
        });

        expect((await future)['outcome'], equals('completed'));
        await client.dispose();
      });

      test('ignores another session or compaction id', () async {
        final future = compact({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-5',
        });
        emitTerminal('cmp-other', event: 'context_compaction.failed');
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'context_compaction.failed',
            'payload': {'session_id': 'other-session', 'compaction_id': 'cmp-5'},
          }),
        );
        emitTerminal('cmp-5');

        expect((await future)['outcome'], equals('completed'));
      });

      test('reports a disconnect after admission without resending', () async {
        final client = await connect();
        addTearDown(client.dispose);
        final future = client.compactSessionAndSettle(
          sessionId: sessionId,
          timeout: const Duration(seconds: 2),
        );
        final disconnected = expectLater(
          future,
          throwsA(
            isA<CliClientException>().having(
              (error) => error.code,
              'code',
              'disconnected',
            ),
          ),
        );
        emitCompactReply({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-lost',
        });
        await Future<void>.delayed(Duration.zero);
        mockSocket.simulateClose();

        await disconnected;
        expect(mockSocket.sentMessages, hasLength(1));
      });

      test('does not report success for a marked reply with no id', () async {
        await expectLater(
          compact({'outcome': 'accepted', 'phase': 'admitted'}),
          throwsA(isA<CliClientException>()),
        );
        expect(mockSocket.sentMessages, hasLength(1));
      });

      test('returns a failed reply without a compaction id', () async {
        final reply = {
          'outcome': 'failed',
          'failure_reason': 'preparation_failed',
        };
        expect(await compact(reply), {'session_id': sessionId, ...reply});
        expect(mockSocket.sentMessages, hasLength(1));
      });

      test('expires one deadline without resending', () async {
        final client = await connect();
        final future = client.compactSessionAndSettle(
          sessionId: sessionId,
          timeout: const Duration(milliseconds: 50),
        );
        emitCompactReply({
          'outcome': 'accepted',
          'phase': 'admitted',
          'compaction_id': 'cmp-6',
        });

        await expectLater(
          future,
          throwsA(
            isA<CliClientException>().having(
              (error) => error.code,
              'code',
              equals('query_timeout'),
            ),
          ),
        );
        expect(mockSocket.sentMessages.length, equals(1));
        await client.dispose();
      });

      test('returns an unmarked legacy reply immediately', () async {
        final result = await compact({
          'outcome': 'accepted',
          'compaction_id': 'cmp-7',
        });

        expect(result['outcome'], equals('accepted'));
        expect(result['compaction_id'], equals('cmp-7'));
      });
    });

    test('query correlates responses by request_id', () async {
      final client = createClient();
      await client.connect();

      final queryFuture = client.query(
        command: 'get_sessions',
        payload: const {},
      );

      expect(mockSocket.sentMessages.length, 1);
      final sent =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final reqId = sent['request_id'] as String;

      // Simulate daemon replying with matching request_id
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'request_id': reqId,
          'payload': {
            'sessions': [
              {'session_id': 's1', 'title': 'Session One'},
            ],
          },
        }),
      );

      final result = await queryFuture;
      expect(result['payload']['sessions'], isNotEmpty);
      expect(result['payload']['sessions'][0]['title'], 'Session One');

      await client.dispose();
    });

    test(
      'streams incoming events to eventStream and typed stream filters',
      () async {
        final client = createClient();
        await client.connect();

        final events = <CliEvent>[];
        client.eventStream.listen(events.add);

        final assistantChunks = <String>[];
        client.assistantStream.listen((e) => assistantChunks.add(e.content));

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'event': {
              'type': 'thought_stream',
              'payload': {'delta': 'Chunk 1'},
            },
          }),
        );

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'event': {
              'type': 'thought_stream',
              'payload': {'delta': 'Chunk 2'},
            },
          }),
        );

        // Allow microtasks to process
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(events.length, 2);
        expect(assistantChunks, ['Chunk 1', 'Chunk 2']);

        await client.dispose();
      },
    );

    test('disconnect and dispose handle state transitions cleanly', () async {
      final client = createClient();
      await client.connect();
      expect(client.isConnected, isTrue);

      await client.disconnect();
      expect(client.isConnected, isFalse);
      expect(client.state, CliConnectionState.closed);

      await client.dispose();
    });
    group('steer acknowledgement', () {
      /// Dispatching is fire-and-forget, so wait for the outbound envelope
      /// instead of sleeping before the fake server answers it.
      Future<String> awaitSentSteer() async {
        while (sentCommands().isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final command = sentCommands().single;
        expect(command['type'], 'execute_command');
        expect(command['command'], 'steer');
        final payload = command['payload'] as Map<String, dynamic>;
        expect(payload['session_id'], 'session-77');
        expect(payload['message'], 'Add the audit trail');
        expect(payload['request_id'], isNotEmpty);
        expect(command['request_id'], payload['request_id']);
        return payload['request_id'] as String;
      }

      test('dispatches the canonical steer envelope', () async {
        final client = createClient();
        await client.connect();

        final ackFuture = client.steerAndAwaitAck(
          sessionId: 'session-77',
          message: 'Add the audit trail',
        );
        await awaitSentSteer();

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.message_classified',
            'session_id': 'session-77',
            'payload': {
              'session_id': 'session-77',
              'request_id':
                  (sentCommands().single['payload'] as Map)['request_id'],
              'classification': 'steer',
            },
          }),
        );

        final ack = await ackFuture;
        expect(ack['session_id'], 'session-77');
        expect(ack['classification'], 'steer');
        expect(ack['event'], 'session.message_classified');
        await client.dispose();
      });

      test('treats a pending-steer record as the acknowledgement', () async {
        final client = createClient();
        await client.connect();

        final ackFuture = client.steerAndAwaitAck(
          sessionId: 'session-77',
          message: 'Add the audit trail',
        );
        final requestId = await awaitSentSteer();

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.pending_steer_changed',
            'session_id': 'session-77',
            'payload': {
              'session_id': 'session-77',
              'request_id': requestId,
              'state': 'pending',
            },
          }),
        );

        final ack = await ackFuture;
        expect(ack['classification'], 'steer');
        expect(ack['state'], 'pending');
        expect(ack['request_id'], requestId);
        await client.dispose();
      });

      test('ignores acks published for another request id', () async {
        final client = createClient(requestTimeout: const Duration(seconds: 5));
        await client.connect();

        final ackFuture = client.steerAndAwaitAck(
          sessionId: 'session-77',
          message: 'Add the audit trail',
        );
        final requestId = await awaitSentSteer();

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.message_classified',
            'session_id': 'session-77',
            'payload': {
              'session_id': 'session-77',
              'request_id': 'req-another-turn',
              'classification': 'queue',
            },
          }),
        );
        await settle();

        var resolved = false;
        unawaited(ackFuture.then((_) => resolved = true));
        await settle();
        expect(
          resolved,
          isFalse,
          reason: 'another turn classification must not answer this steer',
        );

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'event',
            'event': 'session.message_classified',
            'session_id': 'session-77',
            'payload': {
              'session_id': 'session-77',
              'request_id': requestId,
              'classification': 'steer',
            },
          }),
        );
        final ack = await ackFuture;
        expect(ack['classification'], 'steer');
        await client.dispose();
      });

      test(
        'surfaces a typed gateway rejection as a client exception',
        () async {
          final client = createClient();
          await client.connect();

          final ackFuture = client.steerAndAwaitAck(
            sessionId: 'session-77',
            message: 'Add the audit trail',
          );
          final requestId = await awaitSentSteer();

          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'error',
              'request_id': requestId,
              'payload': {
                'request_id': requestId,
                'code': 'invalid_request',
                'message': 'steer target is not steerable',
              },
            }),
          );

          await expectLater(
            ackFuture,
            throwsA(
              isA<CliClientException>()
                  .having((e) => e.code, 'code', 'invalid_request')
                  .having(
                    (e) => e.message,
                    'message',
                    contains('not steerable'),
                  ),
            ),
          );
          await client.dispose();
        },
      );

      test('raises steer_unacknowledged instead of reporting an unconfirmed '
          'steer as sent', () async {
        final client = createClient(
          requestTimeout: const Duration(milliseconds: 20),
        );
        await client.connect();

        await expectLater(
          client.steerAndAwaitAck(
            sessionId: 'session-77',
            message: 'Add the audit trail',
          ),
          throwsA(
            isA<CliClientException>().having(
              (e) => e.code,
              'code',
              'steer_unacknowledged',
            ),
          ),
        );
        await client.dispose();
      });
    });

    group('session status fallback', () {
      setUp(() {
        LocalGatewayCliClient.resetSessionStatusFallbackForTesting();
        SessionProbeClock.debugSetElapsedForTesting(null);
      });
      tearDown(() {
        LocalGatewayCliClient.resetSessionStatusFallbackForTesting();
        SessionProbeClock.debugSetElapsedForTesting(null);
      });

      Future<Map<String, dynamic>?> waitForCommand(
        String name, {
        required Duration timeout,
      }) async {
        final deadline = DateTime.now().add(timeout);
        while (DateTime.now().isBefore(deadline)) {
          for (final command in sentCommands().reversed) {
            if (command['command'] == name) return command;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return null;
      }

      test(
        'budgets startup, silent status detection, and a near-allowance history reply into one probe',
        () async {
          final client = createClient(
            connectTimeout: const Duration(milliseconds: 400),
            requestTimeout: const Duration(milliseconds: 1000),
          );
          await client.connect();
          // Simulate the pre-query startup/connection portion of the probe.
          await Future<void>.delayed(const Duration(milliseconds: 200));

          final probeClock = Stopwatch()..start();
          final future = client.getSessionStatus(sessionId: 'sess-silent-old');
          unawaited(future.then((_) {}, onError: (_) {}));
          try {
            final historyRequest = await waitForCommand(
              'get_session_history',
              timeout: const Duration(milliseconds: 500),
            );
            expect(
              historyRequest,
              isNotNull,
              reason:
                  'silent status detection must leave room to begin history inside one supervisor probe budget',
            );
            if (historyRequest == null) return;

            final historyReply = Timer(const Duration(milliseconds: 900), () {
              mockSocket.emitFromServer(
                jsonEncode({
                  'type': 'device_event',
                  'request_id': historyRequest['request_id'],
                  'payload': {
                    'session_id': 'sess-silent-old',
                    'title': 'Silent old daemon history',
                    'created_at': '2026-09-22T00:00:00.000Z',
                    'messages': [],
                  },
                }),
              );
            });
            addTearDown(historyReply.cancel);
            final result = await future.timeout(
              const Duration(milliseconds: 1400),
            );
            probeClock.stop();
            expect(
              (result['payload'] as Map)['title'],
              'Silent old daemon history',
            );
            expect(probeClock.elapsedMilliseconds, lessThan(1400));
          } finally {
            await client.dispose();
          }
        },
      );

      test(
        'queries status with zero history on a responsive current daemon after slow startup',
        () async {
          final client = createClient(
            connectTimeout: const Duration(milliseconds: 400),
            requestTimeout: const Duration(milliseconds: 1000),
          );
          await client.connect();
          // Simulate pre-query process startup consuming the detection
          // allowance before the client clock starts.
          SessionProbeClock.debugSetElapsedForTesting(
            const Duration(milliseconds: 800),
          );

          final future = client.getSessionStatus(
            sessionId: 'sess-slow-current',
          );
          unawaited(future.then((_) {}, onError: (_) {}));
          try {
            final statusRequest = await waitForCommand(
              'get_session_status',
              timeout: const Duration(milliseconds: 200),
            );
            expect(
              statusRequest,
              isNotNull,
              reason:
                  'slow startup must still let a responsive current daemon answer status',
            );
            if (statusRequest == null) return;
            mockSocket.emitFromServer(
              jsonEncode({
                'type': 'device_event',
                'request_id': statusRequest['request_id'],
                'payload': {
                  'session_id': 'sess-slow-current',
                  'title': 'Slow current daemon status',
                  'created_at': '2026-09-22T00:00:00.000Z',
                  'message_count': 0,
                },
              }),
            );
            final result = await future.timeout(
              const Duration(milliseconds: 500),
            );
            expect(
              (result['payload'] as Map)['title'],
              'Slow current daemon status',
            );
            expect(sentCommands().map((c) => c['command']).toList(), [
              'get_session_status',
            ]);
          } finally {
            await client.dispose();
          }
        },
      );

      test(
        'returns a timeout instead of forcing history when the probe budget is spent',
        () async {
          final client = createClient(
            connectTimeout: const Duration(milliseconds: 400),
            requestTimeout: const Duration(milliseconds: 1000),
          );
          await client.connect();
          SessionProbeClock.debugSetElapsedForTesting(
            const Duration(milliseconds: 1500),
          );

          await expectLater(
            client.getSessionStatus(sessionId: 'sess-budget-spent'),
            throwsA(
              isA<CliClientException>().having(
                (e) => e.code,
                'code',
                'query_timeout',
              ),
            ),
          );
          await settle();
          expect(sentCommands(), isEmpty);
          await client.dispose();
        },
      );

      test(
        'falls back to history once per process on an unsupported response',
        () async {
          final client = createClient();
          await client.connect();

          final first = client.getSessionStatus(sessionId: 'sess-status');
          await settle();
          expect(sentCommands().map((c) => c['command']).toList(), [
            'get_session_status',
          ]);
          final statusRequest = sentCommands().single;
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'error',
              'request_id': statusRequest['request_id'],
              'payload': {
                'code': 'unsupported_command',
                'message': 'Unknown command: get_session_status',
              },
            }),
          );
          await settle();
          expect(sentCommands().map((c) => c['command']).toList(), [
            'get_session_status',
            'get_session_history',
          ]);
          final historyRequest = sentCommands().last;
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': historyRequest['request_id'],
              'payload': {
                'session_id': 'sess-status',
                'title': 'Status fallback',
                'created_at': '2026-09-22T00:00:00.000Z',
                'messages': [],
              },
            }),
          );
          final result = await first;
          expect((result['payload'] as Map)['title'], 'Status fallback');

          final second = client.getSessionStatus(sessionId: 'sess-status');
          await settle();
          expect(
            sentCommands().map((c) => c['command']).toList(),
            ['get_session_status', 'get_session_history', 'get_session_history'],
            reason:
                'the unsupported status result is remembered for the process',
          );
          final secondHistory = sentCommands().last;
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': secondHistory['request_id'],
              'payload': {
                'session_id': 'sess-status',
                'title': 'Status fallback 2',
                'created_at': '2026-09-22T00:00:00.000Z',
                'messages': [],
              },
            }),
          );
          final secondResult = await second;
          expect(
            (secondResult['payload'] as Map)['title'],
            'Status fallback 2',
          );
          await client.dispose();
        },
      );

      test(
        'falls back on no-response timeout and leaves transport failures visible',
        () async {
          final client = createClient(
            requestTimeout: const Duration(milliseconds: 300),
          );
          await client.connect();

          final answered = <String>{};
          final answerTimer = Timer.periodic(
            const Duration(milliseconds: 1),
            (_) {
              for (final command in sentCommands()) {
                if (command['command'] != 'get_session_history') continue;
                final requestId = command['request_id']?.toString();
                if (requestId == null || !answered.add(requestId)) continue;
                mockSocket.emitFromServer(
                  jsonEncode({
                    'type': 'device_event',
                    'request_id': requestId,
                    'payload': {
                      'session_id': (command['payload'] as Map)['session_id'],
                      'title': 'Timeout fallback',
                      'created_at': '2026-09-22T00:00:00.000Z',
                      'messages': [],
                    },
                  }),
                );
              }
            },
          );
          addTearDown(answerTimer.cancel);

          final result = await client.getSessionStatus(
            sessionId: 'sess-timeout',
            timeout: const Duration(milliseconds: 20),
          );
          answerTimer.cancel();
          expect((result['payload'] as Map)['title'], 'Timeout fallback');
          expect(sentCommands().map((c) => c['command']).toList(), [
            'get_session_status',
            'get_session_history',
          ]);
          await client.dispose();
        },
      );

      test(
        'forwards explicit enrichment flags on status and history requests',
        () async {
          final client = createClient();
          await client.connect();

          final statusFuture = client.getSessionStatus(
            sessionId: 'sess-enriched',
            includeUsage: true,
            includePersistedContext: true,
          );
          await settle();
          final statusRequest = sentCommands().single;
          expect(statusRequest['command'], 'get_session_status');
          final statusPayload = statusRequest['payload'] as Map<String, dynamic>;
          expect(statusPayload['session_id'], 'sess-enriched');
          expect(statusPayload['include_usage'], isTrue);
          expect(statusPayload['include_persisted_context'], isTrue);
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': statusRequest['request_id'],
              'payload': {
                'session_id': 'sess-enriched',
                'title': 'Enriched',
                'created_at': '2026-09-22T00:00:00.000Z',
              },
            }),
          );
          await statusFuture;

          final historyFuture = client.getSessionHistory(
            sessionId: 'sess-enriched',
            includeUsage: true,
            includePersistedContext: true,
          );
          await settle();
          final historyRequest = sentCommands().last;
          expect(historyRequest['command'], 'get_session_history');
          final historyPayload =
              historyRequest['payload'] as Map<String, dynamic>;
          expect(historyPayload['session_id'], 'sess-enriched');
          expect(historyPayload['include_usage'], isTrue);
          expect(historyPayload['include_persisted_context'], isTrue);
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': historyRequest['request_id'],
              'payload': {
                'session_id': 'sess-enriched',
                'title': 'Enriched',
                'created_at': '2026-09-22T00:00:00.000Z',
                'messages': [],
              },
            }),
          );
          await historyFuture;
          await client.dispose();
        },
      );

      test(
        'plain status and history requests keep their original payloads',
        () async {
          final client = createClient();
          await client.connect();
          final statusFuture = client.getSessionStatus(sessionId: 'sess-plain');
          await settle();
          expect(
            (sentCommands().single['payload'] as Map)['session_id'],
            'sess-plain',
          );
          expect(
            (sentCommands().single['payload'] as Map).containsKey(
              'include_usage',
            ),
            isFalse,
          );
          expect(
            (sentCommands().single['payload'] as Map).containsKey(
              'include_persisted_context',
            ),
            isFalse,
          );
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': sentCommands().single['request_id'],
              'payload': {
                'session_id': 'sess-plain',
                'title': 'Plain',
                'created_at': '2026-09-22T00:00:00.000Z',
              },
            }),
          );
          await statusFuture;

          final historyFuture = client.getSessionHistory(
            sessionId: 'sess-plain',
          );
          await settle();
          expect(
            (sentCommands().last['payload'] as Map)['session_id'],
            'sess-plain',
          );
          expect(
            (sentCommands().last['payload'] as Map).containsKey('include_usage'),
            isFalse,
          );
          expect(
            (sentCommands().last['payload'] as Map).containsKey(
              'include_persisted_context',
            ),
            isFalse,
          );
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': sentCommands().last['request_id'],
              'payload': {
                'session_id': 'sess-plain',
                'title': 'Plain',
                'created_at': '2026-09-22T00:00:00.000Z',
                'messages': [],
              },
            }),
          );
          await historyFuture;
          await client.dispose();
        },
      );

      test(
        'readProviderUsage sends provider.usage.read and returns the projection without transport identity',
        () async {
          final client = createClient();
          await client.connect();

          final future = client.readProviderUsage(instanceId: 'prov-1');
          await settle();
          final request = sentCommands().single;
          expect(request['command'], 'provider.usage.read');
          final payload = request['payload'] as Map<String, dynamic>;
          expect(payload['provider_instance_id'], 'prov-1');

          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'event',
              'event': 'provider.usage.read_result',
              'request_id': request['request_id'],
              'payload': {
                'request_id': request['request_id'],
                'status': 'available',
                'cached': false,
                'stale': false,
                'age_seconds': 0,
                'provider_instance_id': 'prov-1',
                'provider_template_id': 'opencode-go',
                'fetched_at': '2026-12-19T02:10:00.000Z',
                'windows': <Map<String, dynamic>>[],
                'available_resets': 1,
              },
            }),
          );
          final projection = await future;
          expect(projection.containsKey('request_id'), isFalse);
          expect(projection['status'], equals('available'));
          expect(projection['provider_instance_id'], equals('prov-1'));
          expect(projection['available_resets'], equals(1));
          await client.dispose();
        },
      );

      test('readProviderUsage surfaces a typed gateway error', () async {
        final client = createClient();
        await client.connect();

        final future = client.readProviderUsage(instanceId: 'prov-old');
        await settle();
        final request = sentCommands().single;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'error',
            'request_id': request['request_id'],
            'payload': {
              'code': 'unsupported_command',
              'message': 'Unknown command: provider.usage.read',
            },
          }),
        );
        await expectLater(
          future,
          throwsA(
            isA<CliClientException>().having(
              (e) => e.code,
              'code',
              'unsupported_command',
            ),
          ),
        );
        await client.dispose();
      });

      test(
        'getSessionsPage forwards limit and cursor and reads the page fields',
        () async {
          final client = createClient();
          await client.connect();

          final future = client.getSessionsPage(limit: 2, cursor: 'cursor-1');
          await settle();
          final request = sentCommands().single;
          expect(request['command'], 'get_sessions');
          final payload = request['payload'] as Map<String, dynamic>;
          expect(payload['limit'], equals(2));
          expect(payload['cursor'], equals('cursor-1'));

          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'request_id': request['request_id'],
              'payload': {
                'sessions': [
                  {'session_id': 'sess-1'},
                ],
                'next_cursor': 'cursor-2',
                'has_more': true,
              },
            }),
          );
          final page = await future;
          expect(page.sessions.single['session_id'], equals('sess-1'));
          expect(page.nextCursor, equals('cursor-2'));
          expect(page.hasMore, isTrue);
          await client.dispose();
        },
      );

      test(
        'getSessionsPage surfaces a gateway error for an explicit cursor only',
        () async {
          final client = createClient();
          await client.connect();

          Map<String, dynamic> errorEnvelope(Object? requestId) => {
            'type': 'event',
            'event': 'error',
            'request_id': requestId,
            'payload': {
              'request_id': requestId,
              'message': 'Failed to query sessions: Invalid pagination cursor',
              'code': 'INVALID_QUERY_PARAMETERS',
            },
          };

          // An explicit cursor is user input: a rejected cursor must throw
          // instead of masquerading as the terminal page.
          final cursorFuture = client.getSessionsPage(cursor: 'expired');
          await settle();
          final cursorRequest = sentCommands().single;
          expect(
            (cursorRequest['payload'] as Map<String, dynamic>)['cursor'],
            equals('expired'),
          );
          mockSocket.emitFromServer(
            jsonEncode(errorEnvelope(cursorRequest['request_id'])),
          );
          await expectLater(
            cursorFuture,
            throwsA(
              isA<CliClientException>()
                  .having((e) => e.code, 'code', 'INVALID_QUERY_PARAMETERS')
                  .having(
                    (e) => e.message,
                    'message',
                    contains('Invalid pagination cursor'),
                  ),
            ),
          );

          // The default unpaged listing keeps its historical empty page.
          final defaultFuture = client.getSessionsPage();
          await settle();
          final defaultRequest = sentCommands().last;
          expect(
            (defaultRequest['payload'] as Map<String, dynamic>).containsKey(
              'cursor',
            ),
            isFalse,
          );
          mockSocket.emitFromServer(
            jsonEncode(errorEnvelope(defaultRequest['request_id'])),
          );
          final page = await defaultFuture;
          expect(page.sessions, isEmpty);
          expect(page.nextCursor, isNull);
          expect(page.hasMore, isFalse);
          await client.dispose();
        },
      );

      test(
        'usage-enriched status waits above the daemon usage deadline with headroom',
        () async {
          final client = createClient(
            connectTimeout: const Duration(milliseconds: 100),
            requestTimeout: const Duration(milliseconds: 100),
          );
          await client.connect();
          final future = client.getSessionStatus(
            sessionId: 'sess-enriched-slow',
            includeUsage: true,
            includePersistedContext: true,
          );
          unawaited(future.then((_) {}, onError: (_) {}));
          try {
            final request = await waitForCommand(
              'get_session_status',
              timeout: const Duration(milliseconds: 500),
            );
            expect(request, isNotNull);
            if (request == null) return;
            // Answer after the daemon's own usage deadline has elapsed on top
            // of the client's short requestTimeout: only an enriched budget
            // above deadline + headroom can still accept this response.
            final delay =
                providerUsageCliDeadline + const Duration(milliseconds: 400);
            final reply = Timer(delay, () {
              mockSocket.emitFromServer(
                jsonEncode({
                  'type': 'device_event',
                  'request_id': request['request_id'],
                  'payload': {
                    'session_id': 'sess-enriched-slow',
                    'title': 'Delayed enriched status',
                    'created_at': '2026-12-19T02:00:00.000Z',
                    'provider_usage': {
                      'status': 'available',
                      'cached': false,
                      'provider_instance_id': 'prov-1',
                    },
                  },
                }),
              );
            });
            addTearDown(reply.cancel);
            final result = await future.timeout(
              providerUsageGatewayMinimumWait + const Duration(seconds: 1),
            );
            expect(
              (result['payload'] as Map)['title'],
              'Delayed enriched status',
            );
            expect(sentCommands().map((c) => c['command']).toList(), [
              'get_session_status',
            ]);
          } finally {
            await client.dispose();
          }
        },
      );

      test(
        'enriched status timeout falls back to an enriched history request',
        () async {
          final client = createClient();
          await client.connect();
          final future = client.getSessionStatus(
            sessionId: 'sess-enriched-timeout',
            timeout: const Duration(milliseconds: 100),
            includeUsage: true,
            includePersistedContext: true,
          );
          unawaited(future.then((_) {}, onError: (_) {}));
          try {
            final historyRequest = await waitForCommand(
              'get_session_history',
              timeout: const Duration(milliseconds: 600),
            );
            expect(historyRequest, isNotNull);
            if (historyRequest == null) return;
            final payload = historyRequest['payload'] as Map<String, dynamic>;
            expect(payload['include_usage'], isTrue);
            expect(payload['include_persisted_context'], isTrue);
            mockSocket.emitFromServer(
              jsonEncode({
                'type': 'device_event',
                'request_id': historyRequest['request_id'],
                'payload': {
                  'session_id': 'sess-enriched-timeout',
                  'title': 'Enriched timeout fallback',
                  'created_at': '2026-12-19T02:00:00.000Z',
                  'messages': [],
                },
              }),
            );
            final result = await future.timeout(
              const Duration(milliseconds: 500),
            );
            expect(
              (result['payload'] as Map)['title'],
              'Enriched timeout fallback',
            );
          } finally {
            await client.dispose();
          }
        },
      );

      test(
        'enriched status transport failure is never masked by history fallback',
        () async {
          final client = createClient();
          await client.connect();

          final future = client.getSessionStatus(
            sessionId: 'sess-enriched-down',
            includeUsage: true,
          );
          await settle();
          final statusRequest = sentCommands().single;
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'error',
              'request_id': statusRequest['request_id'],
              'payload': {
                'code': 'connection_failed',
                'message': 'transport unavailable',
              },
            }),
          );
          await expectLater(
            future,
            throwsA(
              isA<CliClientException>().having(
                (e) => e.code,
                'code',
                'connection_failed',
              ),
            ),
          );
          expect(sentCommands().map((c) => c['command']).toList(), [
            'get_session_status',
          ]);
          await client.dispose();
        },
      );

      test('does not mask a real transport failure with history fallback', () async {
        final client = createClient();
        await client.connect();

        final future = client.getSessionStatus(sessionId: 'sess-down');
        await settle();
        final statusRequest = sentCommands().single;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'error',
            'request_id': statusRequest['request_id'],
            'payload': {
              'code': 'connection_failed',
              'message': 'transport unavailable',
            },
          }),
        );

        await expectLater(
          future,
          throwsA(
            isA<CliClientException>()
                .having((e) => e.code, 'code', 'connection_failed')
                .having((e) => e.message, 'message', contains('transport')),
          ),
        );
        expect(sentCommands().map((c) => c['command']).toList(), [
          'get_session_status',
        ]);
        await client.dispose();
      });
    });
  });

  group('LocalGatewayDiscovery', () {
    late Directory tempHome;

    setUp(() {
      tempHome = Directory.systemTemp.createTempSync(
        'sanad_cli_discovery_test_',
      );
    });

    tearDown(() {
      try {
        tempHome.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('reads token from .local_token', () async {
      final tokenFile = File(
        '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
      );
      tokenFile.writeAsStringSync('my-super-secret-token\n');

      final discovery = LocalGatewayDiscovery(sanadHomeOverride: tempHome.path);
      final token = await discovery.readToken();

      expect(token, 'my-super-secret-token');
    });

    test(
      'throws GatewayDiscoveryException when token file is missing',
      () async {
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
        );
        expect(
          () => discovery.readToken(),
          throwsA(isA<GatewayDiscoveryException>()),
        );
      },
    );

    test(
      'discover honors urlOverride and detects non-running daemon without throwing',
      () async {
        final tokenFile = File(
          '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
        );
        tokenFile.writeAsStringSync('test-token');

        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
        );
        final result = await discovery.discover(
          urlOverride: 'ws://127.0.0.1:59999/gateway',
          probeTimeout: const Duration(milliseconds: 50),
        );

        expect(result.port, 59999);
        expect(result.isDaemonRunning, isFalse);
        expect(result.token, 'test-token');
        expect(result.gatewayWsUri.toString(), 'ws://127.0.0.1:59999/gateway');
      },
    );

    test(
      'targeted probe attaches when a healthy endpoint answers slower than the speculative deadline',
      () async {
        final tokenFile = File(
          '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
        );
        tokenFile.writeAsStringSync('test-token');

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = server.listen((request) async {
          // Healthy and authenticated, but deliberately slower than the
          // speculative discovery deadline.
          await Future<void>.delayed(const Duration(milliseconds: 450));
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              '{"status":"ok","home_id":"${sanadHomeIdentity(tempHome.path)}"}',
            );
          await request.response.close();
        });

        try {
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
          );
          final result = await discovery.discover(portOverride: server.port);

          expect(result.isDaemonRunning, isTrue);
          expect(result.port, server.port);
          expect(result.healthData?['status'], 'ok');
        } finally {
          await server.close(force: true);
          await requests.cancel();
        }
      },
    );

    test(
      'targeted probe stays bounded and fails closed when the endpoint never answers',
      () async {
        final tokenFile = File(
          '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
        );
        tokenFile.writeAsStringSync('test-token');

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        // Accepts the connection but never completes the health request.
        final requests = server.listen((request) {});

        try {
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
          );
          final stopwatch = Stopwatch()..start();
          final result = await discovery.discover(portOverride: server.port);
          stopwatch.stop();

          expect(result.isDaemonRunning, isFalse);
          expect(result.healthData, isNull);
          // The applied targeted deadline is bounded: it must be honored
          // (not the legacy 300 ms speculative bound) and must not overrun it
          // beyond a scheduling margin.
          expect(
            stopwatch.elapsed,
            greaterThanOrEqualTo(const Duration(milliseconds: 1500)),
          );
          expect(stopwatch.elapsed, lessThan(const Duration(seconds: 4)));
        } finally {
          await server.close(force: true);
          await requests.cancel();
        }
      },
    );

    test(
      'startup attach retries a timed-out targeted probe within its budget',
      () async {
        var elapsed = Duration.zero;
        var attempts = 0;
        final tokens = <String>[];
        final timeouts = <Duration>[];
        final diagnostics = StringBuffer();
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
          diagnostics: diagnostics,
          startupAttachBudget: const StartupAttachProbeBudget(
            attemptTimeout: Duration(milliseconds: 80),
            totalBudget: Duration(seconds: 1),
            retryDelay: Duration(milliseconds: 20),
          ),
          probeElapsedClock: () => elapsed,
          probeDelay: (delay) async {
            elapsed += delay;
          },
          probeSender:
              ({
                required String host,
                required int port,
                required String token,
                required Duration timeout,
              }) async {
                attempts++;
                tokens.add(token);
                timeouts.add(timeout);
                elapsed += timeout;
                if (attempts == 1) return HealthProbe.timeout;
                return HealthProbe(
                  statusCode: 200,
                  body: {
                    'status': 'ok',
                    'home_id': sanadHomeIdentity(tempHome.path),
                  },
                );
              },
        );

        final result = await discovery.discover(
          portOverride: 58111,
          tokenOverride: 'home-token',
          intent: GatewayDiscoveryIntent.startupAttach,
        );

        expect(result.isDaemonRunning, isTrue);
        expect(result.port, 58111);
        expect(attempts, 2);
        expect(tokens, ['home-token', 'home-token']);
        expect(timeouts, [
          const Duration(milliseconds: 80),
          const Duration(milliseconds: 80),
        ]);
        expect(elapsed, const Duration(milliseconds: 180));
        expect(diagnostics.toString(), contains('retrying health probe'));
      },
    );

    test(
      'startup attach clamps the final attempt to the remaining budget',
      () async {
        var elapsed = Duration.zero;
        final timeouts = <Duration>[];
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
          startupAttachBudget: const StartupAttachProbeBudget(
            attemptTimeout: Duration(milliseconds: 100),
            totalBudget: Duration(milliseconds: 220),
            retryDelay: Duration(milliseconds: 50),
          ),
          probeElapsedClock: () => elapsed,
          probeDelay: (delay) async {
            elapsed += delay;
          },
          probeSender:
              ({
                required String host,
                required int port,
                required String token,
                required Duration timeout,
              }) async {
                timeouts.add(timeout);
                elapsed += timeout;
                return HealthProbe.timeout;
              },
        );

        final result = await discovery.discover(
          portOverride: 58111,
          tokenOverride: 'home-token',
          intent: GatewayDiscoveryIntent.startupAttach,
        );

        expect(result.isDaemonRunning, isFalse);
        expect(timeouts, [
          const Duration(milliseconds: 100),
          const Duration(milliseconds: 70),
        ]);
        expect(elapsed, const Duration(milliseconds: 220));
      },
    );

    test(
      'startup attach skips an inter-attempt gap that cannot fit the budget',
      () async {
        var elapsed = Duration.zero;
        var attempts = 0;
        var delays = 0;
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
          startupAttachBudget: const StartupAttachProbeBudget(
            attemptTimeout: Duration(milliseconds: 100),
            totalBudget: Duration(milliseconds: 130),
            retryDelay: Duration(milliseconds: 50),
          ),
          probeElapsedClock: () => elapsed,
          probeDelay: (delay) async {
            delays++;
            elapsed += delay;
          },
          probeSender:
              ({
                required String host,
                required int port,
                required String token,
                required Duration timeout,
              }) async {
                attempts++;
                elapsed += timeout;
                return HealthProbe.timeout;
              },
        );

        final result = await discovery.discover(
          portOverride: 58111,
          tokenOverride: 'home-token',
          intent: GatewayDiscoveryIntent.startupAttach,
        );

        expect(result.isDaemonRunning, isFalse);
        expect(attempts, 1);
        expect(delays, 0);
        expect(elapsed, const Duration(milliseconds: 100));
      },
    );

    test(
      'startup attach never retries a definitive no-answer failure',
      () async {
        var attempts = 0;
        final diagnostics = StringBuffer();
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
          diagnostics: diagnostics,
          startupAttachBudget: const StartupAttachProbeBudget(
            attemptTimeout: Duration(milliseconds: 100),
            totalBudget: Duration(seconds: 2),
            retryDelay: Duration(milliseconds: 50),
          ),
          probeSender:
              ({
                required String host,
                required int port,
                required String token,
                required Duration timeout,
              }) async {
                attempts++;
                return HealthProbe.noAnswer;
              },
        );

        final result = await discovery.discover(
          portOverride: 58111,
          tokenOverride: 'home-token',
          intent: GatewayDiscoveryIntent.startupAttach,
        );

        expect(result.isDaemonRunning, isFalse);
        expect(attempts, 1);
        expect(diagnostics.toString(), isEmpty);
      },
    );

    test('explicit probeTimeout disables automatic startup retry', () async {
      var attempts = 0;
      final discovery = LocalGatewayDiscovery(
        sanadHomeOverride: tempHome.path,
        startupAttachBudget: const StartupAttachProbeBudget(
          attemptTimeout: Duration(milliseconds: 100),
          totalBudget: Duration(seconds: 2),
          retryDelay: Duration(milliseconds: 50),
        ),
        probeSender:
            ({
              required String host,
              required int port,
              required String token,
              required Duration timeout,
            }) async {
              attempts++;
              return HealthProbe.timeout;
            },
      );

      final result = await discovery.discover(
        portOverride: 58111,
        tokenOverride: 'home-token',
        probeTimeout: const Duration(milliseconds: 50),
        intent: GatewayDiscoveryIntent.startupAttach,
      );

      expect(result.isDaemonRunning, isFalse);
      expect(attempts, 1);
    });

    test(
      'startup attach never retries answered authentication or server failures',
      () async {
        for (final status in [HttpStatus.unauthorized, HttpStatus.forbidden]) {
          var attempts = 0;
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
            startupAttachBudget: const StartupAttachProbeBudget(
              attemptTimeout: Duration(milliseconds: 100),
              totalBudget: Duration(seconds: 2),
              retryDelay: Duration(milliseconds: 50),
            ),
            probeSender:
                ({
                  required String host,
                  required int port,
                  required String token,
                  required Duration timeout,
                }) async {
                  attempts++;
                  return HealthProbe(statusCode: status);
                },
          );

          await expectLater(
            discovery.discover(
              portOverride: 58111,
              tokenOverride: 'home-token',
              intent: GatewayDiscoveryIntent.startupAttach,
            ),
            throwsA(
              isA<GatewayDiscoveryException>().having(
                (error) => error.code,
                'code',
                'home_identity_mismatch',
              ),
            ),
          );
          expect(attempts, 1, reason: 'HTTP $status is a definitive answer');
        }

        var attempts = 0;
        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
          startupAttachBudget: const StartupAttachProbeBudget(
            attemptTimeout: Duration(milliseconds: 100),
            totalBudget: Duration(seconds: 2),
            retryDelay: Duration(milliseconds: 50),
          ),
          probeSender:
              ({
                required String host,
                required int port,
                required String token,
                required Duration timeout,
              }) async {
                attempts++;
                return const HealthProbe(statusCode: 503);
              },
        );

        await expectLater(
          discovery.discover(
            portOverride: 58111,
            tokenOverride: 'home-token',
            intent: GatewayDiscoveryIntent.startupAttach,
          ),
          throwsA(isA<GatewayDiscoveryException>()),
        );
        expect(attempts, 1);
      },
    );

    test(
      'startup attach treats malformed and non-health HTTP answers as definitive',
      () async {
        final malformed = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        var malformedRequests = 0;
        final malformedListener = malformed.listen((request) async {
          malformedRequests++;
          request.response
            ..statusCode = HttpStatus.ok
            ..write('not-json');
          await request.response.close();
        });
        final unhealthy = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        var unhealthyRequests = 0;
        final unhealthyListener = unhealthy.listen((request) async {
          unhealthyRequests++;
          request.response
            ..statusCode = HttpStatus.serviceUnavailable
            ..write('unavailable');
          await request.response.close();
        });

        try {
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
            startupAttachBudget: const StartupAttachProbeBudget(
              attemptTimeout: Duration(milliseconds: 100),
              totalBudget: Duration(seconds: 1),
              retryDelay: Duration(milliseconds: 20),
            ),
          );

          final malformedResult = await discovery.discover(
            portOverride: malformed.port,
            tokenOverride: 'home-token',
            intent: GatewayDiscoveryIntent.startupAttach,
          );
          expect(malformedResult.isDaemonRunning, isFalse);
          expect(malformedRequests, 1);

          await expectLater(
            discovery.discover(
              portOverride: unhealthy.port,
              tokenOverride: 'home-token',
              intent: GatewayDiscoveryIntent.startupAttach,
            ),
            throwsA(isA<GatewayDiscoveryException>()),
          );
          expect(unhealthyRequests, 1);
        } finally {
          await malformed.close(force: true);
          await malformedListener.cancel();
          await unhealthy.close(force: true);
          await unhealthyListener.cancel();
        }
      },
    );

    test(
      'startup attach retries a selected Home runtime record timed out once',
      () async {
        final liveOwner = await LiveAgentCommandProcess.start();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var requestsSeen = 0;
        final requests = server.listen((request) async {
          requestsSeen++;
          if (requestsSeen == 1) return;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              '{"status":"ok","home_id":"${sanadHomeIdentity(tempHome.path)}"}',
            );
          await request.response.close();
        });
        final tokenFile = File(
          '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
        );
        tokenFile.writeAsStringSync('home-token');
        _writeOwnerOnly(
          '${tempHome.path}/${LocalGatewayEndpointRecord.relativePath}',
          jsonEncode({
            'schema': LocalGatewayEndpointRecord.schemaVersion,
            'home_id': sanadHomeIdentity(tempHome.path),
            'host': '127.0.0.1',
            'port': server.port,
            'pid': liveOwner.pid,
          }),
        );

        try {
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
            environment: const {},
            homeSelected: true,
            startupAttachBudget: const StartupAttachProbeBudget(
              attemptTimeout: Duration(milliseconds: 80),
              totalBudget: Duration(seconds: 1),
              retryDelay: Duration(milliseconds: 20),
            ),
          );

          final result = await discovery.discover(
            intent: GatewayDiscoveryIntent.startupAttach,
          );

          expect(result.isDaemonRunning, isTrue);
          expect(result.port, server.port);
          expect(requestsSeen, 2);
        } finally {
          await server.close(force: true);
          await requests.cancel();
          await liveOwner.stop();
        }
      },
    );

    test(
      'probeHealth marks only a timed-out health request as timedOut',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var timedOutRequests = 0;
        final requests = server.listen((request) {
          timedOutRequests++;
        });
        final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final closedPort = closed.port;
        await closed.close(force: true);

        try {
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
          );
          final timedOut = await discovery.probeHealth(
            host: '127.0.0.1',
            port: server.port,
            token: 'home-token',
            timeout: const Duration(milliseconds: 60),
          );
          final refused = await discovery.probeHealth(
            host: '127.0.0.1',
            port: closedPort,
            token: 'home-token',
            timeout: const Duration(milliseconds: 300),
          );

          expect(timedOut.timedOut, isTrue);
          expect(timedOut.isHealthy, isFalse);
          expect(timedOutRequests, 1);
          expect(refused.timedOut, isFalse);
          expect(refused.isHealthy, isFalse);
        } finally {
          await server.close(force: true);
          await requests.cancel();
        }
      },
    );
  });

  group('StandaloneFallbackStrategy', () {
    test('resolves standalone mode when forceStandalone is true', () async {
      final strategy = StandaloneFallbackStrategy();
      final mode = await strategy.resolveMode(forceStandalone: true);
      expect(mode, CliRuntimeMode.standalone);
    });

    test('resolves standalone mode when daemon is not reachable', () async {
      final tempHome = Directory.systemTemp.createTempSync(
        'sanad_standalone_test_',
      );
      try {
        final tokenFile = File(
          '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
        );
        tokenFile.writeAsStringSync('test-token');

        final discovery = LocalGatewayDiscovery(
          sanadHomeOverride: tempHome.path,
        );
        final strategy = StandaloneFallbackStrategy(discovery: discovery);

        final mode = await strategy.resolveMode(
          portOverride: 59998,
          probeTimeout: const Duration(milliseconds: 50),
        );
        expect(mode, CliRuntimeMode.standalone);
      } finally {
        tempHome.deleteSync(recursive: true);
      }
    });

    test(
      'resolves gateway mode for a healthy daemon that answers slower than the speculative deadline',
      () async {
        final tempHome = Directory.systemTemp.createTempSync(
          'sanad_standalone_slow_test_',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = server.listen((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 450));
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              '{"status":"ok","home_id":"${sanadHomeIdentity(tempHome.path)}"}',
            );
          await request.response.close();
        });
        try {
          final tokenFile = File(
            '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
          );
          tokenFile.writeAsStringSync('test-token');

          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
          );
          final strategy = StandaloneFallbackStrategy(discovery: discovery);

          // No probe override: production defaults must resolve the mode.
          final mode = await strategy.resolveMode(portOverride: server.port);

          expect(mode, CliRuntimeMode.gateway);
        } finally {
          await server.close(force: true);
          await requests.cancel();
          tempHome.deleteSync(recursive: true);
        }
      },
    );

    test(
      'resolveDiscovery returns the verified result after a timeout retry',
      () async {
        var elapsed = Duration.zero;
        var attempts = 0;
        final tempHome = Directory.systemTemp.createTempSync(
          'sanad_standalone_busy_test_',
        );
        try {
          File(
            '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
          ).writeAsStringSync('test-token');
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
            startupAttachBudget: const StartupAttachProbeBudget(
              attemptTimeout: Duration(milliseconds: 80),
              totalBudget: Duration(seconds: 1),
              retryDelay: Duration(milliseconds: 20),
            ),
            probeElapsedClock: () => elapsed,
            probeDelay: (delay) async {
              elapsed += delay;
            },
            probeSender:
                ({
                  required String host,
                  required int port,
                  required String token,
                  required Duration timeout,
                }) async {
                  attempts++;
                  elapsed += timeout;
                  if (attempts == 1) return HealthProbe.timeout;
                  return HealthProbe(
                    statusCode: 200,
                    body: {
                      'status': 'ok',
                      'home_id': sanadHomeIdentity(tempHome.path),
                    },
                  );
                },
          );
          final strategy = StandaloneFallbackStrategy(discovery: discovery);

          final result = await strategy.resolveDiscovery(
            portOverride: 58111,
            intent: GatewayDiscoveryIntent.startupAttach,
          );

          expect(result, isNotNull);
          expect(result!.port, 58111);
          expect(
            result.gatewayWsUri.toString(),
            'ws://127.0.0.1:58111/gateway',
          );
          expect(attempts, 2);
        } finally {
          tempHome.deleteSync(recursive: true);
        }
      },
    );

    test(
      'resolveDiscovery keeps single-probe semantics for forced ownership checks',
      () async {
        var attempts = 0;
        final tempHome = Directory.systemTemp.createTempSync(
          'sanad_standalone_single_test_',
        );
        try {
          File(
            '${tempHome.path}/${LocalGatewayCredentials.relativePath}',
          ).writeAsStringSync('test-token');
          final discovery = LocalGatewayDiscovery(
            sanadHomeOverride: tempHome.path,
            startupAttachBudget: const StartupAttachProbeBudget(
              attemptTimeout: Duration(milliseconds: 80),
              totalBudget: Duration(seconds: 1),
              retryDelay: Duration(milliseconds: 20),
            ),
            probeSender:
                ({
                  required String host,
                  required int port,
                  required String token,
                  required Duration timeout,
                }) async {
                  attempts++;
                  return HealthProbe.timeout;
                },
          );
          final strategy = StandaloneFallbackStrategy(discovery: discovery);

          final result = await strategy.resolveDiscovery(portOverride: 58111);

          expect(result, isNull);
          expect(attempts, 1);
        } finally {
          tempHome.deleteSync(recursive: true);
        }
      },
    );
  });
}

void _writeOwnerOnly(String path, String contents) {
  File(path).writeAsStringSync(contents);
  if (!Platform.isWindows) Process.runSync('chmod', ['600', path]);
}
