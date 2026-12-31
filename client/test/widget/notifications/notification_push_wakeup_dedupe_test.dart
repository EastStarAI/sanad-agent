import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_quiet_window.dart';

import '../../helpers/notifications/fake_web_push_client.dart';

/// Proves the web contract's foreground rules at the pipeline boundary: a push
/// is one more copy of the same canonical event, so it goes through the same
/// dedupe, expiry, preference, and presence checks as a socket delivery.
///
/// The browser itself is not exercised here; the worker's own behavior is
/// recorded as unexecuted in the owning task file.
const NotificationCopy _copy = NotificationCopy(
  title: 'Fallback title',
  body: 'Fallback body',
  actionLabels: <NotificationActionIntent, String>{
    NotificationActionIntent.open: 'Open',
  },
);

NotificationActionRouter _idleRouter(DateTime Function() clock) {
  return NotificationActionRouter(
    readPendingAsk: (String sessionId, {String? deviceId}) => null,
    openSession: (NotificationPayload payload) async => true,
    respondToAsk:
        (
          DeviceSuspendedRequest request,
          NotificationActionIntent intent,
          NotificationPayload payload,
        ) async => true,
    clock: clock,
  );
}

Map<String, dynamic> _ask({
  String eventId = 'evt-1',
  String sessionId = 's1',
  String requestId = 'r1',
  String? expiresAt,
}) {
  return <String, dynamic>{
    'type': 'device_event',
    'event': 'notification.dispatch',
    'event_id': eventId,
    'payload': <String, dynamic>{
      'notification': <String, dynamic>{
        'instruction': 'dispatch',
        'event_id': eventId,
        'request_id': requestId,
        'kind': 'permission_request',
        'urgency': 'high',
        'title': 'Approve the command?',
        'body': 'shell wants to run ls',
        'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': requestId},
        if (expiresAt != null) 'expires_at': expiresAt,
      },
    },
  };
}

