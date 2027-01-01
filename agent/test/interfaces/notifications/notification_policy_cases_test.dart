import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_policy_constants.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/notification_reply_excerpt.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

const _desktop = '11111111-1111-4111-8111-111111111111';
const _phone = '22222222-2222-4222-8222-222222222222';
const _cloudUnknown = '33333333-3333-4333-8333-333333333333';

final class _Timer implements NotificationTimer {
  _Timer(this.delay, this.onFire);

  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;
}

final class _Timers {
  final List<_Timer> started = [];

  NotificationTimer create(Duration delay, void Function() onFire) {
    final timer = _Timer(delay, onFire);
    started.add(timer);
    return timer;
  }

  List<_Timer> of(Duration delay) =>
      started.where((timer) => timer.delay == delay).toList();

  void fire(_Timer timer) {
    if (timer.cancelled || timer.fired) return;
    timer.fired = true;
    timer.onFire();
  }
}

final class _Presence implements NotificationTargetPresence {
  _Presence([Set<String> attached = const {_desktop}]) : attached = {...attached};

  final Set<String> attached;

  @override
  bool isInstanceAttached(String clientInstanceId) =>
      attached.contains(clientInstanceId.toLowerCase());
}

const _desktopOrigin = OriginContext(
  platformFamily: PlatformFamily.sanadClient,
  transport: PlatformTransport.local,
  platformId: 'local-daemon',
  sessionId: 'session-1',
  clientInstanceId: _desktop,
);

const _phoneOrigin = OriginContext(
  platformFamily: PlatformFamily.sanadClient,
  transport: PlatformTransport.cloud,
  platformId: 'cloud',
  sessionId: 'session-1',
  clientInstanceId: _phone,
);

final class _Harness {
  _Harness({
    Set<String> attached = const {_desktop, _phone},
    Set<String>? registered,
    bool titlePendingValue = false,
    Map<String, String?>? titles,
  }) : titles = titles ?? {'session-1': 'Fix the build'} {
    presence = _Presence(attached);
    dispatcher = NotificationDispatcher(
      sink: (instruction) {
        instructions.add(instruction);
        if (instruction.eventType ==
            CanonicalEventTypes.notificationVisibilityCheck) {
          final queryId = instruction.payload['query_id']?.toString() ?? '';
          for (final id in [_desktop, _phone]) {
            dispatcher.onVisibilityAnswer(
              queryId: queryId,
              clientInstanceId: id,
              seen: false,
            );
          }
        }
      },
      presence: presence,
      profiles: profiles,
      sessionTitle: (sessionId) => this.titles[sessionId],
      titlePending: (_) => titlePendingValue,
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 12, 30, 10),
      notificationsEnabled: (_) => true,
    );
    for (final id in registered ?? {_desktop, _phone}) {
      profiles.registerFromHello({
        'client_instance_id': id,
        'capabilities': const ['notification_policy_v1'],
        'metadata': {'platform_family': id == _desktop ? 'macos' : 'ios'},
      });
    }
  }

  final List<NotificationInstructionMessage> instructions = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final _Timers timers = _Timers();
  final Map<String, String?> titles;
  late final _Presence presence;
  late final NotificationDispatcher dispatcher;

  List<NotificationInstructionMessage> get dispatches => instructions
      .where((item) => item.eventType == 'notification.dispatch')
      .toList(growable: false);

  List<NotificationInstructionMessage> get withdrawals => instructions
      .where((item) => item.eventType == 'notification.withdraw')
      .toList(growable: false);

  Map<String, dynamic> notificationOf(NotificationInstructionMessage message) =>
      message.payload[NotificationWire.payloadKey] as Map<String, dynamic>;

  List<String> get steps => [
    for (final dispatch in dispatches)
      notificationOf(dispatch)['step'].toString(),
  ];

  List<String> get targets => [
    for (final dispatch in dispatches)
      (notificationOf(dispatch)['target'] as Map)['scope'].toString(),
  ];
}

NotificationAsk _result({String requestId = 'result-1'}) => NotificationAsk(
  sessionId: 'session-1',
  requestId: requestId,
  eventId: 'evt-$requestId',
  kind: NotificationKind.completed,
  excerpt: '',
);

