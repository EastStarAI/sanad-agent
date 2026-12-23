import 'dart:async';

import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'session-stop-bg';

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late ToolBackgroundRegistry registry;
  late PlatformRuntimeBridge bridge;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')
    ''');
    registry = ToolBackgroundRegistry(repository: persisted.backgroundTasks);
    bridge = PlatformRuntimeBridge(backgroundTasks: registry);
  });

  tearDown(() {
    state.dispose();
  });

  BackgroundToolTask registerCall(String toolCallId, String toolName) =>
      registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: toolCallId,
          name: toolName,
          arguments: const {'command': 'sleep 60'},
        ),
        runId: 'run-1',
        generation: 1,
      );

  void moveToBackground(BackgroundToolTask task) {
    registry.move(task, future: Completer<ToolExecutionResult>().future);
  }

  Future<Map<String, dynamic>> askPermission(
    String requestId,
    String toolCallId,
  ) => bridge.requestToolPermission(
    sessionId: sessionId,
    payload: {
      'request_id': requestId,
      'tool_name': 'shell_execute',
      'tool_call_id': toolCallId,
    },
  );

  test(
    'Stop cancels the stopped turn card and keeps a moved background call card pending',
    () async {
      final moved = registerCall('call-bg', 'shell_execute');
      moveToBackground(moved);
      registerCall('call-fg', 'shell_execute');
      final responses = <GatewayResponse>[];
      bridge.attachResponseSink(responses.add);

      final backgroundCard = askPermission('perm-bg', 'call-bg');
      final foregroundCard = askPermission('perm-fg', 'call-fg');
      await Future<void>.delayed(Duration.zero);

      await bridge.cancelPendingPermissionRequests(sessionId: sessionId);

      expect(await foregroundCard, {
        'allowed': false,
        'decision': 'deny',
        'scope': 'once',
        'cancelled': true,
      });
      expect(bridge.pendingPermissionRequestIdsForSession(sessionId), [
        'perm-bg',
      ]);
      expect(
        responses
            .map((response) => response.message.metadata?['canonical_payload'])
            .where(
              (payload) =>
                  payload is Map &&
                  payload['event_type'] ==
                      CanonicalEventTypes.toolPermissionResolved &&
                  payload['request_id'] == 'perm-bg',
            ),
        isEmpty,
      );

      final answer = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: const {
            'session_id': sessionId,
            'request_id': 'perm-bg',
            'allowed': true,
            'scope': 'once',
          },
        ),
      );
      expect(answer.isSuccess, isTrue);
      expect((await backgroundCard)['allowed'], isTrue);
    },
  );

  test('Stop keeps a moved background call question card pending', () async {
    final moved = registerCall('call-question', 'system_ask_user');
    moveToBackground(moved);
    bridge.attachResponseSink((_) {});

    final card = bridge.requestToolPermission(
      sessionId: sessionId,
      payload: const {
        'request_id': 'ask-bg',
        'tool_name': 'system_ask_user',
        'tool_call_id': 'call-question',
        'questions': [
          {'question': 'Which file?'},
        ],
      },
    );
    await Future<void>.delayed(Duration.zero);

    await bridge.cancelPendingPermissionRequests(sessionId: sessionId);

    expect(bridge.pendingPermissionRequestIdsForSession(sessionId), ['ask-bg']);
    final answer = await bridge.handlePermissionResponse(
      CanonicalEvent(
        type: CanonicalEventTypes.toolPermissionResponse,
        sessionId: sessionId,
        payload: const {
          'session_id': sessionId,
          'request_id': 'ask-bg',
          'answer': 'README.md',
        },
      ),
    );
    expect(answer.isSuccess, isTrue);
    final decision = await card;
    expect(decision['answer'], 'README.md');
    expect(decision['cancelled'], isNot(isTrue));
  });
}
