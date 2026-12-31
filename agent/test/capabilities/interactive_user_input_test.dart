/// Plan 252e: a waiting card has no built-in limit. It is resolved as
/// cancelled only when the call's scope is cancelled (the model's
/// `timeout_ms` deadline or Stop), and it never holds the session queue.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

class _CardBridge extends PlatformRuntimeBridge {
  final Completer<Map<String, dynamic>> decision = Completer();
  final List<String> cancelledRequestIds = [];

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) => decision.future;

  @override
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    cancelledRequestIds.add(requestId);
    if (!decision.isCompleted) {
      decision.complete({
        'cancelled': true,
        'allowed': false,
        'outcome': outcome,
      });
    }
    return true;
  }
}

class _MemoryCheckpointStore extends SuspendedCheckpointStore {
  final Map<String, SuspendedCheckpoint> byRequestId = {};

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    byRequestId[checkpoint.requestId] = checkpoint;
  }

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async =>
      byRequestId[requestId];

  @override
  Future<void> deleteByRequestId(String requestId) async {
    byRequestId.remove(requestId);
  }

  @override
  Future<bool> claimDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) async {
    final checkpoint = byRequestId[requestId];
    if (checkpoint == null ||
        checkpoint.status != 'awaiting_permission' ||
        checkpoint.resolvedDecision != null) {
      return false;
    }
    byRequestId[requestId] = checkpoint.copyWith(
      status: status,
      resolvedDecision: resolvedDecision,
    );
    return true;
  }
}

void main() {
  useIsolatedSanadTestHome();

  late _CardBridge bridge;
  late _MemoryCheckpointStore checkpoints;
  late InteractiveUserInput input;

  setUp(() {
    bridge = _CardBridge();
    checkpoints = _MemoryCheckpointStore();
    input = InteractiveUserInput(
      bridge: bridge,
      checkpointStore: () => checkpoints,
    );
  });

  ToolContext contextFor(RunCancellationScope scope) => ToolContext(
    sessionId: 'card-session',
    toolCallId: 'call-card',
    cancellationScope: scope,
  );

  Future<Map<String, dynamic>> ask(ToolContext context) => input.request(
    toolName: 'system_ask_user',
    checkpointPrefix: 'ask',
    context: context,
    args: const {'questions': []},
    fields: const {'questions': []},
  );

  test('a timed-out scope settles the card as a stored timeout', () async {
    final scope = RunCancellationScope(
      sessionId: 'card-session',
      runId: 'run-card',
      workItemId: null,
      generation: 1,
    );
    final asking = ask(contextFor(scope));

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await scope.cancel(reason: RunCancellationReason.timeout);

    await expectLater(asking, throwsA(isA<InteractiveInputCancelled>()));
    expect(bridge.cancelledRequestIds, hasLength(1));
    final settled = checkpoints.byRequestId.values.single;
    expect(settled.status, 'decision_ready');
    expect(settled.resolvedDecision?['outcome'], 'timed_out');
  });

  for (final toolName in ['system_ask_user', 'system_request_secret']) {
    test('model stop of a live $toolName names the assistant', () async {
      final scope = RunCancellationScope(
        sessionId: 'card-session',
        runId: 'run-card',
        workItemId: null,
        generation: 1,
      );
      final asking = input.request(
        toolName: toolName,
        checkpointPrefix: 'card',
        context: contextFor(scope),
        args: const {},
        fields: const {},
      );
      final checked = expectLater(
        asking,
        throwsA(isA<InteractiveInputCancelled>().having(
          (error) => error.message,
          'message',
          'The task was cancelled by the assistant; the request was not answered.',
        )),
      );
      await scope.cancel(reason: RunCancellationReason.assistantStop);
      await checked;
      expect(checkpoints.byRequestId, isEmpty);
    });
  }

  test('without a timeout the card stays open', () async {
    final scope = RunCancellationScope(
      sessionId: 'card-session',
      runId: 'run-card',
      workItemId: null,
      generation: 1,
    );
    var done = false;
    final asking = ask(contextFor(scope)).whenComplete(() => done = true);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(done, isFalse, reason: 'nothing ends an unanswered card');
    expect(bridge.cancelledRequestIds, isEmpty);

    await scope.cancel();
    await expectLater(asking, throwsA(isA<InteractiveInputCancelled>()));
  });

  test(
    'a moved card with timeout_ms is cancelled by the task deadline',
    () async {
      final state = AgentStateDatabase();
      addTearDown(state.dispose);
      final records = PersistedRuntimeStateRepository.fromState(
        state,
      ).backgroundTasks;
      final sessionId = SessionManager().createSession('model-252e').sessionId;
      final registry = ToolBackgroundRegistry(
        repository: records,
        moveAfter: const Duration(milliseconds: 30),
      );
      final cardInput = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
        backgroundTasks: registry,
      );

      final outcome = await registry.runOrMove(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-card-moved',
          name: 'system_ask_user',
          arguments: const {},
        ),
        runScope: RunCancellationScope(
          sessionId: sessionId,
          runId: 'run-card',
          workItemId: null,
          generation: 1,
        ),
        options: const BackgroundCallArguments(
          timeout: Duration(milliseconds: 80),
        ),
        run: (scope, _) async {
          try {
            await cardInput.request(
              toolName: 'system_ask_user',
              checkpointPrefix: 'ask',
              context: ToolContext(
                sessionId: sessionId,
                toolCallId: 'call-card-moved',
                cancellationScope: scope,
              ),
              args: const {},
              fields: const {},
            );
            return ToolExecutionResult.text('answered');
          } on InteractiveInputCancelled {
            return ToolExecutionResult.text(
              'cancelled',
              isError: true,
              errorCode: ToolResultErrorCode.timedOut,
            );
          }
        },
        onForegroundProgress: (_) {},
      );

      expect(outcome.moved, isNotNull);
      await outcome.moved!.settled.future.timeout(const Duration(seconds: 5));

      expect(bridge.cancelledRequestIds, hasLength(1));
      expect(
        records.findTask(outcome.moved!.taskId)!.status,
        BackgroundToolTaskStatus.timedOut,
      );
    },
  );
}
