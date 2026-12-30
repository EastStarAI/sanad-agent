import 'dart:async';

import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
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
      sessionOrigin: (_) => originForBackground ? origin : null,
    );
  }

  final Set<String> notificationsOff;
  final List<NotificationInstructionMessage> instructions = [];
  final List<_RecordingTimer> timers = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final Map<String, String> sessionTitles = {'session-1': 'Fix the build'};

  bool busy = false;
  bool queued = false;
  bool runningBackgroundTasks = false;
  bool pendingDelivery = false;
  bool originForBackground = true;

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
}
