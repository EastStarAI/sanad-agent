/// Plan 252cd: the second entry is delivered exactly once, into the running
/// turn or by waking an idle session, and never into a compaction.
library;

import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/scheduling/schedule_run_recorder.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/blocked_request_replacement_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_command_outcome_publisher.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:test/test.dart';

/// Records what the delivery appended, with the same message_id idempotency
/// the real runner has.
class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];
  String? failingId;

  @override
  Future<void> appendMachineEntry(Message message) async {
    final id = message.metadata?['message_id'];
    if (id == failingId) throw StateError('history write failed');
    if (rows.any((row) => row.metadata?['message_id'] == id)) return;
    rows.add(message);
  }
}

Future<T> _direct<T>(String sessionId, Future<T> Function() action) => action();

/// The running-turn queue delivery writes into: entries land only when the
/// test flushes, like a turn reaching its next safe point.
class _ActiveQueue implements MachineEntryTurnQueue {
  final List<void Function()> _pending = [];

  @override
  bool get hasPendingMachineEntries => _pending.isNotEmpty;

  @override
  void queueMachineEntry(Message message, {void Function()? onAppended}) {
    if (onAppended != null) _pending.add(onAppended);
  }

  @override
  Future<int> flushPendingMachineEntries() async {
    final pending = List.of(_pending);
    _pending.clear();
    for (final run in pending) {
      run();
    }
    return pending.length;
  }
}

class _RecordingTimer implements NotificationTimer {
  _RecordingTimer(this.onFire);

  final void Function() onFire;

  @override
  void cancel() {}
}

class _Presence implements NotificationTargetPresence {
  @override
  bool isInstanceAttached(String clientInstanceId) => true;
}

