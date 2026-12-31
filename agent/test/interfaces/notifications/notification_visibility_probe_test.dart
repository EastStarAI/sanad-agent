import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_policy_constants.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

const _desktop = '11111111-1111-4111-8111-111111111111';
const _phone = '22222222-2222-4222-8222-222222222222';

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
  _Presence([Set<String> attached = const {_desktop, _phone}])
    : attached = {...attached};
  final Set<String> attached;
  @override
  bool isInstanceAttached(String clientInstanceId) =>
      attached.contains(clientInstanceId.toLowerCase());
}

class _Harness {
  _Harness({
    bool titlePending = false,
    bool policyPeers = true,
    Set<String>? attached,
    bool registerProfiles = true,
  }) {
    presence = _Presence(
      attached ?? (policyPeers ? {_desktop, _phone} : {_desktop}),
    );
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: presence,
      profiles: profiles,
      sessionTitle: (_) => 'Fix the build',
      titlePending: (_) => titlePending,
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 12, 30, 10),
    );
    if (registerProfiles) {
      profiles.register(
        clientInstanceId: _desktop,
        capabilities: policyPeers ? const ['notification_policy_v1'] : const [],
      );
      if (policyPeers) {
        profiles.register(
          clientInstanceId: _phone,
          capabilities: const ['notification_policy_v1'],
        );
      }
    }
  }

  final List<NotificationInstructionMessage> instructions = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final _Timers timers = _Timers();
  late final _Presence presence;
  late final NotificationDispatcher dispatcher;

  List<NotificationInstructionMessage> ofType(String type) =>
      instructions.where((item) => item.eventType == type).toList();

  List<NotificationInstructionMessage> get checks =>
      ofType(CanonicalEventTypes.notificationVisibilityCheck);
  List<NotificationInstructionMessage> get dispatches =>
      ofType(CanonicalEventTypes.notificationDispatch);
}

const _origin = OriginContext(
  platformFamily: PlatformFamily.sanadClient,
  transport: PlatformTransport.local,
  platformId: 'local-daemon',
  sessionId: 'session-1',
  clientInstanceId: _desktop,
);

NotificationAsk _result() => const NotificationAsk(
  sessionId: 'session-1',
  requestId: 'result-1',
  eventId: 'evt-result-1',
  kind: NotificationKind.completed,
  excerpt: '',
);

NotificationAsk _ask() => const NotificationAsk(
  sessionId: 'session-1',
  requestId: 'ask-1',
  eventId: 'evt-ask-1',
  kind: NotificationKind.permissionRequest,
  excerpt: 'shell_execute: git status',
);

