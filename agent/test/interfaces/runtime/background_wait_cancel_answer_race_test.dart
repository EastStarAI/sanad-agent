import 'dart:async';

import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/system/background_task_tool.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/runtime/background_entry_handoff.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_agent_secret_store.dart';

/// Task 777 round 4: cancelling a waiting call uses the same checkpoint
/// admission as answering it, live and after a restart, while stopping a
/// started command stays an ordinary running-task cancellation.
void main() {
  useIsolatedSanadTestHome();

  const sessionId = 'session-wait-race';
  const secretValue = 'dummy-wait-race-secret';
  const secretFields = [
    {
      'name': 'DEMO_TOKEN',
      'label': 'Token',
      'masked': true,
      'required': true,
    },
  ];

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late SessionManager sessionManager;
  late SuspendedCheckpointStore checkpoints;
  late _RecordingDelivery delivery;
  late ToolBackgroundRegistry registry;
  late PlatformRuntimeBridge bridge;
  late List<GatewayResponse> responses;
  late MemoryAgentSecretStore secretStore;
  late SecretVaults vaults;
  var sequence = 0;

  setUp(() async {
    await SanadHomeBootstrap.identity().prepare();
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'model-a', '2026-12-24', '2026-12-24')
    ''');
    sessionManager = SessionManager();
    getIt.registerSingleton<SessionManager>(sessionManager);
    checkpoints = SuspendedCheckpointStore(sessionManager: sessionManager);
    getIt.registerSingleton<SuspendedCheckpointStore>(checkpoints);
    delivery = _RecordingDelivery();
    registry = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      delivery: delivery,
    );
    getIt.registerSingleton<ToolBackgroundRegistry>(registry);
    secretStore = MemoryAgentSecretStore();
    vaults = await SecretVaults.open(store: secretStore);
    bridge = PlatformRuntimeBridge(
      secretAcquisition: SecretAcquisition(
        vault: UserSecretVault(vaults: () => vaults),
      ),
      backgroundTasks: registry,
    );
    responses = [];
    bridge.attachResponseSink(responses.add);
  });

  tearDown(() async {
    await SecretVaults.closeAll();
  });

  final cases = <_WaitCase>[
    const _WaitCase(
      name: 'allow',
      toolName: 'shell_execute',
      payload: {'tool_input': {'command': 'echo hi'}},
      answer: {'allowed': true, 'decision': 'allow', 'scope': 'once'},
    ),
    const _WaitCase(
      name: 'deny',
      toolName: 'shell_execute',
      payload: {'tool_input': {'command': 'echo hi'}},
      answer: {'allowed': false, 'decision': 'deny', 'scope': 'once'},
    ),
    const _WaitCase(
      name: 'question',
      toolName: 'system_ask_user',
      payload: {
        'questions': [
          {'question': 'Which file?'},
        ],
      },
      answer: {'answer': 'README.md'},
    ),
    const _WaitCase(
      name: 'secret-skip',
      toolName: SecretToolNames.request,
      payload: {'reason': 'connect', 'fields': secretFields},
      answer: {'allowed': false},
    ),
    const _WaitCase(
      name: 'secret-submit',
      toolName: SecretToolNames.request,
      payload: {'reason': 'connect', 'fields': secretFields},
      answer: {
        'allowed': true,
        SecretAcquisition.valuesKey: {'DEMO_TOKEN': secretValue},
      },
    ),
  ];

  CanonicalEvent answerEvent(String requestId, Map<String, dynamic> answer) =>
      CanonicalEvent(
        type: CanonicalEventTypes.toolPermissionResponse,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          ...answer,
          CommandAuthority.payloadKey: CommandAuthority.owner.value,
        },
      );

  Future<void> saveCheckpoint(_WaitCase waitCase) async {
    final now = DateTime.now().toUtc();
    await checkpoints.save(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-${waitCase.requestId}',
        sessionId: sessionId,
        requestId: waitCase.requestId,
        toolCallId: waitCase.toolCallId,
        toolName: waitCase.toolName,
        status: 'awaiting_permission',
        toolArguments: waitCase.payload,
        permissionPayload: {
          'request_id': waitCase.requestId,
          'tool_name': waitCase.toolName,
          'tool_call_id': waitCase.toolCallId,
          ...waitCase.payload,
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<_LiveWait> startLiveWait(_WaitCase waitCase) async {
    await saveCheckpoint(waitCase);
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: waitCase.toolCallId,
        name: waitCase.toolName,
        arguments: waitCase.payload,
      ),
      runId: 'run-${waitCase.name}',
      generation: 1,
    );
    registry.pauseDeadlineForApproval(sessionId, waitCase.toolCallId);
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);
    task.cancellationScope.register('wait:${waitCase.requestId}', () async {
      bridge.cancelPermissionRequest(
        requestId: waitCase.requestId,
        sessionId: sessionId,
      );
    });
    task.cancellationScope.register('process:${waitCase.requestId}', () async {
      if (!result.isCompleted) {
        result.complete(
          ToolExecutionResult.text(
            'cancelled',
            isError: true,
            errorCode: ToolResultErrorCode.executionFailed,
          ),
        );
      }
    });
    final request = bridge.requestToolPermission(
      sessionId: sessionId,
      payload: {
        'request_id': waitCase.requestId,
        'tool_name': waitCase.toolName,
        'tool_call_id': waitCase.toolCallId,
        ...waitCase.payload,
      },
    );
    await _pumpUntil(
      () => bridge
          .pendingPermissionRequestIdsForSession(sessionId)
          .contains(waitCase.requestId),
    );
    return _LiveWait(
      task: task,
      result: result,
      request: request,
    );
  }

  _WaitCase nextLiveCase(_WaitCase template) {
    final index = ++sequence;
    return template.copyWith(
      requestId: 'req-live-${template.name}-$index',
      toolCallId: 'call-live-${template.name}-$index',
    );
  }

  Future<_RestoredWait> saveRestoredWait(_WaitCase template) async {
    final index = ++sequence;
    final waitCase = template.copyWith(
      requestId: 'req-restored-${template.name}-$index',
      toolCallId: 'call-restored-${template.name}-$index',
    );
    await saveCheckpoint(waitCase);
    final now = DateTime.now().toUtc();
    final taskId = 'task-restored-${template.name}-$index';
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: waitCase.toolCallId,
        toolName: waitCase.toolName,
        runId: 'run-restored-${template.name}-$index',
        generation: 1,
        status: BackgroundToolTaskStatus.awaitingUser,
        movedAt: now,
        createdAt: now,
        updatedAt: now,
      ),
    );
    return _RestoredWait(waitCase: waitCase, taskId: taskId);
  }

  List<String> resolutionOutcomes() => responses
      .where(
        (response) =>
            response.message.metadata?['canonical_event_type'] ==
            CanonicalEventTypes.toolPermissionResolved,
      )
      .map(
        (response) => (response.message.metadata?['canonical_payload']
            as Map?)?['outcome'] as String?,
      )
      .whereType<String>()
      .toList(growable: false);

  for (final template in cases) {
    test(
      'live list Cancel first then ${template.name} answer: one cancelled '
      'result and the answer is already resolved',
      () async {
        final waitCase = nextLiveCase(template);
        final wait = await startLiveWait(waitCase);

        final cancelFuture = registry.cancelToolCall(
          sessionId,
          waitCase.toolCallId,
        );
        final answered = await bridge.handlePermissionResponse(
          answerEvent(waitCase.requestId, waitCase.answer),
        );

        expect(answered.isSuccess, isFalse);
        expect(answered.outcome, 'already_resolved');
        expect(answered.errorCode, 'ALREADY_RESOLVED');
        expect(await cancelFuture, isTrue);
        await _pumpUntil(() => delivery.settled.isNotEmpty);

        expect(delivery.settled, hasLength(1));
        expect(
          delivery.settled.single.status,
          BackgroundToolTaskStatus.cancelled,
        );
        expect(registry.taskForToolCall(sessionId, waitCase.toolCallId), isNull);
        expect(
          bridge.pendingPermissionRequestIdsForSession(sessionId),
          isNot(contains(waitCase.requestId)),
        );
        expect(await checkpoints.getByRequestId(waitCase.requestId), isNull);
        expect(resolutionOutcomes(), ['cancelled']);
        if (waitCase.toolName == SecretToolNames.request) {
          expect(vaults.custom.ids, isEmpty);
        }
        // A second Cancel is a no-op and delivers nothing more.
        expect(
          await registry.cancelToolCall(sessionId, waitCase.toolCallId),
          isFalse,
        );
        expect(delivery.settled, hasLength(1));
        expect(wait.task.sessionId, sessionId);
      },
    );

    if (template.name != 'allow') {
      test(
        'live ${template.name} answer first then Cancel: Cancel writes '
        'nothing and the answer result stands',
        () async {
          final waitCase = nextLiveCase(template);
          final wait = await startLiveWait(waitCase);

          final answered = await bridge.handlePermissionResponse(
            answerEvent(waitCase.requestId, waitCase.answer),
          );
          expect(answered.isSuccess, isTrue, reason: answered.errorMessage);
          expect(
            registry.taskForToolCall(sessionId, waitCase.toolCallId),
            isNotNull,
            reason: 'the result has not committed yet',
          );

          final cancelled = await registry.cancelToolCall(
            sessionId,
            waitCase.toolCallId,
          );
          expect(
            cancelled,
            isFalse,
            reason: 'the answer already owns the wait',
          );
          expect(delivery.settled, isEmpty);

          wait.result.complete(ToolExecutionResult.text('answer result'));
          await _pumpUntil(() => delivery.settled.isNotEmpty);

          expect(delivery.settled, hasLength(1));
          expect(delivery.settled.single.status, BackgroundToolTaskStatus.done);
          expect(delivery.settled.single.result.isError, isFalse);
          expect(resolutionOutcomes(), ['resolved']);
          if (template.toolName == SecretToolNames.request &&
              template.name == 'secret-submit') {
            expect(vaults.custom.read('DEMO_TOKEN'), secretValue);
          } else if (template.toolName == SecretToolNames.request) {
            expect(vaults.custom.ids, isEmpty);
          }
        },
      );
    } else {
      test(
        'live allow answer first then Cancel stops the started command once',
        () async {
          final waitCase = nextLiveCase(template);
          final wait = await startLiveWait(waitCase);

          final answered = await bridge.handlePermissionResponse(
            answerEvent(waitCase.requestId, waitCase.answer),
          );
          expect(answered.isSuccess, isTrue, reason: answered.errorMessage);
          expect(
            registry.taskForToolCall(sessionId, waitCase.toolCallId),
            isNotNull,
            reason: 'the allowed command is still running',
          );

          expect(
            await registry.cancelToolCall(sessionId, waitCase.toolCallId),
            isTrue,
          );
          await _pumpUntil(() => delivery.settled.isNotEmpty);

          expect(delivery.settled, hasLength(1));
          expect(
            delivery.settled.single.status,
            BackgroundToolTaskStatus.cancelled,
          );
          expect(resolutionOutcomes(), ['resolved']);
          expect(wait.result.isCompleted, isTrue);
        },
      );
    }

    if (template.toolName != 'shell_execute') {
      test('model stop of a restored ${template.toolName} names the assistant', () async {
        final restored = await saveRestoredWait(template);
        final tool = BackgroundTaskTool(
          registry: registry,
          repository: persisted.backgroundTasks,
        );
        await tool.executeResult(
          {'action': 'stop', 'task_id': restored.taskId},
          context: ToolContext(sessionId: sessionId),
        );

        final settled = delivery.settled.single;
        expect(settled.status, BackgroundToolTaskStatus.cancelled);
        expect(settled.result.displayText,
            'The task was cancelled by the assistant; the request was not answered.');
      });
    }

    test(
      'restored list Cancel first then ${template.name} answer: one cancelled '
      'result and the answer is already resolved',
      () async {
        final restored = await saveRestoredWait(template);

        expect(
          await registry.cancelToolCall(sessionId, restored.waitCase.toolCallId),
          isTrue,
        );
        await _pumpUntil(() => delivery.settled.isNotEmpty);
        expect(delivery.settled, hasLength(1));
        expect(
          delivery.settled.single.status,
          BackgroundToolTaskStatus.cancelled,
        );
        expect(
          persisted.backgroundTasks.findTask(restored.taskId)!.status,
          BackgroundToolTaskStatus.cancelled,
        );
        expect(
          await checkpoints.getByRequestId(restored.waitCase.requestId),
          isNull,
        );

        final answered = await bridge.handlePermissionResponse(
          answerEvent(restored.waitCase.requestId, template.answer),
        );
        expect(answered.isSuccess, isFalse);
        expect(answered.outcome, 'already_resolved');
        expect(answered.errorCode, 'ALREADY_RESOLVED');
        await _pumpUntil(() => delivery.settled.isNotEmpty);
        expect(delivery.settled, hasLength(1));
        await _pumpUntil(() => resolutionOutcomes().isNotEmpty);
        expect(resolutionOutcomes(), ['already_resolved']);
        if (template.toolName == SecretToolNames.request) {
          expect(vaults.custom.ids, isEmpty);
        }

        // A second Cancel is a no-op and delivers nothing more.
        expect(
          await registry.cancelToolCall(sessionId, restored.waitCase.toolCallId),
          isFalse,
        );
        expect(delivery.settled, hasLength(1));
      },
    );
  }

  test('stopping a started command stays an ordinary running-task cancel', () async {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-running',
        name: 'shell_execute',
        arguments: const {'command': 'sleep 60'},
      ),
      runId: 'run-running',
      generation: 1,
    );
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);
    var cleanupRan = false;
    task.cancellationScope.register('process', () async {
      cleanupRan = true;
      result.complete(
        ToolExecutionResult.text(
          'stopped',
          isError: true,
          errorCode: ToolResultErrorCode.executionFailed,
        ),
      );
    });

    expect(await registry.cancelToolCall(sessionId, 'call-running'), isTrue);
    await _pumpUntil(() => delivery.settled.isNotEmpty);

    expect(cleanupRan, isTrue);
    expect(delivery.settled, hasLength(1));
    expect(
      delivery.settled.single.status,
      BackgroundToolTaskStatus.cancelled,
    );
    expect(registry.task(task.taskId), isNull);
  });
}

class _LiveWait {
  final BackgroundToolTask task;
  final Completer<ToolExecutionResult> result;
  final Future<Map<String, dynamic>> request;

  const _LiveWait({
    required this.task,
    required this.result,
    required this.request,
  });
}

class _RestoredWait {
  final _WaitCase waitCase;
  final String taskId;

  const _RestoredWait({required this.waitCase, required this.taskId});
}

class _WaitCase {
  final String name;
  final String toolName;
  final Map<String, dynamic> payload;
  final Map<String, dynamic> answer;
  final String requestId;
  final String toolCallId;

  const _WaitCase({
    required this.name,
    required this.toolName,
    required this.payload,
    required this.answer,
    this.requestId = '',
    this.toolCallId = '',
  });

  _WaitCase copyWith({
    String? requestId,
    String? toolCallId,
  }) => _WaitCase(
    name: name,
    toolName: toolName,
    payload: payload,
    answer: answer,
    requestId: requestId ?? this.requestId,
    toolCallId: toolCallId ?? this.toolCallId,
  );
}

class _RecordingDelivery implements BackgroundEntryDelivery {
  final List<
    ({
      String taskId,
      ToolExecutionResult result,
      BackgroundToolTaskStatus status,
    })
  >
  settled = [];

  @override
  void onTaskSettled(
    BackgroundToolTask task,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status, {
    Duration? runtime,
  }) {
    settled.add((taskId: task.taskId, result: result, status: status));
  }
}

Future<void> _pumpUntil(bool Function() condition) async {
  for (var turn = 0; turn < 100 && !condition(); turn++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: 'condition did not become true');
}
