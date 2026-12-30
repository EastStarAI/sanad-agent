import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/canonical_to_agent.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import '../support/memory_workspace_policy_store.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('sanad-agent-bridge-test');
    setSanadHomeOverride(tempDir.path);
    SessionManager.resetForTesting();
    getIt.registerSingleton<AuthManager>(AuthManager());
    getIt.registerSingleton<SessionManager>(SessionManager());
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      LocalWorkspaceRuntimeService(
        sanadHomePath: tempDir.path,
        currentWorkingDirectory: tempDir.path,
      ),
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    await tempDir.delete(recursive: true);
    await getIt.reset();
  });

  group('Sanad Bridge Translators', () {
    test(
      'canonical runtime metadata preserves event identity and delivery',
      () {
        final bridge = SanadProtocolBridge();
        final response = GatewayResponse(
          sessionId: 'session-execution-event',
          eventId: 'execution-event-id',
          delivery: DeliveryPolicy.platformFamily(PlatformFamily.sanadClient),
          message: Message(
            role: MessageRole.assistant,
            metadata: const {
              'canonical_event_type': 'session.execution_state_changed',
              'canonical_payload': {
                'session_id': 'session-execution-event',
                'state': 'running',
                'work_item_id': 'work-1',
                'request_id': 'request-1',
                'revision': 1,
                'updated_at': '2026-07-15T12:00:00.000Z',
              },
            },
          ),
        );

        final event = bridge.translateResponse(response);

        expect(event.type, 'session.execution_state_changed');
        expect(event.eventId, 'execution-event-id');
        expect(event.delivery?.scope, DeliveryScope.platformFamily);
        expect(event.delivery?.platformFamily, PlatformFamily.sanadClient);
        expect(event.payload['revision'], 1);
      },
    );

    test('reasoning deltas use their dedicated canonical stream type', () {
      final event = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-reasoning-stream',
          message: Message(
            role: MessageRole.assistant,
            reasoning: 'Inspecting',
          ),
          isComplete: false,
          runId: 'run-reasoning-stream',
          modelStepId: 'step-reasoning-stream',
        ),
      );

      expect(event.type, CanonicalEventTypes.reasoningStream);
      expect(event.payload['content'], 'Inspecting');

      final thought = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-thought-stream',
          message: Message(
            role: MessageRole.assistant,
            thought: 'I will inspect the implementation',
          ),
          isComplete: false,
        ),
      );
      expect(thought.type, CanonicalEventTypes.thoughtStream);
      expect(thought.payload['content'], 'I will inspect the implementation');

      final ordinary = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-ordinary-stream',
          message: Message(
            role: MessageRole.assistant,
            content: 'Visible answer',
          ),
          isComplete: false,
        ),
      );
      expect(ordinary.type, CanonicalEventTypes.thoughtStream);
      expect(ordinary.payload['content'], 'Visible answer');

      // A reasoning chunk that is only whitespace still belongs to the
      // reasoning stream: the ordinal was already allocated on that key, so
      // reclassifying it here would drop the chunk and desynchronize the event
      // from its own sequence.
      final whitespaceReasoning = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-whitespace-reasoning',
          message: Message(role: MessageRole.assistant, reasoning: '\n'),
          isComplete: false,
          modelStepId: 'step-whitespace-reasoning',
          streamSeq: 3,
        ),
      );
      expect(whitespaceReasoning.type, CanonicalEventTypes.reasoningStream);
      expect(whitespaceReasoning.payload['content'], '\n');
      expect(whitespaceReasoning.payload['stream_seq'], 3);
    });

    test(
      'handleCommand accepts device-command runtime recovery payloads',
      () async {
        final bridge = SanadProtocolBridge();
        final emitted = <Map<String, dynamic>>[];

        final retryHandled = await bridge.handleCommand({
          'command': 'session.runtime_retry',
          'payload': {
            'session_id': 'session-1',
            'request_id': 'request-1',
            'provider_instance_id': 'provider-1',
            'model_id': 'model-1',
          },
        }, (envelope) async => emitted.add(envelope));
        final continueHandled = await bridge.handleCommand({
          'command': 'session.runtime_continue_with_provider',
          'payload': {
            'session_id': 'session-1',
            'request_id': 'request-2',
            'provider_instance_id': 'provider-2',
            'model_id': 'model-2',
          },
        }, (envelope) async => emitted.add(envelope));

        final replayHandled = await bridge.handleCommand({
          'command': 'session.turn_replay',
          'payload': {
            'session_id': 'session-1',
            'request_id': 'request-3',
            'target_request_id': 'request-1',
            'action': 'retry',
          },
        }, (envelope) async => emitted.add(envelope));

        expect(retryHandled, isTrue);
        expect(continueHandled, isTrue);
        expect(replayHandled, isTrue);
        expect(emitted, isEmpty);
      },
    );

    test('CanonicalToAgent translates think command correctly', () {
      final rawData = {
        'command': 'think',
        'payload': {
          'message': 'Hello SanadAgent!',
          'session_id': 'session_123',
          'command_authority': 'owner',
          'workspace_id': '/tmp/workspace',
          'model': 'openai/gpt-5',
          'thinking_mode': 'deep',
          'permission_mode': 'full_access',
        },
        'device_id': 'dev_456',
      };

      final event = CanonicalToAgent.translate(rawData, 'sanad_gateway');

      expect(event, isNotNull);
      expect(event!.sessionId, equals('session_123'));
      expect(event.message.content, equals('Hello SanadAgent!'));
      expect(event.message.role, equals(MessageRole.user));
      expect(event.turnRequest?.workspaceId, equals('/tmp/workspace'));
      expect(event.turnRequest?.model, equals('openai/gpt-5'));
      expect(event.turnRequest?.thinkingMode, equals('deep'));
      expect(
        event.turnRequest?.metadata.containsKey('permission_mode'),
        isFalse,
      );
    });

    test('CanonicalToAgent discards permission_mode from steer', () {
      final event = CanonicalToAgent.translate({
        'command': 'steer',
        'payload': {
          'message': 'Adjust the active turn',
          'session_id': 'session_steer',
          'workspace_id': 'workspace-1',
          'permission_mode': 'full_access',
        },
      }, 'sanad_gateway');

      expect(event, isNotNull);
      expect(event?.type, 'steer');
      expect(
        event?.turnRequest?.metadata.containsKey('permission_mode'),
        isFalse,
      );
    });

    test(
      'CanonicalToAgent translates create_session without session_id to a new UUID sessionId',
      () {
        final rawData = {
          'command': 'create_session',
          'payload': {'title': 'New Session Title', 'request_id': 'req_999'},
          'device_id': 'dev_456',
        };

        final event = CanonicalToAgent.translate(rawData, 'sanad_gateway');

        expect(event, isNotNull);
        expect(event!.sessionId, isNot(equals('default')));
        expect(event.sessionId.length, equals(36)); // standard UUIDv4 length
        expect(event.runId, equals('req_999'));
        expect(event.type, equals('create_session'));
      },
    );

    test(
      'CanonicalToAgent translates create_session with model and preferences correctly',
      () {
        final rawData = {
          'command': 'create_session',
          'payload': {
            'title': 'New Session Title',
            'request_id': 'req_999',
            'command_authority': 'owner',
            'workspace_id': '/tmp/workspace',
            'provider_id': 'ollama',
            'model': 'llama3',
            'thinking_mode': 'normal',
          },
          'device_id': 'dev_456',
        };

        final event = CanonicalToAgent.translate(rawData, 'sanad_gateway');

        expect(event, isNotNull);
        expect(event!.runId, equals('req_999'));
        expect(event.type, equals('create_session'));
        expect(event.turnRequest, isNotNull);
        expect(event.turnRequest?.workspaceId, equals('/tmp/workspace'));
        expect(event.turnRequest?.providerId, equals('ollama'));
        expect(event.turnRequest?.model, equals('llama3'));
        expect(event.turnRequest?.thinkingMode, equals('normal'));
      },
    );

    test('CanonicalToAgent returns null for unknown commands', () {
      final rawData = {
        'command': 'completely_unknown_command',
        'payload': {},
        'device_id': 'dev_456',
      };

      final event = CanonicalToAgent.translate(rawData, 'sanad_gateway');
      expect(event, isNull);
    });

    test(
      'AgentToCanonical translates session_created response and includes request_id in payload',
      () {
        final response = GatewayResponse(
          sessionId: 'session_new_uuid',
          message: Message(role: MessageRole.assistant, content: 'Chat Title'),
          isSessionCreated: true,
          isComplete: true,
          runId: 'req_999',
        );

        final canonical = AgentToCanonical.translate(response);

        expect(canonical.type, equals('session_created'));
        expect(canonical.payload['id'], equals('session_new_uuid'));
        expect(canonical.payload['session_id'], equals('session_new_uuid'));
        expect(canonical.payload['title'], equals('Chat Title'));
        expect(canonical.payload['request_id'], equals('req_999'));
        expect(canonical.payload['run_id'], equals('req_999'));
      },
    );

    test('AgentToCanonical translates streaming response', () {
      final response = GatewayResponse(
        sessionId: 'session_123',
        message: Message(role: MessageRole.assistant, content: 'Thinking...'),
        isComplete: false,
      );

      final canonical = AgentToCanonical.translate(response);

      expect(canonical.type, equals(CanonicalEventTypes.thoughtStream));
      expect(canonical.payload['content'], equals('Thinking...'));
      expect(canonical.payload['status'], equals('running'));
      expect(canonical.sessionId, equals('session_123'));
    });

    test(
      'AgentToCanonical keeps ownership and display identities separate',
      () {
        final thought = AgentToCanonical.translate(
          GatewayResponse(
            sessionId: 'session_123',
            message: Message(role: MessageRole.assistant, content: 'Thinking'),
            isComplete: false,
            runId: 'run-1',
            modelStepId: 'step-1',
          ),
        );
        final tool = AgentToCanonical.translate(
          GatewayResponse(
            sessionId: 'session_123',
            message: Message(role: MessageRole.tool, content: '{}'),
            isComplete: false,
            runId: 'run-1',
            modelStepId: 'step-1',
            toolCallId: 'call-1',
            toolName: 'lookup',
            isToolUse: true,
          ),
        );

        expect(thought.payload['run_id'], 'run-1');
        expect(thought.payload['model_step_id'], 'step-1');
        expect(tool.payload['run_id'], 'run-1');
        expect(tool.payload['model_step_id'], 'step-1');
        expect(tool.payload['tool_call_id'], 'call-1');
      },
    );

    test('AgentToCanonical translates tool use response', () {
      final response = GatewayResponse(
        sessionId: 'session_123',
        message: Message(role: MessageRole.tool, content: '{"arg": 1}'),
        isComplete: false,
        toolName: 'my_tool',
        isToolUse: true,
      );

      final canonical = AgentToCanonical.translate(response);

      expect(canonical.type, equals('tool_use'));
      expect(canonical.payload['tool'], equals('my_tool'));
      expect(canonical.payload['input'], equals('{"arg": 1}'));
      expect(canonical.payload, isNot(contains('content')));
      expect(canonical.payload['status'], equals('running'));
    });

    test('AgentToCanonical translates tool result response', () {
      final response = GatewayResponse(
        sessionId: 'session_123',
        message: Message(role: MessageRole.tool, content: 'success'),
        isComplete: false,
        toolName: 'my_tool',
        isToolResult: true,
        isToolError: false,
      );

      final canonical = AgentToCanonical.translate(response);

      expect(canonical.type, equals('tool_result'));
      expect(canonical.payload['tool'], equals('my_tool'));
      expect(canonical.payload['output'], equals('success'));
      expect(canonical.payload, isNot(contains('content')));
      expect(canonical.payload['isError'], isFalse);
    });

    test(
      'AgentToCanonical translates final answer with usage and model info',
      () {
        final response = GatewayResponse(
          sessionId: 'session_123',
          message: Message(role: MessageRole.assistant, content: 'Done!'),
          isComplete: true,
          model: 'model-a',
          modelDisplay: 'Model A',
          provider: 'ollama',
          usage: {'input': 10, 'output': 5},
          runtimeMs: 500,
        );

        final canonical = AgentToCanonical.translate(response);

        expect(canonical.type, equals(CanonicalEventTypes.finalAnswer));
        expect(canonical.payload['content'], equals('Done!'));
        expect(canonical.payload['status'], equals('done'));
        expect(canonical.payload['model'], equals('model-a'));
        expect(canonical.payload['usage']['input'], equals(10));
        expect(canonical.payload['runtime_ms'], equals(500));
        expect(canonical.payload['timestamp'], isNotNull);
      },
    );

    test(
      'AgentToCanonical translates user message response and preserves metadata & request_id',
      () {
        final response = GatewayResponse(
          sessionId: 'session_123',
          message: Message(
            role: MessageRole.user,
            content: 'Hello World',
            metadata: {'queued': true, 'request_id': 'req_456'},
          ),
          isComplete: true,
        );

        final canonical = AgentToCanonical.translate(response);

        expect(canonical.type, equals('user_message'));
        expect(canonical.payload['content'], equals('Hello World'));
        expect(canonical.payload['status'], equals('done'));
        expect(canonical.payload['metadata']['queued'], isTrue);
        expect(canonical.payload['metadata']['request_id'], equals('req_456'));
        expect(canonical.payload['request_id'], equals('req_456'));
      },
    );
  });

  group('explicit attachment-bearing steer refusal', () {
    Future<List<Map<String, dynamic>>> refusalFor(
      Map<String, dynamic> command,
    ) async {
      final emitted = <Map<String, dynamic>>[];
      final handled = await SanadProtocolBridge().handleCommand(
        command,
        (envelope) async => emitted.add(envelope),
      );
      expect(handled, isTrue);
      return emitted;
    }

    test('steer, session.steer, and think:steer each yield one error', () async {
      for (final command in <Map<String, dynamic>>[
        {
          'command': 'steer',
          'request_id': 'req-steer-attachments',
          'payload': {
            'session_id': 'session-steer',
            'request_id': 'req-steer-attachments',
            'message': 'look at this',
            'attachment_ids': ['att-1'],
          },
        },
        {
          'command': 'session.steer',
          'payload': {
            'session_id': 'session-steer',
            'request_id': 'req-session-steer',
            'message': 'look at this',
            'attachment_ids': ['att-1'],
          },
        },
        {
          'command': 'think',
          'payload': {
            'session_id': 'session-steer',
            'request_id': 'req-think-steer',
            'message': 'look at this',
            'mode': 'steer',
            'attachment_ids': ['att-1'],
          },
        },
      ]) {
        final emitted = await refusalFor(command);
        expect(emitted, hasLength(1));
        final envelope = emitted.single;
        expect(envelope['type'], 'event');
        expect(envelope['event'], 'error');
        expect(envelope['session_id'], 'session-steer');
        final payload = envelope['payload'] as Map<String, dynamic>;
        final requestId = (command['payload'] as Map)['request_id'];
        expect(payload['session_id'], 'session-steer');
        expect(payload['request_id'], requestId);
        expect(payload['code'], 'steer_attachments_unsupported');
        expect(payload['is_fatal'], isFalse);
        expect(
          payload['message'],
          contains('explicit steer cannot carry attachments'),
        );
      }
    });

    test('an invalid attachment list on an explicit steer is refused once', () async {
      final emitted = await refusalFor({
        'command': 'session.steer',
        'payload': {
          'session_id': 'session-steer',
          'request_id': 'req-invalid-attachments',
          'message': 'look at this',
          'attachment_ids': ['../bad-id'],
        },
      });

      expect(emitted, hasLength(1));
      final payload = emitted.single['payload'] as Map<String, dynamic>;
      expect(payload['request_id'], 'req-invalid-attachments');
      expect(payload['code'], 'steer_attachments_unsupported');
    });

    test('a text-only steer is not intercepted and still translates', () async {
      final command = {
        'command': 'steer',
        'payload': {
          'session_id': 'session-steer',
          'request_id': 'req-text-only',
          'message': 'keep going',
        },
      };
      final emitted = <Map<String, dynamic>>[];
      final handled = await SanadProtocolBridge().handleCommand(
        command,
        (envelope) async => emitted.add(envelope),
      );

      expect(handled, isFalse);
      expect(emitted, isEmpty);
      final event = CanonicalToAgent.translate(command, 'sanad_gateway');
      expect(event?.type, 'steer');
      expect(event?.turnRequest?.requestId, 'req-text-only');
    });

    test('translate keeps returning null for attachment-bearing steers', () {
      for (final command in <Map<String, dynamic>>[
        {
          'command': 'steer',
          'payload': {
            'session_id': 'session-steer',
            'message': 'look',
            'attachment_ids': ['att-1'],
          },
        },
        {
          'command': 'session.steer',
          'payload': {
            'session_id': 'session-steer',
            'message': 'look',
            'attachment_ids': ['att-1'],
          },
        },
        {
          'command': 'think',
          'payload': {
            'session_id': 'session-steer',
            'message': 'look',
            'mode': 'steer',
            'attachment_ids': ['att-1'],
          },
        },
        {
          'command': 'think',
          'payload': {
            'session_id': 'session-steer',
            'message': 'look',
            'attachment_ids': ['att-1', 'att-1'],
          },
        },
      ]) {
        expect(CanonicalToAgent.translate(command, 'sanad_gateway'), isNull);
      }
    });
  });

  group('Sanad Protocol Models', () {
    test('AgentCapabilities toJson follows Protocol v1 schema', () {
      final caps = AgentCapabilities(
        displayName: 'Test Agent',
        thinkingModes: ['fast'],
      );

      final json = caps.toJson();

      expect(json['display_name'], equals('Test Agent'));
      expect(json['protocol_version'], equals('v1'));
      expect(json['capabilities'].containsKey('models'), isFalse);
      expect(json['capabilities']['thinking_modes_list'], isEmpty);
      expect(json['capabilities']['thinking_mode_source'], equals('model'));
      expect(json['capabilities']['supports_stop'], isTrue);
      expect(json['capabilities']['supports_workspaces'], isTrue);
      expect(json['capabilities']['supports_local_tool_runtime'], isTrue);
      expect(
        json['capabilities'].containsKey('supports_remote_update'),
        isFalse,
      );
      expect(
        json['capabilities'].containsKey('supports_remote_restart'),
        isFalse,
      );
      expect(
        json['capabilities'].containsKey(
          'supports_remote_workspace_management',
        ),
        isFalse,
      );
      expect(
        json['capabilities'].containsKey('supports_remote_mcp_management'),
        isFalse,
      );
    });
    // ...

    test('CanonicalEvent fromJson/toJson roundtrip', () {
      final original = CanonicalEvent(
        type: 'test_event',
        payload: {'key': 'value'},
        sessionId: 't1',
      );

      final json = original.toJson();
      final fromJson = CanonicalEvent.fromJson(json);

      expect(fromJson.type, equals('test_event'));
      expect(fromJson.payload['key'], equals('value'));
      expect(fromJson.sessionId, equals('t1'));
    });

    test('CanonicalEvent normalizes legacy numeric event ids to strings', () {
      final event = CanonicalEvent.fromJson({
        'type': 'legacy_event',
        'payload': <String, dynamic>{},
        'event_id': 42,
      });

      expect(event.eventId, '42');
    });
  });

  group('Sanad Protocol Bridge Runtime Queries', () {
    test('handleCommand lists workspaces', () async {
      final sessionManager = getIt<SessionManager>();
      final wsPath = '${tempDir.path}/workspace-test';
      await Directory(wsPath).create(recursive: true);
      sessionManager.db.saveWorkspace(
        path: wsPath,
        source: 'created',
        updatedAt: DateTime.now().toIso8601String(),
      );
      final bridge = SanadProtocolBridge();
      Map<String, dynamic>? emitted;

      final handled = await bridge.handleCommand(
        {
          'command': 'list_workspaces',
          'payload': {'request_id': 'req-1'},
        },
        (envelope) async {
          emitted = envelope;
        },
      );

      expect(handled, isTrue);
      expect(emitted?['event'], equals(CanonicalEventTypes.workspacesList));
      expect((emitted?['payload']['workspaces'] as List).isNotEmpty, isTrue);
    });

    test(
      'handleCommand lists sessions with persisted workspace context',
      () async {
        final bridge = SanadProtocolBridge();
        final workspacePath = '${tempDir.path}/workspace-a';
        await Directory(workspacePath).create(recursive: true);
        final sessionManager = getIt<SessionManager>();
        sessionManager.db.saveSession(
          SessionState(
            sessionId: 'session-1',
            model: 'sanad-agent',
            title: 'Workspace Session',
            workspaceId: workspacePath,
            createdAt: DateTime.parse('2026-01-01T00:00:00Z'),
            updatedAt: DateTime.parse('2026-01-01T00:00:00Z'),
          ),
        );
        sessionManager.saveSessionMetadata('session-1', {
          'workspace_id': workspacePath,
          'workspace_name': 'workspace-a',
          'workspace_path': workspacePath,
        });

        Map<String, dynamic>? emitted;
        final handled = await bridge.handleCommand(
          {
            'command': 'get_sessions',
            'payload': {'request_id': 'req-sessions'},
          },
          (envelope) async {
            emitted = envelope;
          },
        );

        expect(handled, isTrue);
        final sessions = emitted?['payload']['sessions'] as List<dynamic>;
        final session = Map<String, dynamic>.from(sessions.single as Map);
        expect(session['workspace_id'], workspacePath);
        expect(session['workspace_name'], 'workspace-a');
        expect(session['workspace_path'], workspacePath);
      },
    );

    test(
      'handleCommand get_sessions marks sessions with visible runtime recovery notices',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        final recovery = RuntimeRecoveryService(
          ProviderInstanceRepository.inMemory(),
          ProviderRateLimiter(),
        );
        getIt.registerSingleton<RuntimeRecoveryService>(recovery);
        sessionManager.db.saveSession(
          SessionState(
            sessionId: 'session-1',
            model: 'sanad-agent',
            title: 'Recovery Session',
            createdAt: DateTime.parse('2026-01-01T00:00:00Z'),
            updatedAt: DateTime.parse('2026-01-01T00:00:00Z'),
          ),
        );
        recovery.reportFailure(
          sessionId: 'session-1',
          reason: RuntimeFailureReason.rateLimit,
          title: 'Waiting for provider',
          message: 'The session is blocked until you retry or stop.',
          forceBlocked: true,
        );

        Map<String, dynamic>? emitted;
        final handled = await bridge.handleCommand(
          {
            'command': 'get_sessions',
            'payload': {'request_id': 'req-recovery-sessions'},
          },
          (envelope) async {
            emitted = envelope;
          },
        );

        expect(handled, isTrue);
        final sessions = emitted?['payload']['sessions'] as List<dynamic>;
        final session = Map<String, dynamic>.from(sessions.single as Map);
        final metadata = Map<String, dynamic>.from(session['metadata'] as Map);
        expect(metadata['has_runtime_recovery_notice'], isTrue);
        expect(
          metadata['runtime_recovery_status'],
          RuntimeNoticeStatus.blocked.name,
        );
      },
    );

    test('handleCommand creates workspace and returns tree queries', () async {
      final bridge = SanadProtocolBridge();
      Map<String, dynamic>? created;

      final createdPath = '${tempDir.path}/demo-workspace';
      await bridge.handleCommand(
        {
          'command': 'create_workspace',
          'payload': {
            'request_id': 'req-2',
            'name': 'demo-workspace',
            'path': createdPath,
          },
        },
        (envelope) async {
          created = envelope;
        },
      );

      expect(created?['event'], equals(CanonicalEventTypes.workspaceCreated));
      final createdWorkspace = Map<String, dynamic>.from(
        created?['payload']['workspace'] as Map,
      );
      final createdWorkspaceId = createdWorkspace['id'] as String;
      final createdWorkspacePath = createdWorkspace['path'] as String;
      expect(createdWorkspaceId, isNot(createdWorkspacePath));
      expect(Directory(createdWorkspacePath).existsSync(), isTrue);

      final workspaceRoot = Directory(createdWorkspacePath);
      await File('${workspaceRoot.path}/README.md').writeAsString('hello');

      Map<String, dynamic>? tree;
      await bridge.handleCommand(
        {
          'command': 'browse_workspace_tree',
          'payload': {
            'request_id': 'req-3',
            'workspace_id': createdWorkspaceId,
          },
        },
        (envelope) async {
          tree = envelope;
        },
      );

      expect(tree?['event'], equals(CanonicalEventTypes.workspaceTree));
      expect(tree?['payload']['workspace_id'], createdWorkspaceId);
      final entries = tree?['payload']['entries'] as List<dynamic>;
      expect(entries.any((entry) => entry['name'] == 'README.md'), isTrue);
      expect(tree?['payload']['parent_path'], isNull);
    });

    test(
      'handleCommand contains duplicate workspace relocation errors',
      () async {
        final service = getIt<LocalWorkspaceRuntimeService>();
        final firstDirectory = Directory('${tempDir.path}/first-workspace')
          ..createSync();
        final secondDirectory = Directory('${tempDir.path}/second-workspace')
          ..createSync();
        final firstWorkspace = await service.createWorkspace(
          path: firstDirectory.path,
        );
        await service.createWorkspace(path: secondDirectory.path);
        final bridge = SanadProtocolBridge();
        Map<String, dynamic>? emitted;

        final handled = await bridge.handleCommand({
          'command': 'workspace.relocate',
          'payload': {
            'request_id': 'workspace-relocate-error-1',
            'workspace_id': firstWorkspace['id'],
            'new_path': secondDirectory.path,
          },
        }, (envelope) async => emitted = envelope);

        expect(handled, isTrue);
        expect(emitted?['event'], 'error');
        expect(emitted?['request_id'], 'workspace-relocate-error-1');
        expect(
          emitted?['payload']['message'],
          'Failed to change workspace path: '
          'That folder is already connected to another workspace.',
        );
      },
    );

    test(
      'handleCommand removes a workspace record without deleting its folder',
      () async {
        final service = getIt<LocalWorkspaceRuntimeService>();
        final directory = Directory('${tempDir.path}/remove-workspace')
          ..createSync();
        final workspace = await service.createWorkspace(path: directory.path);
        Map<String, dynamic>? emitted;

        final handled = await SanadProtocolBridge().handleCommand({
          'command': CanonicalEventTypes.removeWorkspace,
          'payload': {
            'request_id': 'workspace-remove-1',
            'workspace_id': workspace['id'],
          },
        }, (envelope) async => emitted = envelope);

        expect(handled, isTrue);
        expect(emitted?['event'], CanonicalEventTypes.workspaceRemoved);
        expect(emitted?['request_id'], 'workspace-remove-1');
        expect(emitted?['payload']['workspace_id'], workspace['id']);
        expect(directory.existsSync(), isTrue);
        expect(await service.listWorkspaces(), isEmpty);
      },
    );

    test(
      'handleCommand mutates folders with correlated acknowledgments',
      () async {
        final bridge = SanadProtocolBridge();
        final parent = Directory('${tempDir.path}/folder-parent')..createSync();

        Future<Map<String, dynamic>> send(
          String command,
          Map<String, dynamic> payload,
        ) async {
          Map<String, dynamic>? emitted;
          final handled = await bridge.handleCommand({
            'command': command,
            'payload': payload,
          }, (envelope) async => emitted = envelope);
          expect(handled, isTrue);
          return emitted!;
        }

        final created = await send('workspace.create_folder', {
          'request_id': 'folder-create-1',
          'parent_path': parent.path,
          'name': 'created',
        });
        final createdPath = created['payload']['path'] as String;
        expect(created['event'], CanonicalEventTypes.folderCreated);
        expect(created['request_id'], 'folder-create-1');
        expect(Directory(createdPath).existsSync(), isTrue);

        final renamed = await send('workspace.rename_folder', {
          'request_id': 'folder-rename-1',
          'path': createdPath,
          'new_name': 'renamed',
        });
        final renamedPath = renamed['payload']['path'] as String;
        expect(renamed['event'], CanonicalEventTypes.folderRenamed);
        expect(renamed['request_id'], 'folder-rename-1');
        expect(Directory(renamedPath).existsSync(), isTrue);

        final deleted = await send('workspace.delete_folder', {
          'request_id': 'folder-delete-1',
          'path': renamedPath,
        });
        expect(deleted['event'], CanonicalEventTypes.folderDeleted);
        expect(deleted['request_id'], 'folder-delete-1');
        expect(Directory(renamedPath).existsSync(), isFalse);
      },
    );

    test('handleCommand returns correlated folder mutation errors', () async {
      final bridge = SanadProtocolBridge();
      Map<String, dynamic>? emitted;

      await bridge.handleCommand({
        'command': 'workspace.create_folder',
        'payload': {
          'request_id': 'folder-error-1',
          'parent_path': tempDir.path,
          'name': '../outside',
        },
      }, (envelope) async => emitted = envelope);

      expect(emitted?['event'], 'error');
      expect(emitted?['request_id'], 'folder-error-1');
      expect(emitted?['payload']['message'], contains('single path segment'));
    });

    test('handleCommand exposes mcp servers and slash commands', () async {
      final homeMcpConfig = File('${tempDir.path}/mcp_config.json');
      await homeMcpConfig.writeAsString('''
{
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem"]
    }
  }
}
''');

      final bridge = SanadProtocolBridge();
      Map<String, dynamic>? mcpEnvelope;
      await bridge.handleCommand(
        {
          'command': 'list_mcp_servers',
          'payload': {'request_id': 'req-4'},
        },
        (envelope) async {
          mcpEnvelope = envelope;
        },
      );

      expect(mcpEnvelope?['event'], equals(CanonicalEventTypes.mcpServersList));
      expect(mcpEnvelope?['payload']['global']['scope'], equals('global'));
      expect(
        (mcpEnvelope?['payload']['effective']['servers'] as List).first['name'],
        equals('filesystem'),
      );
      expect(
        ((mcpEnvelope?['payload']['global']['document'] as Map)['mcpServers']
            as Map)['filesystem'],
        isNotNull,
      );

      Map<String, dynamic>? slashEnvelope;
      await bridge.handleCommand(
        {
          'command': 'search_slash_commands',
          'payload': {'request_id': 'req-5', 'query': 'compact'},
        },
        (envelope) async {
          slashEnvelope = envelope;
        },
      );

      expect(
        slashEnvelope?['event'],
        equals(CanonicalEventTypes.slashCommandsList),
      );
      final commands = slashEnvelope?['payload']['commands'] as List<dynamic>;
      expect(commands.any((entry) => entry['command'] == 'compact'), isTrue);
    });

    test(
      'handleCommand saves and deletes MCP servers through runtime',
      () async {
        final workspacePath = '${tempDir.path}/workspace-a';
        await Directory(workspacePath).create(recursive: true);
        final workspace = getIt<SessionManager>().db.createOrGetWorkspace(
          path: workspacePath,
          source: 'created',
        );
        final workspaceId = workspace['id'] as String;

        final bridge = SanadProtocolBridge();
        Map<String, dynamic>? savedEnvelope;
        await bridge.handleCommand(
          {
            'command': 'save_mcp_server',
            'payload': {
              'request_id': 'req-6',
              'scope': 'workspace',
              'workspace_id': workspaceId,
              'config': {
                'name': 'github',
                'command': 'npx',
                'args': ['-y', '@modelcontextprotocol/server-github'],
              },
            },
          },
          (envelope) async {
            savedEnvelope = envelope;
          },
        );

        expect(
          savedEnvelope?['event'],
          equals(CanonicalEventTypes.mcpServerSaved),
        );
        final workspaceServers =
            savedEnvelope?['payload']['workspace']['servers'] as List<dynamic>;
        expect(workspaceServers.single['name'], equals('github'));

        final savedFile = File(
          '${tempDir.path}/workspaces/$workspaceId/mcp_config.json',
        );
        expect(savedFile.existsSync(), isTrue);
        expect(
          SanadSettingsStore.mcpConfigFileForWorkspace(
            workspacePath,
          ).existsSync(),
          isFalse,
        );

        Map<String, dynamic>? deletedEnvelope;
        await bridge.handleCommand(
          {
            'command': 'delete_mcp_server',
            'payload': {
              'request_id': 'req-7',
              'scope': 'workspace',
              'workspace_id': workspaceId,
              'server_name': 'github',
            },
          },
          (envelope) async {
            deletedEnvelope = envelope;
          },
        );

        expect(
          deletedEnvelope?['event'],
          equals(CanonicalEventTypes.mcpServerDeleted),
        );
        expect(
          (deletedEnvelope?['payload']['workspace']['servers']
              as List<dynamic>),
          isEmpty,
        );
      },
    );
  });

  group('In-Flight Thought Stream Snapshots', () {
    test('translateResponse is side-effect free across transport copies', () {
      final bridge = SanadProtocolBridge();
      final sessionManager = getIt<SessionManager>();
      const sessionId = 'session-stream-translation';
      sessionManager.saveInFlightSnapshot(sessionId, {
        'type': CanonicalEventTypes.thoughtStream,
        'status': 'running',
        'session_id': sessionId,
        'run_id': 'run-abc',
        'model_step_id': 'step-1',
        'content': 'Already projected',
      });
      final response = GatewayResponse(
        sessionId: sessionId,
        message: Message(role: MessageRole.assistant, content: ' chunk'),
        isComplete: false,
        runId: 'run-abc',
        modelStepId: 'step-1',
      );

      expect(bridge.translateResponse(response).type, 'thought_stream');
      expect(bridge.translateResponse(response).type, 'thought_stream');

      final snapshot = sessionManager.getInFlightSnapshot(sessionId);
      expect(snapshot?['content'], 'Already projected');
    });

    test('get_session_history injects in_flight snapshot if present', () async {
      final bridge = SanadProtocolBridge();
      final sessionManager = getIt<SessionManager>();

      sessionManager.saveInFlightSnapshot('session_history_session', {
        'type': 'thought_stream',
        'status': 'running',
        'session_id': 'session_history_session',
        'run_id': 'run_123',
        'content': 'Currently streaming thought content',
        'timestamp': 1234567,
        'updated_at': 1234567,
      });

      Map<String, dynamic>? emitted;
      await bridge.handleCommand(
        {
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-history',
            'session_id': 'session_history_session',
          },
        },
        (envelope) async {
          emitted = envelope;
        },
      );

      expect(emitted, isNotNull);
      expect(emitted?['event'], equals(CanonicalEventTypes.sessionHistory));
      final payload = emitted?['payload'];
      expect(payload, isNotNull);

      final inFlight = payload['in_flight'];
      expect(inFlight, isNotNull);
      expect(
        inFlight['content'],
        equals('Currently streaming thought content'),
      );
      expect(inFlight['run_id'], equals('run_123'));
      expect(payload['execution_snapshot'], {
        'session_id': 'session_history_session',
        'state': 'idle',
        'work_item_id': null,
        'request_id': null,
        'revision': 0,
        'updated_at': '1970-01-01T00:00:00.000Z',
      });
    });

    test(
      'get_session_history returns the latest persisted provider usage',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-latest-usage';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'model-a',
            createdAt: DateTime.utc(2026, 7, 18),
            updatedAt: DateTime.utc(2026, 7, 18, 1),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'First'),
          Message(
            role: MessageRole.assistant,
            content: 'First answer',
            metadata: const {
              'usage': {'input_tokens': 100, 'cached_tokens': 40},
              'context_tokens': 1000,
            },
          ),
          Message(role: MessageRole.user, content: 'Second'),
          Message(
            role: MessageRole.assistant,
            content: 'Second answer',
            metadata: const {
              'usage': {'input_tokens': 250, 'cached_tokens': 175},
              'context_tokens': 1000,
            },
          ),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-latest-usage',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final usage = Map<String, dynamic>.from(
          emitted?['payload']['context_usage'] as Map,
        );
        expect(usage['input_tokens'], 250);
        expect(usage['cached_tokens'], 175);
        expect(usage['context_window_tokens'], 1000);
        final messages = emitted?['payload']['messages'] as List;
        expect(messages.last['context_usage'], usage);
      },
    );

    test(
      'session history keeps typed thought reasoning and final answer separate',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-typed-thought-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'gpt-5.4',
            createdAt: DateTime.utc(2026, 7, 27),
            updatedAt: DateTime.utc(2026, 7, 27, 1),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Fix it'),
          Message(
            role: MessageRole.assistant,
            thought: 'I will update the implementation.',
            reasoning: '**Planning**\n\n**Refining**',
            content: 'The fix is complete.',
            metadata: const {
              'run_id': 'run-codex',
              'model_step_id': 'step-codex',
            },
          ),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-typed-thought-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = (emitted?['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();
        expect(messages.map((row) => row['type']), [
          'user_message',
          'reasoning',
          'thought',
          'final_answer',
        ]);
        expect(messages[1]['content'], '**Planning**\n\n**Refining**');
        expect(messages[2]['content'], 'I will update the implementation.');
        expect(messages[3]['content'], 'The fix is complete.');
        expect(messages[3]['status'], 'done');
        expect(messages[3]['message_id'], isNotEmpty);
        expect(messages[3]['turn_id'], isNotEmpty);
      },
    );

    test(
      'sessions_list includes a virtual idle execution snapshot per row',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        sessionManager.db.saveSession(
          SessionState(
            sessionId: 'session-list-snapshot',
            model: 'model-a',
            providerId: 'provider-a',
            createdAt: DateTime.utc(2026, 7, 15),
            updatedAt: DateTime.utc(2026, 7, 15),
            routeRevision: 3,
            routeUpdatedAt: DateTime.utc(2026, 7, 15, 1),
          ),
        );

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_sessions',
          'payload': {'request_id': 'req-list'},
        }, (envelope) async => emitted = envelope);

        final sessions = emitted?['payload']['sessions'] as List;
        final row = sessions.cast<Map<String, dynamic>>().singleWhere(
          (candidate) => candidate['session_id'] == 'session-list-snapshot',
        );
        expect(row['execution_snapshot']['state'], 'idle');
        expect(row['execution_snapshot']['revision'], 0);
        expect(
          row['execution_snapshot']['session_id'],
          'session-list-snapshot',
        );
        expect(row['route_revision'], 3);
        expect(row['route_updated_at'], '2026-07-15T01:00:00.000Z');
        // Task 927: no background task, so the row carries no summary field.
        expect(row.containsKey('background_tasks'), isFalse);
      },
    );

    test(
      'sessions_list carries the live background counts of its page only',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        final now = DateTime.utc(2026, 7, 15);
        for (final id in ['session-bg-busy', 'session-bg-quiet']) {
          sessionManager.db.saveSession(
            SessionState(
              sessionId: id,
              model: 'model-a',
              createdAt: now,
              updatedAt: now,
            ),
          );
        }
        final runtime = PersistedRuntimeStateRepository.fromState(
          sessionManager.db.state,
        );
        getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
        BackgroundToolTaskRecord record(
          String taskId,
          BackgroundToolTaskStatus status,
        ) => BackgroundToolTaskRecord(
          taskId: taskId,
          sessionId: 'session-bg-busy',
          toolCallId: 'call-$taskId',
          toolName: 'shell_execute',
          runId: 'run-1',
          generation: 1,
          status: status,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        );
        runtime.backgroundTasks
          ..insertTask(record('task-a', BackgroundToolTaskStatus.running))
          ..insertTask(record('task-b', BackgroundToolTaskStatus.awaitingUser));

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_sessions',
          'payload': {'request_id': 'req-list-bg'},
        }, (envelope) async => emitted = envelope);

        final rows = (emitted?['payload']['sessions'] as List)
            .cast<Map<String, dynamic>>();
        final busy = rows.singleWhere(
          (row) => row['session_id'] == 'session-bg-busy',
        );
        final quiet = rows.singleWhere(
          (row) => row['session_id'] == 'session-bg-quiet',
        );
        expect(busy['background_tasks'], {
          'running': 1,
          'awaiting': 1,
          'awaiting_tool_call_ids': ['call-task-b'],
        });
        expect(quiet.containsKey('background_tasks'), isFalse);
      },
    );

    test(
      'get_session_history tail carries the current background summary including zero',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        final now = DateTime.utc(2026, 7, 15);
        const sessionId = 'session-bg-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'model-a',
            createdAt: now,
            updatedAt: now,
          ),
        );
        final runtime = PersistedRuntimeStateRepository.fromState(
          sessionManager.db.state,
        );
        getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
        BackgroundToolTaskRecord record(
          String taskId,
          BackgroundToolTaskStatus status,
          String toolCallId,
        ) => BackgroundToolTaskRecord(
          taskId: taskId,
          sessionId: sessionId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          runId: 'run-1',
          generation: 1,
          status: status,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        );
        runtime.backgroundTasks
          ..insertTask(
            record(
              'task-run',
              BackgroundToolTaskStatus.running,
              'call-run',
            ),
          )
          ..insertTask(
            record(
              'task-wait',
              BackgroundToolTaskStatus.awaitingUser,
              'call-wait',
            ),
          );

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-history-bg',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);
        expect(emitted?['payload']['background_tasks'], {
          'running': 1,
          'awaiting': 1,
          'awaiting_tool_call_ids': ['call-wait'],
        });

        runtime.backgroundTasks
          ..deleteTask('task-run')
          ..deleteTask('task-wait');
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-history-bg-zero',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);
        expect(emitted?['payload']['background_tasks'], {
          'running': 0,
          'awaiting': 0,
        });
      },
    );

    test(
      'a second client history query receives the durable active snapshot',
      () async {
        const sessionId = 'session-second-client';
        final sessionManager = getIt<SessionManager>();
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'model-a',
            providerId: 'provider-a',
            createdAt: DateTime.utc(2026, 7, 15),
            updatedAt: DateTime.utc(2026, 7, 15),
            routeRevision: 5,
            routeUpdatedAt: DateTime.utc(2026, 7, 15, 2),
          ),
        );
        final state = AgentStateDatabase.inMemory();
        addTearDown(state.dispose);
        state.db.execute(
          '''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES (?, ?, ?, ?)
          ''',
          [sessionId, 'model-a', '2026-07-15', '2026-07-15'],
        );
        final persistedState = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(
          persistedState,
        );
        persistedState.executionState.enqueueWorkItem(
          workItemId: 'work-second-client',
          sessionId: sessionId,
          requestId: 'request-second-client',
          state: SessionWorkState.running,
        );
        final bridge = SanadProtocolBridge();

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'session_id': sessionId,
            'request_id': 'history-client-2',
          },
        }, (envelope) async => emitted = envelope);

        final snapshot = emitted?['payload']['execution_snapshot'];
        expect(snapshot['state'], 'running');
        expect(snapshot['work_item_id'], 'work-second-client');
        expect(snapshot['request_id'], 'request-second-client');
        expect(snapshot['revision'], 1);
        expect(emitted?['payload']['route_revision'], 5);
        expect(
          emitted?['payload']['route_updated_at'],
          '2026-07-15T02:00:00.000Z',
        );
      },
    );

    test(
      'get_session_history restores persisted reasoning around tool turns and final answers',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-reasoning-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'gpt-5.5',
            createdAt: DateTime.parse('2026-07-14T01:00:00Z'),
            updatedAt: DateTime.parse('2026-07-14T01:01:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Inspect the project'),
          Message(
            role: MessageRole.assistant,
            reasoning: 'Planning the inspection',
            content: 'I will inspect the file.',
            toolCalls: [
              ToolCall(
                id: 'tool-reasoning-1',
                name: 'file_read',
                arguments: const {'path': 'lib/main.dart'},
              ),
            ],
            metadata: const {'run_id': 'run-reasoning'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-reasoning-1',
            content: 'file contents',
          ),
          Message(
            role: MessageRole.assistant,
            reasoning: 'Reviewing the result',
            content: 'Inspection complete',
            metadata: const {'run_id': 'run-reasoning'},
          ),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-reasoning-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        expect(messages.map((message) => message['type']), [
          'user_message',
          'reasoning',
          'thought',
          'tool_use',
          'tool_result',
          'reasoning',
          'final_answer',
        ]);
        expect(messages[1]['content'], 'Planning the inspection');
        expect(messages[2]['content'], 'I will inspect the file.');
        expect(messages[3]['input'], '{"path":"lib/main.dart"}');
        expect(messages[3], isNot(contains('content')));
        expect(messages[4]['output'], 'file contents');
        expect(messages[4], isNot(contains('content')));
        expect(messages[5]['content'], 'Reviewing the result');
        expect(messages[6]['content'], 'Inspection complete');

        final persisted = sessionManager.getMessages(sessionId);
        expect(persisted[1].reasoning, 'Planning the inspection');
        expect(persisted[3].reasoning, 'Reviewing the result');
      },
    );

    test(
      'history pages preserve fan-out identity and tail-only runtime state',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-paged-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'gpt-5.5',
            createdAt: DateTime.parse('2026-07-14T01:00:00Z'),
            updatedAt: DateTime.parse('2026-07-14T01:01:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Inspect'),
          Message(
            role: MessageRole.assistant,
            reasoning: 'Planning',
            content: 'Reading',
            toolCalls: [
              ToolCall(
                id: 'tool-page-1',
                name: 'file_read',
                arguments: const {'path': 'lib/main.dart'},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-page-1',
            content: 'contents',
          ),
          Message(role: MessageRole.assistant, content: 'Done'),
        ]);

        Future<Map<String, dynamic>> page({
          String? cursor,
          String? anchor,
        }) async {
          Map<String, dynamic>? emitted;
          await bridge.handleCommand({
            'command': 'get_session_history',
            'payload': {
              'request_id': 'req-${cursor ?? anchor ?? 'tail'}',
              'session_id': sessionId,
              'limit': 1,
              'cursor': ?cursor,
              'anchor_event_id': ?anchor,
            },
          }, (envelope) async => emitted = envelope);
          return Map<String, dynamic>.from(emitted!['payload'] as Map);
        }

        final tail = await page();
        final page3 = await page(cursor: tail['next_cursor'] as String);
        final page2 = await page(cursor: page3['next_cursor'] as String);
        final page1 = await page(cursor: page2['next_cursor'] as String);
        final allRows = [
          page1,
          page2,
          page3,
          tail,
        ].expand((payload) => payload['messages'] as List).cast<Map>().toList();
        final eventIds = allRows.map((row) => row['event_id']).toList();

        expect(eventIds.toSet(), hasLength(eventIds.length));
        expect(page2['messages'].map((row) => row['type']), [
          'reasoning',
          'thought',
          'tool_use',
        ]);
        expect(tail, contains('execution_snapshot'));
        expect(page3, isNot(contains('execution_snapshot')));
        expect(page1['has_more'], isFalse);

        final anchorId = page2['messages'][1]['event_id'] as String;
        final anchored = await page(anchor: anchorId);
        expect(anchored['page_kind'], 'anchor');
        expect(
          (anchored['messages'] as List).any(
            (row) => row['event_id'] == anchorId,
          ),
          isTrue,
        );
        expect(anchored, contains('execution_snapshot'));
      },
    );

    test(
      'get_session_history restores typed tool errors without relying on text prefixes',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-tool-error-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:01:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Run the check'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-error-1',
                name: 'project_check',
                arguments: const {},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-error-1',
            content: 'Validation failed for two files',
            metadata: const {'is_error': true},
          ),
          Message(role: MessageRole.assistant, content: 'The check failed.'),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-tool-error-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        final toolResult = messages.singleWhere(
          (message) => message['type'] == 'tool_result',
        );
        expect(toolResult['output'], 'Validation failed for two files');
        expect(toolResult['isError'], isTrue);
      },
    );

    test(
      'get_session_history carries the typed code of a denied tool call',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-denied-tool-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-10-21T00:00:00Z'),
            updatedAt: DateTime.parse('2026-10-21T00:01:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Delete the build'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-denied-1',
                name: 'shell_execute',
                arguments: const {'command': 'rm -rf build'},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-denied-1',
            toolResult: ToolExecutionResult.text(
              'Error executing tool: Exception: User denied permission for tool shell_execute.',
              isError: true,
              errorCode: ToolResultErrorCode.permissionDenied,
            ),
            metadata: const {'is_error': true},
          ),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {'request_id': 'req-denied-history', 'session_id': sessionId},
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        final toolResult = messages.singleWhere(
          (message) => message['type'] == 'tool_result',
        );
        expect(toolResult['errorCode'], 'permission_denied');
        expect(toolResult['isError'], isTrue);
      },
    );

    test(
      'get_session_history restores the complete cancelled tool terminal',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-cancelled-tool-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-08-29T00:00:00Z'),
            updatedAt: DateTime.parse('2026-08-29T00:01:00Z'),
          ),
        );
        const cancelledEnvelope =
            '{"isError":true,"output":"Command cancelled by user.",'
            '"duration_ms":3400,"terminal_reason":"cancelled_by_user"}';
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Run a command'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-cancelled-1',
                name: 'shell_execute',
                arguments: const {'command': 'sleep 10'},
              ),
            ],
            metadata: const {
              'run_id': 'run-cancelled-1',
              'model_step_id': 'step-cancelled-1',
            },
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-cancelled-1',
            content: cancelledEnvelope,
            metadata: const {
              'run_id': 'run-cancelled-1',
              'model_step_id': 'step-cancelled-1',
              'generation': 5,
              'revision': 23,
              'status': 'cancelled',
              'reason': 'user_stop',
              'is_error': true,
              'started_at': '2026-08-29T00:00:10.000Z',
              'terminal_at': '2026-08-29T00:00:11.000Z',
              'cleanup_outcome': 'cancelled',
            },
          ),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-cancelled-tool-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        final toolResult = messages.singleWhere(
          (message) => message['type'] == 'tool_result',
        );
        expect(toolResult['status'], 'cancelled');
        expect(toolResult['run_id'], 'run-cancelled-1');
        expect(toolResult['model_step_id'], 'step-cancelled-1');
        expect(toolResult['tool_call_id'], 'tool-cancelled-1');
        expect(toolResult['generation'], 5);
        expect(toolResult['revision'], 23);
        expect(toolResult['reason'], 'user_stop');
        expect(toolResult['started_at'], '2026-08-29T00:00:10.000Z');
        expect(toolResult['terminal_at'], '2026-08-29T00:00:11.000Z');
        expect(toolResult['cleanup_outcome'], 'cancelled');
        expect(toolResult['output'], cancelledEnvelope);
      },
    );

    test(
      'get_session_history restores steer after its tool result without exposing markers',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-steer-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:06:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Original request'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-call-1',
                name: 'test_tool',
                arguments: const {},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-call-1',
            content:
                'tool result\n\n$steerMarkerOpen\nChange direction\n$steerMarkerClose',
            metadata: {
              'steer_original_content': 'tool result',
              'steer_messages': [
                {
                  'text': 'Change direction',
                  'request_id': 'steer-history-1',
                  'received_at': '2026-07-02T10:05:00.000Z',
                },
              ],
            },
          ),
          Message(role: MessageRole.assistant, content: 'Adjusted answer'),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-steer-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        expect(messages.map((message) => message['type']), [
          'user_message',
          'tool_use',
          'tool_result',
          'user_message',
          'final_answer',
        ]);
        expect(messages[2]['output'], 'tool result');
        expect(messages[2], isNot(contains('content')));
        expect(messages[3]['content'], 'Change direction');
        expect(messages[3]['request_id'], 'steer-history-1');
        expect(messages[3]['metadata']['steer'], isTrue);
      },
    );

    test(
      'get_session_history preserves assistant output superseded by late steer as a thought',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-late-steer-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:06:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Original request'),
          Message(
            role: MessageRole.assistant,
            content: 'Answer before steer',
            metadata: {'superseded_by_steer': true},
          ),
          Message(
            role: MessageRole.user,
            content: 'Revise the answer',
            metadata: {
              'steer': true,
              'request_id': 'steer-late-history-1',
              'received_at': '2026-07-02T10:05:00.000Z',
            },
          ),
          Message(role: MessageRole.assistant, content: 'Adjusted answer'),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-late-steer-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        final messages = emitted?['payload']['messages'] as List;
        expect(messages.map((message) => message['content']), [
          'Original request',
          'Answer before steer',
          'Revise the answer',
          'Adjusted answer',
        ]);
        expect(messages[1]['type'], 'thought');
        expect(messages[2]['request_id'], 'steer-late-history-1');
      },
    );

    test(
      'get_session_history restores authoritative started_at, terminal_at, and runtime_ms for completed tools and sets tool_use started_at',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-tool-timing-history';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:06:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Run command'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-call-timing-1',
                name: 'run_command',
                arguments: {'command': 'sleep 5'},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'tool-call-timing-1',
            content: 'done',
            metadata: {
              'started_at': '2026-07-02T10:00:05.100Z',
              'terminal_at': '2026-07-02T10:00:10.550Z',
              'runtime_ms': 5450,
            },
          ),
          Message(role: MessageRole.assistant, content: 'Finished command'),
        ]);

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-tool-timing-history',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        expect(emitted, isNotNull);
        final messages = (emitted!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();

        final toolUse = messages.firstWhere((m) => m['type'] == 'tool_use');
        final toolResult = messages.firstWhere(
          (m) => m['type'] == 'tool_result',
        );

        expect(toolUse['status'], 'done');
        expect(toolUse['started_at'], '2026-07-02T10:00:05.100Z');
        expect(toolUse['created_at'], '2026-07-02T10:00:05.100Z');

        expect(toolResult['started_at'], '2026-07-02T10:00:05.100Z');
        expect(toolResult['terminal_at'], '2026-07-02T10:00:10.550Z');
        expect(toolResult['runtime_ms'], 5450);
        expect(toolResult['created_at'], '2026-07-02T10:00:10.550Z');
      },
    );

    test(
      'get_session_history resolves view_image name and preview when oversized >1MiB result is split onto separate page',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-view-image-oversized';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'claude-haiku-4.5',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:05:00Z'),
          ),
        );

        // >1 MiB canonical base64 payload to exceed defaultSessionHistoryPageBytes (1024 * 1024)
        final oversizedBytes = Uint8List(1024 * 1024 + 256);
        final oversizedBase64 = base64.encode(oversizedBytes);

        sessionManager.saveSessionHistory(sessionId, [
          Message(
            role: MessageRole.user,
            content: 'Analyze this photo',
            metadata: {'turn_id': 'turn-lg'},
          ),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'call_view_img_large',
                name: 'view_image',
                arguments: {'path': 'fixtures/photo.png'},
              ),
            ],
            metadata: {'turn_id': 'turn-lg'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'call_view_img_large',
            content: 'Image loaded (1200×800, image/png, 1048832 bytes)',
            toolResult: ToolExecutionResult(
              schemaVersion: 1,
              blocks: [
                ToolImageBlock(
                  dataBase64: oversizedBase64,
                  mimeType: 'image/png',
                  width: 1200,
                  height: 800,
                  detail: ToolImageDetail.high,
                ),
                ToolTextBlock(
                  text: 'Image loaded (1200×800, image/png, 1048832 bytes)',
                ),
              ],
            ),
            metadata: {
              'tool_call_id': 'call_view_img_large',
              'run_id': 'run-lg',
              'model_step_id': 'step-lg',
              'turn_id': 'turn-lg',
              'started_at': '2026-07-02T10:00:01.000Z',
              'terminal_at': '2026-07-02T10:00:02.500Z',
              'runtime_ms': 1500,
              'is_error': false,
            },
          ),
          Message(
            role: MessageRole.assistant,
            content: 'Finished image analysis.',
          ),
        ]);

        // Verify page budget split: defaultSessionHistoryPageBytes (1MB) splits the 4 messages across pages
        final page = sessionManager.getPersistedMessagePage(sessionId);
        expect(page.hasMore, isTrue);
        // Page contains at most the latest messages, excluding the assistant tool call
        expect(
          page.messages.any(
            (pm) =>
                pm.message.role == MessageRole.assistant &&
                pm.message.toolCalls?.any(
                      (c) => c.id == 'call_view_img_large',
                    ) ==
                    true,
          ),
          isFalse,
        );

        // Request tail page (which receives only final assistant due to 1MB page budget)
        Map<String, dynamic>? tailEnvelope;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-view-img-oversized-tail',
            'session_id': sessionId,
          },
        }, (envelope) async => tailEnvelope = envelope);

        final tailCursor = tailEnvelope!['payload']['next_cursor'] as String?;
        expect(tailCursor, isNotNull);

        // Fetch older page containing the oversized tool result on its own page
        Map<String, dynamic>? toolPageEnvelope;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-view-img-oversized-tool',
            'session_id': sessionId,
            'cursor': tailCursor,
          },
        }, (envelope) async => toolPageEnvelope = envelope);

        expect(toolPageEnvelope, isNotNull);
        final messages = (toolPageEnvelope!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();

        final toolResult = messages.firstWhere(
          (m) => m['type'] == 'tool_result',
        );

        // Resolved exact call name from persisted history despite being on separate page
        expect(toolResult['tool'], 'view_image');
        expect(toolResult['tool_call_id'], 'call_view_img_large');
        expect(toolResult['run_id'], 'run-lg');
        expect(toolResult['model_step_id'], 'step-lg');

        // Media preview projection preserved without putting raw image bytes on public wire
        expect(toolResult['media'], isNotNull);
        final media = toolResult['media'] as Map<String, dynamic>;
        expect(media['width'], 1200);
        expect(media['height'], 800);
        expect(media['mime_type'], 'image/png');
        expect(media['name'], 'view-image.png');
        expect(media['availability'], 'available');
        expect(media.containsKey('bytes'), isFalse);
        expect(media.containsKey('data_base64'), isFalse);
      },
    );

    test(
      'get_session_history resolves outside-page tool context with limit: 1 and cursor pagination',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionId = 'session-view-image-limit1';
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'claude-haiku-4.5',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:05:00Z'),
          ),
        );

        final testImageBase64 = base64.encode(Uint8List(512));
        sessionManager.saveSessionHistory(sessionId, [
          Message(
            role: MessageRole.user,
            content: 'Inspect picture',
            metadata: {'turn_id': 'turn-paged'},
          ),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'call_view_img_paged',
                name: 'view_image',
                arguments: {'path': 'photo.jpg'},
              ),
            ],
            metadata: {'turn_id': 'turn-paged'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'call_view_img_paged',
            content: 'Image loaded (640×480, image/jpeg, 512 bytes)',
            toolResult: ToolExecutionResult(
              schemaVersion: 1,
              blocks: [
                ToolImageBlock(
                  dataBase64: testImageBase64,
                  mimeType: 'image/jpeg',
                  width: 640,
                  height: 480,
                  detail: ToolImageDetail.high,
                ),
                ToolTextBlock(
                  text: 'Image loaded (640×480, image/jpeg, 512 bytes)',
                ),
              ],
            ),
            metadata: {
              'tool_call_id': 'call_view_img_paged',
              'run_id': 'run-paged',
              'model_step_id': 'step-paged',
              'turn_id': 'turn-paged',
            },
          ),
          Message(role: MessageRole.assistant, content: 'Done analysis.'),
        ]);

        // Tail page with limit: 1 returns only the final assistant
        Map<String, dynamic>? tailEnvelope;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-paged-tail',
            'session_id': sessionId,
            'limit': 1,
          },
        }, (envelope) async => tailEnvelope = envelope);

        final tailCursor = tailEnvelope!['payload']['next_cursor'] as String?;
        expect(tailCursor, isNotNull);

        // Fetch older page with limit: 1 (returns ONLY the tool result row)
        Map<String, dynamic>? olderEnvelope;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-paged-older',
            'session_id': sessionId,
            'limit': 1,
            'cursor': tailCursor,
          },
        }, (envelope) async => olderEnvelope = envelope);

        final olderMessages = (olderEnvelope!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();
        expect(olderMessages.length, 1);
        final toolResult = olderMessages.single;
        expect(toolResult['type'], 'tool_result');
        expect(toolResult['tool'], 'view_image');
        expect(toolResult['tool_call_id'], 'call_view_img_paged');
        expect(toolResult['media']['mime_type'], 'image/jpeg');
        expect(toolResult['media']['name'], 'view-image.jpg');
        expect(toolResult['media']['width'], 640);
        expect(toolResult['media']['height'], 480);
      },
    );

    test(
      'get_session_history preserves multi-call batching and enforces session isolation',
      () async {
        final bridge = SanadProtocolBridge();
        final sessionManager = getIt<SessionManager>();
        const sessionA = 'session-multi-iso-a';
        const sessionB = 'session-multi-iso-b';

        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionA,
            model: 'm-a',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionB,
            model: 'm-b',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

        final imageBase64 = base64.encode(Uint8List(256));
        // Session A: assistant made TWO tool calls: call-a-img and call-a-cmd
        sessionManager.saveSessionHistory(sessionA, [
          Message(
            role: MessageRole.user,
            content: 'Do both',
            metadata: {'turn_id': 'turn-a'},
          ),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'call-a-img',
                name: 'view_image',
                arguments: {'path': 'a.png'},
              ),
              ToolCall(
                id: 'call-a-cmd',
                name: 'run_command',
                arguments: {'cmd': 'ls'},
              ),
            ],
            metadata: {'turn_id': 'turn-a'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'call-a-img',
            content: 'Image loaded (300×200, image/png, 256 bytes)',
            toolResult: ToolExecutionResult(
              schemaVersion: 1,
              blocks: [
                ToolImageBlock(
                  dataBase64: imageBase64,
                  mimeType: 'image/png',
                  width: 300,
                  height: 200,
                  detail: ToolImageDetail.auto,
                ),
                ToolTextBlock(
                  text: 'Image loaded (300×200, image/png, 256 bytes)',
                ),
              ],
            ),
            metadata: {'tool_call_id': 'call-a-img', 'turn_id': 'turn-a'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'call-a-cmd',
            content: 'file1.txt\nfile2.txt',
            metadata: {'tool_call_id': 'call-a-cmd', 'turn_id': 'turn-a'},
          ),
        ]);

        // Session B: assistant made a tool call with same command name
        sessionManager.saveSessionHistory(sessionB, [
          Message(
            role: MessageRole.user,
            content: 'Run cmd in B',
            metadata: {'turn_id': 'turn-b'},
          ),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'call-b-cmd',
                name: 'run_command',
                arguments: {'cmd': 'pwd'},
              ),
            ],
            metadata: {'turn_id': 'turn-b'},
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'call-b-cmd',
            content: '/tmp',
            metadata: {'tool_call_id': 'call-b-cmd', 'turn_id': 'turn-b'},
          ),
        ]);

        // Query session A with limit 2 (fetching tool results)
        Map<String, dynamic>? envA;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {'session_id': sessionA, 'limit': 2},
        }, (env) async => envA = env);

        final msgsA = (envA!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();
        final imgResult = msgsA.firstWhere(
          (m) => m['tool_call_id'] == 'call-a-img',
        );
        final cmdResult = msgsA.firstWhere(
          (m) => m['tool_call_id'] == 'call-a-cmd',
        );

        // Multi-call pairing: call-a-img matches view_image, call-a-cmd matches run_command
        expect(imgResult['tool'], 'view_image');
        expect(imgResult['media'], isNotNull);
        expect(cmdResult['tool'], 'run_command');
        expect(cmdResult['media'], isNull);

        // Query session B: must resolve run_command and never pair with Session A's view_image
        Map<String, dynamic>? envB;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {'session_id': sessionB, 'limit': 1},
        }, (env) async => envB = env);

        final msgsB = (envB!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();
        final bCmdResult = msgsB.single;
        expect(bCmdResult['tool'], 'run_command');
        expect(bCmdResult['media'], isNull);
      },
    );

    test(
      'get_session_history marks actively executing tool calls as running with their started_at from continuation metadata',
      () async {
        final sessionManager = getIt<SessionManager>();
        final state = AgentStateDatabase.inMemory();
        addTearDown(state.dispose);
        final repo = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(repo);
        final bridge = SanadProtocolBridge();
        const sessionId = 'session-tool-active-running';
        state.db.execute(
          '''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES (?, ?, ?, ?)
          ''',
          [
            sessionId,
            'sanad-agent',
            '2026-07-02T10:00:00Z',
            '2026-07-02T10:00:00Z',
          ],
        );
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:06:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Long running task'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-call-running-1',
                name: 'long_task',
                arguments: {'duration': 120},
              ),
            ],
          ),
        ]);

        repo.workItems.enqueueWorkItem(
          workItemId: 'work-item-running-1',
          sessionId: sessionId,
          requestId: 'req-tool-active-running',
          state: SessionWorkState.running,
          continuationMetadata: {
            'currently_executing_tools': ['tool-call-running-1'],
            'tool_started_at': {
              'tool-call-running-1': '2026-07-02T10:01:02.000Z',
            },
          },
        );

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-tool-active-running',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        expect(emitted, isNotNull);
        final messages = (emitted!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();

        final toolUse = messages.firstWhere((m) => m['type'] == 'tool_use');
        expect(toolUse['status'], 'running');
        expect(toolUse['started_at'], '2026-07-02T10:01:02.000Z');
        expect(toolUse['created_at'], '2026-07-02T10:01:02.000Z');
      },
    );

    test(
      'get_session_history projects a finished sibling as done and an executing sibling as running without tool results',
      () async {
        final sessionManager = getIt<SessionManager>();
        final state = AgentStateDatabase.inMemory();
        addTearDown(state.dispose);
        final repo = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(repo);
        final bridge = SanadProtocolBridge();
        const sessionId = 'session-tool-parallel-siblings';
        state.db.execute(
          '''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES (?, ?, ?, ?)
          ''',
          [
            sessionId,
            'sanad-agent',
            '2026-07-02T10:00:00Z',
            '2026-07-02T10:00:00Z',
          ],
        );
        sessionManager.db.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'sanad-agent',
            createdAt: DateTime.parse('2026-07-02T10:00:00Z'),
            updatedAt: DateTime.parse('2026-07-02T10:06:00Z'),
          ),
        );
        sessionManager.saveSessionHistory(sessionId, [
          Message(role: MessageRole.user, content: 'Run both tools'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'tool-call-fast-1',
                name: 'search_grep',
                arguments: {'pattern': 'needle'},
              ),
              ToolCall(
                id: 'tool-call-slow-1',
                name: 'web_fetch',
                arguments: {'url': 'https://example.test'},
              ),
            ],
          ),
        ]);
        repo.workItems.enqueueWorkItem(
          workItemId: 'work-item-parallel-siblings',
          sessionId: sessionId,
          requestId: 'req-tool-parallel-siblings',
          state: SessionWorkState.running,
          continuationMetadata: {
            'currently_executing_tools': ['tool-call-slow-1'],
            'tool_started_at': {
              'tool-call-fast-1': '2026-07-02T10:01:01.000Z',
              'tool-call-slow-1': '2026-07-02T10:01:02.000Z',
            },
          },
        );

        Map<String, dynamic>? emitted;
        await bridge.handleCommand({
          'command': 'get_session_history',
          'payload': {
            'request_id': 'req-tool-parallel-siblings',
            'session_id': sessionId,
          },
        }, (envelope) async => emitted = envelope);

        expect(emitted, isNotNull);
        final messages = (emitted!['payload']['messages'] as List)
            .cast<Map<String, dynamic>>();
        expect(
          messages.where((m) => m['type'] == 'tool_result'),
          isEmpty,
          reason: 'no sibling has a durable result row yet',
        );
        final toolUses = messages
            .where((m) => m['type'] == 'tool_use')
            .cast<Map<String, dynamic>>()
            .toList();
        final fast = toolUses.firstWhere(
          (m) => m['tool_call_id'] == 'tool-call-fast-1',
        );
        final slow = toolUses.firstWhere(
          (m) => m['tool_call_id'] == 'tool-call-slow-1',
        );
        expect(fast['status'], 'done');
        expect(fast['started_at'], '2026-07-02T10:01:01.000Z');
        expect(slow['status'], 'running');
        expect(slow['started_at'], '2026-07-02T10:01:02.000Z');
      },
    );
  });

  group('Workspace Policy Commands', () {
    test(
      'workspace.get_policy returns policy from WorkspacePolicyStore',
      () async {
        final bridge = SanadProtocolBridge();
        final policyStore = MemoryWorkspacePolicyStore();
        getIt.registerSingleton<WorkspacePolicyStore>(policyStore);

        final workspacePath = '${tempDir.path}/test_workspace';
        Directory(workspacePath).createSync();
        final registered = await getIt<LocalWorkspaceRuntimeService>()
            .createWorkspace(path: workspacePath);
        final workspaceId = registered['id'] as String;
        policyStore.bind(workspaceId, registered['path'] as String);
        await policyStore.seed(
          workspaceId,
          const WorkspacePolicy(
            permissionMode: WorkspacePermissionMode.fullAccess,
          ),
        );

        Map<String, dynamic>? emitted;
        final handled = await bridge.handleCommand(
          {
            'command': 'workspace.get_policy',
            'payload': {'request_id': 'req-1', 'workspace_path': workspacePath},
          },
          (envelope) async {
            emitted = envelope;
          },
        );

        expect(handled, isTrue);
        expect(emitted, isNotNull);
        expect(
          emitted?['event'],
          equals(CanonicalEventTypes.workspaceGetPolicy),
        );
        expect(emitted?['payload']['request_id'], equals('req-1'));
        expect(emitted?['payload']['permissionMode'], equals('full_access'));
      },
    );

    test(
      'workspace.set_permission_mode resolves the registered id and supports both modes',
      () async {
        final bridge = SanadProtocolBridge();
        final announced = <(String, WorkspacePolicy)>[];
        getIt.registerSingleton<WorkspacePolicyAnnouncer>(
          WorkspacePolicyAnnouncer((id, policy) => announced.add((id, policy))),
        );
        final policyStore = MemoryWorkspacePolicyStore();
        getIt.registerSingleton<WorkspacePolicyStore>(policyStore);

        final workspacePath = '${tempDir.path}/test_workspace_2';
        Directory(workspacePath).createSync();
        final workspace = await getIt<LocalWorkspaceRuntimeService>()
            .createWorkspace(path: workspacePath);
        policyStore.bind(
          workspace['id'] as String,
          workspace['path'] as String,
        );
        final forgedPath = '${tempDir.path}/forged_workspace';
        Directory(forgedPath).createSync();

        final List<Map<String, dynamic>> emittedEnvelopes = [];
        final handled = await bridge.handleCommand(
          {
            'command': 'workspace.set_permission_mode',
            'payload': {
              'request_id': 'req-2',
              'workspace_id': workspace['id'],
              'workspace_path': forgedPath,
              'permission_mode': 'full_access',
              // Loopback ingress stamp; widening requires local owner.
              CommandAuthority.payloadKey: CommandAuthority.owner.value,
            },
          },
          (envelope) async {
            emittedEnvelopes.add(envelope);
          },
        );

        expect(handled, isTrue);
        // The reply goes to the requester; the change is announced to every
        // client through WorkspacePolicyAnnouncer.
        expect(emittedEnvelopes, hasLength(1));
        expect(announced.single.$1, equals(workspace['id']));
        expect(
          announced.single.$2.permissionMode,
          equals(WorkspacePermissionMode.fullAccess),
        );

        final response = emittedEnvelopes.single;
        expect(
          response['event'],
          equals(CanonicalEventTypes.workspaceSetPermissionMode),
        );
        expect(response['payload']['request_id'], equals('req-2'));
        expect(response['payload']['permissionMode'], equals('full_access'));

        // Verify stored in the daemon database under the registered id.
        final policy = await policyStore.readPolicy(workspace['id'] as String);
        expect(
          policy.permissionMode,
          equals(WorkspacePermissionMode.fullAccess),
        );
        expect(
          SanadSettingsStore.settingsFileForWorkspace(forgedPath).existsSync(),
          isFalse,
        );

        emittedEnvelopes.clear();
        await bridge.handleCommand({
          'command': 'workspace.set_permission_mode',
          'payload': {
            'request_id': 'req-3',
            'workspace_id': workspace['id'],
            'permission_mode': 'default',
          },
        }, (envelope) async => emittedEnvelopes.add(envelope));

        expect(emittedEnvelopes, hasLength(1));
        expect(announced, hasLength(2));
        expect(
          emittedEnvelopes.last['payload']['permissionMode'],
          equals('default'),
        );
        expect(
          (await policyStore.readPolicy(workspacePath)).permissionMode,
          WorkspacePermissionMode.defaultMode,
        );
      },
    );

    test('search_sessions emits correlated anchored results', () async {
      final manager = getIt<SessionManager>();
      manager.db.saveSession(
        SessionState(
          sessionId: 'search-session',
          model: 'model-1',
          title: 'Searchable conversation',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      );
      manager.db.replaceMessages('search-session', [
        Message(role: MessageRole.user, content: 'protocol needle'),
      ]);
      Map<String, dynamic>? emitted;

      final handled = await SanadProtocolBridge().handleCommand({
        'command': CanonicalEventTypes.searchSessions,
        'payload': {'request_id': 'search-1', 'query': 'needle'},
      }, (envelope) async => emitted = envelope);

      expect(handled, isTrue);
      expect(emitted?['event'], CanonicalEventTypes.sessionSearchResults);
      expect(emitted?['request_id'], 'search-1');
      expect(emitted?['payload']['results'], hasLength(1));
      expect(
        emitted?['payload']['results'][0]['anchor_event_id'],
        matches(r'^history:search-session:\d+:user_message:0$'),
      );
    });

    test(
      'workspace.set_permission_mode rejects an unknown workspace id',
      () async {
        final bridge = SanadProtocolBridge();
        final policyStore = MemoryWorkspacePolicyStore();
        getIt.registerSingleton<WorkspacePolicyStore>(policyStore);
        final forgedPath = '${tempDir.path}/unregistered_workspace';
        Directory(forgedPath).createSync();

        Map<String, dynamic>? emitted;
        final handled = await bridge.handleCommand({
          'command': 'workspace.set_permission_mode',
          'payload': {
            'request_id': 'req-unknown-workspace',
            'workspace_id': 'unknown-workspace-id',
            'workspace_path': forgedPath,
            'permission_mode': 'full_access',
          },
        }, (envelope) async => emitted = envelope);

        expect(handled, isTrue);
        expect(emitted?['event'], 'error');
        expect(
          emitted?['payload']['message'],
          contains('Workspace not found.'),
        );
        expect(
          SanadSettingsStore.settingsFileForWorkspace(forgedPath).existsSync(),
          isFalse,
        );
      },
    );
  });
}
