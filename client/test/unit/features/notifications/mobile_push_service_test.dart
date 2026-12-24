import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/mobile_push_service.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_message.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_token.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_deep_link.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/domain/services/mobile_foreground_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';

class _FakeAdapter implements NotificationPlatformAdapter {
  final List<NotificationPresentationRequest> shown = <NotificationPresentationRequest>[];
  final List<int> cancelled = <int>[];

  @override
  bool get isSupported => true;

  @override
  bool get supportsApprovalActions => true;

  @override
  bool get canOpenSystemSettings => false;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const <NotificationActionIntent, String>{},
    Map<NotificationKind, String> kindLabels = const <NotificationKind, String>{},
  }) async {}

  @override
  Future<NotificationPermissionStatus> checkPermission() async => NotificationPermissionStatus.granted;

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<NotificationPermissionStatus> requestPermission() async => NotificationPermissionStatus.granted;

  @override
  Future<void> show(NotificationPresentationRequest request) async => shown.add(request);

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async {
    cancelled.add(notificationId);
    return true;
  }

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> dispose() async {}
}

class _FakeTransport implements MobilePushTransport {
  final StreamController<MobilePushMessage> displayController = StreamController<MobilePushMessage>.broadcast();
  final StreamController<MobilePushMessage> interactionController = StreamController<MobilePushMessage>.broadcast();
  final StreamController<MobilePushToken> tokenController = StreamController<MobilePushToken>.broadcast();
  MobilePushMessage? initial;
  List<MobilePushMessage> pendingInteractions = <MobilePushMessage>[];
  Completer<void>? takePendingGate;
  final List<String> ackedTapIds = <String>[];
  final List<String?> visibleSessions = <String?>[];
  final List<String> callOrder = <String>[];
  List<DeliveredPushAsk> delivered = <DeliveredPushAsk>[];
  final List<DeliveredPushAsk> removed = <DeliveredPushAsk>[];

  @override
  bool get isSupported => true;

  @override
  Stream<MobilePushMessage> get displays => displayController.stream;

  @override
  Stream<MobilePushMessage> get interactions {
    callOrder.add('listen_interactions');
    return interactionController.stream;
  }

  @override
  Stream<MobilePushToken> get tokenRefreshes => tokenController.stream;

  @override
  Future<MobilePushMessage?> takeInitialMessage() async => initial;

  @override
  Future<List<MobilePushMessage>> takePendingInteractions() async {
    callOrder.add('take_pending');
    final gate = takePendingGate;
    if (gate != null) await gate.future;
    if (pendingInteractions.isNotEmpty) return List<MobilePushMessage>.from(pendingInteractions);
    return initial == null ? const <MobilePushMessage>[] : <MobilePushMessage>[initial!];
  }

  @override
  Future<void> ackInteraction(String tapId) async {
    callOrder.add('ack:$tapId');
    ackedTapIds.add(tapId);
    pendingInteractions.removeWhere((message) => message.tapId == tapId);
  }

  @override
  Future<MobilePushToken?> currentToken() async => null;

  @override
  Future<void> ensureRegistration() async {}

  @override
  Future<void> reportVisibleSession(String? sessionId) async => visibleSessions.add(sessionId);

  @override
  Future<List<DeliveredPushAsk>> deliveredAsks() async {
    callOrder.add('delivered');
    return List<DeliveredPushAsk>.from(delivered);
  }

  @override
  Future<void> removeDeliveredAsks(List<DeliveredPushAsk> asks) async {
    callOrder.add('remove');
    removed.addAll(asks);
  }

  @override
  Future<void> dispose() async {}
}

final NotificationCopy _copy = NotificationCopy(
  title: 'Fallback title',
  body: 'Fallback body',
  actionLabels: <NotificationActionIntent, String>{
    NotificationActionIntent.allowOnce: 'Allow once',
    NotificationActionIntent.allowSession: 'Allow for this session',
    NotificationActionIntent.deny: 'Deny',
    NotificationActionIntent.open: 'Open',
  },
);

/// The canonical notification event the socket also delivers.
Map<String, dynamic> _notification({
  String eventId = 'evt-1',
  String sessionId = 's1',
  String requestId = 'r1',
  String? expiresAt,
}) {
  return <String, dynamic>{
    'event': 'notification.dispatch',
    'event_id': eventId,
    'session_id': sessionId,
    'device_id': 'cloud-1',
    'payload': <String, dynamic>{
      'kind': 'permission_request',
      'urgency': 'high',
      'title': 'Approve the command?',
      'body': 'shell wants to run ls',
      'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': requestId},
      if (expiresAt != null) 'expires_at': expiresAt,
    },
  };
}