void main() {
  late FakeNotificationAdapter adapter;
  late NotificationService service;
  late StreamController<Map<String, dynamic>> socket;
  late StreamController<Map<String, dynamic>> push;
  late NotificationPresence presence;
  late NotificationPreferences preferences;
  late DateTime now;

  Future<void> mount() async {
    now = DateTime.utc(2026, 1, 1, 12);
    presence = const NotificationPresence(windowVisible: true);
    preferences = const NotificationPreferences();
    adapter = FakeNotificationAdapter();
    socket = StreamController<Map<String, dynamic>>.broadcast();
    push = StreamController<Map<String, dynamic>>.broadcast();
    addTearDown(socket.close);
    addTearDown(push.close);
    service = NotificationService(
      adapter: adapter,
      // The socket and the browser wake-up are two copies of one event stream.
      eventStreams: <Stream<Map<String, dynamic>>>[socket.stream, push.stream],
      copyResolver: (NotificationKind kind) => _copy,
      readPreferences: () => preferences,
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => presence,
      actionRouter: _idleRouter(() => now),
      quietWindow: NotificationQuietWindow(duration: Duration.zero, clock: () => now),
      clock: () => now,
    );
    await service.start();
    addTearDown(service.dispose);
  }

  test('a wake-up that arrives only by push displays once', () async {
    await mount();

    final decision = await service.handleEvent(_ask());

    expect(decision!.shouldDisplay, isTrue);
    expect(adapter.shown, hasLength(1));
  });

  test('the same canonical event over socket and push displays once', () async {
    await mount();

    final socketDecision = await service.handleEvent(_ask());
    final pushDecision = await service.handleEvent(_ask());

    expect(socketDecision!.shouldDisplay, isTrue);
    expect(pushDecision!.shouldDisplay, isFalse);
    expect(pushDecision.outcome.name, 'dropDuplicate');
    expect(adapter.shown, hasLength(1));
  });

  test('a wake-up for the session on screen shows nothing', () async {
    await mount();
    presence = const NotificationPresence(
      windowVisible: true,
      deviceId: 'd1',
      sessionId: 's1',
      requestId: 'r1',
      atEnd: true,
    );

    final decision = await service.handleEvent(_ask());

    expect(decision!.shouldDisplay, isFalse);
    expect(decision.outcome.name, 'suppressedOnScreen');
    expect(adapter.shown, isEmpty);
  });

  test('a wake-up for another visible session still displays', () async {
    await mount();
    presence = const NotificationPresence(
      windowVisible: true,
      deviceId: 'd1',
      sessionId: 'other-session',
    );

    final decision = await service.handleEvent(_ask());

    expect(decision!.shouldDisplay, isTrue);
    expect(adapter.shown, hasLength(1));
  });

  test('a late escalation for an expired ask is dropped', () async {
    await mount();

    final decision = await service.handleEvent(
      _ask(expiresAt: now.subtract(const Duration(minutes: 1)).toIso8601String()),
    );

    expect(decision!.outcome.name, 'dropExpired');
    expect(adapter.shown, isEmpty);
  });

  test('a disabled kind is not raised from a wake-up', () async {
    await mount();
    preferences = const NotificationPreferences().withKind(NotificationKind.permissionRequest, false);

    final decision = await service.handleEvent(_ask());

    expect(decision!.outcome.name, 'suppressedDisabled');
    expect(adapter.shown, isEmpty);
  });

  group('phone notification state table and race guards', () {
    Future<NotificationService> mountPhone({
      NotificationPlatformAdapter? customAdapter,
      Future<List<DeliveredPushAsk>> Function()? readDeliveredAsks,
      Future<void> Function(
        String sessionId, {
        String? kind,
        String? eventId,
        String? requestId,
        String? deviceId,
        bool allowWholeSession,
      })? onWithdrawAsk,
      Duration deliveredReadTimeout = const Duration(milliseconds: 400),
      Set<String> initialSeenEventIds = const <String>{},
      void Function(Set<String> ids)? onSeenEventIdsChanged,
      NotificationPresence Function()? readPresence,
    }) async {
      final phoneService = NotificationService(
        adapter: customAdapter ?? adapter,
        eventStreams: const <Stream<Map<String, dynamic>>>[],
        copyResolver: (NotificationKind kind) => _copy,
        readPreferences: () => preferences,
        readPermission: () => NotificationPermissionStatus.granted,
        readPresence: readPresence ?? () => presence,
        actionRouter: _idleRouter(() => now),
        quietWindow: NotificationQuietWindow(duration: Duration.zero, clock: () => now),
        readDeliveredAsks: readDeliveredAsks,
        deliveredReadTimeout: deliveredReadTimeout,
        onWithdrawAsk: onWithdrawAsk,
        initialSeenEventIds: initialSeenEventIds,
        onSeenEventIdsChanged: onSeenEventIdsChanged,
        clock: () => now,
      );
      await phoneService.start();
      addTearDown(phoneService.dispose);
      return phoneService;
    }

    test('closed/background and paused-seconds-before-ask show once and suppress duplicate escalation', () async {
      await mount();
      presence = const NotificationPresence(windowVisible: false);
      final phone = await mountPhone(readDeliveredAsks: () async => const <DeliveredPushAsk>[]);

      await phone.handleEvent(_ask(eventId: 'evt-bg', sessionId: 's1', requestId: 'r1'));
      await phone.handleEvent(_ask(eventId: 'evt-bg', sessionId: 's1', requestId: 'r1'));

      expect(adapter.shown, hasLength(1));
    });

    test('opened from icon skips local show when the tray already holds the ask, still shows another ask', () async {
      await mount();
      presence = const NotificationPresence(windowVisible: true);
      final phone = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[
          DeliveredPushAsk(
            handle: 's1:permission_request',
            sessionId: 's1',
            kind: 'permission_request',
            eventId: 'evt-tray',
            requestId: 'r1',
          ),
        ],
      );

      final skipped = await phone.handleEvent(_ask(eventId: 'evt-tray', sessionId: 's1', requestId: 'r1'));
      final other = await phone.handleEvent(_ask(eventId: 'evt-other', sessionId: 's2', requestId: 'r2'));

      expect(skipped!.shouldDisplay, isFalse);
      expect(other!.shouldDisplay, isTrue);
      expect(adapter.shown, hasLength(1));
    });

    test('open on device A suppresses only A; device B still shows one', () async {
      await mount();
      final phoneA = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        readPresence: () => const NotificationPresence(
          windowVisible: true,
          deviceId: 'd1',
          sessionId: 's1',
          requestId: 'r1',
          atEnd: true,
        ),
      );
      final adapterB = FakeNotificationAdapter();
      final phoneB = await mountPhone(
        customAdapter: adapterB,
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        readPresence: () => const NotificationPresence(windowVisible: false),
      );

      await phoneA.handleEvent(_ask(eventId: 'evt-multi', sessionId: 's1', requestId: 'r1'));
      await phoneB.handleEvent(_ask(eventId: 'evt-multi', sessionId: 's1', requestId: 'r1'));

      expect(adapter.shown, isEmpty);
      expect(adapterB.shown, hasLength(1));
    });

    test('tray read failure or timeout still shows the ask (never drops)', () async {
      await mount();
      final failing = await mountPhone(
        readDeliveredAsks: () async => throw StateError('read failed'),
      );
      final slow = await mountPhone(
        deliveredReadTimeout: const Duration(milliseconds: 15),
        readDeliveredAsks: () => Completer<List<DeliveredPushAsk>>().future,
      );

      await failing.handleEvent(_ask(eventId: 'evt-fail-read', sessionId: 's1', requestId: 'r1'));
      await slow.handleEvent(_ask(eventId: 'evt-slow-read', sessionId: 's2', requestId: 'r2'));

      expect(adapter.shown, hasLength(2));
    });

    test('withdrawal and resolved events invoke mobile tray removal even when not in _presented', () async {
      await mount();
      final withdrawn = <String>[];
      final phone = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        onWithdrawAsk: (sessionId, {kind, eventId, requestId, deviceId, allowWholeSession = false}) async {
          withdrawn.add('$deviceId|$sessionId|$eventId|$requestId');
        },
      );

      await phone.handleEvent(<String, dynamic>{
        'event': 'notification.withdraw',
        'event_id': 'evt-w',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'notification': <String, dynamic>{
            'event_id': 'ask-1',
            'request_id': 'r1',
            'kind': 'permission_request',
          },
        },
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_resolved',
        'device_id': 'dev-b',
        'session_id': 's1',
        'request_id': 'r2',
        'payload': <String, dynamic>{'session_id': 's1', 'request_id': 'r2'},
      });

      expect(withdrawn, <String>[
        'dev-a|s1|ask-1|r1',
        'dev-b|s1|null|r2',
      ]);
    });

    test('two Agents with the same session and kind do not cross-match tray read-back', () async {
      await mount();
      final phone = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[
          DeliveredPushAsk(
            handle: 'dev-a:s1',
            sessionId: 's1',
            kind: 'permission_request',
            eventId: 'evt-same',
            requestId: 'r1',
            deviceId: 'dev-a',
          ),
        ],
      );

      await phone.handleEvent(<String, dynamic>{..._ask(eventId: 'evt-same'), 'device_id': 'dev-b'});

      expect(adapter.shown, hasLength(1));
    });

    test('duplicate during read-back does not clear original claim; stale native failure does not fall back', () async {
      await mount();
      final native = _FakeNativeAskAdapter();
      final readGate = Completer<List<DeliveredPushAsk>>();
      var readCount = 0;
      final phone = await mountPhone(
        customAdapter: native,
        readDeliveredAsks: () {
          readCount += 1;
          return readGate.future;
        },
      );

      // Duplicate arrives while the first is awaiting tray read-back.
      final first = phone.handleEvent(_ask(eventId: 'evt-dup', sessionId: 's1', requestId: 'r1'));
      final duplicate = await phone.handleEvent(_ask(eventId: 'evt-dup', sessionId: 's1', requestId: 'r1'));
      expect(duplicate!.outcome.name, 'dropDuplicate');
      expect(readCount, 1);

      readGate.complete(const <DeliveredPushAsk>[]);
      await Future<void>.delayed(Duration.zero);
      expect(native.nativeAttempts, 1);

      // A newer ask arrives while evt-dup is awaiting its native post.
      final second = phone.handleEvent(_ask(eventId: 'evt-new', sessionId: 's1', requestId: 'r2'));
      await Future<void>.delayed(Duration.zero);

      // evt-dup's native post fails AFTER evt-new claimed the slot: must NOT fall back to plugin!
      native.completers[0].complete(NotificationAskCopyOutcome.failed);
      await first;
      expect(native.pluginShown, isEmpty);

      // evt-new returns cancelled: must NOT fall back to plugin either.
      native.completers[1].complete(NotificationAskCopyOutcome.cancelled);
      await second;
      expect(native.pluginShown, isEmpty);
    });

    test('persisted ask event ids dedupe replays across service restarts even with an empty tray', () async {
      await mount();
      Set<String> stored = <String>{};
      final firstRun = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        onSeenEventIdsChanged: (ids) => stored = ids,
      );
      await firstRun.handleEvent(_ask(eventId: 'evt-persist', sessionId: 's1', requestId: 'r1'));
      expect(stored, contains('evt-persist'));

      final secondAdapter = FakeNotificationAdapter();
      final secondRun = await mountPhone(
        customAdapter: secondAdapter,
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        initialSeenEventIds: stored,
      );
      final replay = await secondRun.handleEvent(_ask(eventId: 'evt-persist', sessionId: 's1', requestId: 'r1'));
      expect(replay!.outcome.name, 'dropDuplicate');
      expect(secondAdapter.shown, isEmpty);
    });

    test('late or repeated resolved for an older ask never invalidates a newer ask claim', () async {
      await mount();
      final readGates = <Completer<List<DeliveredPushAsk>>>[];
      final withdrawn = <String>[];
      final phone = await mountPhone(
        readDeliveredAsks: () {
          final gate = Completer<List<DeliveredPushAsk>>();
          readGates.add(gate);
          return gate.future;
        },
        onWithdrawAsk: (sessionId, {kind, eventId, requestId, deviceId, allowWholeSession = false}) async {
          withdrawn.add('$deviceId|$sessionId|$requestId');
        },
      );

      final first = phone.handleEvent(<String, dynamic>{..._ask(eventId: 'evt-1', sessionId: 's1', requestId: 'r1'), 'device_id': 'dev-a'});
      final second = phone.handleEvent(<String, dynamic>{..._ask(eventId: 'evt-2', sessionId: 's1', requestId: 'r2'), 'device_id': 'dev-a'});
      // Late resolved for r1, wrong-device resolved for r2, and id-less resolved must leave r2's claim alive.
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_resolved',
        'device_id': 'dev-a',
        'session_id': 's1',
        'request_id': 'r1',
        'payload': <String, dynamic>{'session_id': 's1', 'request_id': 'r1'},
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_resolved',
        'device_id': 'dev-b',
        'session_id': 's1',
        'request_id': 'r2',
        'payload': <String, dynamic>{'session_id': 's1', 'request_id': 'r2'},
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_resolved',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{'session_id': 's1'},
      });

      readGates[0].complete(const <DeliveredPushAsk>[]);
      readGates[1].complete(const <DeliveredPushAsk>[]);
      await first;
      final secondDecision = await second;

      expect(secondDecision, isNotNull);
      expect(secondDecision!.shouldDisplay, isTrue);
      expect(adapter.shown, hasLength(1));
      expect(adapter.shown.single.payload, contains('r2'));
      expect(withdrawn, isNotEmpty);
    });

    test('stopped event matching session_command_outcome_publisher withdraws whole session; id-less resolved does not', () async {
      await mount();
      final native = _FakeNativeAskAdapter();
      final readGate = Completer<List<DeliveredPushAsk>>();
      final withdrawCalls = <String>[];
      final phone = await mountPhone(
        customAdapter: native,
        readDeliveredAsks: () => readGate.future,
        onWithdrawAsk: (sessionId, {kind, eventId, requestId, deviceId, allowWholeSession = false}) async {
          withdrawCalls.add('$deviceId|$sessionId|$requestId|$allowWholeSession');
        },
      );

      final pending = phone.handleEvent(<String, dynamic>{
        ..._ask(eventId: 'evt-stop', sessionId: 's1', requestId: 'r1'),
        'device_id': 'dev-a',
      });
      // Id-less resolved must NOT cancel the in-flight ask.
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_resolved',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{'session_id': 's1'},
      });
      // Stopped event carries only session_id (no request_id/event_id).
      await phone.handleEvent(<String, dynamic>{
        'event': 'stopped',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{'session_id': 's1'},
      });
      readGate.complete(const <DeliveredPushAsk>[]);
      for (final completer in native.completers) {
        if (!completer.isCompleted) completer.complete(NotificationAskCopyOutcome.posted);
      }
      await pending;

      expect(withdrawCalls, <String>[
        'dev-a|s1|null|false',
        'dev-a|s1|null|true',
      ]);
      expect(native.pluginShown, isEmpty);
      expect(native.nativeAttempts, 0);
    });

    test('a stopped event keeps a moved request notification and withdraws a non-kept ask by request', () async {
      await mount();
      final withdrawCalls = <String>[];
      final phone = await mountPhone(
        readDeliveredAsks: () async => const <DeliveredPushAsk>[],
        onWithdrawAsk: (sessionId, {kind, eventId, requestId, deviceId, allowWholeSession = false}) async {
          withdrawCalls.add('$deviceId|$sessionId|$requestId|$allowWholeSession');
        },
      );

      await phone.handleEvent(<String, dynamic>{
        ..._ask(eventId: 'evt-moved', sessionId: 's1', requestId: 'r1'),
        'device_id': 'dev-a',
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_request',
        'device_id': 'dev-a',
        'session_id': 's1',
        'request_id': 'r1',
        'payload': <String, dynamic>{
          'request_id': 'r1',
          'session_id': 's1',
          'tool_name': 'shell',
        },
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'stopped',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'session_id': 's1',
          'kept_request_ids': ['r1'],
        },
      });
      expect(withdrawCalls, isEmpty);

      await phone.handleEvent(<String, dynamic>{
        ..._ask(eventId: 'evt-fg', sessionId: 's1', requestId: 'r2'),
        'device_id': 'dev-a',
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'tool_permission_request',
        'device_id': 'dev-a',
        'session_id': 's1',
        'request_id': 'r2',
        'payload': <String, dynamic>{
          'request_id': 'r2',
          'session_id': 's1',
          'tool_name': 'shell',
        },
      });
      await phone.handleEvent(<String, dynamic>{
        'event': 'stopped',
        'device_id': 'dev-a',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'session_id': 's1',
          'kept_request_ids': ['r-bg'],
        },
      });
      expect(withdrawCalls, <String>['dev-a|s1|r2|false']);
    });
  });
}

class _FakeNativeAskAdapter extends FakeNotificationAdapter implements NativeAskCopyPresenter {
  final List<Completer<NotificationAskCopyOutcome>> completers = <Completer<NotificationAskCopyOutcome>>[];
  final List<NotificationPresentationRequest> pluginShown = <NotificationPresentationRequest>[];
  int nativeAttempts = 0;

  @override
  Future<void> show(NotificationPresentationRequest request) async {
    pluginShown.add(request);
    await super.show(request);
  }

  @override
  Future<NotificationAskCopyOutcome?> presentAskCopy(NotificationPresentationRequest request) {
    nativeAttempts += 1;
    final completer = Completer<NotificationAskCopyOutcome>();
    completers.add(completer);
    return completer.future;
  }

  @override
  Future<void> removeAskCopies(NotificationAskCopyIdentity identity) async {}
}
