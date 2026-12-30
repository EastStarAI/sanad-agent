/// Plan 252f / Task 741: an explicit Stop ends the session's interactive
/// waits but never the card of a call the background still owns, and the
/// restart after that Stop keeps both the record and the card.
library;

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_stop_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:test/test.dart';

class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async {
    rows.add(message);
  }
}

Future<T> _serialize<T>(String sessionId, Future<T> Function() action) =>
    action();

void main() {
  const sessionId = 'session-stop-bg-card';

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late SuspendedCheckpointRepository checkpoints;
  late List<GatewayResponse> responses;
  late SessionStopCoordinator coordinator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')",
    );
    checkpoints = SuspendedCheckpointRepository(state);
    responses = [];
    coordinator = SessionStopCoordinator(
      turnExecutor: SessionTurnExecutor(
        emitResponse: responses.add,
        getPersistedState: () => persisted,
      ),
      queueCoordinator: SessionQueueCoordinator(
        getPersistedState: () => persisted,
        defaultModelForProvider: (_) => null,
      ),
      busySessions: <String>{},
      suspendedEvents: <String, Object?>{},
      getPersistedState: () => persisted,
      listRecoverableSuspensions: () async =>
          checkpoints.listSuspendedCheckpoints(),
      emitResponse: responses.add,
      drainNextQueuedEvent: (_) {},
      manualOwners: {},
      settleManualOwner: (_) {},
    );
  });

  tearDown(() => state.dispose());

  SuspendedCheckpoint checkpoint(String requestId, String toolCallId) =>
      SuspendedCheckpoint(
        checkpointId: 'cp-$requestId',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'sleep 60'},
        permissionPayload: const {'tool_name': 'shell_execute'},
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      );

  void insertBackgroundTask(
    String toolCallId, {
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.awaitingUser,
  }) {
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-$toolCallId',
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 1,
        status: status,
        movedAt: DateTime.utc(2026, 12, 23),
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  Map<String, dynamic> stoppedPayload() =>
      responses
              .map((response) => response.message.metadata)
              .whereType<Map<String, dynamic>>()
              .singleWhere(
                (metadata) => metadata['canonical_event_type'] == 'stopped',
              )['canonical_payload']
          as Map<String, dynamic>;

  BackgroundTaskRestartReconciler reconciler() {
    final appender = _RecordingAppender();
    final delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: _serialize,
      runnerFor: (_) => appender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, _, _) async {},
      retryAfterCompaction: (_, _) {},
    );
    return BackgroundTaskRestartReconciler(
      repository: () => persisted.backgroundTasks,
      delivery: delivery,
      activeWorkItemFor: (session) => persisted.findActiveWorkItem(session),
      listSuspendedCheckpoints: () async =>
          checkpoints.listSuspendedCheckpoints(),
      historyFor: (_) => const [],
      startWake: (_, _, _) async {},
      isSessionBusy: (_) => false,
      hasQueuedEvents: (_) => false,
    );
  }

  test(
    'Stop keeps the card and checkpoint of a background call and names it',
    () async {
      insertBackgroundTask('call-bg');
      checkpoints.saveSuspendedCheckpoint(checkpoint('perm-bg', 'call-bg'));
      checkpoints.saveSuspendedCheckpoint(checkpoint('perm-fg', 'call-fg'));

      await coordinator.requestStop(sessionId, forceEmitStopped: true);

      expect(
        checkpoints.getSuspendedCheckpointByRequestId('perm-bg'),
        isNotNull,
      );
      expect(checkpoints.getSuspendedCheckpointByRequestId('perm-fg'), isNull);
      expect(
        stoppedPayload()['kept_request_ids'],
        unorderedEquals(['perm-bg']),
      );
      expect(
        persisted.backgroundTasks.findTasksForSession(sessionId).single.status,
        BackgroundToolTaskStatus.awaitingUser,
      );
    },
  );

  test(
    'Stop without a background card keeps the old stopped payload',
    () async {
      checkpoints.saveSuspendedCheckpoint(checkpoint('perm-fg', 'call-fg'));

      await coordinator.requestStop(sessionId, forceEmitStopped: true);

      expect(stoppedPayload().containsKey('kept_request_ids'), isFalse);
      expect(checkpoints.getSuspendedCheckpointByRequestId('perm-fg'), isNull);
    },
  );

  test(
    'interruptActiveTurn keeps a background card and returns its id without an await gap',
    () async {
      insertBackgroundTask('call-bg');
      checkpoints.saveSuspendedCheckpoint(checkpoint('perm-bg', 'call-bg'));
      checkpoints.saveSuspendedCheckpoint(checkpoint('perm-fg', 'call-fg'));
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-suspended',
        sessionId: sessionId,
        requestId: 'req-suspended',
        state: SessionWorkState.waiting,
        payload: const {'message': 'wait'},
      );

      final interruption = await coordinator.interruptActiveTurn(
        sessionId: sessionId,
      );

      expect(interruption.keptRequestIds, unorderedEquals(['perm-bg']));
      expect(
        checkpoints.getSuspendedCheckpointByRequestId('perm-bg'),
        isNotNull,
      );
      expect(checkpoints.getSuspendedCheckpointByRequestId('perm-fg'), isNull);
    },
  );

  test('the restart after such a Stop keeps the record and its card', () async {
    insertBackgroundTask('call-bg');
    checkpoints.saveSuspendedCheckpoint(checkpoint('perm-bg', 'call-bg'));

    await coordinator.requestStop(sessionId, forceEmitStopped: true);
    await reconciler().settleAfterRestart();

    expect(checkpoints.getSuspendedCheckpointByRequestId('perm-bg'), isNotNull);
    expect(
      persisted.backgroundTasks.findTasksForSession(sessionId).single.status,
      BackgroundToolTaskStatus.awaitingUser,
    );
  });
}
