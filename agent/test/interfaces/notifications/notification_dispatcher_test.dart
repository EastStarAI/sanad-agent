import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:test/test.dart';

const _desktopInstance = '11111111-1111-4111-8111-111111111111';
const _phoneInstance = '22222222-2222-4222-8222-222222222222';

/// A timer the test owns, so no case waits for the escalation window.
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

  void fireAll() {
    for (final timer in List<_RecordingTimer>.from(started)) {
      fire(timer);
    }
  }
}

final class _Presence implements NotificationTargetPresence {
  _Presence([Set<String> attached = const {}]) : attached = {...attached};

  final Set<String> attached;

  @override
  bool isInstanceAttached(String clientInstanceId) =>
      attached.contains(clientInstanceId.toLowerCase());
}

final class _Harness {
  _Harness({
    Set<String> attached = const {_desktopInstance},
    Set<String>? notificationsOff,
    bool Function(String sessionId, String requestId)? isRequestOpen,
  }) : notificationsOff = {...?notificationsOff} {
    presence = _Presence(attached);
    profiles.register(clientInstanceId: _desktopInstance);
    profiles.register(clientInstanceId: _phoneInstance);
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: presence,
      profiles: profiles,
      sessionTitle: (sessionId) => sessionTitles[sessionId],
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 11, 13, 10),
      escalationDelay: NotificationDispatcher.defaultEscalationDelay,
      notificationsEnabled: (sessionId) =>
          !this.notificationsOff.contains(sessionId),
      isRequestOpen: isRequestOpen,
    );
  }

  /// Conversations whose per-conversation switch is off, standing in for the
  /// durable session metadata the production read hook consults.
  final Set<String> notificationsOff;

  final List<NotificationInstructionMessage> instructions = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final Map<String, String> sessionTitles = {'session-1': 'Fix the build'};
  final _Timers timers = _Timers();
  late final _Presence presence;
  late final NotificationDispatcher dispatcher;

  static const origin = OriginContext(
    platformFamily: PlatformFamily.sanadClient,
    transport: PlatformTransport.local,
    platformId: 'local-daemon',
    sessionId: 'session-1',
    clientInstanceId: _desktopInstance,
  );

  List<NotificationInstructionMessage> get dispatches => instructions
      .where((i) => i.eventType == 'notification.dispatch')
      .toList(growable: false);

  List<NotificationInstructionMessage> get withdrawals => instructions
      .where((i) => i.eventType == 'notification.withdraw')
      .toList(growable: false);

  Map<String, dynamic> notificationOf(NotificationInstructionMessage message) =>
      message.payload[NotificationWire.payloadKey] as Map<String, dynamic>;
}

NotificationAsk _ask({
  String requestId = 'request-1',
  String sessionId = 'session-1',
  NotificationKind kind = NotificationKind.permissionRequest,
  String excerpt = 'shell_execute: git status',
}) => NotificationAsk(
  sessionId: sessionId,
  requestId: requestId,
  eventId: 'evt-$requestId',
  kind: kind,
  excerpt: excerpt,
);