void main() {
  const sessionId = 'session-252cd';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late _RecordingAppender fresh;
  late bool compacting;
  late bool busy;
  late bool queued;
  late List<String> drains;
  late List<String> wakes;
  late Map<String, void Function()> compactionRetries;
  late List<CanonicalEvent> published;
  late List<String> settledNotifications;
  late List<WorkNotificationAttribution> settledAttributions;
  late List<WorkNotificationAttribution> wakeAttributions;
  late BackgroundResultDeliveryService delivery;
  late int serializationRuns;
  void Function()? onWake;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')",
    );
    fresh = _RecordingAppender();
    compacting = false;
    busy = false;
    queued = false;
    serializationRuns = 0;
    drains = [];
    wakes = [];
    compactionRetries = {};
    published = [];
    settledNotifications = [];
    settledAttributions = [];
    wakeAttributions = [];
    onWake = null;
    delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: <T>(String session, Future<T> Function() action) {
        serializationRuns++;
        return action();
      },
      runnerFor: (_) => fresh,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => busy,
      isCompacting: (_) => compacting,
      hasQueued: (_) => queued,
      drainQueue: drains.add,
      startWake: (session, wakeId, attribution) async {
        onWake?.call();
        wakes.add(wakeId);
        wakeAttributions.add(attribution);
      },
      retryAfterCompaction: (session, retry) =>
          compactionRetries[session] = retry,
      publishFamilyEvent: published.add,
      onTaskSettledNotification:
          ({
            required String sessionId,
            required String taskId,
            required WorkNotificationAttribution attribution,
          }) {
            settledNotifications.add('$sessionId:$taskId');
            settledAttributions.add(attribution);
          },
      onScheduledRunClose:
          ({
            required String sessionId,
            required String scheduleId,
            required String runId,
            required ScheduledRunCloseReason reason,
            String? activeTurnRunId,
          }) {
            // Delivery-focused harness: the close table itself is proven
            // in the producer group below; here only rule 2 is mirrored so
            // a wake-carried run stays open.
            if (activeTurnRunId == runId) return;
            terminalizeScheduledRunRow(
              persisted: persisted,
              recorder: ScheduleRunRecorder(db: SessionDB.fromState(state)),
              sessionId: sessionId,
              scheduleId: scheduleId,
              runId: runId,
              succeeded: true,
            );
          },
    );
  });

  tearDown(() => state.dispose());

  BackgroundToolTask task(
    String taskId, {
    String toolName = 'shell',
    Map<String, dynamic> arguments = const {'command': 'echo hi'},
    WorkNotificationAttribution attribution = WorkNotificationAttribution.user,
  }) => BackgroundToolTask(
    taskId: taskId,
    sessionId: sessionId,
    toolCallId: 'call-$taskId',
    toolName: toolName,
    runId: 'run-1',
    generation: 1,
    cancellationScope: RunCancellationScope(
      sessionId: sessionId,
      runId: 'run-1',
      workItemId: 'work-1',
      generation: 1,
      attribution: attribution,
    ),
    attribution: attribution,
    startedAt: DateTime.utc(2026, 12, 23),
    arguments: arguments,
  );

  void insertTask(
    String taskId, {
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.done,
    String toolName = 'shell',
    String? cancelReason,
    WorkNotificationAttribution? attribution,
  }) {
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: 'call-$taskId',
        toolName: toolName,
        runId: 'run-1',
        generation: 1,
        status: status,
        cancelReason: cancelReason,
        attribution: attribution,
        movedAt: DateTime.utc(2026, 12, 23),
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  Future<BackgroundToolTask> userStoppedTask(String taskId) async {
    final stopped = task(taskId);
    await stopped.cancellationScope.cancel(
      reason: RunCancellationReason.userStop,
    );
    return stopped;
  }

  for (final release in ['Stop', 'replacement', 'restored terminal']) {
    test('$release retries an owed result', () async {
      final orchestrator = SessionRunOrchestrator();
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery);
      addTearDown(() async {
        orchestrator.dispose();
        await getIt.unregister<BackgroundResultDeliveryService>();
        await getIt.unregister<PersistedRuntimeStateRepository>();
      });
      final owner = persisted.enqueueWorkItem(
        workItemId: 'parked',
        sessionId: sessionId,
        requestId: 'old',
        state: switch (release) {
          'Stop' => SessionWorkState.waiting,
          'replacement' => SessionWorkState.blocked,
          _ => SessionWorkState.resuming,
        },
      );
      insertTask('task-1');
      compacting = true;
      delivery.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await delivery.retry(sessionId);
      expect(fresh.rows, isEmpty);
      expect(wakes, isEmpty);
      // Keep the delivery pending without running its compaction callback:
      // the release itself must trigger the next round.
      compacting = false;
      if (release == 'Stop') {
        await orchestrator.requestStop(sessionId);
      } else if (release == 'replacement') {
        persisted.upsertNotice(
          sessionId: sessionId,
          requestId: owner.requestId,
          status: 'blocked',
          reason: 'auth',
          title: 'Blocked',
          message: 'Provider needs attention.',
        );
        final queue = SessionQueueCoordinator(
          getPersistedState: () => persisted,
          defaultModelForProvider: (_) => null,
        );
        final replacement = BlockedRequestReplacementCoordinator(
          stopCoordinator: orchestrator.stopCoordinator,
          turnExecutor: SessionTurnExecutor(
            emitResponse: (_) {},
            getPersistedState: () => persisted,
          ),
          queueCoordinator: queue,
          outcomePublisher: SessionCommandOutcomePublisher(emit: (_) {}),
          suspendedEvents: {},
          busySessions: orchestrator.busySessions,
          getPersistedState: () => persisted,
          getRecovery: () => null,
          resumeInFlight: (_) => false,
        );
        expect(
          await replacement.settle(
            sessionId: sessionId,
            event: GatewayEvent(
              sessionId: sessionId,
              platformId: 'test',
              message: Message(role: MessageRole.user, content: 'new'),
            ),
            request: AgentTurnRequest(
              sessionId: sessionId,
              requestId: 'new',
              message: 'new',
            ),
            owner: owner,
          ),
          isTrue,
        );
        queued = queue.hasQueuedEvents(sessionId);
        expect(queued, isTrue);
      } else {
        expect(
          persisted.transitionOwnedWorkItem(
            sessionId: sessionId,
            workItemId: owner.workItemId,
            toState: SessionWorkState.completed,
          ),
          isTrue,
        );
        orchestrator.reconcilePersistedSuspendedTerminal(sessionId);
      }
      await Future<void>.delayed(Duration.zero);
      expect(fresh.rows.single.metadata?['message_id'], 'background:task-1');
      expect(
        persisted.backgroundTasks.findTask('task-1')?.resultMessageId,
        'background:task-1',
      );
      expect(published, hasLength(1));
      expect(
        wakes,
        release == 'replacement' ? isEmpty : ['background-wake:task-1'],
      );
      expect(drains, release == 'replacement' ? [sessionId] : isEmpty);
    });
  }

  test('an idle session is woken once per delivery round', () async {
    insertTask('task-1');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, ['background-wake:task-1']);
    expect(drains, isEmpty);
  });

  test(
    'a settlement during the retry wake runs one follow-up without another retry',
    () async {
      insertTask('task-1');
      insertTask('task-2');
      compacting = true;
      delivery.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('one'),
        BackgroundToolTaskStatus.done,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(delivery.hasPendingDelivery(sessionId), isTrue);
      compacting = false;
      serializationRuns = 0;
      onWake = () {
        onWake = null;
        // A second task settles while the retry's own wake is running and
        // the round still holds the session's scheduled guard.
        delivery.onTaskSettled(
          task('task-2'),
          ToolExecutionResult.text('two'),
          BackgroundToolTaskStatus.done,
        );
      };

      await delivery.retry(sessionId);

      expect(
        fresh.rows.map((row) => row.metadata?['message_id']),
        ['background:task-1', 'background:task-2'],
      );
      expect(
        published.map((event) => event.payload['message_id']),
        ['background:task-1', 'background:task-2'],
      );
      expect(delivery.hasPendingDelivery(sessionId), isFalse);
      expect(wakes, hasLength(2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(serializationRuns, 2);
      expect(wakes, hasLength(2));
    },
  );

  test('a repeated append failure does not arm a follow-up round', () async {
    insertTask('task-1');
    fresh.failingId = 'background:task-1';
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final before = serializationRuns;

    await delivery.retry(sessionId);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(serializationRuns, before + 1);
    expect(fresh.rows, isEmpty);
    expect(wakes, isEmpty);
  });

  test('a queued message is drained instead of starting a second wake',
      () async {
    insertTask('task-1');
    queued = true;
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(drains, [sessionId]);
    expect(wakes, isEmpty);
  });

  test('a task waiting for the user is delivered only with its real outcome',
      () async {
    insertTask('task-1', status: BackgroundToolTaskStatus.awaitingUser);
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('which file?'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, isEmpty);
    expect(wakes, isEmpty);

    persisted.backgroundTasks.transition(
      taskId: 'task-1',
      to: BackgroundToolTaskStatus.done,
    );
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('file edited'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.single.content, contains('file edited'));
    expect(fresh.rows.single.content, isNot(contains('which file?')));
  });

  test('a card answer is delivered as it is, without a second command line',
      () async {
    insertTask('task-1', status: BackgroundToolTaskStatus.error);
    const command = 'rm -rf build';
    final answer = InteractiveRequestAnswer.forDecision(
      toolName: 'shell_execute',
      arguments: const {'command': command},
      decision: const {'allowed': false},
    ).resultText;
    delivery.onTaskSettled(
      task(
        'task-1',
        toolName: 'shell_execute',
        arguments: const {'command': command},
      ),
      ToolExecutionResult.text(
        answer,
        isError: true,
        errorCode: ToolResultErrorCode.permissionDenied,
      ),
      BackgroundToolTaskStatus.error,
    );
    await delivery.retry(sessionId);

    final content = fresh.rows.single.content!;
    expect(content, answer, reason: 'the live answer, byte for byte');
    expect(
      command.allMatches(content),
      hasLength(1),
      reason: 'the command appears once, inside the answer',
    );
  });

  test('a timed-out question carries no possible-side-effects warning',
      () async {
    insertTask(
      'task-q',
      toolName: 'system_ask_user',
      status: BackgroundToolTaskStatus.timedOut,
    );
    const arguments = {
      'questions': [
        {'question': 'Which file?'},
      ],
    };
    final answer = InteractiveRequestAnswer.forDecision(
      toolName: 'system_ask_user',
      arguments: arguments,
      decision: const {'cancelled': true},
      timedOut: true,
    ).text;
    delivery.onTaskSettled(
      task('task-q', toolName: 'system_ask_user', arguments: arguments),
      ToolExecutionResult.text(
        answer,
        isError: true,
        errorCode: ToolResultErrorCode.timedOut,
      ),
      BackgroundToolTaskStatus.timedOut,
    );
    await delivery.retry(sessionId);

    final content = fresh.rows.single.content!;
    expect(content, answer);
    expect(content, isNot(contains('may have had effects')));
  });

  test('two finished tasks produce two entries and one wake', () async {
    insertTask('task-1');
    insertTask('task-2');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('one'),
      BackgroundToolTaskStatus.done,
    );
    delivery.onTaskSettled(
      task('task-2'),
      ToolExecutionResult.text('two'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.map((row) => row.metadata?['message_id']),
        ['background:task-1', 'background:task-2']);
    expect(wakes, ['background-wake:task-1']);
  });

  test('a failed append does not consume the eventual wake identity', () async {
    insertTask('task-1');
    insertTask('task-2');
    compacting = true;
    fresh.failingId = 'background:task-1';
    for (final id in ['task-1', 'task-2']) {
      delivery.onTaskSettled(
        task(id),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
    }
    await delivery.retry(sessionId);
    compacting = false;
    await delivery.retry(sessionId);
    expect(fresh.rows.single.metadata?['message_id'], 'background:task-2');
    expect(wakes, ['background-wake:task-2']);

    fresh.failingId = null;
    await delivery.retry(sessionId);
    expect(fresh.rows.last.metadata?['message_id'], 'background:task-1');
    expect(wakes, ['background-wake:task-2', 'background-wake:task-1']);
  });

  test('a delivered task is never delivered again', () async {
    insertTask('task-1');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, hasLength(1));
  });

  test('a delivered task is never delivered again after a restart', () async {
    insertTask('task-1');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);
    expect(fresh.rows, hasLength(1));
    expect(wakes, hasLength(1));

    final restartedAppender = _RecordingAppender();
    final restartedWakes = <String>[];
    final restarted = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: _direct,
      runnerFor: (_) => restartedAppender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, wakeId, _) async => restartedWakes.add(wakeId),
      retryAfterCompaction: (_, _) {},
    );
    restarted.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await restarted.retry(sessionId);

    expect(restartedAppender.rows, isEmpty);
    expect(restartedWakes, isEmpty);
  });

  test('an entry is deferred while compacting and retried after it', () async {
    insertTask('task-1');
    compacting = true;
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, isEmpty);
    expect(wakes, isEmpty);
    expect(compactionRetries[sessionId], isNotNull);
    expect(published, isEmpty);

    compacting = false;
    compactionRetries[sessionId]!();
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, hasLength(1));
    expect(published, hasLength(1));
  });

  test('the committed second entry is published live with its history identity', () async {
    insertTask('task-1');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
      runtime: const Duration(seconds: 9),
    );
    await delivery.retry(sessionId);

    final event = published.single;
    expect(event.type, CanonicalEventTypes.backgroundResult);
    expect(event.sessionId, sessionId);
    expect(event.payload['message_id'], 'background:task-1');
    expect(event.payload['origin_kind'], 'background_result');
    expect(event.payload['background_task_id'], 'task-1');
    expect(event.payload['background_task_status'], 'done');
    expect(event.payload['content'], fresh.rows.single.content);
    expect(
      (event.payload['metadata'] as Map)['message_id'],
      'background:task-1',
    );
    // The entry names the tool behind it, on the persisted row the history
    // projection reads and on the live copy, so a Client can draw the same
    // tool again even when the call row is not in its loaded window.
    expect(fresh.rows.single.metadata?['background_tool_name'], 'shell');
    expect(
      fresh.rows.single.metadata?['background_tool_arguments'],
      {'command': 'echo hi'},
    );
    final liveMetadata = event.payload['metadata'] as Map;
    expect(liveMetadata['background_tool_name'], 'shell');
    expect(liveMetadata['background_tool_arguments'], {'command': 'echo hi'});
    // The whole run handed over by the settlement, on the persisted row and
    // on its live copy - never the delivery time.
    expect(fresh.rows.single.metadata?['background_runtime_ms'], 9000);
    expect(liveMetadata['background_runtime_ms'], 9000);
  });

  test('the second entry carries display-safe arguments only', () async {
    Future<Map<String, dynamic>> deliver(
      String taskId, {
      required String toolName,
      required Map<String, dynamic> arguments,
    }) async {
      published.clear();
      fresh.rows.clear();
      insertTask(taskId, toolName: toolName);
      delivery.onTaskSettled(
        task(taskId, toolName: toolName, arguments: arguments),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await delivery.retry(sessionId);
      final persisted = fresh.rows.single.metadata!;
      final live = published.single.payload['metadata'] as Map;
      // Live and history copies are the same value, so a Client draws one row.
      expect(live['background_tool_arguments'], persisted['background_tool_arguments']);
      return persisted;
    }

    // An ordinary tool keeps exactly what the ordinary row shows.
    final shell = await deliver(
      'task-shell',
      toolName: 'shell_execute',
      arguments: const {'command': 'echo hi'},
    );
    expect(shell['background_tool_arguments'], {'command': 'echo hi'});

    // The local image path is redacted, as the history row already redacts it.
    final image = await deliver(
      'task-image',
      toolName: 'view_image',
      arguments: const {'path': '/Users/me/private.png', 'detail': 'high'},
    );
    expect(image['background_tool_arguments'], {
      'path': '[local image path redacted]',
      'detail': 'high',
    });

    // A secret request carries names only: no labels, no reason, no value.
    const dummy = 'sk-dummy-value';
    final secret = await deliver(
      'task-secret',
      toolName: InteractiveRequestAnswer.secretRequestToolName,
      arguments: const {
        'reason': 'The deploy needs a token',
        'fields': [
          {'name': 'DEPLOY_TOKEN', 'label': 'Deploy token', 'value': dummy},
        ],
      },
    );
    expect(secret['background_tool_arguments'], {
      'fields': ['DEPLOY_TOKEN'],
    });
    expect(secret.toString(), isNot(contains(dummy)));
    expect(secret.toString(), isNot(contains('Deploy token')));
    expect(secret.toString(), isNot(contains('The deploy needs a token')));
  });

  test('model stop of a waiting permission does not blame the user', () async {
    insertTask('permission', status: BackgroundToolTaskStatus.cancelled);
    final stopped = task('permission');
    await stopped.cancellationScope.cancel(
      reason: RunCancellationReason.assistantStop,
    );
    delivery.onTaskSettled(
      stopped,
      ToolExecutionResult.text(
        'The user cancelled the task; the request was not answered.',
        isError: true,
        errorCode: ToolResultErrorCode.permissionDenied,
      ),
      BackgroundToolTaskStatus.cancelled,
    );

    await delivery.retry(sessionId);

    final entry = fresh.rows.single;
    expect(entry.content, contains('cancelled by the assistant'));
    expect(entry.content, isNot(contains('The user cancelled')));
    expect(entry.metadata?['background_task_status'], 'cancelled');
    expect(
      wakes,
      ['background-wake:permission'],
      reason: 'a model stop is not a user stop: it still wakes the Agent',
    );
  });

  test('a user stop while idle writes the entry and wakes nothing', () async {
    insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
    delivery.onTaskSettled(
      await userStoppedTask('task-stopped'),
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
      BackgroundToolTaskStatus.cancelled,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(fresh.rows.single.content, contains('cancelled by the user'));
    expect(wakes, isEmpty, reason: 'the user stop starts no turn');
    expect(drains, isEmpty);
    expect(
      persisted.backgroundTasks.unfinishedCountsForSession(sessionId),
      (running: 0, awaiting: 0),
      reason: 'no background pulse stays after the delivery',
    );
    expect(
      persisted.backgroundTasks.findTask('task-stopped')?.status,
      BackgroundToolTaskStatus.delivered,
    );
  });

  test('one wake for a round with a user stop and a self finish', () async {
    insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
    insertTask('task-done');
    delivery.onTaskSettled(
      await userStoppedTask('task-stopped'),
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
      BackgroundToolTaskStatus.cancelled,
    );
    delivery.onTaskSettled(
      task('task-done'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.map((row) => row.metadata?['message_id']), [
      'background:task-stopped',
      'background:task-done',
    ]);
    expect(
      wakes,
      ['background-wake:task-done'],
      reason: 'the self finish still wakes once; the user stop adds none',
    );
  });

  test(
    'a user stop with a queued message drains the queue without a wake',
    () async {
      insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
      queued = true;
      delivery.onTaskSettled(
        await userStoppedTask('task-stopped'),
        ToolExecutionResult.text('Command cancelled by user.', isError: true),
        BackgroundToolTaskStatus.cancelled,
      );
      await delivery.retry(sessionId);

      expect(fresh.rows, hasLength(1));
      expect(drains, [sessionId], reason: 'the waiting message is sent');
      expect(wakes, isEmpty);
    },
  );

  test(
    'a user stop recorded before a restart wakes nothing after it',
    () async {
      insertTask(
        'task-stopped',
        status: BackgroundToolTaskStatus.cancelled,
        cancelReason: 'userStop',
      );
      final record = persisted.backgroundTasks.findTask('task-stopped')!;
      expect(record.stoppedByUser, isTrue);
      // The record-only carrier a restart delivery uses: no live scope
      // reason, so only the durable record knows who stopped the task.
      delivery.onTaskSettled(
        BackgroundToolTask.fromRecord(record),
        ToolExecutionResult.text('Command cancelled by user.', isError: true),
        BackgroundToolTaskStatus.cancelled,
      );
      await delivery.retry(sessionId);

      expect(fresh.rows, hasLength(1));
      expect(fresh.rows.single.content, contains('cancelled by the user'));
      expect(wakes, isEmpty);
      expect(drains, isEmpty);
    },
  );

  test('the next wake carries an earlier user-stop entry', () async {
    insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
    insertTask('task-done');
    delivery.onTaskSettled(
      await userStoppedTask('task-stopped'),
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
      BackgroundToolTaskStatus.cancelled,
    );
    await delivery.retry(sessionId);
    expect(wakes, isEmpty);

    delivery.onTaskSettled(
      task('task-done'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.map((row) => row.metadata?['message_id']), [
      'background:task-stopped',
      'background:task-done',
    ]);
    expect(wakes, ['background-wake:task-done']);
  });

  test('settlement and wake carry the originating work attribution', () async {
    insertTask('task-cli');
    delivery.onTaskSettled(
      task('task-cli', attribution: WorkNotificationAttribution.cli),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(settledAttributions, hasLength(1));
    expect(settledAttributions.single.isCli, isTrue);
    expect(wakes, ['background-wake:task-cli']);
    expect(wakeAttributions, hasLength(1));
    expect(wakeAttributions.single.isCli, isTrue);
  });

  group('scheduled run covered by another turn', () {
    final scheduledRun = WorkNotificationAttribution.scheduled(
      scheduleId: 'sched-1',
      scheduleRunId: 'run-x',
    );

    void startScheduledRun() {
      ScheduleRunRecorder(db: SessionDB.fromState(state)).startRun(
        id: 'run-x',
        scheduleId: 'sched-1',
        runAt: DateTime.utc(2026, 12, 23),
        trigger: ScheduledTaskRunTrigger.scheduled,
      );
    }

    ScheduledTaskRunStatus runStatus() =>
        SessionDB.fromState(state).scheduledTaskRuns.getRun('run-x')!.status;

    test('result inside a queued turn closes the run silently', () async {
      startScheduledRun();
      insertTask('task-x', attribution: scheduledRun);
      queued = true;
      delivery.onTaskSettled(
        task('task-x', attribution: scheduledRun),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await delivery.retry(sessionId);

      expect(wakes, isEmpty);
      expect(drains, [sessionId]);
      expect(runStatus(), ScheduledTaskRunStatus.succeeded);
    });

    test('a user-stopped task without a wake closes the run silently', () async {
      startScheduledRun();
      insertTask(
        'task-x',
        status: BackgroundToolTaskStatus.cancelled,
        cancelReason: 'userStop',
        attribution: scheduledRun,
      );
      final stopped = task('task-x', attribution: scheduledRun);
      await stopped.cancellationScope.cancel(
        reason: RunCancellationReason.userStop,
      );
      delivery.onTaskSettled(
        stopped,
        ToolExecutionResult.text('cancelled', isError: true),
        BackgroundToolTaskStatus.cancelled,
      );
      await delivery.retry(sessionId);

      expect(wakes, isEmpty);
      expect(runStatus(), ScheduledTaskRunStatus.succeeded);
    });

    test('a wake carrying the run leaves it for the turn-end decision', () async {
      startScheduledRun();
      insertTask('task-x', attribution: scheduledRun);
      delivery.onTaskSettled(
        task('task-x', attribution: scheduledRun),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await delivery.retry(sessionId);

      expect(wakes, ['background-wake:task-x']);
      expect(wakeAttributions.single.scheduleRunId, 'run-x');
      expect(runStatus(), ScheduledTaskRunStatus.running);
    });
  });

  group('scheduled run close table through real delivery + producer', () {
    final scheduled = WorkNotificationAttribution.scheduled(
      scheduleId: 'sched-1',
      scheduleRunId: 'run-x',
    );
    late ScheduleRunRecorder recorder;
    late WorkNotificationProducer producer;
    late BackgroundResultDeliveryService realDelivery;
    late _ActiveQueue activeQueue;
    late bool turnActive;
    late List<NotificationInstructionMessage> instructions;

    List<String> kinds() => [
      for (final i in instructions.where(
        (i) => i.eventType == 'notification.dispatch',
      ))
        (i.payload[NotificationWire.payloadKey] as Map<String, dynamic>)['kind']
            .toString(),
    ];

    ScheduledTaskRunStatus status() =>
        SessionDB.fromState(state).scheduledTaskRuns.getRun('run-x')!.status;

    void startTurn(WorkNotificationAttribution attribution) =>
        producer.onTurnStarted(sessionId: sessionId, attribution: attribution);

    void endTurn(
      WorkNotificationAttribution attribution,
      WorkNotificationOutcome outcome,
    ) => producer.onTurnEnded(
      sessionId: sessionId,
      requestId: 'run-x',
      outcome: outcome,
      attribution: attribution,
    );

    setUp(() {
      recorder = ScheduleRunRecorder(db: SessionDB.fromState(state));
      recorder.startRun(
        id: 'run-x',
        scheduleId: 'sched-1',
        runAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
        trigger: ScheduledTaskRunTrigger.scheduled,
      );
      instructions = [];
      activeQueue = _ActiveQueue();
      turnActive = false;
      producer = WorkNotificationProducer(
        dispatcher: NotificationDispatcher(
          sink: instructions.add,
          presence: _Presence(),
          profiles: ClientInstanceProfiles(),
          timerFactory: (delay, onFire) => _RecordingTimer(onFire),
          now: () => DateTime.utc(2026, 12, 30, 10),
          notificationsEnabled: (_) => true,
        ),
        hasQueuedEvents: (_) => false,
        isSessionBusy: (_) => turnActive,
        hasRunningBackgroundTasks: (_) => false,
        hasPendingBackgroundDelivery: (_) => false,
        hasOpenRunWork: (s, r) =>
            hasOpenRunWorkFor(persisted.backgroundTasks, s, r),
        onScheduledRunTerminal:
            ({
              required String sessionId,
              required String scheduleId,
              required String runId,
              required bool succeeded,
            }) => terminalizeScheduledRunRow(
              persisted: persisted,
              recorder: recorder,
              sessionId: sessionId,
              scheduleId: scheduleId,
              runId: runId,
              succeeded: succeeded,
            ),
      );
      realDelivery = BackgroundResultDeliveryService(
        repository: () => persisted.backgroundTasks,
        serializeOperation: _direct,
        runnerFor: (_) => fresh,
        activeRunnerFor: (_) => turnActive ? activeQueue : null,
        isSessionBusy: (_) => turnActive,
        isCompacting: (_) => false,
        hasQueued: (_) => false,
        drainQueue: (_) {},
        startWake: (session, wakeId, attribution) async {
          wakes.add(wakeId);
        },
        retryAfterCompaction: (_, _) {},
        onScheduledRunClose:
            ({
              required String sessionId,
              required String scheduleId,
              required String runId,
              required ScheduledRunCloseReason reason,
              String? activeTurnRunId,
            }) => producer.closeScheduledRun(
              sessionId: sessionId,
              scheduleId: scheduleId,
              runId: runId,
              reason: reason,
              activeTurnRunId: activeTurnRunId,
            ),
      );
    });

    test('quick command ends during its own turn: decided at that end', () async {
      startTurn(scheduled);
      turnActive = true;
      insertTask('task-x', attribution: scheduled);
      realDelivery.onTaskSettled(
        task('task-x', attribution: scheduled),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await realDelivery.retry(sessionId);
      await activeQueue.flushPendingMachineEntries();

      expect(kinds(), isEmpty, reason: 'covered must defer to the own turn');
      expect(status(), ScheduledTaskRunStatus.running);

      endTurn(scheduled, WorkNotificationOutcome.completed);
      expect(kinds(), ['scheduled_result']);
      expect(status(), ScheduledTaskRunStatus.succeeded);
    });

    test('first command stopped while second runs: one at the real end', () async {
      startTurn(scheduled);
      turnActive = true;
      insertTask(
        'task-1',
        status: BackgroundToolTaskStatus.cancelled,
        cancelReason: 'userStop',
        attribution: scheduled,
      );
      insertTask('task-2', attribution: scheduled);
      final stopped = task('task-1', attribution: scheduled);
      await stopped.cancellationScope.cancel(
        reason: RunCancellationReason.userStop,
      );
      realDelivery.onTaskSettled(
        stopped,
        ToolExecutionResult.text('cancelled', isError: true),
        BackgroundToolTaskStatus.cancelled,
      );
      await realDelivery.retry(sessionId);
      await activeQueue.flushPendingMachineEntries();

      expect(kinds(), isEmpty, reason: 'task-2 still open defers');
      expect(status(), ScheduledTaskRunStatus.running);
      endTurn(scheduled, WorkNotificationOutcome.completed);
      expect(kinds(), isEmpty, reason: 'own turn end still defers to task-2');

      turnActive = false;
      realDelivery.onTaskSettled(
        task('task-2', attribution: scheduled),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await realDelivery.retry(sessionId);
      expect(wakes, ['background-wake:task-2']);
      expect(kinds(), isEmpty, reason: 'wake-carried run waits for its turn');

      startTurn(scheduled);
      endTurn(scheduled, WorkNotificationOutcome.completed);
      expect(kinds(), ['scheduled_result']);
      expect(status(), ScheduledTaskRunStatus.succeeded);
    });

    for (final finishedFirst in [true, false]) {
      test(
        'idle batch finished + user-stopped, ${finishedFirst ? 'finished' : 'stopped'} first: one notification at wake end',
        () async {
          insertTask('task-f', attribution: scheduled);
          insertTask(
            'task-s',
            status: BackgroundToolTaskStatus.cancelled,
            cancelReason: 'userStop',
            attribution: scheduled,
          );
          final stopped = task('task-s', attribution: scheduled);
          await stopped.cancellationScope.cancel(
            reason: RunCancellationReason.userStop,
          );
          void settleFinished() => realDelivery.onTaskSettled(
            task('task-f', attribution: scheduled),
            ToolExecutionResult.text('done'),
            BackgroundToolTaskStatus.done,
          );
          void settleStopped() => realDelivery.onTaskSettled(
            stopped,
            ToolExecutionResult.text('cancelled', isError: true),
            BackgroundToolTaskStatus.cancelled,
          );
          if (finishedFirst) {
            settleFinished();
            settleStopped();
          } else {
            settleStopped();
            settleFinished();
          }
          await realDelivery.retry(sessionId);

          expect(wakes, ['background-wake:task-f']);
          expect(
            kinds(),
            isEmpty,
            reason: 'the wake-carried run must survive the batch',
          );
          expect(status(), ScheduledTaskRunStatus.running);

          startTurn(scheduled);
          endTurn(scheduled, WorkNotificationOutcome.completed);
          expect(kinds(), ['scheduled_result']);
          expect(status(), ScheduledTaskRunStatus.succeeded);
        },
      );
    }

    test('Stop on the wake turn closes the run, no notification', () async {
      insertTask('task-x', attribution: scheduled);
      realDelivery.onTaskSettled(
        task('task-x', attribution: scheduled),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await realDelivery.retry(sessionId);
      expect(wakes, ['background-wake:task-x']);

      startTurn(scheduled);
      endTurn(scheduled, WorkNotificationOutcome.stopped);
      expect(kinds(), isEmpty);
      expect(status(), ScheduledTaskRunStatus.succeeded);
    });

    test('covered by a user message closes silently', () async {
      startTurn(WorkNotificationAttribution.user);
      turnActive = true;
      insertTask('task-x', attribution: scheduled);
      realDelivery.onTaskSettled(
        task('task-x', attribution: scheduled),
        ToolExecutionResult.text('done'),
        BackgroundToolTaskStatus.done,
      );
      await realDelivery.retry(sessionId);
      await activeQueue.flushPendingMachineEntries();

      expect(kinds(), isEmpty);
      expect(status(), ScheduledTaskRunStatus.succeeded);
    });
  });

  test('a background task stopped by the user requests no done notification', () async {
    insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
    delivery.onTaskSettled(
      await userStoppedTask('task-stopped'),
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
      BackgroundToolTaskStatus.cancelled,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(settledNotifications, isEmpty);
  });

  for (final reason in [
    RunCancellationReason.assistantStop,
    RunCancellationReason.userStop,
  ]) {
    test('${reason.name} names the stopper in the second entry', () async {
      insertTask('task-stopped', status: BackgroundToolTaskStatus.cancelled);
      final stopped = task('task-stopped');
      await stopped.cancellationScope.cancel(reason: reason);
      delivery.onTaskSettled(
        stopped,
        ToolExecutionResult.text(
          reason == RunCancellationReason.assistantStop
              ? 'Command stopped by the assistant.'
              : 'Command cancelled by user.',
          isError: true,
        ),
        BackgroundToolTaskStatus.cancelled,
      );

      await delivery.retry(sessionId);

      expect(fresh.rows, hasLength(1));
      expect(
        fresh.rows.single.content,
        contains(
          reason == RunCancellationReason.assistantStop
              ? 'cancelled by the assistant'
              : 'cancelled by the user',
        ),
      );
    });
  }
}
