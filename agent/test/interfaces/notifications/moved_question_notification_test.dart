/// Task 834: a question's notification lives while its request is open.
///
/// Drives the real platform runtime bridge, the real interactive question tool,
/// the real background task registry, and the real gateway execution-state
/// listener: the answer a moved question waits for must keep its notification
/// through the turn end, and withdraw it exactly once at the answer.
library;

import 'dart:async';
import 'dart:convert';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

const _desktopInstance = '11111111-1111-4111-8111-111111111111';
const _phoneInstance = '22222222-2222-4222-8222-222222222222';

final class _RecordingTimer implements NotificationTimer {
  _RecordingTimer(this.delay, this.onFire);

  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;
}

final class _Timers {
  final List<_RecordingTimer> started = [];

  NotificationTimer create(Duration delay, void Function() onFire) {
    final timer = _RecordingTimer(delay, onFire);
    started.add(timer);
    return timer;
  }

  void fire(_RecordingTimer timer) {
    if (timer.cancelled || timer.fired) return;
    timer.fired = true;
    timer.onFire();
  }
}

final class _Presence implements NotificationTargetPresence {
  @override
  bool isInstanceAttached(String clientInstanceId) =>
      clientInstanceId.toLowerCase() == _desktopInstance;
}

void main() {
  const sessionId = 'session-834';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late SessionManager sessions;
  late SuspendedCheckpointStore checkpoints;
  late ToolBackgroundRegistry registry;
  late PlatformRuntimeBridge bridge;
  late NotificationDispatcher dispatcher;
  late GatewayManager gateway;
  late _Timers timers;
  late List<NotificationInstructionMessage> instructions;
  late WorkNotificationProducer producer;
  const origin = OriginContext(
    platformFamily: PlatformFamily.sanadClient,
    transport: PlatformTransport.local,
    platformId: 'local-daemon',
    sessionId: sessionId,
    clientInstanceId: _desktopInstance,
  );

  setUp(() async {
    state = AgentStateDatabase.inMemory();
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')
    ''');
    persisted = PersistedRuntimeStateRepository.fromState(state);
    if (GetIt.instance.isRegistered<SessionManager>()) {
      SessionManager.resetForTesting();
    }
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    GetIt.instance.registerSingleton<SessionManager>(sessions);
    checkpoints = SuspendedCheckpointStore(sessionManager: sessions);
    GetIt.instance.registerSingleton<SuspendedCheckpointStore>(checkpoints);

    timers = _Timers();
    instructions = [];
    final profiles = ClientInstanceProfiles()
      ..register(clientInstanceId: _desktopInstance)
      ..register(clientInstanceId: _phoneInstance);
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: _Presence(),
      profiles: profiles,
      sessionTitle: (_) => 'Fix 834',
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 12, 24, 5, 38),
      isRequestOpen: sessions.isRequestOpen,
    );
    GetIt.instance.registerSingleton<NotificationDispatcher>(dispatcher);
    GetIt.instance.registerSingleton<PersistedRuntimeStateRepository>(
      persisted,
    );

    registry = ToolBackgroundRegistry(repository: persisted.backgroundTasks);
    bridge = PlatformRuntimeBridge(
      notifications: dispatcher,
      backgroundTasks: registry,
    );
    GetIt.instance.registerSingleton<PlatformRuntimeBridge>(bridge);
    gateway = GatewayManager()..attachOrchestrator();
    producer = WorkNotificationProducer(
      dispatcher: dispatcher,
      hasQueuedEvents: (_) => false,
      isSessionBusy: (_) => false,
      hasRunningBackgroundTasks: (_) => false,
      hasPendingBackgroundDelivery: (_) => false,
      hasOpenUserRequest: sessions.hasOpenRequest,
    );
  });

  tearDown(() async {
    await gateway.stop();
    await dispatcher.dispose();
    await GetIt.instance.reset();
    SessionManager.resetForTesting();
    state.dispose();
  });

  List<NotificationInstructionMessage> dispatches() => instructions
      .where((message) => message.eventType == 'notification.dispatch')
      .toList(growable: false);

  List<NotificationInstructionMessage> withdrawals() => instructions
      .where((message) => message.eventType == 'notification.withdraw')
      .toList(growable: false);

  Map<String, dynamic> notificationOf(NotificationInstructionMessage message) =>
      message.payload[NotificationWire.payloadKey] as Map<String, dynamic>;

  Future<void> publishSnapshot(
    SessionExecutionState snapshotState, {
    int revision = 2,
  }) async {
    persisted.executionState.publishCommittedChange(
      SessionExecutionSnapshotChange(
        snapshot: SessionExecutionSnapshot(
          sessionId: sessionId,
          state: snapshotState,
          workItemId: null,
          requestId: null,
          revision: revision,
          updatedAt: DateTime.utc(2026, 12, 24, 5, 38, 17),
        ),
        changed: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);
  }

  test(
    'a moved question keeps its notification through the turn end and withdraws once at the answer',
    (    ) async {
      bridge.registerSessionOrigin(
        sessionId,
        const OriginContext(
          platformFamily: PlatformFamily.sanadClient,
          transport: PlatformTransport.local,
          platformId: 'local-daemon',
          sessionId: sessionId,
          clientInstanceId: _desktopInstance,
        ),
      );
      bridge.registerSessionHandlers(
        sessionId,
        responseEmitter: (_) async {},
      );

      final task = registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-question',
          name: 'system_ask_user',
          arguments: const {
            'questions': [
              {'question': 'Which file should I edit?'},
            ],
          },
        ),
        runId: 'run-1',
        generation: 1,
      );
      final answer = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
        backgroundTasks: registry,
      ).request(
        toolName: 'system_ask_user',
        checkpointPrefix: 'question',
        context: ToolContext(
          sessionId: sessionId,
          toolCallId: 'call-question',
          runId: 'run-1',
          generation: 1,
          cancellationScope: task.cancellationScope,
        ),
        args: const {
          'questions': [
            {'question': 'Which file should I edit?'},
          ],
        },
        fields: const {
          'questions': [
            {'question': 'Which file should I edit?'},
          ],
        },
      );

      // The question waits in the foreground, raises its notification, then
      // moves to the background after the 30s window.
      await Future<void>.delayed(Duration.zero);
      final requestId = bridge.pendingPermissionRequestIdsForSession(
        sessionId,
      ).single;
      expect(dispatches(), hasLength(1));
      expect(timers.started, hasLength(1));
      expect(
        dispatcher.isEscalationArmed(
          sessionId: sessionId,
          requestId: requestId,
        ),
        isTrue,
      );

      registry.move(
        task,
        future: answer.then(
          (decision) => ToolExecutionResult.text(
            jsonEncode(decision['answer'] ?? ''),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Stop and the turn end arrive right after the move while the question
      // still waits; a later turn starts and ends too.
      await publishSnapshot(SessionExecutionState.stopping, revision: 2);
      expect(withdrawals(), isEmpty);
      await publishSnapshot(SessionExecutionState.idle, revision: 3);
      expect(withdrawals(), isEmpty);
      await publishSnapshot(SessionExecutionState.running, revision: 4);
      await publishSnapshot(SessionExecutionState.idle, revision: 5);
      expect(withdrawals(), isEmpty);
      expect(
        dispatcher.isEscalationArmed(
          sessionId: sessionId,
          requestId: requestId,
        ),
        isTrue,
      );

      // The 90s escalation still arrives once for the moved request.
      timers.fire(timers.started.single);
      expect(dispatches(), hasLength(2));
      expect(
        notificationOf(dispatches().last)['step'],
        'escalation',
      );
      await publishSnapshot(SessionExecutionState.stopping, revision: 6);
      expect(dispatches(), hasLength(2));
      expect(withdrawals(), isEmpty);

      // The answer ends the request and withdraws its notification once.
      final outcome = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'session_id': sessionId,
            'request_id': requestId,
            'answer': 'README.md',
          },
        ),
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      expect((await answer)['answer'], 'README.md');
      await Future<void>.delayed(Duration.zero);

      expect(withdrawals(), hasLength(1));
      final withdrawn = notificationOf(withdrawals().single);
      expect(withdrawn['request_id'], requestId);
      expect(withdrawn['reason'], NotificationWithdrawReason.resolved);
      expect(
        dispatcher.isEscalationArmed(
          sessionId: sessionId,
          requestId: requestId,
        ),
        isFalse,
      );

      // A repeated response or a later terminal snapshot withdraws nothing.
      await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'session_id': sessionId,
            'request_id': requestId,
            'answer': 'README.md',
          },
        ),
      );
      await publishSnapshot(SessionExecutionState.idle, revision: 7);
      expect(withdrawals(), hasLength(1));
    },
  );

  test(
    'Stop cancels a foreground question and withdraws its notification once',
    () async {
      bridge.registerSessionOrigin(
        sessionId,
        const OriginContext(
          platformFamily: PlatformFamily.sanadClient,
          transport: PlatformTransport.local,
          platformId: 'local-daemon',
          sessionId: sessionId,
          clientInstanceId: _desktopInstance,
        ),
      );
      bridge.registerSessionHandlers(
        sessionId,
        responseEmitter: (_) async {},
      );
      final task = registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-fg',
          name: 'system_ask_user',
          arguments: const {
            'questions': [
              {'question': 'Which file?'},
            ],
          },
        ),
        runId: 'run-2',
        generation: 1,
      );
      final question = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
        backgroundTasks: registry,
      ).request(
        toolName: 'system_ask_user',
        checkpointPrefix: 'question',
        context: ToolContext(
          sessionId: sessionId,
          toolCallId: 'call-fg',
          runId: 'run-2',
          generation: 1,
          cancellationScope: task.cancellationScope,
        ),
        args: const {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
        fields: const {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
      );

      await Future<void>.delayed(Duration.zero);
      final requestId = bridge.pendingPermissionRequestIdsForSession(
        sessionId,
      ).single;
      expect(dispatches(), hasLength(1));
      await publishSnapshot(SessionExecutionState.stopping, revision: 2);
      expect(withdrawals(), isEmpty);

      await bridge.cancelPendingPermissionRequests(sessionId: sessionId);
      final failure = await question.then<Object?>(
        (value) => value,
        onError: (Object error) => error,
      );
      expect(failure, isA<InteractiveInputCancelled>());
      await Future<void>.delayed(Duration.zero);

      expect(withdrawals(), hasLength(1));
      final withdrawn = notificationOf(withdrawals().single);
      expect(withdrawn['request_id'], requestId);
      expect(withdrawn['reason'], NotificationWithdrawReason.resolved);
      expect(sessions.isRequestOpen(sessionId, requestId), isFalse);
      await publishSnapshot(SessionExecutionState.idle, revision: 3);
      expect(withdrawals(), hasLength(1));
    },
  );

  test(
    'a moved question withholds the completed alert until its answer',
    () async {
      bridge.registerSessionOrigin(sessionId, origin);
      bridge.registerSessionHandlers(sessionId, responseEmitter: (_) async {});
      final task = registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-871',
          name: 'system_ask_user',
          arguments: const {
            'questions': [
              {'question': 'Which branch?'},
            ],
          },
        ),
        runId: 'run-871',
        generation: 1,
      );
      final answer = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
        backgroundTasks: registry,
      ).request(
        toolName: 'system_ask_user',
        checkpointPrefix: 'question',
        context: ToolContext(
          sessionId: sessionId,
          toolCallId: 'call-871',
          runId: 'run-871',
          generation: 1,
          cancellationScope: task.cancellationScope,
        ),
        args: const {
          'questions': [
            {'question': 'Which branch?'},
          ],
        },
        fields: const {
          'questions': [
            {'question': 'Which branch?'},
          ],
        },
      );
      await Future<void>.delayed(Duration.zero);
      final requestId = bridge.pendingPermissionRequestIdsForSession(
        sessionId,
      ).single;
      registry.move(
        task,
        future: answer.then(
          (decision) => ToolExecutionResult.text(
            jsonEncode(decision['answer'] ?? ''),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dispatches(), hasLength(1));

      // The turn that moved the question to the background ends with a reply:
      // the open ask's own notification is the only alert.
      producer.onTurnEnded(
        sessionId: sessionId,
        requestId: 'turn-871-first',
        outcome: WorkNotificationOutcome.completed,
        origin: origin,
      );
      expect(dispatches(), hasLength(1));

      final outcome = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'session_id': sessionId,
            'request_id': requestId,
            'answer': 'main',
          },
        ),
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      await answer;
      await Future<void>.delayed(Duration.zero);
      expect(withdrawals(), hasLength(1));

      // After the answer the turn that follows notifies as usual.
      producer.onTurnEnded(
        sessionId: sessionId,
        requestId: 'turn-871-next',
        outcome: WorkNotificationOutcome.completed,
        origin: origin,
      );
      expect(dispatches(), hasLength(2));
      expect(
        notificationOf(dispatches().last)['kind'],
        NotificationKind.completed.value,
      );
    },
  );

  test(
    'a failed turn notifies while its question is open',
    () async {
      bridge.registerSessionOrigin(sessionId, origin);
      bridge.registerSessionHandlers(sessionId, responseEmitter: (_) async {});
      final task = registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-871-failed',
          name: 'system_ask_user',
          arguments: const {
            'questions': [
              {'question': 'Which file?'},
            ],
          },
        ),
        runId: 'run-871-failed',
        generation: 1,
      );
      final question = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
        backgroundTasks: registry,
      ).request(
        toolName: 'system_ask_user',
        checkpointPrefix: 'question',
        context: ToolContext(
          sessionId: sessionId,
          toolCallId: 'call-871-failed',
          runId: 'run-871-failed',
          generation: 1,
          cancellationScope: task.cancellationScope,
        ),
        args: const {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
        fields: const {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(dispatches(), hasLength(1));

      producer.onTurnEnded(
        sessionId: sessionId,
        requestId: 'turn-871-failed',
        outcome: WorkNotificationOutcome.failed,
        origin: origin,
      );
      expect(dispatches(), hasLength(2));
      expect(
        notificationOf(dispatches().last)['kind'],
        NotificationKind.failed.value,
      );

      await bridge.cancelPendingPermissionRequests(sessionId: sessionId);
      await question.then<Object?>(
        (value) => value,
        onError: (Object error) => error,
      );
    },
  );
}