void main() {
  group('origin-first dispatch', () {
    test('a reachable origin is dispatched once and arms one timer', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, hasLength(1));
      final notification = harness.notificationOf(harness.dispatches.single);
      expect(notification['step'], 'origin');
      expect((notification['target'] as Map)['scope'], 'client_instance');
      expect(
        (notification['target'] as Map)['client_instance_id'],
        _desktopInstance,
      );
      expect(harness.timers.started, hasLength(1));
      expect(harness.timers.started.single.delay, const Duration(seconds: 90));
      expect(
        harness.dispatcher.isEscalationArmed(
          sessionId: 'session-1',
          requestId: 'request-1',
        ),
        isTrue,
      );
    });

    test('an unreachable origin reaches the account immediately', () {
      final harness = _Harness(attached: {_phoneInstance});
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, hasLength(1));
      final notification = harness.notificationOf(harness.dispatches.single);
      expect(notification['step'], 'immediate');
      expect((notification['target'] as Map)['scope'], 'account');
      expect(harness.timers.started, isEmpty);
    });

    test('a missing origin reaches the account immediately', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask());

      expect(harness.dispatches, hasLength(1));
      expect(
        harness.notificationOf(harness.dispatches.single)['step'],
        'immediate',
      );
      expect(harness.timers.started, isEmpty);
    });

    test('a CLI origin reaches the account immediately', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(
        ask: _ask(),
        origin: const OriginContext(
          platformFamily: PlatformFamily.cli,
          transport: PlatformTransport.cli,
          clientInstanceId: _desktopInstance,
        ),
      );

      expect(
        harness.notificationOf(harness.dispatches.single)['step'],
        'immediate',
      );
      expect(harness.timers.started, isEmpty);
    });
  });

  group('escalation timer', () {
    test('the 90-second expiry names the other known device exactly once', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      harness.timers.fireAll();
      harness.timers.fireAll();

      expect(harness.dispatches, hasLength(2));
      expect(
        harness.notificationOf(harness.dispatches.last)['step'],
        'escalation',
      );
      expect(
        harness.notificationOf(harness.dispatches.last)['target'],
        {'scope': 'client_instance', 'client_instance_id': _phoneInstance},
      );
      // The timer never arms a second window for the same ask.
      expect(harness.timers.started, hasLength(1));
    });

    test('an immediate fan-out never arms a timer to escalate again', () {
      final harness = _Harness(attached: {_phoneInstance});
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.timers.fireAll();

      expect(harness.dispatches, hasLength(1));
      expect(harness.timers.started, isEmpty);
    });

    test('duplicate creation is a no-op, so one ask keeps one timer', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, hasLength(1));
      expect(harness.timers.started, hasLength(1));
      expect(harness.dispatcher.pendingCount, 1);
    });

    test('two asks of one session each own one timer', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.dispatcher.onAskCreated(
        ask: _ask(requestId: 'request-2'),
        origin: _Harness.origin,
      );

      expect(harness.timers.started, hasLength(2));
      expect(harness.dispatcher.pendingCount, 2);
    });

    test('opening the conversation cancels a result but never an ask', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.dispatcher.onResultCreated(
        result: _ask(requestId: 'result-1', kind: NotificationKind.completed),
        origin: _Harness.origin,
      );
      expect(harness.timers.started, hasLength(2));

      harness.dispatcher.onConversationOpened('session-1');

      expect(harness.timers.started.first.cancelled, isFalse);
      expect(harness.timers.started.last.cancelled, isTrue);
      expect(harness.dispatcher.pendingCount, 1);
      expect(harness.withdrawals, hasLength(1));
      // The ask still escalates if nobody answers it.
      harness.timers.fireAll();
      expect(harness.dispatches, hasLength(3));
      expect(
        harness.notificationOf(harness.dispatches.last)['step'],
        'escalation',
      );
    });

    test('the origin step and the escalation keep one ask identity', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.timers.fireAll();

      // A Client dedupes and replaces by this identity, and the device that
      // ignored the origin step only presents the escalation when the two match.
      expect(
        harness.dispatches
            .map((dispatch) => harness.notificationOf(dispatch)['event_id'])
            .toSet(),
        {'evt-request-1'},
      );
      expect(
        harness.dispatches
            .map((dispatch) => harness.notificationOf(dispatch)['step'])
            .toList(),
        ['origin', 'escalation'],
      );
    });
  });

  group('resolution and cancellation', () {
    test('resolution 10 seconds in prevents the fan-out and withdraws', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      harness.dispatcher.onAskResolved(
        sessionId: 'session-1',
        requestId: 'request-1',
        reason: NotificationWithdrawReason.resolved,
      );
      harness.timers.fireAll();

      expect(harness.dispatches, hasLength(1));
      expect(harness.timers.started.single.cancelled, isTrue);
      expect(harness.withdrawals, hasLength(1));
      expect(
        harness.notificationOf(harness.withdrawals.single)['reason'],
        NotificationWithdrawReason.resolved,
      );
      expect(harness.dispatcher.pendingCount, 0);
    });

    test(
      'resolution after the fan-out withdraws once and never re-notifies',
      () {
        final harness = _Harness();
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
        harness.timers.fireAll();

        harness.dispatcher.onAskResolved(
          sessionId: 'session-1',
          requestId: 'request-1',
          reason: NotificationWithdrawReason.alreadyResolved,
        );
        harness.dispatcher.onAskResolved(
          sessionId: 'session-1',
          requestId: 'request-1',
          reason: NotificationWithdrawReason.alreadyResolved,
        );

        expect(harness.dispatches, hasLength(2));
        expect(harness.withdrawals, hasLength(1));
      },
    );

    test('no notification is created for a key that is already resolved', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.dispatcher.onAskResolved(
        sessionId: 'session-1',
        requestId: 'request-1',
        reason: NotificationWithdrawReason.resolved,
      );
      final dispatchesBefore = harness.dispatches.length;

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, hasLength(dispatchesBefore));
      expect(harness.timers.started, hasLength(1));
    });

    test(
      'a terminal session state withdraws every live ask of the session',
      () {
        final harness = _Harness();
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
        harness.dispatcher.onAskCreated(
          ask: _ask(requestId: 'request-2'),
          origin: _Harness.origin,
        );
        harness.dispatcher.onAskCreated(
          ask: _ask(requestId: 'request-3', sessionId: 'session-2'),
          origin: _Harness.origin,
        );

        harness.dispatcher.onSessionTerminal('session-1');

        expect(harness.withdrawals, hasLength(2));
        for (final withdrawal in harness.withdrawals) {
          expect(
            harness.notificationOf(withdrawal)['reason'],
            NotificationWithdrawReason.sessionTerminal,
          );
          expect(withdrawal.sessionId, 'session-1');
        }
        expect(harness.dispatcher.pendingCount, 1);
        for (final timer in harness.timers.started.take(2)) {
          expect(timer.cancelled, isTrue);
        }
      },
    );

    test(
      'a terminal session state keeps an open request and withdraws it once closed',
      () {
        final openRequests = {'request-1'};
        final harness = _Harness(
          isRequestOpen: (sessionId, requestId) =>
              sessionId == 'session-1' && openRequests.contains(requestId),
        );
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
        harness.dispatcher.onAskCreated(
          ask: _ask(requestId: 'request-2'),
          origin: _Harness.origin,
        );
        harness.dispatcher.onAskCreated(
          ask: _ask(requestId: 'request-3', sessionId: 'session-2'),
          origin: _Harness.origin,
        );

        harness.dispatcher.onSessionTerminal('session-1');

        expect(
          harness.withdrawals.map(
            (withdrawal) =>
                harness.notificationOf(withdrawal)['request_id'],
          ),
          ['request-2'],
        );
        expect(
          harness.notificationOf(harness.withdrawals.single)['reason'],
          NotificationWithdrawReason.sessionTerminal,
        );
        expect(harness.dispatcher.pendingCount, 2);
        expect(harness.timers.started[0].cancelled, isFalse);
        expect(harness.timers.started[1].cancelled, isTrue);
        expect(
          harness.dispatcher.isEscalationArmed(
            sessionId: 'session-1',
            requestId: 'request-1',
          ),
          isTrue,
        );

        // The request ends (answer, cancel, timeout, or deletion) and a later
        // terminal state withdraws it once.
        openRequests.remove('request-1');
        harness.dispatcher.onSessionTerminal('session-1');
        harness.dispatcher.onSessionTerminal('session-1');

        expect(harness.withdrawals, hasLength(2));
        expect(
          harness.notificationOf(harness.withdrawals.last)['request_id'],
          'request-1',
        );
        expect(harness.timers.started[0].cancelled, isTrue);
        expect(harness.dispatcher.pendingCount, 1);
      },
    );

    test(
      'a failing open-request lookup keeps the ask instead of breaking the listener',
      () {
        final records = <LogRecord>[];
        final root = Logger.root;
        final previousLevel = root.level;
        root.level = Level.WARNING;
        final subscription = root.onRecord.listen(records.add);
        addTearDown(() {
          subscription.cancel();
          root.level = previousLevel;
        });
        final harness = _Harness(
          isRequestOpen: (_, _) => throw StateError('database closed'),
        );
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

        harness.dispatcher.onSessionTerminal('session-1');

        expect(harness.withdrawals, isEmpty);
        expect(harness.dispatcher.pendingCount, 1);
        expect(harness.timers.started.single.cancelled, isFalse);
        expect(
          records
              .where(
                (record) =>
                    record.loggerName == 'NotificationDispatcher' &&
                    record.level >= Level.WARNING,
              )
              .toList(),
          hasLength(1),
        );
      },
    );

    test(
      'turning notifications off withdraws even an open request',
      () {
        final harness = _Harness(isRequestOpen: (_, _) => true);
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
        final durable = _ask(requestId: 'request-restart');

        harness.dispatcher.onNotificationsDisabled(
          'session-1',
          unresolvedAsks: [durable],
        );

        expect(harness.withdrawals, hasLength(2));
        for (final withdrawal in harness.withdrawals) {
          expect(
            harness.notificationOf(withdrawal)['reason'],
            NotificationWithdrawReason.notificationsDisabled,
          );
        }
      },
    );

    test(
      'a terminal state keeps an open durable ask and withdraws a closed one',
      () {
        final openRequests = {'request-open'};
        final harness = _Harness(
          isRequestOpen: (_, requestId) => openRequests.contains(requestId),
        );
        final open = _ask(requestId: 'request-open');
        final closed = _ask(requestId: 'request-closed');

        harness.dispatcher.onSessionTerminal(
          'session-1',
          unresolvedAsks: [open, closed],
        );

        expect(
          harness.withdrawals.map(
            (withdrawal) => harness.notificationOf(withdrawal)['request_id'],
          ),
          ['request-closed'],
        );
        expect(
          harness.notificationOf(harness.withdrawals.single)['reason'],
          NotificationWithdrawReason.sessionTerminal,
        );
      },
    );

    test(
      'dispose withdraws what is still tracked and cancels the timers',
      () async {
        final harness = _Harness();
        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

        await harness.dispatcher.dispose();

        expect(harness.withdrawals, hasLength(1));
        expect(
          harness.notificationOf(harness.withdrawals.single)['reason'],
          NotificationWithdrawReason.disposed,
        );
        expect(harness.timers.started.single.cancelled, isTrue);
        expect(harness.dispatcher.pendingCount, 0);
      },
    );
  });

  group('copy, target and failure containment', () {
    test(
      'a registered Arabic locale renders Arabic with the title untouched',
      () {
        final harness = _Harness();
        harness.profiles.register(
          clientInstanceId: _desktopInstance,
          locale: 'ar',
        );

        harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

        final notification = harness.notificationOf(harness.dispatches.single);
        expect(notification['locale'], 'ar');
        expect(notification['title'], 'Fix the build');
        expect(notification['body'], contains('مطلوب موافقة'));
        final actions = notification['actions'] as List;
        expect((actions.first as Map)['label'], 'اسمح مرة واحدة');
      },
    );

    test('an unregistered locale falls back to English', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      final notification = harness.notificationOf(harness.dispatches.single);
      expect(notification['locale'], 'en');
      expect(notification['title'], 'Fix the build');
    });

    test('the session title is resolved when the ask carries none', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(
        ask: NotificationAsk(
          sessionId: 'session-1',
          requestId: 'request-1',
          eventId: 'evt-1',
          kind: NotificationKind.userQuestion,
          excerpt: 'Which database?',
        ),
        origin: _Harness.origin,
      );

      expect(
        harness.notificationOf(harness.dispatches.single)['title'],
        'Fix the build',
      );
    });

    test('a removed Client-owned kind is never dispatched by the Agent', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(
        ask: _ask(kind: NotificationKind('connection_lost')),
        origin: _Harness.origin,
      );

      expect(harness.instructions, isEmpty);
      expect(harness.dispatcher.pendingCount, 0);
    });

    test('a throwing sink never reaches the ask and never leaks payload', () {
      var calls = 0;
      final dispatcher = NotificationDispatcher(
        sink: (_) {
          calls += 1;
          throw StateError('transport down');
        },
        presence: _Presence({_desktopInstance}),
        profiles: ClientInstanceProfiles(),
      );

      // The dispatch is attempted and contained; the waiter keeps its ask.
      expect(
        () => dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin),
        returnsNormally,
      );
      expect(calls, 1);
      expect(dispatcher.pendingCount, 1);
    });
  });

  group('per-device preferences at dispatch', () {
    test('a device that muted the kind is not sent the origin dispatch', () {
      final harness = _Harness();
      harness.profiles.register(
        clientInstanceId: _desktopInstance,
        notifications: const {
          'kinds': {'permission_request': 'off'},
        },
      );

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, isEmpty);
      expect(
        harness.dispatcher.isEscalationArmed(
          sessionId: 'session-1',
          requestId: 'request-1',
        ),
        isTrue,
        reason: 'the escalation still runs, and the other devices keep the default',
      );

      harness.timers.fireAll();
      expect(harness.dispatches, hasLength(1));
      expect(
        harness.notificationOf(harness.dispatches.single)['target'],
        {'scope': 'client_instance', 'client_instance_id': _phoneInstance},
      );
    });

    test('a muted origin never suppresses the ask for the other devices', () {
      final harness = _Harness(attached: {_desktopInstance, _phoneInstance});
      harness.profiles.register(
        clientInstanceId: _desktopInstance,
        notifications: const {
          'enabled': false,
        },
      );

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, isEmpty);
      harness.timers.fireAll();
      expect(harness.dispatches, hasLength(1), reason: 'the other device still gets the step');
      expect(
        harness.notificationOf(harness.dispatches.single)['target'],
        {'scope': 'client_instance', 'client_instance_id': _phoneInstance},
      );
    });

    test('a lowered urgency rides the dispatch the Agent publishes', () {
      final harness = _Harness();
      harness.profiles.register(
        clientInstanceId: _desktopInstance,
        notifications: const {
          'kinds': {'permission_request': 'normal'},
        },
      );

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      final notification = harness.notificationOf(harness.dispatches.single);
      expect(notification['urgency'], 'normal');
      expect(
        (notification['platform_hints'] as Map)['android_channel_id'],
        'sanad_permission_request_normal',
        reason: 'a lowered urgency picks the quieter channel instead of the default one',
      );
    });

    test('a declaration for another device does not change this one', () {
      final harness = _Harness(attached: {_desktopInstance});
      harness.profiles.register(
        clientInstanceId: _phoneInstance,
        notifications: const {
          'kinds': {'permission_request': 'off'},
        },
      );

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.dispatches, hasLength(1));
      expect(harness.notificationOf(harness.dispatches.single)['urgency'], 'high');
    });

    test('a restarted dispatcher still withdraws an unresolved ask by derived id', () {
      final before = _Harness();
      final ask = NotificationAsk.fromSuspension(
        sessionId: 'session-1',
        requestId: 'request-restart',
        eventId: NotificationAsk.eventIdFor('session-1', 'request-restart'),
        kind: NotificationKind.permissionRequest,
        payload: const {'tool_name': 'shell_execute'},
      );
      before.dispatcher.onAskCreated(ask: ask, origin: _Harness.origin);
      final dispatchedEventId = before.notificationOf(before.dispatches.single)['event_id'];

      final afterRestart = _Harness();
      afterRestart.dispatcher.onAskResolved(
        sessionId: 'session-1',
        requestId: 'request-restart',
        reason: NotificationWithdrawReason.resolved,
      );
      afterRestart.dispatcher.onAskResolved(
        sessionId: 'session-1',
        requestId: 'request-restart',
        reason: NotificationWithdrawReason.alreadyResolved,
      );

      expect(afterRestart.withdrawals, hasLength(1));
      final withdrawn = afterRestart.notificationOf(afterRestart.withdrawals.single);
      expect(withdrawn['event_id'], dispatchedEventId);
      expect(withdrawn['request_id'], 'request-restart');
      expect(withdrawn['reason'], NotificationWithdrawReason.resolved);
    });
  });

  group('per-conversation switch', () {
    test('absent metadata means on and only an explicit false is off', () {
      expect(sessionNotificationsEnabled(null), isTrue);
      expect(sessionNotificationsEnabled(const <String, dynamic>{}), isTrue);
      expect(
        sessionNotificationsEnabled(const <String, dynamic>{
          notificationsEnabledMetadataKey: true,
        }),
        isTrue,
      );
      expect(
        sessionNotificationsEnabled(const <String, dynamic>{
          notificationsEnabledMetadataKey: false,
        }),
        isFalse,
      );
    });

    test('off dispatches nothing and arms no timer', () {
      final harness = _Harness(notificationsOff: {'session-1'});

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(harness.instructions, isEmpty);
      expect(harness.timers.started, isEmpty);
      expect(harness.dispatcher.pendingCount, 0);
    });

    test('off withdraws the ask already shown and cancels its timer', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.notificationsOff.add('session-1');

      harness.dispatcher.onNotificationsDisabled('session-1');

      expect(harness.withdrawals, hasLength(1));
      expect(
        harness.notificationOf(harness.withdrawals.single)['reason'],
        NotificationWithdrawReason.notificationsDisabled,
      );
      expect(harness.timers.started.single.cancelled, isTrue);
      expect(harness.dispatcher.pendingCount, 0);
    });

    test('turning back on does not send the old ask again', () {
      final harness = _Harness();
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.notificationsOff.add('session-1');
      harness.dispatcher.onNotificationsDisabled('session-1');
      harness.notificationsOff.remove('session-1');

      // Neither the switch turning on nor a late duplicate of the same ask may
      // resurrect a withdrawn notification.
      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.timers.fireAll();

      expect(harness.dispatches, hasLength(1));
      expect(harness.withdrawals, hasLength(1));
    });

    test('a restarted dispatcher withdraws a durable ask on switch off', () {
      final harness = _Harness();
      final durable = NotificationAsk(
        sessionId: 'session-1',
        requestId: 'request-restart',
        eventId: NotificationAsk.eventIdFor('session-1', 'request-restart'),
        kind: NotificationKind.permissionRequest,
        excerpt: '',
      );

      // A restarted process remembers no ask, so the switch derives what was
      // shown from durable storage and hands it to the withdrawal.
      harness.dispatcher.onNotificationsDisabled(
        'session-1',
        unresolvedAsks: [durable],
      );
      harness.dispatcher.onNotificationsDisabled(
        'session-1',
        unresolvedAsks: [durable],
      );

      expect(harness.withdrawals, hasLength(1));
      final withdrawal = harness.notificationOf(harness.withdrawals.single);
      expect(withdrawal['event_id'], durable.eventId);
      expect(withdrawal['request_id'], 'request-restart');
      expect(
        withdrawal['reason'],
        NotificationWithdrawReason.notificationsDisabled,
      );
    });

    test('a failing switch read never reaches the ask flow', () {
      final instructions = <NotificationInstructionMessage>[];
      final dispatcher = NotificationDispatcher(
        sink: instructions.add,
        presence: _Presence({_desktopInstance}),
        profiles: ClientInstanceProfiles(),
        timerFactory: _Timers().create,
        notificationsEnabled: (sessionId) => throw StateError('metadata read'),
      );

      dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);

      expect(instructions, isEmpty);
      expect(dispatcher.pendingCount, 0);
    });

    test('off in one conversation leaves another conversation notifying', () {
      final harness = _Harness(notificationsOff: {'session-1'});

      harness.dispatcher.onAskCreated(ask: _ask(), origin: _Harness.origin);
      harness.dispatcher.onAskCreated(
        ask: _ask(requestId: 'request-2', sessionId: 'session-2'),
        origin: _Harness.origin,
      );

      expect(harness.dispatches, hasLength(1));
      expect(harness.dispatches.single.sessionId, 'session-2');
    });
  });

  group('default-off kinds reach only explicitly opted-in devices', () {
    void optIn(_Harness harness, String instanceId) {
      harness.profiles.register(
        clientInstanceId: instanceId,
        notifications: const {
          'kinds': {'background_task_done': 'on'},
        },
      );
    }

    String? targetOf(_Harness harness, int index) =>
        (harness.notificationOf(harness.dispatches[index])['target']
            as Map)['client_instance_id'] as String?;

    test('the escalation never re-alerts the already alerted opted-in origin', () {
      final harness = _Harness(
        attached: {_desktopInstance, _phoneInstance},
      );
      optIn(harness, _desktopInstance);
      // The phone is registered but never chose this kind.
      harness.profiles.register(clientInstanceId: _phoneInstance);

      harness.dispatcher.onAskCreated(
        ask: _ask(kind: NotificationKind.backgroundTaskDone),
        origin: _Harness.origin,
      );

      expect(harness.dispatches, hasLength(1));
      expect(targetOf(harness, 0), _desktopInstance);

      harness.timers.fireAll();

      expect(
        harness.dispatches,
        hasLength(1),
        reason: 'the alerted device is never named again',
      );
    });

    test('the escalation reaches only an opted-in device that was not alerted', () {
      final harness = _Harness(
        attached: {_desktopInstance, _phoneInstance},
      );
      optIn(harness, _desktopInstance);
      optIn(harness, _phoneInstance);

      harness.dispatcher.onAskCreated(
        ask: _ask(kind: NotificationKind.backgroundTaskDone),
        origin: _Harness.origin,
      );
      expect(targetOf(harness, 0), _desktopInstance);

      harness.timers.fireAll();

      expect(harness.dispatches, hasLength(2));
      expect(targetOf(harness, 1), _phoneInstance);
    });

    test('non-opted-in origin falls to the opted-in set at the first step', () {
      final harness = _Harness(
        attached: {_desktopInstance, _phoneInstance},
      );
      harness.profiles.register(clientInstanceId: _desktopInstance);
      optIn(harness, _phoneInstance);

      harness.dispatcher.onAskCreated(
        ask: _ask(kind: NotificationKind.backgroundTaskDone),
        origin: _Harness.origin,
      );

      expect(harness.dispatches, hasLength(1));
      expect(targetOf(harness, 0), _phoneInstance);
      // No account-wide timer may follow either.
      harness.timers.fireAll();
      expect(harness.dispatches, hasLength(1));
    });

    test('without an origin only opted-in instances are addressed', () {
      final harness = _Harness(
        attached: {_desktopInstance, _phoneInstance},
      );
      harness.profiles.register(clientInstanceId: _desktopInstance);
      optIn(harness, _phoneInstance);

      harness.dispatcher.onAskCreated(
        ask: _ask(kind: NotificationKind.backgroundTaskDone),
      );

      expect(harness.dispatches, hasLength(1));
      expect(targetOf(harness, 0), _phoneInstance);
    });
  });
}