void main() {
  group('silent visibility query before the first alert', () {
    test('asks every connected policy client and waits for every answer', () {
      final h = _Harness();
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);

      expect(h.checks, hasLength(1));
      expect(h.dispatches, isEmpty);
      final query = h.checks.single;
      final queryId = query.payload['query_id']!.toString();
      expect(query.payload['session_id'], 'session-1');
      expect(query.payload['request_id'], 'result-1');
      expect(query.payload['kind'], 'completed');
      final wait = h.timers.of(NotificationPolicyConstants.visibilityWait);
      expect(wait, hasLength(1));
      expect(wait.single.delay, const Duration(seconds: 1));

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _phone,
        seen: false,
      );
      expect(h.dispatches, isEmpty, reason: 'one peer has not answered yet');
      expect(wait.single.cancelled, isFalse);

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _desktop,
        seen: false,
      );
      expect(h.dispatches, hasLength(1));
      expect(wait.single.cancelled, isTrue);
    });

    test('first seen answer stops the alert before any dispatch', () {
      final h = _Harness();
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);
      final queryId = h.checks.single.payload['query_id']!.toString();

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _phone,
        seen: true,
      );

      expect(h.dispatches, isEmpty);
      expect(h.ofType(CanonicalEventTypes.notificationWithdraw), isEmpty);
      expect(h.dispatcher.pendingCount, 0);
      expect(
        h.timers.of(NotificationPolicyConstants.visibilityWait).single.cancelled,
        isTrue,
      );
      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _desktop,
        seen: false,
      );
      expect(h.dispatches, isEmpty);
    });

    test('a seen answer for an ask keeps it tracked silently until the user leaves', () {
      final h = _Harness();
      h.dispatcher.onAskCreated(ask: _ask(), origin: _origin);
      final queryId = h.checks.single.payload['query_id']!.toString();

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _desktop,
        seen: true,
      );

      expect(h.dispatches, isEmpty);
      expect(h.dispatcher.pendingCount, 1);
      h.dispatcher.onItemSeen(
        sessionId: 'session-1',
        requestId: 'ask-1',
        seen: false,
        clientInstanceId: _desktop,
      );
      expect(h.dispatches, hasLength(1));
    });

    test('answers from invalid or non-awaited instances are ignored', () {
      final h = _Harness();
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);
      final queryId = h.checks.single.payload['query_id']!.toString();

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: 'not-a-valid-instance',
        seen: true,
      );
      expect(h.dispatcher.pendingCount, 1);
      expect(h.dispatches, isEmpty);

      const outsider = '33333333-3333-4333-8333-333333333333';
      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: outsider,
        seen: true,
      );
      expect(h.dispatcher.pendingCount, 1);
      expect(h.dispatches, isEmpty);

      h.dispatcher.onVisibilityAnswer(queryId: queryId, seen: true);
      expect(h.dispatcher.pendingCount, 1);
      expect(h.dispatches, isEmpty);

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _phone,
        seen: false,
      );
      expect(h.dispatches, isEmpty, reason: 'desktop has not answered');

      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _desktop,
        seen: false,
      );
      expect(h.dispatches, hasLength(1));
    });

    test('an announced phone after an Agent restart is asked before the alert', () {
      final h = _Harness(
        attached: {_phone},
        registerProfiles: false,
      );
      final bridge = PlatformRuntimeBridge(notifications: h.dispatcher);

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

      expect(h.profiles.supportsNotificationPolicy(_phone), isTrue);
      expect(h.ofType(CanonicalEventTypes.notificationLastUsed), isEmpty);
      expect(h.dispatcher.lastUsedDeviceId, isNull);

      h.dispatcher.onResultCreated(result: _result(), origin: _origin);
      expect(h.checks, hasLength(1));
      final queryId = h.checks.single.payload['query_id']!.toString();
      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _phone,
        seen: true,
      );
      expect(h.dispatches, isEmpty);
    });

    test('the wait ends at one second and dispatches when nobody answers', () {
      final h = _Harness();
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);
      final wait = h.timers
          .of(NotificationPolicyConstants.visibilityWait)
          .single;

      h.timers.fire(wait);

      expect(h.dispatches, hasLength(1));
    });

    test('runs together with the title wait, never after it', () {
      final h = _Harness(titlePending: true);
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);

      expect(h.timers.started, hasLength(2));
      expect(
        h.timers
            .of(NotificationPolicyConstants.visibilityWait)
            .single
            .delay,
        NotificationPolicyConstants.visibilityWait,
      );
      expect(
        h.timers.of(NotificationPolicyConstants.titleWait).single.delay,
        NotificationPolicyConstants.titleWait,
      );

      final queryId = h.checks.single.payload['query_id']!.toString();
      h.timers.fire(h.timers.of(NotificationPolicyConstants.titleWait).single);
      expect(
        h.dispatches,
        isEmpty,
        reason: 'the visibility wait must settle before the first alert',
      );
      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _desktop,
        seen: false,
      );
      h.dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: _phone,
        seen: false,
      );
      expect(h.dispatches, hasLength(1));
    });

    test('no connected policy client means no query and immediate dispatch', () {
      final h = _Harness(policyPeers: false);
      h.dispatcher.onResultCreated(result: _result(), origin: _origin);

      expect(h.checks, isEmpty);
      expect(h.dispatches, hasLength(1));
      expect(
        h.timers.started.where(
          (timer) => timer.delay == NotificationPolicyConstants.visibilityWait,
        ),
        isEmpty,
      );
    });
  });
}
