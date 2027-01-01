import 'dart:async';

import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/session_busy_projection.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/scheduling/schedule_run_recorder.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/runtime/pending_permission_entry.dart';
import 'package:sanad_agent/interfaces/runtime/permission_notification_bridge.dart';
import 'package:test/test.dart';

const _desktopInstance = '11111111-1111-4111-8111-111111111111';

final class _RecordingTimer implements NotificationTimer {
  _RecordingTimer(this.delay, this.onFire);

  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;
}

final class _Presence implements NotificationTargetPresence {
  _Presence([Set<String> attached = const {_desktopInstance}])
    : attached = {...attached};

  final Set<String> attached;

  @override
  bool isInstanceAttached(String clientInstanceId) =>
      attached.contains(clientInstanceId.toLowerCase());
}

final class _Harness {
  _Harness({Set<String>? notificationsOff})
    : notificationsOff = {...?notificationsOff} {
    profiles.register(clientInstanceId: _desktopInstance);
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: _Presence(),
      profiles: profiles,
      sessionTitle: (sessionId) => sessionTitles[sessionId],
      timerFactory: (delay, onFire) {
        final timer = _RecordingTimer(delay, onFire);
        timers.add(timer);
        return timer;
      },
      now: () => DateTime.utc(2026, 12, 30, 10),
      notificationsEnabled: (sessionId) =>
          !this.notificationsOff.contains(sessionId),
    );
    producer = WorkNotificationProducer(
      dispatcher: dispatcher,
      hasQueuedEvents: (_) => queued,
      isSessionBusy: (_) => busy,
      hasRunningBackgroundTasks: (_) => runningBackgroundTasks,
      hasPendingBackgroundDelivery: (_) => pendingDelivery,
      hasOpenUserRequest: (sessionId) => openUserRequests.contains(sessionId),
      sessionOrigin: (_) => originForBackground ? origin : null,
      hasOpenRunWork: (sessionId, runId) => openRuns.contains(runId),
      onScheduledRunTerminal:
          ({
            required String sessionId,
            required String scheduleId,
            required String runId,
            required bool succeeded,
          }) {
            terminalizedRuns.add((runId: runId, succeeded: succeeded));
            return terminalizeApplies;
          },
    );
  }

  final Set<String> notificationsOff;
  final List<NotificationInstructionMessage> instructions = [];
  final List<_RecordingTimer> timers = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final Map<String, String> sessionTitles = {'session-1': 'Fix the build'};

  final Set<String> openRuns = {};
  final List<({String runId, bool succeeded})> terminalizedRuns = [];
  bool terminalizeApplies = true;

  bool busy = false;
  bool queued = false;
  bool runningBackgroundTasks = false;
  bool pendingDelivery = false;
  bool originForBackground = true;
  final Set<String> openUserRequests = {};

  static const origin = OriginContext(
    platformFamily: PlatformFamily.sanadClient,
    transport: PlatformTransport.local,
    platformId: 'local-daemon',
    sessionId: 'session-1',
    clientInstanceId: _desktopInstance,
  );

  late final NotificationDispatcher dispatcher;
  late final WorkNotificationProducer producer;

  List<NotificationInstructionMessage> get dispatches => instructions
      .where((i) => i.eventType == 'notification.dispatch')
      .toList(growable: false);

  List<NotificationInstructionMessage> get withdrawals => instructions
      .where((i) => i.eventType == 'notification.withdraw')
      .toList(growable: false);

  List<String> get dispatchedKinds => [
    for (final dispatch in dispatches)
      (dispatch.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>)['kind']
          .toString(),
  ];

  void enableBackgroundTaskDone(String instanceId) {
    profiles.register(
      clientInstanceId: instanceId,
      notifications: const {
        'kinds': {'background_task_done': 'on'},
      },
    );
  }
}