NotificationAsk _ask({String requestId = 'ask-1'}) => NotificationAsk(
  sessionId: 'session-1',
  requestId: requestId,
  eventId: 'evt-$requestId',
  kind: NotificationKind.permissionRequest,
  excerpt: 'shell_execute: git status',
);

void main() {
  group('section 6 policy table on the Agent side', () {
    final cases = <({String name, Future<void> Function(_Harness) run, List<String> steps, List<String> targets, int withdrawals})>[
      (
        name: 'watching the reply finish: seen ends it with no escalation',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'result-1',
            seen: true,
            clientInstanceId: _desktop,
          );
          for (final timer in h.timers.started.toList()) {
            h.timers.fire(timer);
          }
        },
        steps: ['origin'],
        targets: ['client_instance'],
        withdrawals: 1,
      ),
      (
        name: 'window minimized or another conversation: first device then others after 90 s',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
        },
        steps: ['origin', 'escalation'],
        targets: ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'conversation open unattended: its device first, others after 90 s',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
        },
        steps: ['origin', 'escalation'],
        targets: ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'conversation open scrolled up: that device first, seen at the end',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'result-1',
            seen: true,
            clientInstanceId: _desktop,
          );
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
        },
        steps: ['origin'],
        targets: ['client_instance'],
        withdrawals: 1,
      ),
      (
        name: 'sent from the phone, watching on the desktop: nothing after seen',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'result-1',
            seen: true,
            clientInstanceId: _desktop,
          );
        },
        steps: ['origin'],
        targets: ['client_instance'],
        withdrawals: 1,
      ),
      (
        name: 'sent from the phone, using another conversation on the desktop: desktop first',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
        },
        steps: ['origin', 'escalation'],
        targets: ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'sent from the phone, idle at the desktop: phone first, desktop after 90 s',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_phone);
          h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
          expect(
            (h.notificationOf(h.dispatches.first)['target'] as Map)['client_instance_id'],
            _phone,
          );
        },
        steps: ['origin', 'escalation'],
        targets: ['client_instance', 'client_instance'],
        withdrawals: 0,
      ),
      (
        name: 'last used device closed or disconnected: all devices at once',
        run: (h) async {
          expect(h.dispatcher.onDeviceUsed(_phone), isTrue);
          h.presence.attached.remove(_phone);
          h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
        },
        steps: ['immediate'],
        targets: ['account'],
        withdrawals: 0,
      ),
      (
        name: 'question seen unanswered then user leaves: first device then others 90 s later',
        run: (h) async {
          h.dispatcher.onDeviceUsed(_desktop);
          h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'ask-1',
            seen: true,
            clientInstanceId: _desktop,
          );
          expect(h.dispatches, hasLength(1), reason: 'seen ask stays silent');
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'ask-1',
            seen: false,
            clientInstanceId: _desktop,
          );
          expect(h.dispatches, hasLength(2), reason: 'leaving notifies first device at once');
          for (final timer in h.timers.of(NotificationPolicyConstants.escalationStep)) {
            h.timers.fire(timer);
          }
          expect(h.timers.started.last.delay, NotificationPolicyConstants.escalationStep);
        },
        steps: ['origin', 'origin', 'escalation'],
        targets: ['client_instance', 'client_instance', 'account'],
        withdrawals: 1,
      ),
    ];

    for (final policyCase in cases) {
      test(policyCase.name, () async {
        final harness = _Harness();
        await policyCase.run(harness);

        expect(harness.steps, policyCase.steps);
        expect(harness.targets, policyCase.targets);
        expect(harness.withdrawals, hasLength(policyCase.withdrawals));
      });
    }
  });

  group('per-item seen reports', () {
    test('a seen result ends and removes the notification everywhere', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'result-1',
        seen: true,
        clientInstanceId: _desktop,
      );

      expect(h.dispatcher.pendingCount, 0);
      expect(h.withdrawals, hasLength(1));
      expect(
        h.notificationOf(h.withdrawals.single)['reason'],
        NotificationWithdrawReason.seen,
      );
      for (final timer in h.timers.started) {
        expect(timer.cancelled, isTrue);
      }
    });

    test('a seen ask holds the timer until the user leaves', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: true,
        clientInstanceId: _desktop,
      );

      expect(h.dispatcher.pendingCount, 1);
      expect(h.withdrawals, hasLength(1));
      expect(
        h.timers.started.every((timer) => timer.cancelled),
        isTrue,
        reason: 'no step may fire while the ask is seen',
      );

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: false,
        clientInstanceId: _desktop,
      );
      expect(h.dispatches, hasLength(2));
      expect(h.steps, ['origin', 'origin']);
      expect(
        h.timers.started.last.delay,
        NotificationPolicyConstants.escalationStep,
      );
    });

    test('two devices seeing one ask resume only after the last leaves', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);
      for (final id in [_desktop, _phone]) {
        h.dispatcher.onItemSeen(
          sessionId: 'session-1',
          requestId: 'ask-1',
          seen: true,
          clientInstanceId: id,
        );
      }
      expect(h.dispatches, hasLength(1));
      expect(h.withdrawals, hasLength(1));

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: false,
        clientInstanceId: _desktop,
      );
      expect(h.dispatches, hasLength(1), reason: 'phone still sees the ask');

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: false,
        clientInstanceId: _phone,
      );
      expect(h.dispatches, hasLength(2));
      expect(
        h.timers.started.last.delay,
        NotificationPolicyConstants.escalationStep,
      );
    });

    test('two devices seeing one ask resume only after the last disconnects', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);
      for (final id in [_desktop, _phone]) {
        h.dispatcher.onItemSeen(
          sessionId: 'session-1',
          requestId: 'ask-1',
          seen: true,
          clientInstanceId: id,
        );
      }

      h.presence.attached.remove(_desktop);
      h.dispatcher.onPresenceChanged();
      expect(h.dispatches, hasLength(1), reason: 'phone is still attached');

      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();
      expect(h.dispatches, hasLength(2));
    });

    test('a seen ask disconnects: user left, normal path starts', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);
      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: true,
        clientInstanceId: _desktop,
      );

      h.presence.attached.remove(_desktop);
      h.dispatcher.onPresenceChanged();

      expect(h.dispatches, hasLength(2));
      expect(h.dispatches.last.payload[NotificationWire.payloadKey]['target'], {
        'scope': 'account',
      });
      expect(h.timers.started.every((timer) => timer.cancelled || timer.delay == NotificationPolicyConstants.escalationStep), isTrue);
    });

    test('one item report leaves the other item untouched', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(requestId: 'ask-1'), origin: _desktopOrigin);
      h.dispatcher.onAskCreated(ask: _ask(requestId: 'ask-2'), origin: _desktopOrigin);

      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: true,
        clientInstanceId: _desktop,
      );

      expect(h.dispatcher.pendingCount, 2);
      expect(h.dispatcher.isEscalationArmed(sessionId: 'session-1', requestId: 'ask-1'), isFalse);
      expect(h.dispatcher.isEscalationArmed(sessionId: 'session-1', requestId: 'ask-2'), isTrue);
    });

    test('an answered ask ends by resolution, cancelling the held state', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _desktopOrigin);
      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: true,
        clientInstanceId: _desktop,
      );

      h.dispatcher.onAskResolved(
        sessionId: 'session-1',
        requestId: 'ask-1',
        reason: NotificationWithdrawReason.resolved,
      );

      expect(h.dispatcher.pendingCount, 0);
      expect(h.timers.started.every((timer) => timer.cancelled), isTrue);
    });
  });

  // Card 1401: a device that was already alerted for an item is never alerted
  // again for it by a lost connection or by the 90-second step, and the step
  // names only the other known devices.
  group('one alert per item and device (card 1401)', () {
    String targetIdOf(_Harness h, int index) =>
        ((h.notificationOf(h.dispatches[index])['target']
            as Map)['client_instance_id'] ?? 'account')
        .toString();

    test('reply: phone detaches after 8 s, nothing more then, desktop at 90 s and not the phone', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
      expect(h.dispatches, hasLength(1));
      expect(targetIdOf(h, 0), _phone);

      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();
      expect(
        h.dispatches,
        hasLength(1),
        reason: 'a lost connection publishes nothing for the item',
      );
      final escalation = h.timers
          .of(NotificationPolicyConstants.escalationStep)
          .single;
      expect(escalation.cancelled, isFalse, reason: 'the step stays armed');

      h.timers.fire(escalation);
      expect(h.steps, ['origin', 'escalation']);
      expect(targetIdOf(h, 1), _desktop);
      expect(
        targetIdOf(h, 1),
        isNot(_phone),
        reason: 'the alerted phone is never named again',
      );
      expect(h.targets, ['client_instance', 'client_instance']);
    });

    test('question: phone detaches after 8 s, nothing more then, desktop at 90 s and not the phone', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _phoneOrigin);
      expect(h.dispatches, hasLength(1));
      expect(targetIdOf(h, 0), _phone);

      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();
      expect(h.dispatches, hasLength(1));

      final escalation = h.timers
          .of(NotificationPolicyConstants.escalationStep)
          .single;
      expect(escalation.cancelled, isFalse);
      h.timers.fire(escalation);
      expect(h.steps, ['origin', 'escalation']);
      expect(targetIdOf(h, 1), _desktop);
      expect(h.targets, ['client_instance', 'client_instance']);
    });

    test('detach before the first step keeps the all-devices-at-once rule', () {
      final h = _Harness(titlePendingValue: true, titles: {'session-1': null});
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
      expect(h.dispatches, isEmpty);

      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();
      h.timers.fire(h.timers.of(NotificationPolicyConstants.titleWait).single);

      expect(h.steps, ['immediate']);
      expect(h.targets, ['account']);
      expect(
        h.timers.of(NotificationPolicyConstants.escalationStep),
        isEmpty,
        reason: 'there is no second step after an all-devices dispatch',
      );
    });

    test('only one device known: the 90 s step names nobody and no account step follows', () {
      final h = _Harness(registered: {_phone});
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      final escalation = h.timers
          .of(NotificationPolicyConstants.escalationStep)
          .single;
      h.timers.fire(escalation);

      expect(h.dispatches, hasLength(1));
      expect(h.targets, ['client_instance']);
      expect(targetIdOf(h, 0), _phone);
    });

    test('desktop first, phone offline: the 90 s step reaches the phone account-wide', () {
      final h = _Harness(attached: {_desktop});
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      expect(targetIdOf(h, 0), _desktop);

      h.timers.fire(
        h.timers.of(NotificationPolicyConstants.escalationStep).single,
      );

      expect(h.steps, ['origin', 'escalation']);
      expect(h.targets, ['client_instance', 'account']);
    });

    test('phone first, desktop connected and tablet offline: both named at 90 s, the phone not', () {
      const tablet = '44444444-4444-4444-8444-444444444444';
      final h = _Harness(attached: {_desktop, _phone});
      h.profiles.registerFromHello({
        'client_instance_id': tablet,
        'capabilities': const ['notification_policy_v1'],
        'metadata': const {'platform_family': 'android'},
      });
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      h.timers.fire(
        h.timers.of(NotificationPolicyConstants.escalationStep).single,
      );

      expect(h.steps, ['origin', 'escalation', 'escalation']);
      expect(h.targets, ['client_instance', 'client_instance', 'client_instance']);
      expect([for (var i = 0; i < 3; i++) targetIdOf(h, i)], [
        _phone,
        _desktop,
        tablet,
      ]);
    });

    test('unknown first platform with another known device is treated as a phone', () {
      final h = _Harness(registered: {_desktop});
      h.profiles.register(
        clientInstanceId: _phone,
        capabilities: const ['notification_policy_v1'],
      );
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      h.timers.fire(
        h.timers.of(NotificationPolicyConstants.escalationStep).single,
      );

      expect(h.steps, ['origin', 'escalation']);
      expect(h.targets, ['client_instance', 'client_instance']);
      expect(targetIdOf(h, 1), _desktop);
    });

    test('unknown first platform with no other known device falls to account-wide', () {
      final h = _Harness(registered: {});
      h.profiles.register(
        clientInstanceId: _phone,
        capabilities: const ['notification_policy_v1'],
      );
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      h.timers.fire(
        h.timers.of(NotificationPolicyConstants.escalationStep).single,
      );

      expect(h.steps, ['origin', 'escalation']);
      expect(h.targets, ['client_instance', 'account']);
    });

    test('a disconnected policy peer gets no visibility question', () {
      final profiles = ClientInstanceProfiles();
      profiles.registerFromHello({
        'client_instance_id': _desktop,
        'capabilities': const ['notification_policy_v1'],
        'metadata': const {'platform_family': 'macos'},
      });
      profiles.registerFromHello({
        'client_instance_id': _phone,
        'capabilities': const ['notification_policy_v1'],
        'metadata': const {'platform_family': 'ios'},
      });
      final presence = _Presence({_desktop});
      final timers = _Timers();
      final instructions = <NotificationInstructionMessage>[];
      final dispatcher = NotificationDispatcher(
        sink: instructions.add,
        presence: presence,
        profiles: profiles,
        sessionTitle: (_) => 'Fix the build',
        timerFactory: timers.create,
      );
      dispatcher.onDeviceUsed(_desktop);
      dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      final check = instructions
          .where(
            (item) =>
                item.eventType ==
                CanonicalEventTypes.notificationVisibilityCheck,
          )
          .single;
      dispatcher.onVisibilityAnswer(
        queryId: check.payload['query_id']!.toString(),
        clientInstanceId: _desktop,
        seen: false,
      );

      expect(
        instructions.where(
          (item) => item.eventType == CanonicalEventTypes.notificationDispatch,
        ),
        hasLength(1),
        reason: 'the disconnected phone is not awaited',
      );
      expect(
        timers.of(NotificationPolicyConstants.visibilityWait).single.cancelled,
        isTrue,
      );
    });

    test('reconnect and detach twice neither re-alerts the phone nor wakes the desktop early', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();
      h.presence.attached.add(_phone);
      h.dispatcher.onDeviceUsed(_phone, announceOnly: true);
      h.presence.attached.remove(_phone);
      h.dispatcher.onPresenceChanged();

      expect(h.dispatches, hasLength(1));
      final escalation = h.timers
          .of(NotificationPolicyConstants.escalationStep)
          .single;
      expect(escalation.cancelled, isFalse);
      h.timers.fire(escalation);
      expect(h.steps, ['origin', 'escalation']);
      expect(h.targets, ['client_instance', 'client_instance']);
      expect(targetIdOf(h, 1), _desktop);
    });

    test('the 90 s step hands each other known device its own locale and urgency', () {
      final h = _Harness();
      h.profiles.register(
        clientInstanceId: _desktop,
        locale: 'ar',
        notifications: const {
          'kinds': {'completed': 'normal'},
        },
      );
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

      h.timers.fire(
        h.timers.of(NotificationPolicyConstants.escalationStep).single,
      );

      final escalation = h.notificationOf(h.dispatches.last);
      expect(escalation['step'], 'escalation');
      expect(escalation['locale'], 'ar');
      expect(escalation['urgency'], 'normal');
    });

    for (final (preference, attached, expectedUrgency) in [
      ('off', false, 'high'),
      ('off', true, null),
      ('normal', false, 'high'),
    ]) {
      test('the 90 s step with a $preference peer (attached: $attached)', () {
        final h = _Harness(attached: {_phone, _cloudUnknown});
        final socket = Object();
        h.profiles.registerFromHello({
          'client_instance_id': _cloudUnknown,
          'locale': 'ar',
          'metadata': {'platform_family': 'ios'},
          'notifications': {
            'kinds': {'completed': preference},
          },
        }, connectionKey: socket);
        if (!attached) {
          h.profiles.forget(_cloudUnknown, connectionKey: socket);
          h.presence.attached.remove(_cloudUnknown);
          h.dispatcher.onPresenceChanged();
        }
        h.dispatcher.onDeviceUsed(_phone);
        h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);

        h.timers.fire(
          h.timers.of(NotificationPolicyConstants.escalationStep).single,
        );

        final peerDispatches = [
          for (var i = 0; i < h.dispatches.length; i++)
            if (targetIdOf(h, i) == _cloudUnknown)
              h.notificationOf(h.dispatches[i]),
        ];
        if (expectedUrgency == null) {
          expect(peerDispatches, isEmpty);
        } else {
          expect(peerDispatches.single['step'], 'escalation');
          expect(peerDispatches.single['locale'], 'ar');
          expect(peerDispatches.single['urgency'], expectedUrgency);
        }
      });
    }

    test('user message withdraws the old reply and nothing rings later', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_phone);
      h.dispatcher.onResultCreated(result: _result(), origin: _phoneOrigin);
      h.dispatcher.onAskCreated(ask: _ask(), origin: _phoneOrigin);
      final escalationTimers = h.timers
          .of(NotificationPolicyConstants.escalationStep)
          .toList();

      h.dispatcher.onConversationOpened('session-1');

      expect(h.withdrawals, hasLength(1));
      expect(
        h.notificationOf(h.withdrawals.single)['reason'],
        NotificationWithdrawReason.conversationOpened,
      );
      for (final timer in escalationTimers) {
        h.timers.fire(timer);
      }
      expect(
        h.dispatches.where(
          (dispatch) => h.notificationOf(dispatch)['event_id'] == 'evt-result-1',
        ),
        hasLength(1),
        reason: 'the withdrawn reply never rings again',
      );
      expect(h.steps, ['origin', 'origin', 'escalation']);
      expect(
        h.dispatcher.pendingCount,
        1,
        reason: 'the open question keeps its notification',
      );
    });
  });

  group('title and body rules', () {
    test('a pending title waits at most three seconds, then dispatches with what exists', () {
      final h = _Harness(titlePendingValue: true, titles: {'session-1': null});
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      expect(h.dispatches, isEmpty);
      expect(h.timers.started.single.delay, NotificationPolicyConstants.titleWait);

      h.timers.fire(h.timers.started.single);
      expect(h.dispatches, hasLength(1));
      expect(h.notificationOf(h.dispatches.single)['title'], 'Work finished');
    });

    test('a title that arrives early dispatches at once and cancels the three-second wait', () {
      final h = _Harness(titlePendingValue: true, titles: {'session-1': null});
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      final wait = h.timers.started.single;

      h.titles['session-1'] = 'Readable title';
      h.dispatcher.onSessionTitleUpdated('session-1');

      expect(wait.cancelled, isTrue);
      expect(h.dispatches, hasLength(1));
      expect(h.notificationOf(h.dispatches.single)['title'], 'Readable title');
    });

    test('the 90-second step reads the title again', () {
      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      expect(h.notificationOf(h.dispatches.single)['title'], 'Fix the build');

      h.titles['session-1'] = 'Renamed title';
      h.timers.fire(h.timers.of(NotificationPolicyConstants.escalationStep).single);

      expect(h.notificationOf(h.dispatches.last)['title'], 'Renamed title');
    });

    test('the first readable sentence of the reply is the body, plain and bounded', () {
      final reply = '# Done\n\nI fixed the **build** and `tests` now pass. Second sentence here.';
      final excerpt = NotificationReplyExcerpt.firstSentence(reply);
      expect(excerpt, 'I fixed the build and tests now pass.');

      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(
        result: NotificationAsk(
          sessionId: 'session-1',
          requestId: 'result-1',
          eventId: 'evt-result-1',
          kind: NotificationKind.completed,
          excerpt: excerpt,
        ),
        origin: _desktopOrigin,
      );
      final body = h.notificationOf(h.dispatches.single)['body'] as String;
      expect(body, 'I fixed the build and tests now pass.');
    });

    test('a secret containing a period is redacted before the sentence is cut', () {
      final reply = 'The config reports "password":"hunter2. shadow" for the user.';
      final excerpt = NotificationReplyExcerpt.firstSentence(reply);

      expect(excerpt, isNot(contains('hunter2')));
      expect(excerpt, isNot(contains('shadow')));
    });

    test('inline emphasis leaves identifiers with underscores unchanged', () {
      expect(
        NotificationReplyExcerpt.firstSentence(
          'Check foo_bar_baz and __bold__ words.',
        ),
        'Check foo_bar_baz and bold words.',
      );
    });

    test('a code-only reply falls back to the existing fixed body', () {
      expect(NotificationReplyExcerpt.firstSentence('```dart\nvoid main() {}\n```'), '');

      final h = _Harness();
      h.dispatcher.onDeviceUsed(_desktop);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      expect(
        h.notificationOf(h.dispatches.single)['body'],
        'The work finished with nothing left running.',
      );
    });
  });

  group('compatibility', () {
    test('an older client without report capability keeps origin-first behavior', () {
      final h = _Harness();
      final old = ClientInstanceProfiles();
      old.register(clientInstanceId: _desktop);
      final dispatcher = NotificationDispatcher(
        sink: h.instructions.add,
        presence: h.presence,
        profiles: old,
        timerFactory: h.timers.create,
        sessionTitle: (_) => 'Fix the build',
      );

      dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      expect(h.dispatches, hasLength(1));
      expect(h.steps, ['origin']);
      expect(
        (h.notificationOf(h.dispatches.single)['target'] as Map)['client_instance_id'],
        _desktop,
      );
      expect(h.timers.started.single.delay, NotificationPolicyConstants.escalationStep);

      // The legacy conversation-open marker still cancels the result timer and
      // withdraws it account-wide, with no per-item report from this Client.
      dispatcher.onConversationOpened('session-1');
      expect(h.withdrawals, hasLength(1));
      expect(
        h.notificationOf(h.withdrawals.single)['reason'],
        NotificationWithdrawReason.conversationOpened,
      );
    });

    test('a modern client with no device used report notifies all immediately', () {
      final h = _Harness();
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      expect(h.steps, ['immediate']);
      expect(h.targets, ['account']);
      expect(h.timers.started, isEmpty);
    });

    test('an unregistered cloud origin notifies every device at once', () {
      final h = _Harness(attached: {_desktop, _phone, _cloudUnknown});
      const cloudOrigin = OriginContext(
        platformFamily: PlatformFamily.sanadClient,
        transport: PlatformTransport.cloud,
        platformId: 'cloud',
        sessionId: 'session-1',
        clientInstanceId: _cloudUnknown,
      );

      h.dispatcher.onResultCreated(result: _result(), origin: cloudOrigin);

      expect(h.steps, ['immediate']);
      expect(h.targets, ['account']);
      expect(h.timers.started, isEmpty);
    });

    test('profile hello advertises the report capability in its capability list', () {
      final profiles = ClientInstanceProfiles();
      final profile = profiles.registerFromHello({
        'client_instance_id': _desktop,
        'capabilities': const ['notification_policy_v1'],
      });
      expect(profile?.notificationPolicy, isTrue);
      expect(profiles.supportsNotificationPolicy(_desktop), isTrue);
    });
  });

  group('report wire path', () {
    test('device used broadcasts the coarse last-used handoff to every client', () {
      final h = _Harness();
      expect(h.dispatcher.onDeviceUsed(_desktop), isTrue);
      final handoff = h.instructions.where(
        (item) => item.eventType == CanonicalEventTypes.notificationLastUsed,
      );
      expect(handoff, hasLength(1));
      expect(handoff.single.payload['client_instance_id'], _desktop);
    });

    test('an announce-only reconnect keeps the desktop as the first device', () {
      final h = _Harness();
      final bridge = PlatformRuntimeBridge(notifications: h.dispatcher);
      expect(
        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationDeviceUsed,
            payload: const {'client_instance_id': _desktop},
          ),
        ),
        isTrue,
      );
      expect(h.dispatcher.lastUsedDeviceId, _desktop);
      final handoffsAfterUse = h.instructions
          .where(
            (item) => item.eventType == CanonicalEventTypes.notificationLastUsed,
          )
          .length;

      expect(
        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationDeviceUsed,
            payload: const {
              'client_instance_id': _phone,
              'announce_only': true,
            },
          ),
        ),
        isTrue,
      );

      expect(h.dispatcher.lastUsedDeviceId, _desktop);
      expect(
        h.instructions
            .where(
              (item) =>
                  item.eventType == CanonicalEventTypes.notificationLastUsed,
            )
            .length,
        handoffsAfterUse,
        reason: 'a connection announcement is not use',
      );
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      expect(h.dispatches, hasLength(1));
      expect(
        (h.notificationOf(h.dispatches.single)['target'] as Map)['client_instance_id'],
        _desktop,
      );
    });

    test('translator admits all additive report commands', () {
      final used = CanonicalCommandTranslator.translate({
        'command': CanonicalEventTypes.notificationDeviceUsed,
        'payload': const <String, dynamic>{'announce_only': true},
      });
      final seen = CanonicalCommandTranslator.translate({
        'command': CanonicalEventTypes.notificationItemSeen,
        'payload': const {
          'session_id': 'session-1',
          'request_id': 'result-1',
          'seen': true,
        },
      });
      final answer = CanonicalCommandTranslator.translate({
        'command': CanonicalEventTypes.notificationVisibilityAnswer,
        'payload': const {
          'query_id': 'visibility-1',
          'session_id': 'session-1',
          'request_id': 'result-1',
          'kind': 'completed',
          'event_id': 'evt-result-1',
          'seen': false,
        },
      });
      expect(used?.type, CanonicalEventTypes.notificationDeviceUsed);
      expect(used?.payload['announce_only'], isTrue);
      expect(seen?.type, CanonicalEventTypes.notificationItemSeen);
      expect(seen?.sessionId, 'session-1');
      expect(answer?.type, CanonicalEventTypes.notificationVisibilityAnswer);
      expect(answer?.sessionId, 'session-1');
    });

    test('runtime bridge applies authenticated device-used and seen reports', () {
      final h = _Harness();
      final bridge = PlatformRuntimeBridge(notifications: h.dispatcher);
      h.dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);

      expect(
        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationDeviceUsed,
            payload: const {'client_instance_id': _desktop},
          ),
        ),
        isTrue,
      );
      expect(h.dispatcher.lastUsedDeviceId, _desktop);

      expect(
        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationItemSeen,
            sessionId: 'session-1',
            payload: const {
              'client_instance_id': _desktop,
              'session_id': 'session-1',
              'request_id': 'result-1',
              'seen': true,
            },
          ),
        ),
        isTrue,
      );
      expect(h.dispatcher.pendingCount, 0);
      expect(h.withdrawals, hasLength(1));
      expect(
        h.notificationOf(h.withdrawals.single)['reason'],
        NotificationWithdrawReason.seen,
      );
    });

    test('runtime bridge applies an authenticated visibility answer', () {
      final h = _Harness();
      final dispatcher = NotificationDispatcher(
        sink: h.instructions.add,
        presence: h.presence,
        profiles: h.profiles,
        sessionTitle: (_) => 'Fix the build',
        timerFactory: h.timers.create,
      );
      final bridge = PlatformRuntimeBridge(notifications: dispatcher);
      dispatcher.onResultCreated(result: _result(), origin: _desktopOrigin);
      final queryId = h.instructions
          .where((item) => item.eventType == CanonicalEventTypes.notificationVisibilityCheck)
          .single
          .payload['query_id']!
          .toString();

      expect(
        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationVisibilityAnswer,
            sessionId: 'session-1',
            payload: {
              'client_instance_id': _desktop,
              'query_id': queryId,
              'session_id': 'session-1',
              'request_id': 'result-1',
              'kind': 'completed',
              'event_id': 'evt-result-1',
              'seen': true,
            },
          ),
        ),
        isTrue,
      );
      expect(h.dispatches, isEmpty);
    });

    test('an older Agent ignores the unknown report command without an error', () {
      final event = CanonicalCommandTranslator.translate({
        'command': 'notification.unknown_report',
        'payload': const <String, dynamic>{},
      });
      expect(event, isNull);
    });
  });
}
