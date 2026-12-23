/// Plan 252gj G2: the two background requests are dispatched by the gateway
/// behaviour into the runtime bridge, which hands them to the one task
/// registry. An unknown command and an unknown call id change nothing.
library;

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/session_busy_projection.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../../../support/isolated_sanad_test_home.dart';

class _Ingress with SanadGatewayBehavior {
  @override
  final Logger logger = Logger('test-background-ingress');

  @override
  final SanadProtocolBridge protocolBridge = SanadProtocolBridge();

  @override
  String get transportName => 'test';
}

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late ToolBackgroundRegistry registry;
  late PlatformRuntimeBridge bridge;
  late String sessionId;
  late List<Map<String, dynamic>> responses;

  setUp(() {
    state = AgentStateDatabase();
    registry = ToolBackgroundRegistry(
      repository: PersistedRuntimeStateRepository.fromState(state).backgroundTasks,
      busySessions: SessionBusyProjection(),
      moveAfter: const Duration(minutes: 10),
    );
    bridge = PlatformRuntimeBridge(backgroundTasks: registry);
    sessionId = SessionManager().createSession('model-252gj').sessionId;
    responses = [];
  });

  tearDown(() => state.dispose());

  Future<bool> send(String command, Map<String, dynamic> payload) =>
      _Ingress().handleIncomingCommand(
        envelope: {
          'command': command,
          'payload': {
            'request_id': 'req-252gj',
            'session_id': sessionId,
            ...payload,
          },
        },
        runtimeBridge: bridge,
        onResponse: (response) async => responses.add(response),
      );

  test('a background request moves exactly the named running call', () async {
    final result = Completer<ToolExecutionResult>();
    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-1',
        name: 'shell_execute',
        arguments: const {},
      ),
      runScope: RunCancellationScope(
        sessionId: sessionId,
        workItemId: null,
        runId: 'run-1',
        generation: 1,
      ),
      run: (_, _) => result.future,
      onForegroundProgress: (_) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      await send('tool_background_request', {'tool_call_id': 'call-1'}),
      isTrue,
    );
    final outcome = await execution;

    expect(outcome.moved, isNotNull);
    expect(outcome.moved!.toolCallId, 'call-1');
    result.complete(ToolExecutionResult.text('done'));
    await outcome.moved!.settled.future;
  });

  test('a cancel request cancels exactly the named call', () async {
    BackgroundToolTask register(String callId) => registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: callId,
        name: 'shell_execute',
        arguments: const {},
      ),
      runId: 'run-1',
      generation: 1,
    );
    final first = register('call-a');
    final second = register('call-b');

    expect(
      await send('tool_cancel_request', {'tool_call_id': 'call-a'}),
      isTrue,
    );
    // The cancel settles asynchronously in the bridge.
    await Future<void>.delayed(Duration.zero);

    expect(registry.task(first.taskId), isNull);
    expect(registry.task(second.taskId), isNotNull);
    registry.release(second);
  });

  test('an unknown call id changes nothing', () async {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-live',
        name: 'shell_execute',
        arguments: const {},
      ),
      runId: 'run-1',
      generation: 1,
    );

    expect(
      await send('tool_background_request', {'tool_call_id': 'call-missing'}),
      isTrue,
    );
    expect(
      await send('tool_cancel_request', {'tool_call_id': 'call-missing'}),
      isTrue,
    );
    await Future<void>.delayed(Duration.zero);

    expect(registry.task(task.taskId), isNotNull);
    expect(responses, isEmpty, reason: 'no error event for a no-op request');
    registry.release(task);
  });

  test('an unknown command is ignored without an error event', () async {
    final handled = await _Ingress().handleIncomingCommand(
      envelope: {
        'command': 'tool_background_request_v2',
        'payload': {'request_id': 'req-1', 'session_id': sessionId},
      },
      runtimeBridge: PlatformRuntimeBridge(),
      onResponse: (response) async => responses.add(response),
    );

    expect(handled, isFalse);
    expect(responses, isEmpty);
  });

  test('a bridge without a registry answers the request as a no-op', () async {
    final handled = await _Ingress().handleIncomingCommand(
      envelope: {
        'command': 'tool_background_request',
        'payload': {
          'request_id': 'req-1',
          'session_id': sessionId,
          'tool_call_id': 'call-1',
        },
      },
      runtimeBridge: PlatformRuntimeBridge(),
      onResponse: (response) async => responses.add(response),
    );

    expect(handled, isTrue);
    expect(responses, isEmpty);
  });
}