void main() {
  group('ask producers', () {
    test('permission, question, and secret asks notify with the ask kinds', () async {
      final harness = _Harness();
      final bridge = PermissionNotificationBridge(harness.dispatcher);

      for (final entry in <({String toolName, String requestId})>[
        (toolName: 'shell_execute', requestId: 'req-permission'),
        (toolName: 'system_ask_user', requestId: 'req-question'),
        (toolName: 'system_request_secret', requestId: 'req-secret'),
      ]) {
        await bridge.askCreated(
          pending: PendingPermissionEntry(
            completer: Completer<Map<String, dynamic>>(),
            sessionId: 'session-1',
            requestId: entry.requestId,
            toolName: entry.toolName,
            payload: <String, dynamic>{'request_id': entry.requestId},
          ),
          eventId: 'evt-${entry.requestId}',
          origin: _Harness.origin,
        );
      }

      expect(
        harness.dispatchedKinds,
        <String>['permission_request', 'user_question', 'user_question'],
      );
    });
  });

  group('finished-work producer', () {
    test('completed notifies once when the turn ends and nothing continues', () {
      final harness = _Harness();

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );
      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );

      expect(harness.dispatches, hasLength(1));
      expect(harness.dispatchedKinds, <String>['completed']);
      final notification =
          harness.dispatches.single.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>;
      expect(notification['title'], 'Fix the build');
      expect(
        notification['body'],
        'The work finished with nothing left running.',
      );
    });

    test('completed is withheld while queued, running, or pending work continues', () {
      for (final continueWork in <void Function(_Harness)>[
        (h) => h.busy = true,
        (h) => h.queued = true,
        (h) => h.runningBackgroundTasks = true,
        (h) => h.pendingDelivery = true,
      ]) {
        final harness = _Harness();
        continueWork(harness);

        harness.producer.onTurnEnded(
          sessionId: 'session-1',
          requestId: 'turn-1',
          outcome: WorkNotificationOutcome.completed,
          origin: _Harness.origin,
        );

        expect(harness.dispatches, isEmpty);
      }
    });

    test('completed is withheld while an ask of the same conversation is open and returns after the answer', () {
      final harness = _Harness();
      harness.openUserRequests.add('session-1');

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );
      expect(harness.dispatches, isEmpty);

      harness.openUserRequests.remove('session-1');
      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-2',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );
      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('an open ask in another conversation does not withhold completed', () {
      final harness = _Harness();
      harness.openUserRequests.add('session-2');

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );

      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('failed still notifies while an ask of the same conversation is open', () {
      final harness = _Harness();
      harness.openUserRequests.add('session-1');

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.failed,
        origin: _Harness.origin,
      );

      expect(harness.dispatchedKinds, <String>['failed']);
    });

    test('failed notifies after a terminal error or exhausted provider limit', () {
      final harness = _Harness();

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.failed,
        origin: _Harness.origin,
      );

      expect(harness.dispatchedKinds, <String>['failed']);
      final notification =
          harness.dispatches.single.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>;
      expect(notification['title'], 'Fix the build');
      expect(
        notification['body'],
        'The work stopped after an error or reached a provider limit.',
      );
    });

    test('CLI runs and scheduled turns never notify from the shared turn path', () {
      for (final attribution in <WorkNotificationAttribution>[
        WorkNotificationAttribution.cli,
        WorkNotificationAttribution.scheduled(scheduleId: 'sched-1'),
        WorkNotificationAttribution.user.silenced(),
      ]) {
        final harness = _Harness();
        harness.producer.onTurnEnded(
          sessionId: 'session-1',
          requestId: 'turn-1',
          outcome: WorkNotificationOutcome.completed,
          attribution: attribution,
          origin: _Harness.origin,
        );
        expect(harness.dispatches, isEmpty, reason: '$attribution');
      }
    });

    test('a CLI or scheduled origin never announces its settled background task', () {
      for (final attribution in <WorkNotificationAttribution>[
        WorkNotificationAttribution.cli,
        WorkNotificationAttribution.scheduled(scheduleId: 'sched-1'),
        WorkNotificationAttribution.user.silenced(),
      ]) {
        final harness = _Harness()..enableBackgroundTaskDone(_desktopInstance);
        harness.busy = true;
        harness.producer.onBackgroundTaskSettled(
          sessionId: 'session-1',
          taskId: 'task-1',
          attribution: attribution,
        );
        expect(harness.dispatches, isEmpty, reason: '$attribution');
      }
    });

    test('a muted conversation never notifies', () {
      final harness = _Harness(notificationsOff: {'session-1'});

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );

      expect(harness.dispatches, isEmpty);
    });

    group('scheduled decision at turn end (real store)', () {
      late AgentStateDatabase state;
      late PersistedRuntimeStateRepository persisted;
      late ScheduleRunRecorder recorder;
      late _Harness harness;
      late WorkNotificationProducer producer;

      setUp(() {
        state = AgentStateDatabase.inMemory();
        persisted = PersistedRuntimeStateRepository.fromState(state);
        state.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) "
          "VALUES ('session-1', 'gpt-4o', '2026-01-01', '2026-01-01')",
        );
        recorder = ScheduleRunRecorder(db: SessionDB.fromState(state));
        harness = _Harness();
        producer = WorkNotificationProducer(
          dispatcher: harness.dispatcher,
          hasQueuedEvents: (_) => false,
          isSessionBusy: (_) => false,
          hasRunningBackgroundTasks: (_) => false,
          hasPendingBackgroundDelivery: (_) => false,
          hasOpenRunWork: (sessionId, runId) =>
              hasOpenRunWorkFor(persisted.backgroundTasks, sessionId, runId),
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
      });

      tearDown(() => state.dispose());

      String startRun(String runId) {
        recorder.startRun(
          id: runId,
          scheduleId: 'sched-1',
          // Inside the 90-day retention window, or the row is pruned with
          // the write and no decision can ever apply to it.
          runAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
          trigger: ScheduledTaskRunTrigger.scheduled,
        );
        return runId;
      }

      void insertTask(
        String taskId,
        String runId,
        BackgroundToolTaskStatus status,
      ) {
        persisted.backgroundTasks.insertTask(
          BackgroundToolTaskRecord(
            taskId: taskId,
            sessionId: 'session-1',
            toolCallId: 'call-$taskId',
            toolName: 'shell',
            runId: 'turn-run',
            generation: 1,
            status: status,
            attribution: WorkNotificationAttribution.scheduled(
              scheduleId: 'sched-1',
              scheduleRunId: runId,
            ),
            movedAt: DateTime.utc(2026, 1, 2),
            createdAt: DateTime.utc(2026, 1, 2),
            updatedAt: DateTime.utc(2026, 1, 2),
          ),
        );
      }

      void markDelivered(String taskId) {
        persisted.backgroundTasks.transition(
          taskId: taskId,
          to: BackgroundToolTaskStatus.delivered,
          resultMessageId: 'background:$taskId',
        );
      }

      void endTurn(
        String runId, {
        WorkNotificationOutcome outcome = WorkNotificationOutcome.completed,
        WorkNotificationProducer? producerOverride,
      }) {
        (producerOverride ?? producer).onTurnEnded(
          sessionId: 'session-1',
          requestId: runId,
          outcome: outcome,
          attribution: WorkNotificationAttribution.scheduled(
            scheduleId: 'sched-1',
            scheduleRunId: runId,
          ),
          origin: _Harness.origin,
        );
      }

      test('failed command, normal wake reply: one scheduled_result', () {
        startRun('run-1');
        insertTask('task-1', 'run-1', BackgroundToolTaskStatus.error);
        // The wake turn is the last turn carrying the run; delivery already
        // marked the task delivered, so no work of the run is open.
        markDelivered('task-1');
        endTurn('run-1');
        expect(harness.dispatchedKinds, <String>['scheduled_result']);
        expect(
          recorder.scheduleIdOfRun('run-1'),
          'sched-1',
          reason: 'the run row terminalized over the real store',
        );
        endTurn('run-1');
        expect(harness.dispatchedKinds, hasLength(1));
      });

      test('two runs in one conversation decide independently', () {
        startRun('run-1');
        startRun('run-2');
        insertTask('task-1', 'run-1', BackgroundToolTaskStatus.done);
        // Run 1 still has open (undelivered) work: its turn end decides
        // nothing yet, even though the task itself finished.
        endTurn('run-1');
        expect(harness.dispatches, isEmpty);
        // Run 2 has no open work and decides now.
        endTurn('run-2');
        expect(harness.dispatchedKinds, <String>['scheduled_result']);
        // Run 1's task settles; its wake turn decides.
        markDelivered('task-1');
        endTurn('run-1');
        expect(harness.dispatchedKinds, <String>[
          'scheduled_result',
          'scheduled_result',
        ]);
      });

      test('restart between task end and wake: exactly one, then none', () {
        startRun('run-1');
        insertTask('task-1', 'run-1', BackgroundToolTaskStatus.error);
        markDelivered('task-1');
        endTurn('run-1');
        expect(harness.dispatchedKinds, <String>['scheduled_result']);

        // A fresh producer (restarted daemon) over the same store must not
        // announce the already-decided run again.
        final restarted = _Harness();
        final restartedProducer = WorkNotificationProducer(
          dispatcher: restarted.dispatcher,
          hasQueuedEvents: (_) => false,
          isSessionBusy: (_) => false,
          hasRunningBackgroundTasks: (_) => false,
          hasPendingBackgroundDelivery: (_) => false,
          hasOpenRunWork: (sessionId, runId) =>
              hasOpenRunWorkFor(persisted.backgroundTasks, sessionId, runId),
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
        endTurn('run-1', producerOverride: restartedProducer);
        expect(restarted.dispatches, isEmpty);
      });

      test('a stopped last carrying turn closes silently', () {
        startRun('run-1');
        insertTask('task-1', 'run-1', BackgroundToolTaskStatus.done);
        markDelivered('task-1');
        endTurn('run-1', outcome: WorkNotificationOutcome.stopped);
        expect(harness.dispatchedKinds, isEmpty);
        expect(
          SessionDB.fromState(state).scheduledTaskRuns.getRun('run-1')!.status,
          ScheduledTaskRunStatus.succeeded,
          reason: 'stopped closes the row, never leaves it running',
        );
      });

      test('a failed last turn decides failed', () {
        startRun('run-1');
        insertTask('task-1', 'run-1', BackgroundToolTaskStatus.done);
        markDelivered('task-1');
        endTurn('run-1', outcome: WorkNotificationOutcome.failed);
        expect(harness.dispatchedKinds, <String>['failed']);
      });
    });

    test('scheduled runs notify scheduled_result on success and failed on error', () {
      for (final succeeded in <bool>[true, false]) {
        final harness = _Harness();
        harness.producer.onScheduledRunEnded(
          sessionId: 'session-1',
          runId: 'run-1',
          succeeded: succeeded,
        );

        expect(
          harness.dispatchedKinds,
          <String>[succeeded ? 'scheduled_result' : 'failed'],
        );
      }
    });

    test('background task done is off by default and only notifies while work continues', () {
      final off = _Harness();
      off.busy = true;
      off.producer.onBackgroundTaskSettled(
        sessionId: 'session-1',
        taskId: 'task-1',
      );
      expect(off.dispatches, isEmpty);

      final lastUnit = _Harness()..enableBackgroundTaskDone(_desktopInstance);
      lastUnit.producer.onBackgroundTaskSettled(
        sessionId: 'session-1',
        taskId: 'task-1',
      );
      expect(lastUnit.dispatches, isEmpty);

      final continues = _Harness()..enableBackgroundTaskDone(_desktopInstance);
      continues.busy = true;
      continues.producer.onBackgroundTaskSettled(
        sessionId: 'session-1',
        taskId: 'task-1',
      );
      expect(continues.dispatchedKinds, <String>['background_task_done']);
    });

    test('opening the conversation cancels the result timer and withdraws it', () {
      final harness = _Harness();
      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-1',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
      );
      expect(harness.timers, hasLength(1));
      expect(harness.timers.single.cancelled, isFalse);

      harness.dispatcher.onConversationOpened('session-1');

      expect(harness.timers.single.cancelled, isTrue);
      expect(harness.withdrawals, hasLength(1));
      final notification =
          harness.withdrawals.single.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>;
      expect(
        notification['reason'],
        NotificationWithdrawReason.conversationOpened,
      );
      expect(harness.dispatcher.pendingCount, 0);
    });
  });

  // Card 686: a command started (or moved) in the background holds no queue
  // since card 680, but the work has not ended, so the first reply must not
  // raise "work finished"; exactly one completed lands at the real end.
  group('real registry: completed waits for background work (card 686)', () {
    const sessionId = 'session-1';
    late AgentStateDatabase state;
    late SessionBusyProjection busy;
    late ToolBackgroundRegistry registry;
    late _Harness harness;
    late WorkNotificationProducer producer;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      // The durable task row references its session like the scheduled group.
      state.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('session-1', 'gpt-4o', '2026-01-01', '2026-01-01')",
      );
      busy = SessionBusyProjection();
      registry = ToolBackgroundRegistry(
        repository: PersistedRuntimeStateRepository.fromState(
          state,
        ).backgroundTasks,
        busySessions: busy,
        moveAfter: const Duration(minutes: 10),
      );
      harness = _Harness();
      producer = WorkNotificationProducer(
        dispatcher: harness.dispatcher,
        hasQueuedEvents: (_) => false,
        isSessionBusy: (_) => false,
        hasRunningBackgroundTasks: registry.hasRunningTasksFor,
        hasPendingBackgroundDelivery: (_) => false,
      );
    });

    tearDown(() => state.dispose());

    RunCancellationScope scopeFor(String runId) => RunCancellationScope(
      sessionId: sessionId,
      runId: runId,
      workItemId: null,
      generation: 1,
    );

    /// A command that runs until [gate] completes, or its own scope is
    /// cancelled by the user (the x / panel stop).
    Future<ToolExecutionResult> Function(
      RunCancellationScope,
      void Function(Map<String, dynamic>),
    )
    command(Completer<ToolExecutionResult> gate, [Completer<void>? started]) =>
        (scope, _) {
          if (started != null && !started.isCompleted) started.complete();
          scope.register('process', () async {
            if (!gate.isCompleted) {
              gate.complete(
                ToolExecutionResult.text('cancelled while running', isError: true),
              );
            }
          });
          return gate.future;
        };

    Future<({BackgroundToolTask task, Completer<ToolExecutionResult> gate})>
    startInBackground(String callId) async {
      final gate = Completer<ToolExecutionResult>();
      final outcome = await registry.runOrMove(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: callId,
          name: 'shell_execute',
          arguments: const {'background': true},
        ),
        runScope: scopeFor('run-$callId'),
        options: const BackgroundCallArguments(startsInBackground: true),
        run: command(gate),
        onForegroundProgress: (_) {},
      );
      return (task: outcome.moved!, gate: gate);
    }

    void endReply(
      String requestId, {
      WorkNotificationOutcome outcome = WorkNotificationOutcome.completed,
    }) => producer.onTurnEnded(
      sessionId: sessionId,
      requestId: requestId,
      outcome: outcome,
      origin: _Harness.origin,
    );

    Future<void> finish(
      BackgroundToolTask task,
      Completer<ToolExecutionResult> gate,
    ) async {
      gate.complete(ToolExecutionResult.text('done'));
      await task.settled.future;
    }

    test('background: true: no completed at first reply, one at wake', () async {
      final started = await startInBackground('call-bg');

      expect(busy.hasTaskHold(sessionId), isFalse, reason: 'card 680: queue stays free');
      expect(registry.hasRunningTasksFor(sessionId), isTrue);
      endReply('first-reply');
      expect(harness.dispatchedKinds, isEmpty);

      await finish(started.task, started.gate);
      endReply('wake-reply');
      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('moved to background after the wait: same rule', () async {
      final gate = Completer<ToolExecutionResult>();
      final startedSignal = Completer<void>();
      final execution = registry.runOrMove(
        sessionId: sessionId,
        toolCall: ToolCall(id: 'call-moved', name: 'shell_execute', arguments: const {}),
        runScope: scopeFor('run-moved'),
        run: command(gate, startedSignal),
        onForegroundProgress: (_) {},
      );
      await startedSignal.future;
      expect(registry.requestMove(sessionId, 'call-moved'), isTrue);
      final outcome = await execution;

      expect(busy.hasTaskHold(sessionId), isFalse, reason: 'card 680: queue stays free');
      expect(registry.hasRunningTasksFor(sessionId), isTrue);
      endReply('first-reply');
      expect(harness.dispatchedKinds, isEmpty);

      await finish(outcome.moved!, gate);
      endReply('wake-reply');
      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('two commands: one completed only after the last ends', () async {
      final first = await startInBackground('call-one');
      final second = await startInBackground('call-two');
      endReply('first-reply');
      expect(harness.dispatchedKinds, isEmpty);

      await finish(first.task, first.gate);
      endReply('wake-first');
      expect(harness.dispatchedKinds, isEmpty, reason: 'second still runs');

      await finish(second.task, second.gate);
      endReply('wake-second');
      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('user stops the command: no completed from it, next reply notifies', () async {
      final started = await startInBackground('call-stopped');
      endReply('first-reply');
      expect(harness.dispatchedKinds, isEmpty);

      expect(await registry.cancelToolCall(sessionId, 'call-stopped'), isTrue);
      await started.task.settled.future;
      expect(registry.hasRunningTasksFor(sessionId), isFalse);
      endReply('wake-reply', outcome: WorkNotificationOutcome.stopped);
      expect(harness.dispatchedKinds, isEmpty);

      endReply('next-reply');
      expect(harness.dispatchedKinds, <String>['completed']);
    });

    test('a task waiting for the user is not running work', () async {
      final task = registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(id: 'call-card', name: 'system_ask_user', arguments: const {}),
        runId: 'run-card',
        generation: 1,
      );
      registry.markAwaitingUser(task.taskId);

      expect(registry.hasRunningTasksFor(sessionId), isFalse);
      endReply('first-reply');
      expect(harness.dispatchedKinds, <String>['completed']);
    });
  });

  group('result body', () {
    test('a completed reply carries its first plain sentence as the body', () {
      final harness = _Harness();

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-reply',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
        replyText: '# Result\n\nI fixed the **build** and tests pass. More details follow.',
      );

      final notification =
          harness.dispatches.single.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>;
      expect(notification['body'], 'I fixed the build and tests pass.');
    });

    test('a code-only completed reply keeps the fixed fallback body', () {
      final harness = _Harness();

      harness.producer.onTurnEnded(
        sessionId: 'session-1',
        requestId: 'turn-code',
        outcome: WorkNotificationOutcome.completed,
        origin: _Harness.origin,
        replyText: '```dart\nvoid main() {}\n```',
      );

      final notification =
          harness.dispatches.single.payload[NotificationWire.payloadKey]
              as Map<String, dynamic>;
      expect(
        notification['body'],
        'The work finished with nothing left running.',
      );
    });
  });
}