MobilePushMessage _push(
  Map<String, dynamic> event, {
  String? actionId,
  String? tapId,
}) {
  return MobilePushMessage.fromData(<String, Object?>{
    MobilePushMessage.envelopeKey: jsonEncode(event),
    if (actionId != null) MobilePushMessage.actionKey: actionId,
    if (tapId != null) MobilePushMessage.tapIdKey: tapId,
  });
}

Map<String, dynamic> _request({String eventType = 'tool_permission_request', String requestId = 'r1'}) {
  return <String, dynamic>{
    'event': eventType,
    'event_id': 'evt-ask-$eventType',
    'session_id': 's1',
    'request_id': requestId,
    'device_id': 'cloud-1',
    'payload': <String, dynamic>{
      'request_id': requestId,
      'session_id': 's1',
      'tool_name': 'shell',
      'permission_class': 'execute',
      'scope': 'once',
    },
  };
}

void main() {
  late _FakeAdapter adapter;
  late _FakeTransport transport;
  late NotificationService notifications;
  late NotificationAskRegistry asks;
  late MobilePushService service;
  late NotificationPresence presence;
  late bool authenticated;
  late DateTime now;
  late List<DeviceSuspendedRequest> responded;
  late List<NotificationActionIntent> respondedIntents;
  late List<String> opened;

  setUp(() async {
    now = DateTime.utc(2026, 1, 1, 12);
    adapter = _FakeAdapter();
    transport = _FakeTransport();
    asks = NotificationAskRegistry();
    presence = NotificationPresence.none;
    authenticated = true;
    responded = <DeviceSuspendedRequest>[];
    respondedIntents = <NotificationActionIntent>[];
    opened = <String>[];

    final router = NotificationActionRouter(
      readPendingAsk: asks.pendingFor,
      openSession: (payload) async => opened.add(payload.sessionId),
      respondToAsk: (request, intent, payload) async {
        responded.add(request);
        respondedIntents.add(intent);
      },
      clock: () => now,
    );

    notifications = NotificationService(
      adapter: adapter,
      eventStreams: const <Stream<Map<String, dynamic>>>[],
      copyResolver: (NotificationKind kind) => _copy,
      readPreferences: () => const NotificationPreferences(),
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => presence,
      readApprovalActionLabels: () => _copy.actionLabels,
      readKindLabels: () => <NotificationKind, String>{NotificationKind.permissionRequest: 'Permission requests'},
      askRegistry: asks,
      actionRouter: router,
      clock: () => now,
    );
    await notifications.start();

    service = MobilePushService(
      transport: transport,
      notifications: notifications,
      actionRouter: router,
      readPresence: () => presence,
      isAppInForeground: () => presence.windowVisible,
      isAuthenticated: () => authenticated,
      awaitReady: () async {
        transport.callOrder.add('ready');
        return <DeviceConfig>[
          DeviceConfig(
            id: 'agent-1',
            name: 'Remote',
            hardwareId: 'hw-1',
            metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
          ),
        ];
      },
      clock: () => now,
    );
  });

  tearDown(() async {
    await service.dispose();
    await notifications.dispose();
  });

  group('MobilePushService display', () {
    test('the exact session on screen raises no banner', () async {
      presence = const NotificationPresence(windowVisible: true, deviceId: 'd1', sessionId: 's1');

      final decision = await service.handleDisplay(_push(_notification()));

      expect(decision?.outcome, MobileForegroundOutcome.inAppOnly);
      expect(adapter.shown, isEmpty);
    });

    test('another session raises a heads-up notification with the Agent copy and actions', () async {
      presence = const NotificationPresence(windowVisible: true, deviceId: 'd1', sessionId: 'other');

      await service.handleDisplay(_push(_notification()));

      expect(adapter.shown, hasLength(1));
      final request = adapter.shown.single;
      expect(request.title, 'Approve the command?');
      expect(request.body, 'shell wants to run ls');
      expect(request.urgency.isInterruptive, isTrue);
      expect(request.androidChannelId, 'sanad_permission_request_high');
      expect(request.iosCategoryId, 'SANAD_PERMISSION_REQUEST');
      expect(request.actions.map((action) => action.id), containsAll(<String>['allow_once', 'deny']));
    });

    test('the same event over the socket and over push is one notification', () async {
      presence = const NotificationPresence(windowVisible: true, deviceId: 'd1', sessionId: 'other');

      await notifications.handleEvent(_notification());
      await service.handleDisplay(_push(_notification()));

      expect(adapter.shown, hasLength(1));
    });

    test('an expired arrival never wakes the device', () async {
      presence = const NotificationPresence(windowVisible: true, deviceId: 'd1', sessionId: 'other');

      final decision = await service.handleDisplay(
        _push(_notification(expiresAt: '2026-01-01T11:00:00.000Z')),
      );

      expect(decision, isNull);
      expect(adapter.shown, isEmpty);
    });

    test('an unreadable arrival is dropped instead of guessed', () async {
      final decision = await service.handleDisplay(
        MobilePushMessage.fromData(const <String, Object?>{'nothing': 'useful'}),
      );

      expect(decision, isNull);
      expect(adapter.shown, isEmpty);
    });
  });

  group('MobilePushService interaction', () {
    test('an approval is answered through the existing ask path', () async {
      asks.observe(_request());

      final outcome = await service.handleInteraction(
        _push(_notification(), actionId: 'allow_once'),
      );

      expect(outcome, NotificationActionOutcome.responded);
      expect(responded.single.requestId, 'r1');
      expect(respondedIntents.single, NotificationActionIntent.allowOnce);
      expect(opened, isEmpty);
    });

    test('a denial is answered through the same path', () async {
      asks.observe(_request());

      await service.handleInteraction(_push(_notification(), actionId: 'deny'));

      expect(respondedIntents.single, NotificationActionIntent.deny);
    });

    test('real device_id envelopes approve and deny the right Agent ask on phone and keep same session apart', () async {
      final dualService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async => opened.add(payload.sessionId),
          respondToAsk: (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
          },
          clock: () => now,
        ),
        readPresence: () => presence,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        awaitReady: () async => <DeviceConfig>[
          DeviceConfig(id: 'agent-a', name: 'A', metadata: const <String, dynamic>{'cloud_device_id': 'dev-a'}),
          DeviceConfig(id: 'agent-b', name: 'B', metadata: const <String, dynamic>{'cloud_device_id': 'dev-b'}),
        ],
        clock: () => now,
      );
      addTearDown(dualService.dispose);

      final serverEnv = <String, dynamic>{
        ..._request(requestId: 'r-a'),
        'device_id': 'dev-a',
        'hardware_id': 'hw-a',
      };
      final localEnv = <String, dynamic>{
        'type': 'device_event',
        'message_type': 'event',
        ..._request(requestId: 'r-b'),
        'device_id': 'dev-b',
        'hardware_id': 'hw-b',
      };
      asks.observe(serverEnv);
      asks.observe(localEnv);

      final outcomeA = await dualService.handleInteraction(
        _push(
          <String, dynamic>{..._notification(requestId: 'r-a'), 'device_id': 'dev-a', 'hardware_id': 'hw-a'},
          actionId: 'allow_once',
        ),
      );
      final outcomeB = await dualService.handleInteraction(
        _push(
          <String, dynamic>{..._notification(requestId: 'r-b'), 'device_id': 'dev-b', 'hardware_id': 'hw-b'},
          actionId: 'deny',
        ),
      );
      final crossAgent = await dualService.handleInteraction(
        _push(
          <String, dynamic>{..._notification(requestId: 'r-b'), 'device_id': 'dev-a', 'hardware_id': 'hw-a'},
          actionId: 'allow_once',
        ),
      );

      expect(outcomeA, NotificationActionOutcome.responded);
      expect(outcomeB, NotificationActionOutcome.responded);
      expect(crossAgent, NotificationActionOutcome.stale);
      expect(responded.map((r) => r.requestId), <String>['r-a', 'r-b']);
      expect(respondedIntents, <NotificationActionIntent>[
        NotificationActionIntent.allowOnce,
        NotificationActionIntent.deny,
      ]);
    });

    test('opening a notification navigates without answering anything', () async {
      asks.observe(_request());

      final outcome = await service.handleInteraction(_push(_notification(), actionId: 'open'));

      expect(outcome, NotificationActionOutcome.opened);
      expect(opened, <String>['s1']);
      expect(responded, isEmpty);
    });

    test('an approval for an already resolved ask is dropped', () async {
      asks.observe(_request());
      asks.observe(_request(eventType: 'tool_permission_resolved'));

      final outcome = await service.handleInteraction(
        _push(_notification(), actionId: 'allow_once'),
      );

      expect(outcome, NotificationActionOutcome.stale);
      expect(responded, isEmpty);
    });

    test('an approval for an unknown ask fails closed', () async {
      final outcome = await service.handleInteraction(
        _push(_notification(), actionId: 'allow_once'),
      );

      expect(outcome, NotificationActionOutcome.stale);
      expect(responded, isEmpty);
    });

    test('an interaction with an expired ask is stale even when the ask is pending', () async {
      asks.observe(_request());

      final outcome = await service.handleInteraction(
        _push(_notification(expiresAt: '2026-01-01T11:00:00.000Z'), actionId: 'allow_once'),
      );

      expect(outcome, NotificationActionOutcome.stale);
      expect(responded, isEmpty);
    });

    test('a launch interaction is handled once the service starts', () async {
      asks.observe(_request());
      transport.initial = _push(_notification(), actionId: 'allow_session');

      await service.start();

      expect(respondedIntents.single, NotificationActionIntent.allowSession);
    });

    test('a forged open intent never answers a permission or question or shows intent text', () async {
      asks.observe(_request());
      for (final kind in const <String>['permission_request', 'user_question']) {
        final forged = _push(
          <String, dynamic>{
            'event': 'notification.dispatch',
            'event_id': 'forged-$kind',
            'session_id': 's1',
            'request_id': 'r1',
            'payload': <String, dynamic>{
              'kind': kind,
              'urgency': 'high',
              'title': 'Forged phishing title',
              'body': 'Forged phishing body',
              'deep_link': <String, dynamic>{'session_id': 's1', 'request_id': 'r1'},
            },
          },
          actionId: 'open',
        );

        final outcome = await service.handleInteraction(forged);

        expect(outcome, NotificationActionOutcome.opened);
      }

      expect(opened, <String>['s1', 's1']);
      expect(responded, isEmpty);
      expect(adapter.shown, isEmpty);
    });

    test('a forged open intent is dropped when signed out', () async {
      authenticated = false;
      asks.observe(_request());

      final outcome = await service.handleInteraction(
        _push(_notification(), actionId: 'open'),
      );

      expect(outcome, NotificationActionOutcome.dropped);
      expect(opened, isEmpty);
      expect(responded, isEmpty);
      expect(adapter.shown, isEmpty);
    });

    test('mixed push ingress matrix opens only a known signed-in session', () async {
      final devices = <DeviceConfig>[
        DeviceConfig(
          id: 'agent-1',
          name: 'Remote',
          hardwareId: 'hw-1',
          metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
        ),
      ];
      final sessions = <String, List<Session>>{
        'agent-1': <Session>[
          Session(
            id: 'known-s1',
            title: 'Known',
            deviceId: 'agent-1',
            createdAt: now,
            updatedAt: now,
          ),
        ],
      };
      final strictOpened = <String>[];
      var signedIn = true;
      final strictService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async => strictOpened.add(payload.sessionId),
          respondToAsk: (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
          },
          clock: () => now,
        ),
        readPresence: () => presence,
        isAppInForeground: () => false,
        isAuthenticated: () => signedIn,
        openPushSession: (payload, _, isStillValid) => MobilePushService.openVerifiedPushSession(
          payload: payload,
          readDevices: () => devices,
          sessionsForDevice: (id) => sessions[id] ?? const <Session>[],
          refreshSessions: (device) async => sessions[device.id] ?? const <Session>[],
          isStillValid: isStillValid,
          openDestination: (destination) async => strictOpened.add('${destination.deviceId}:${destination.sessionId}'),
        ),
        clock: () => now,
      );
      asks.observe(_request());

      Map<String, dynamic> mixedEvent(String kind, String sessionId) => <String, dynamic>{
        'event': 'notification.dispatch',
        'event_id': 'mix-$kind-$sessionId',
        'device_id': 'cloud-1',
        'session_id': sessionId,
        'payload': <String, dynamic>{
          'kind': kind,
          'urgency': 'high',
          'title': 'Forged supplied title',
          'body': 'Forged supplied body',
          'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': 'r1'},
        },
      };

      // Unknown session while signed in -> dropped.
      expect(
        await strictService.handleInteraction(_push(mixedEvent('permission_request', 'unknown'), actionId: 'open')),
        NotificationActionOutcome.dropped,
      );
      // Signed out with known session -> dropped.
      signedIn = false;
      expect(
        await strictService.handleInteraction(_push(mixedEvent('user_question', 'known-s1'), actionId: 'open')),
        NotificationActionOutcome.dropped,
      );
      // Signed in with known session (both permission_request & user_question) -> opened only, never answered or shown.
      signedIn = true;
      expect(
        await strictService.handleInteraction(_push(mixedEvent('permission_request', 'known-s1'), actionId: 'open')),
        NotificationActionOutcome.opened,
      );
      expect(
        await strictService.handleInteraction(_push(mixedEvent('user_question', 'known-s1'), actionId: 'open')),
        NotificationActionOutcome.opened,
      );

      expect(strictOpened, <String>['agent-1:known-s1', 'agent-1:known-s1']);
      expect(responded, isEmpty);
      expect(adapter.shown, isEmpty);
      await strictService.dispose();
    });

    test(
      'cold tap waits for delayed auth and inventory, refreshes empty cache, and opens remote session once',
      () async {
        final remoteDevice = DeviceConfig(
          id: 'agent-remote',
          name: 'Workstation',
          hardwareId: 'hw-remote',
          metadata: const <String, dynamic>{'cloud_device_id': 'cloud-remote'},
        );
        final remoteSession = Session(
          id: 'remote-s1',
          title: 'Remote session',
          deviceId: 'agent-remote',
          createdAt: now,
          updatedAt: now,
        );
        Map<String, dynamic> remoteEvent(String sessionId) => <String, dynamic>{
          'event': 'notification.dispatch',
          'event_id': 'cold-$sessionId',
          'device_id': 'cloud-remote',
          'session_id': sessionId,
          'payload': <String, dynamic>{
            'kind': 'permission_request',
            'urgency': 'high',
            'title': 'Approve?',
            'body': 'shell',
            'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': 'r1'},
          },
        };

        Future<List<String>> runColdTap({
          required bool switchAccountDuringRefresh,
          required bool sessionPresentOnRefresh,
        }) async {
          final openedDestinations = <String>[];
          var authPending = true;
          var authed = false;
          var sessionKey = 'user-1:1';
          final readyCompleter = Completer<void>();

          final coldService = MobilePushService(
            transport: transport,
            notifications: notifications,
            actionRouter: NotificationActionRouter(
              readPendingAsk: asks.pendingFor,
              openSession: (_) async => openedDestinations.add('legacy-fallback'),
              respondToAsk: (_, __, ___) async {},
              clock: () => now,
            ),
            readPresence: () => NotificationPresence.none,
            isAppInForeground: () => false,
            isAuthenticated: () => authed,
            isAuthPending: () => authPending,
            readSessionKey: () => authed ? sessionKey : null,
            awaitReady: () async {
              await readyCompleter.future;
              authPending = false;
              authed = true;
              return <DeviceConfig>[remoteDevice];
            },
            openPushSession: (payload, inventory, isStillValid) => MobilePushService.openVerifiedPushSession(
              payload: payload,
              readDevices: () => inventory ?? const <DeviceConfig>[],
              sessionsForDevice: (_) => const <Session>[], // empty cache on cold start
              refreshSessions: (device) async {
                expect(device.id, 'agent-remote');
                if (switchAccountDuringRefresh) sessionKey = 'user-2:2';
                return sessionPresentOnRefresh ? <Session>[remoteSession] : const <Session>[];
              },
              isStillValid: isStillValid,
              openDestination: (destination) async =>
                  openedDestinations.add('${destination.deviceId}:${destination.sessionId}'),
            ),
            clock: () => now,
          );

          final handleFuture = coldService.handleInteraction(
            _push(remoteEvent('remote-s1'), actionId: 'open'),
          );
          readyCompleter.complete();
          await handleFuture;
          await coldService.dispose();
          return openedDestinations;
        }

        expect(
          await runColdTap(switchAccountDuringRefresh: false, sessionPresentOnRefresh: true),
          <String>['agent-remote:remote-s1'],
        );
        expect(
          await runColdTap(switchAccountDuringRefresh: true, sessionPresentOnRefresh: true),
          isEmpty,
        );
        expect(
          await runColdTap(switchAccountDuringRefresh: false, sessionPresentOnRefresh: false),
          isEmpty,
        );
      },
    );

    test('drains queued taps in order, keeps unacked tap on detach, and skips acked replay', () async {
      final order = <String>[];
      final detachCompleter = Completer<void>();
      var blockFirst = true;

      final fifoService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async {
            order.add(payload.sessionId);
            if (blockFirst && payload.sessionId == 's1') {
              await detachCompleter.future;
            }
          },
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        clock: () => now,
      );

      transport.pendingInteractions = <MobilePushMessage>[
        _push(
          _notification(eventId: 'e1', sessionId: 's1'),
          actionId: 'open',
          tapId: 'tap-1',
        ),
        _push(
          _notification(eventId: 'e2', sessionId: 's2'),
          actionId: 'open',
          tapId: 'tap-2',
        ),
      ];

      // Engine 1 takes the pending snapshot before any live tap can enter the
      // lane, starts draining tap-1, then disposes before completion.
      final start1 = fifoService.start();
      await Future<void>.delayed(Duration.zero);
      expect(transport.callOrder.indexOf('take_pending'), lessThan(transport.callOrder.indexOf('listen_interactions')));
      await fifoService.dispose();
      detachCompleter.complete();
      await start1;
      expect(transport.ackedTapIds, isEmpty);
      expect(transport.pendingInteractions, hasLength(2));

      // Replacement engine drains both in FIFO order and acks each after handling.
      blockFirst = false;
      order.clear();
      final fifoService2 = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async => order.add(payload.sessionId),
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        clock: () => now,
      );
      await fifoService2.start();
      expect(order, <String>['s1', 's2']);
      expect(transport.ackedTapIds, <String>['tap-1', 'tap-2']);
      expect(transport.pendingInteractions, isEmpty);

      // Third engine sees no acknowledged replay.
      order.clear();
      final fifoService3 = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async => order.add(payload.sessionId),
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        clock: () => now,
      );
      await fifoService3.start();
      expect(order, isEmpty);
      await fifoService2.dispose();
      await fifoService3.dispose();
    });

    test('a live tap waits for the drained tap and is acknowledged after it', () async {
      final firstGate = Completer<void>();
      final acked = <String>[];

      final serialService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async {
            if (payload.sessionId == 's1') await firstGate.future;
          },
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        clock: () => now,
      );
      // The transport records acknowledgements; the serial order is the
      // contract: tap-2 must not be acknowledged while tap-1 is still running.
      transport.pendingInteractions = <MobilePushMessage>[
        _push(
          _notification(eventId: 'e1', sessionId: 's1'),
          actionId: 'open',
          tapId: 'tap-1',
        ),
      ];

      final startFuture = serialService.start();
      await Future<void>.delayed(Duration.zero);
      transport.interactionController.add(
        _push(
          _notification(eventId: 'e2', sessionId: 's2'),
          actionId: 'open',
          tapId: 'tap-2',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(transport.ackedTapIds, isEmpty);
      firstGate.complete();
      await startFuture;
      await Future<void>.delayed(Duration.zero);

      acked.addAll(transport.ackedTapIds);
      expect(acked, <String>['tap-1', 'tap-2']);
      await serialService.dispose();
    });

    test('a live tap arriving before the pending snapshot is handled after it', () async {
      final snapshotGate = Completer<void>();
      transport.takePendingGate = snapshotGate;
      transport.pendingInteractions = <MobilePushMessage>[
        _push(
          _notification(eventId: 'e1', sessionId: 's1'),
          actionId: 'open',
          tapId: 'tap-1',
        ),
      ];

      final startFuture = service.start();
      await Future<void>.delayed(Duration.zero);
      // The tap arrives while the pending snapshot is still being read.
      transport.interactionController.add(
        _push(
          _notification(eventId: 'e2', sessionId: 's2'),
          actionId: 'open',
          tapId: 'tap-2',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      snapshotGate.complete();
      await startFuture;
      await Future<void>.delayed(Duration.zero);

      expect(opened, <String>['s1', 's2']);
      expect(transport.ackedTapIds, <String>['tap-1', 'tap-2']);
    });

    test('a queued tap binds to the account generation it arrived under', () async {
      var sessionKey = 'account-1';
      final firstGate = Completer<void>();
      final boundService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async {
            opened.add(payload.sessionId);
            if (payload.sessionId == 's1') await firstGate.future;
          },
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        readSessionKey: () => sessionKey,
        clock: () => now,
      );
      transport.pendingInteractions = <MobilePushMessage>[
        _push(
          _notification(eventId: 'e1', sessionId: 's1'),
          actionId: 'open',
          tapId: 'tap-1',
        ),
      ];

      final startFuture = boundService.start();
      await Future<void>.delayed(Duration.zero);
      transport.interactionController.add(
        _push(
          _notification(eventId: 'e2', sessionId: 's2'),
          actionId: 'open',
          tapId: 'tap-2',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // The account switches while the second tap is queued behind the first.
      sessionKey = 'account-2';
      firstGate.complete();
      await startFuture;
      await Future<void>.delayed(Duration.zero);

      expect(opened, <String>['s1']);
      expect(transport.ackedTapIds, <String>['tap-1', 'tap-2']);
      await boundService.dispose();
    });

    test('a decision requires the registered origin device, like an open', () async {
      asks.observe(_request());
      final decisionService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (payload) async => opened.add(payload.sessionId),
          respondToAsk: (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
          },
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        awaitReady: () async => <DeviceConfig>[
          DeviceConfig(
            id: 'agent-1',
            name: 'Remote',
            hardwareId: 'hw-1',
            metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
          ),
        ],
        clock: () => now,
      );

      final registered = await decisionService.handleInteraction(
        _push(<String, dynamic>{..._notification(), 'device_id': 'cloud-1'}, actionId: 'allow_once'),
      );
      // A hardware identifier is not the registered identity.
      final hardware = await decisionService.handleInteraction(
        _push(<String, dynamic>{..._notification(), 'device_id': 'hw-1'}, actionId: 'allow_once'),
      );

      expect(registered, NotificationActionOutcome.responded);
      expect(hardware, NotificationActionOutcome.dropped);
      expect(responded, hasLength(1));
      await decisionService.dispose();
    });

    test('a decision without a request id only opens the conversation', () async {
      asks.observe(_request());
      final event = <String, dynamic>{
        'event': 'notification.dispatch',
        'event_id': 'e-no-request',
        'session_id': 's1',
        'payload': <String, dynamic>{
          'kind': 'permission_request',
          'urgency': 'high',
          'title': 'Approve?',
          'body': 'shell wants to run ls',
          'deep_link': <String, dynamic>{'session_id': 's1'},
        },
      };

      final outcome = await service.handleInteraction(_push(event, actionId: 'allow_once'));

      expect(outcome, NotificationActionOutcome.opened);
      expect(opened, <String>['s1']);
      expect(responded, isEmpty);
    });

    test('opening a push session accepts only one explicit registered origin', () async {
      final devices = <DeviceConfig>[
        DeviceConfig(
          id: 'agent-1',
          name: 'Remote',
          hardwareId: 'hw-1',
          metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
        ),
        DeviceConfig(
          id: 'agent-2',
          name: 'Duplicate',
          hardwareId: 'hw-2',
          metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
        ),
      ];
      final sessions = <String, List<Session>>{
        'agent-1': <Session>[
          Session(id: 'known-s1', title: 'Known', deviceId: 'agent-1', createdAt: now, updatedAt: now),
        ],
      };
      final opened = <String>[];

      Future<bool> open(String? deviceId, String? hardwareId) {
        return MobilePushService.openVerifiedPushSession(
          payload: NotificationPayload(
            eventId: 'e1',
            kind: NotificationKind.permissionRequest,
            urgency: NotificationUrgency.high,
            deepLink: const NotificationDeepLink(sessionId: 'known-s1', requestId: 'r1'),
            collapseKey: 'k',
            notificationId: 1,
            deviceId: deviceId,
            hardwareId: hardwareId,
          ),
          readDevices: () => devices,
          sessionsForDevice: (id) => sessions[id] ?? const <Session>[],
          refreshSessions: (device) async => sessions[device.id] ?? const <Session>[],
          isStillValid: () => true,
          openDestination: (destination) async => opened.add('${destination.sessionId}'),
        );
      }

      // The hardware id of a registered row is not its registered identity.
      expect(await open(null, 'hw-1'), isFalse);
      // A canonical id carried by two rows is ambiguous, so nothing opens.
      expect(await open('cloud-1', null), isFalse);
      expect(opened, isEmpty);

      // The unambiguous registered identity still opens the exact session.
      devices.removeLast();
      expect(await open('cloud-1', null), isTrue);
      expect(opened, <String>['known-s1']);
    });

    test('an interaction resolves against the bootstrap snapshot, not cached state', () async {
      final snapshotDevice = DeviceConfig(
        id: 'agent-fresh',
        name: 'Fresh',
        metadata: const <String, dynamic>{'cloud_device_id': 'cloud-fresh'},
      );
      final opened = <String>[];
      final snapshotService = MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async => opened.add('legacy'),
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => false,
        isAuthenticated: () => true,
        awaitReady: () async => <DeviceConfig>[snapshotDevice],
        openPushSession: (payload, inventory, isStillValid) => MobilePushService.openVerifiedPushSession(
          payload: payload,
          readDevices: () => inventory ?? const <DeviceConfig>[],
          sessionsForDevice: (_) => <Session>[
            Session(id: 'remote-s1', title: 'Remote', deviceId: 'agent-fresh', createdAt: now, updatedAt: now),
          ],
          refreshSessions: (device) async => const <Session>[],
          isStillValid: isStillValid,
          openDestination: (destination) async => opened.add('${destination.sessionId}'),
        ),
        clock: () => now,
      );

      final outcome = await snapshotService.handleInteraction(
        _push(<String, dynamic>{
          ..._notification(sessionId: 'remote-s1'),
          // The explicit registered identity the fresh snapshot carries.
          'device_id': 'cloud-fresh',
        }, actionId: 'open'),
      );

      expect(outcome, NotificationActionOutcome.opened);
      expect(opened, <String>['remote-s1']);
      await snapshotService.dispose();
    });
  });

  group('MobilePushService replay-proven reconciliation', () {
    DeliveredPushAsk ask(
      String sessionId,
      String requestId, {
      String kind = 'permission_request',
      String eventId = '',
      String deviceId = '',
    }) =>
        DeliveredPushAsk(
          handle: '$deviceId:$sessionId:$requestId',
          sessionId: sessionId,
          kind: kind,
          eventId: eventId,
          requestId: requestId,
          deviceId: deviceId,
        );

    MobilePushService buildReconcileService({
      String? Function()? readSessionKey,
      Future<List<DeviceConfig>?> Function()? awaitReady,
      bool Function(DeliveredPushAsk ask)? isAskResolvedByReplay,
      Duration? deliveredReadTimeout,
    }) {
      return MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async {},
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => presence,
        isAppInForeground: () => presence.windowVisible,
        isAuthenticated: () => authenticated,
        readSessionKey: readSessionKey ?? () => 'acct-1:1',
        awaitReady: awaitReady ??
            () async => <DeviceConfig>[
                  DeviceConfig(id: 'agent-1', name: 'Remote', metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'}),
                ],
        isAskResolvedByReplay: isAskResolvedByReplay ?? (entry) => asks.isProvenResolved(sessionId: entry.sessionId, deviceId: entry.deviceId, requestId: entry.requestId),
        deliveredReadTimeout: deliveredReadTimeout,
        clock: () => now,
      );
    }

    test('opening or resuming an unanswered conversation removes nothing', () async {
      presence = const NotificationPresence(windowVisible: true, deviceId: 'cloud-1', sessionId: 'A');
      transport.delivered = <DeliveredPushAsk>[ask('A', 'a1', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('offline then opened removes only asks proven resolved by replay', () async {
      asks.observe(<String, dynamic>{
        ..._request(requestId: 'a1', eventType: 'tool_permission_resolved'),
        'session_id': 'A',
        'device_id': 'cloud-1',
      });
      transport.delivered = <DeliveredPushAsk>[
        ask('A', 'a1', deviceId: 'cloud-1'),
        ask('A', 'a2', deviceId: 'cloud-1'),
        ask('B', 'b1', deviceId: 'cloud-1'),
        ask('A', 'result', kind: 'completed', deviceId: 'cloud-1'),
      ];
      final reconcileService = buildReconcileService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed.map((entry) => entry.requestId), <String>['a1']);
      await reconcileService.dispose();
    });

    test('bootstrap failure or timeout removes nothing', () async {
      asks.observe(<String, dynamic>{
        ..._request(requestId: 'a1', eventType: 'tool_permission_resolved'),
        'session_id': 'A',
      });
      transport.delivered = <DeliveredPushAsk>[ask('A', 'a1')];
      final offlineService = buildReconcileService(awaitReady: () async => null);

      await offlineService.reconcileDeliveredAsks();

      expect(transport.removed, isEmpty);
      expect(transport.callOrder, isNot(contains('delivered')));
      await offlineService.dispose();
    });

    test('tray read failure or timeout removes nothing', () async {
      final failingTransport = _FailingDeliveredTransport();
      final reconcileService = MobilePushService(
        transport: failingTransport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async {},
          respondToAsk: (_, __, ___) async {},
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        isAppInForeground: () => true,
        isAuthenticated: () => true,
        readSessionKey: () => 'acct-1:1',
        awaitReady: () async => <DeviceConfig>[DeviceConfig(id: 'agent-1', name: 'Remote')],
        isAskResolvedByReplay: (_) => true,
        deliveredReadTimeout: const Duration(milliseconds: 20),
        clock: () => now,
      );

      await reconcileService.reconcileDeliveredAsks();

      expect(failingTransport.removedCount, 0);
      await reconcileService.dispose();
    });

    test('account switch during bootstrap leaves past-account tray untouched', () async {
      var sessionKey = 'acct-1:1';
      final gate = Completer<List<DeviceConfig>?>();
      transport.delivered = <DeliveredPushAsk>[ask('A', 'a1')];
      final reconcileService = buildReconcileService(
        readSessionKey: () => sessionKey,
        awaitReady: () => gate.future,
        isAskResolvedByReplay: (_) => true,
      );

      final pending = reconcileService.reconcileDeliveredAsks();
      sessionKey = 'acct-2:2';
      gate.complete(<DeviceConfig>[DeviceConfig(id: 'agent-2', name: 'Other')]);
      await pending;

      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('two Agents with the same session and kind remove only the resolved Agent', () async {
      asks.observe(<String, dynamic>{
        ..._request(requestId: 'r1', eventType: 'tool_permission_resolved'),
        'session_id': 's1',
        'device_id': 'dev-a',
      });
      transport.delivered = <DeliveredPushAsk>[
        ask('s1', 'r1', deviceId: 'dev-a'),
        ask('s1', 'r1', deviceId: 'dev-b'),
      ];
      final reconcileService = buildReconcileService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed.map((entry) => entry.deviceId), <String>['dev-a']);
      await reconcileService.dispose();
    });

    test('id-less removeMatchingDeliveredAsks requires allowWholeSession', () async {
      transport.delivered = <DeliveredPushAsk>[
        ask('s1', 'r1', deviceId: 'dev-a'),
        ask('s1', 'r2', deviceId: 'dev-b'),
      ];
      final withdrawalService = buildReconcileService();

      await withdrawalService.removeMatchingDeliveredAsks(sessionId: 's1', deviceId: 'dev-a');
      expect(transport.removed, isEmpty);

      await withdrawalService.removeMatchingDeliveredAsks(
        sessionId: 's1',
        deviceId: 'dev-a',
        allowWholeSession: true,
      );
      expect(transport.removed.map((entry) => entry.deviceId), <String>['dev-a']);
      await withdrawalService.dispose();
    });
  });
}

class _FailingDeliveredTransport extends _FakeTransport {
  int removedCount = 0;

  @override
  Future<List<DeliveredPushAsk>> deliveredAsks() async => throw StateError('tray unavailable');

  @override
  Future<void> removeDeliveredAsks(List<DeliveredPushAsk> asks) async {
    removedCount += asks.length;
  }
}
