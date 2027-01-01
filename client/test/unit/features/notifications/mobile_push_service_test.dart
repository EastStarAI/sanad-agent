import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_event_handler.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/mobile_push_service.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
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

import '../../../mocks/mock_socket_service.dart';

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
  Completer<void>? deliveredGate;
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
    final gate = deliveredGate;
    if (gate != null) await gate.future;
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

/// Drives a real conversation store through the socket command/event path so
/// delivered-ask reconciliation reads the same snapshots production loads.
class _AskSnapshotHarness {
  _AskSnapshotHarness({String cloudDeviceId = 'cloud-1'}) {
    this.cloudDeviceId = cloudDeviceId;
    agentId = 'agent-$cloudDeviceId';
    socket = FakeSanadSocketService(hardwareId: agentId)..setConnected(true);
    device = DeviceConfig(
      id: agentId,
      name: 'SanadAgent',
      metadata: <String, dynamic>{'cloud_device_id': cloudDeviceId},
    );
    gateway = SocketConversationCommandGateway(config: device, controller: socket);
    store = DeviceConversationStore();
    final mapper = UnifiedDeviceMapper();
    commands = ConversationCommands(gateway: gateway, conversationStore: store, mapper: mapper);
    handler = ConversationEventHandler(
      device: device,
      gateway: gateway,
      conversationStore: store,
      mapper: mapper,
    );
  }

  late final String cloudDeviceId;
  late final String agentId;
  late final FakeSanadSocketService socket;
  late final DeviceConfig device;
  late final SocketConversationCommandGateway gateway;
  late final DeviceConversationStore store;
  late final ConversationCommands commands;
  late final ConversationEventHandler handler;

  bool deviceConnected = true;

  /// Loads one history snapshot from a received `session_history` envelope.
  ///
  /// [beforeReply] runs after the Client issued the command and before its
  /// reply arrives, so a test can invalidate the snapshot or deliver a live
  /// ask while the read is in flight.
  Future<void> hydrateSessionHistory({
    required String sessionId,
    required List<String> openRequestIds,
    String? singletonRequestId,
    String executionState = 'idle',
    int revision = 1,
    Future<void> Function()? beforeReply,
  }) async {
    final load = commands.loadSessionHistory(sessionId);
    final command = socket.capturedCommands.lastWhere(
      (entry) => entry['command'] == 'get_session_history',
    );
    final payload = command['payload'] as Map<String, dynamic>;
    final requestId = payload['request_id'] as String;
    await beforeReply?.call();
    socket.eventRouter.routeEvent(<String, dynamic>{
      'device_id': agentId,
      'event': 'session_history',
      'request_id': requestId,
      'payload': <String, dynamic>{
        'request_id': requestId,
        'session_id': sessionId,
        'messages': const <Map<String, dynamic>>[],
        'pending_permission_request_ids': openRequestIds,
        if (singletonRequestId != null)
          'pending_permission_request': <String, dynamic>{
            'request_id': singletonRequestId,
            'session_id': sessionId,
            'tool_name': 'shell_execute',
          },
        'execution_snapshot': <String, dynamic>{
          'session_id': sessionId,
          'state': executionState,
          'revision': revision,
        },
      },
    });
    await load;
  }

  Future<void> deliverLiveAsk(String sessionId, String requestId) async {
    handler.handleIncomingEvent(<String, dynamic>{
      'device_id': agentId,
      'event': 'tool_permission_request',
      'payload': <String, dynamic>{
        'session_id': sessionId,
        'request_id': requestId,
        'tool_name': 'shell_execute',
      },
    });
    await Future<void>.delayed(Duration.zero);
  }

  DeliveredAskState resolve(DeliveredPushAsk ask) {
    final attention = store.currentAttentionStates[ask.sessionId];
    final executionState = attention?.executionSnapshot.state;
    return MobilePushService.askState(
      delivered: ask,
      sessionKnown: attention != null,
      pendingStateKnown: attention?.pendingStateKnown ?? false,
      awaitingAsk:
          executionState == SessionExecutionState.waiting || executionState == SessionExecutionState.blocked,
      pendingRequestIds: <String>[
        for (final request in attention?.pendingSuspendedRequests ?? const <DeviceSuspendedRequest>[])
          request.requestId,
      ],
      deviceConnected: deviceConnected,
    );
  }

  DeliveredPushAsk deliveredAsk({
    required String sessionId,
    required String requestId,
    String? deviceId,
    String kind = 'permission_request',
  }) => DeliveredPushAsk(
    handle: '${deviceId ?? cloudDeviceId}:$sessionId:$requestId',
    sessionId: sessionId,
    kind: kind,
    requestId: requestId,
    deviceId: deviceId ?? cloudDeviceId,
  );

  void dispose() {
    handler.dispose();
    gateway.dispose();
    store.dispose();
    socket.dispose();
  }
}

Map<String, dynamic> _snapshotAsk({required String sessionId, required String requestId}) =>
    <String, dynamic>{
      'request_id': requestId,
      'session_id': sessionId,
      'tool_name': 'shell_execute',
      'permission_class': 'execute',
      'scope': 'once',
      'tool_input': <String, dynamic>{'command': 'echo push-r3-row1'},
      'tool': <String, dynamic>{'name': 'shell_execute'},
    };

Map<String, dynamic> _historyRow(String sessionId, String content) => <String, dynamic>{
  'id': 'row-$sessionId',
  'event_id': 'row-$sessionId',
  'sender': 'user',
  'type': 'user_message',
  'content': content,
  'created_at': '2026-01-01T00:00:00Z',
  'session_id': sessionId,
};

Map<String, dynamic> _historyReply({
  required String sessionId,
  required String requestId,
  List<Map<String, dynamic>> pending = const <Map<String, dynamic>>[],
  List<Map<String, dynamic>> messages = const <Map<String, dynamic>>[],
  String deviceId = 'cloud-1',
}) => <String, dynamic>{
  'device_id': deviceId,
  'hardware_id': deviceId,
  'type': 'event',
  'event': 'session_history',
  'event_id': 'evt-history-$requestId',
  'session_id': sessionId,
  'request_id': requestId,
  'payload': <String, dynamic>{
    'request_id': requestId,
    'session_id': sessionId,
    'messages': messages,
    'execution_snapshot': <String, dynamic>{
      'session_id': sessionId,
      'state': 'blocked',
      'revision': 1,
    },
    'pending_permission_request': pending.isEmpty ? null : pending.first,
    'pending_permission_request_ids': <String>[
      for (final ask in pending) ask['request_id'] as String,
    ],
    'pending_permission_requests': pending,
  },
};

/// Cold-start push interaction fed by the real socket event stream the
/// NotificationService consumes, with a real history command for ask reads.
class _ColdStartSnapshotHarness {
  _ColdStartSnapshotHarness({bool readAskSessionOnWait = false}) {
    socket = FakeSanadSocketService(hardwareId: 'cloud-1')..setConnected(true);
    device = DeviceConfig(
      id: 'agent-cloud-1',
      name: 'SanadAgent',
      hardwareId: 'cloud-1',
      metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
    );
    gateway = SocketConversationCommandGateway(config: device, controller: socket);
    store = DeviceConversationStore();
    final mapper = UnifiedDeviceMapper();
    commands = ConversationCommands(
      gateway: gateway,
      conversationStore: store,
      mapper: mapper,
    );
    handler = ConversationEventHandler(
      device: device,
      gateway: gateway,
      conversationStore: store,
      mapper: mapper,
    );
    asks = NotificationAskRegistry();
    transport = _FakeTransport();
    adapter = _FakeAdapter();
    router = NotificationActionRouter(
      readPendingAsk: asks.pendingFor,
      askRegistry: asks,
      waitTimeout: const Duration(seconds: 15),
      openSession: (_) async => true,
      openVerifiedSession: (_) async {
        verifiedOpened.add('opened');
        return true;
      },
      respondToAsk: (request, intent, payload) async {
        responded.add((requestId: request.requestId, intent: intent));
        return true;
      },
      prepareAskSession: readAskSessionOnWait
          ? (payload) async {
              if (await ready() == null) return;
              await commands.querySessionHistory(payload.sessionId);
            }
          : null,
      clock: () => now,
    );
    notifications = NotificationService(
      adapter: adapter,
      eventStreams: <Stream<Map<String, dynamic>>>[socket.events],
      copyResolver: (_) => _copy,
      readPreferences: () => const NotificationPreferences(),
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => NotificationPresence.none,
      readApprovalActionLabels: () => _copy.actionLabels,
      readKindLabels: () => const <NotificationKind, String>{},
      askRegistry: asks,
      actionRouter: router,
      clock: () => now,
    );
    mobile = MobilePushService(
      transport: transport,
      notifications: notifications,
      actionRouter: router,
      readPresence: () => NotificationPresence.none,
      isAppInForeground: () => false,
      isAuthenticated: () => true,
      readSessionKey: () => 'user-a:1',
      awaitReady: ready,
      isAskResolvedByReplay: (ask) => asks.isProvenResolved(
        sessionId: ask.sessionId,
        deviceId: ask.deviceId,
        requestId: ask.requestId,
      ),
      clock: () => now,
    );
  }

  final DateTime now = DateTime.utc(2026, 1, 1, 12);
  late final FakeSanadSocketService socket;
  late final DeviceConfig device;
  late final SocketConversationCommandGateway gateway;
  late final DeviceConversationStore store;
  late final ConversationCommands commands;
  late final ConversationEventHandler handler;
  late final NotificationAskRegistry asks;
  late final _FakeTransport transport;
  late final _FakeAdapter adapter;
  late final NotificationActionRouter router;
  late final NotificationService notifications;
  late final MobilePushService mobile;
  final List<({String requestId, NotificationActionIntent intent})> responded = [];
  final List<String> verifiedOpened = [];
  Completer<void>? readinessGate;

  Future<List<DeviceConfig>?> ready() async {
    final gate = readinessGate;
    if (gate != null) await gate.future;
    return <DeviceConfig>[device];
  }

  Future<void> start() async {
    await notifications.start();
    await mobile.start();
  }

  List<Map<String, dynamic>> historyCommands() => <Map<String, dynamic>>[
    for (final command in socket.capturedCommands)
      if (command['command'] == 'get_session_history') command,
  ];

  void emitHistory({
    required String sessionId,
    required String requestId,
    List<Map<String, dynamic>> pending = const <Map<String, dynamic>>[],
    List<Map<String, dynamic>> messages = const <Map<String, dynamic>>[],
  }) {
    socket.debugEmitEvent(
      _historyReply(
        sessionId: sessionId,
        requestId: requestId,
        pending: pending,
        messages: messages,
      ),
      route: true,
    );
  }

  Future<void> dispose() async {
    await mobile.dispose();
    await notifications.dispose();
    handler.dispose();
    gateway.dispose();
    store.dispose();
    socket.dispose();
  }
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
      askRegistry: asks,
      openSession: (payload) async { opened.add(payload.sessionId); return true; },
      respondToAsk: (request, intent, payload) async {
        responded.add(request);
        respondedIntents.add(intent);
        return true;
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

  NotificationActionRouter buildRouter({
    Duration waitTimeout = Duration.zero,
    Future<bool> Function(DeviceSuspendedRequest, NotificationActionIntent, NotificationPayload)? respondToAsk,
    Future<bool> Function(NotificationPayload)? openSession,
    Future<bool> Function(NotificationPayload)? openVerifiedSession,
  }) {
    return NotificationActionRouter(
      readPendingAsk: asks.pendingFor,
      askRegistry: asks,
      waitTimeout: waitTimeout,
      openSession: openSession ??
          (payload) async {
            opened.add(payload.sessionId);
            return true;
          },
      openVerifiedSession: openVerifiedSession,
      respondToAsk: respondToAsk ??
          (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
            return true;
          },
      clock: () => now,
    );
  }

  MobilePushService buildDecisionService({
    NotificationAskRegistry? registry,
    String? Function()? readSessionKey,
    Duration waitTimeout = Duration.zero,
    PushInventoryReader? awaitReady,
    PushSessionOpener? openPushSession,
    Future<bool> Function(DeviceSuspendedRequest, NotificationActionIntent, NotificationPayload)? respondToAsk,
    Future<bool> Function(NotificationPayload)? openSession,
    Future<bool> Function(NotificationPayload)? openVerifiedSession,
  }) {
    final ready = awaitReady ??
        () async => <DeviceConfig>[
              DeviceConfig(
                id: 'agent-1',
                name: 'Remote',
                hardwareId: 'hw-1',
                metadata: const <String, dynamic>{'cloud_device_id': 'cloud-1'},
              ),
            ];
    Future<bool> verifiedOpen(NotificationPayload payload) async {
      final inventory = await ready();
      if (!authenticated) return false;
      final opener = openPushSession;
      if (opener == null) return false;
      return opener(payload, inventory, () => authenticated);
    }

    return MobilePushService(
      transport: transport,
      notifications: notifications,
      actionRouter: buildRouter(
        waitTimeout: waitTimeout,
        respondToAsk: respondToAsk,
        openSession: openSession,
        openVerifiedSession: openVerifiedSession ??
            (waitTimeout > Duration.zero ? verifiedOpen : null),
      ),
      readPresence: () => presence,
      isAppInForeground: () => false,
      isAuthenticated: () => authenticated,
      readSessionKey: readSessionKey ?? () => authenticated ? 'user-a:1' : null,
      openPushSession: openPushSession,
      awaitReady: ready,
      isAskResolvedByReplay: (ask) => (registry ?? asks).isProvenResolved(
        sessionId: ask.sessionId,
        deviceId: ask.deviceId,
        requestId: ask.requestId,
      ),
      clock: () => now,
    );
  }

  group('MobilePushService display', () {
    test('the exact session on screen raises no banner', () async {
      presence = const NotificationPresence(
        windowVisible: true,
        deviceId: 'd1',
        sessionId: 's1',
        atEnd: true,
      );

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
          askRegistry: asks,
          openSession: (payload) async { opened.add(payload.sessionId); return true; },
          respondToAsk: (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
            return true;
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
      asks.observe(<String, dynamic>{
        ..._request(requestId: 'r-c'),
        'device_id': 'dev-b',
        'hardware_id': 'hw-b',
      });
      final crossAgent = await dualService.handleInteraction(
        _push(
          <String, dynamic>{..._notification(requestId: 'r-c'), 'device_id': 'dev-a', 'hardware_id': 'hw-a'},
          actionId: 'allow_once',
        ),
      );

      expect(outcomeA, NotificationActionOutcome.responded);
      expect(outcomeB, NotificationActionOutcome.responded);
      // The ask itself is the decision authority: the notification names
      // request r-c, so it answers r-c on its own Agent even when the payload
      // metadata names another device.
      expect(crossAgent, NotificationActionOutcome.responded);
      expect(responded.map((r) => r.requestId), <String>['r-a', 'r-b', 'r-c']);
      expect(respondedIntents, <NotificationActionIntent>[
        NotificationActionIntent.allowOnce,
        NotificationActionIntent.deny,
        NotificationActionIntent.allowOnce,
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

    test('an approval with no pending ask fails closed on the zero-wait path', () async {
      final outcome = await service.handleInteraction(
        _push(_notification(), actionId: 'allow_once'),
      );

      expect(outcome, NotificationActionOutcome.stale);
      expect(responded, isEmpty);
      expect(opened, isEmpty);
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
          openSession: (payload) async { strictOpened.add(payload.sessionId); return true; },
          respondToAsk: (request, intent, payload) async {
            responded.add(request);
            respondedIntents.add(intent);
            return true;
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
          openDestination: (destination) async {
            strictOpened.add('${destination.deviceId}:${destination.sessionId}');
            return true;
          },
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
              openSession: (_) async { openedDestinations.add('legacy-fallback'); return true; },
              respondToAsk: (_, __, ___) async => true,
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
              openDestination: (destination) async {
                openedDestinations.add('${destination.deviceId}:${destination.sessionId}');
                return true;
              },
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
            return true;
          },
          respondToAsk: (_, __, ___) async => true,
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
          openSession: (payload) async { order.add(payload.sessionId); return true; },
          respondToAsk: (_, __, ___) async => true,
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
          openSession: (payload) async { order.add(payload.sessionId); return true; },
          respondToAsk: (_, __, ___) async => true,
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
            return true;
          },
          respondToAsk: (_, __, ___) async => true,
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
            return true;
          },
          respondToAsk: (_, __, ___) async => true,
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
      expect(transport.ackedTapIds, <String>['tap-1']);
      await boundService.dispose();
    });

    test('a decision is decided by the pending ask, not the device inventory', () async {
      asks.observe(_request());
      final decisionService = buildDecisionService(
        awaitReady: () async => <DeviceConfig>[],
      );

      asks.observe(_request(requestId: 'r1'));
      final stored = await decisionService.handleInteraction(
        _push(<String, dynamic>{..._notification(requestId: 'r1'), 'device_id': 'cloud-1'}, actionId: 'allow_once'),
      );
      // The payload metadata does not match the inventory; the ask still
      // decides because its request id is the pending ask.
      asks.observe(_request(requestId: 'r2'));
      final hardware = await decisionService.handleInteraction(
        _push(<String, dynamic>{..._notification(requestId: 'r2'), 'device_id': 'hw-1'}, actionId: 'allow_once'),
      );
      // A drained interaction from a closed-app launch travels the same path.
      asks.observe(_request(requestId: 'r-drained'));
      transport.pendingInteractions = <MobilePushMessage>[
        _push(
          <String, dynamic>{..._notification(requestId: 'r-drained'), 'device_id': 'hw-1'},
          actionId: 'deny',
          tapId: 'tap-drained',
        ),
      ];
      await decisionService.start();

      expect(stored, NotificationActionOutcome.responded);
      expect(hardware, NotificationActionOutcome.responded);
      expect(responded.map((request) => request.requestId), <String>['r1', 'r2', 'r-drained']);
      expect(respondedIntents, <NotificationActionIntent>[
        NotificationActionIntent.allowOnce,
        NotificationActionIntent.allowOnce,
        NotificationActionIntent.deny,
      ]);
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
          openDestination: (destination) async {
            opened.add('${destination.sessionId}');
            return true;
          },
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
          openSession: (_) async { opened.add('legacy'); return true; },
          respondToAsk: (_, __, ___) async => true,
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
          openDestination: (destination) async {
            opened.add('${destination.sessionId}');
            return true;
          },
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

  group('MobilePushService closed-app decisions', () {
    test('an ask arriving after more than 8 s is still answered within the bound', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(_push(_notification(requestId: 'r-late'), actionId: 'allow_once'))
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);

        now = now.add(const Duration(seconds: 9));
        async.elapse(const Duration(seconds: 9));
        asks.observe(_request(requestId: 'r-late'));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(responded.single.requestId, 'r-late');
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('when the bound ends without the ask the ask conversation opens', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        final verifiedOpened = <String>[];
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          openPushSession: (payload, inventory, isStillValid) async {
            verifiedOpened.add(payload.sessionId);
            return true;
          },
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r-missing'),
                  actionId: 'deny',
                  tapId: 'tap-missing',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(opened, isEmpty);
        expect(transport.ackedTapIds, isEmpty);

        now = now.add(const Duration(seconds: 15));
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.opened);
        expect(opened, isEmpty);
        expect(verifiedOpened, <String>['s1']);
        expect(responded, isEmpty);
        expect(transport.ackedTapIds, <String>['tap-missing']);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('the bound counts from the moment the app takes the press, including queue time', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        final gate = Completer<void>();
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          openPushSession: (payload, inventory, isStillValid) async {
            if (payload.sessionId == 'hold') {
              await gate.future;
              return true;
            }
            opened.add(payload.sessionId);
            return true;
          },
        );
        unawaited(decisionService.start());
        async.flushMicrotasks();

        transport.interactionController.add(
          _push(_notification(eventId: 'e-hold', sessionId: 'hold'), actionId: 'open', tapId: 'tap-hold'),
        );
        async.flushMicrotasks();
        transport.interactionController.add(
          _push(_notification(eventId: 'e-late', requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-late'),
        );
        async.flushMicrotasks();

        now = now.add(const Duration(seconds: 10));
        async.elapse(const Duration(seconds: 10));
        gate.complete();
        async.flushMicrotasks();
        expect(opened, isEmpty);

        now = now.add(const Duration(seconds: 5));
        async.elapse(const Duration(seconds: 5));
        async.flushMicrotasks();
        expect(opened, <String>['s1']);

        now = now.add(const Duration(seconds: 1));
        async.elapse(const Duration(seconds: 1));
        asks.observe(_request(requestId: 'r1'));
        async.flushMicrotasks();
        expect(responded, isEmpty);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('a repeated press for the same ask is answered once in the same run', () async {
      asks.observe(_request(requestId: 'r1'));
      final decisionService = buildDecisionService();

      final first = await decisionService.handleInteraction(
        _push(_notification(requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-1'),
      );
      final second = await decisionService.handleInteraction(
        _push(_notification(requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-2'),
      );

      expect(first, NotificationActionOutcome.responded);
      expect(second, NotificationActionOutcome.responded);
      expect(responded, hasLength(1));
      expect(transport.ackedTapIds, <String>['tap-1', 'tap-2']);
      await decisionService.dispose();
    });

    test('a press is acknowledged only after the ask is answered', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r-ack'),
                  actionId: 'allow_once',
                  tapId: 'tap-ack',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(transport.ackedTapIds, isEmpty);

        now = now.add(const Duration(seconds: 2));
        async.elapse(const Duration(seconds: 2));
        asks.observe(_request(requestId: 'r-ack'));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(responded.single.requestId, 'r-ack');
        expect(transport.ackedTapIds, <String>['tap-ack']);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('a dropped or expired press is not acknowledged', () async {
      asks.observe(_request(requestId: 'r-exp'));
      authenticated = false;
      final decisionService = buildDecisionService();

      final signedOut = await decisionService.handleInteraction(
        _push(_notification(requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-outside'),
      );
      expect(signedOut, NotificationActionOutcome.dropped);

      authenticated = true;
      final expired = await decisionService.handleInteraction(
        _push(
          _notification(
            eventId: 'evt-exp',
            requestId: 'r-exp',
            expiresAt: now.subtract(const Duration(seconds: 1)).toIso8601String(),
          ),
          actionId: 'allow_once',
          tapId: 'tap-expired',
        ),
      );
      expect(expired, NotificationActionOutcome.stale);
      expect(responded, isEmpty);
      expect(opened, isEmpty);
      expect(transport.ackedTapIds, isEmpty);
      await decisionService.dispose();
    });

    test('a sign-out during the wait drops the press without answering or acknowledging', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r-out'),
                  actionId: 'allow_once',
                  tapId: 'tap-out',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        authenticated = false;
        asks.observe(_request(requestId: 'r-out'));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.dropped);
        expect(responded, isEmpty);
        expect(opened, isEmpty);
        expect(transport.ackedTapIds, isEmpty);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('an account switch during the wait drops the press without answering or acknowledging', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        var sessionKey = 'user-a:1';
        final decisionService = buildDecisionService(
          readSessionKey: () => sessionKey,
          waitTimeout: const Duration(seconds: 15),
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r-switch'),
                  actionId: 'allow_once',
                  tapId: 'tap-switch',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        sessionKey = 'user-b:2';
        asks.observe(_request(requestId: 'r-switch'));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.dropped);
        expect(responded, isEmpty);
        expect(opened, isEmpty);
        expect(transport.ackedTapIds, isEmpty);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('a decision is never applied to a newer ask of the same session', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        asks.observe(_request(requestId: 'r-old'));
        asks.observe(_request(requestId: 'r-new'));
        final verifiedOpened = <String>[];
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          openPushSession: (payload, inventory, isStillValid) async {
            verifiedOpened.add(payload.sessionId);
            return true;
          },
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(_notification(requestId: 'r-old'), actionId: 'allow_once'),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(responded, isEmpty);

        now = now.add(const Duration(seconds: 15));
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.opened);
        expect(responded, isEmpty);
        expect(opened, isEmpty);
        expect(verifiedOpened, <String>['s1']);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('a press whose answer did not leave is not acknowledged or marked sent', () async {
      asks.observe(_request(requestId: 'r1'));
      var offline = true;
      final decisionService = buildDecisionService(
        respondToAsk: (request, intent, payload) async {
          if (offline) throw StateError('The Agent is not reachable; the response was not sent.');
          responded.add(request);
          respondedIntents.add(intent);
          return true;
        },
      );

      final first = await decisionService.handleInteraction(
        _push(_notification(requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-1'),
      );
      expect(first, NotificationActionOutcome.dropped);
      expect(responded, isEmpty);
      expect(transport.ackedTapIds, isEmpty);

      offline = false;
      final second = await decisionService.handleInteraction(
        _push(_notification(requestId: 'r1'), actionId: 'allow_once', tapId: 'tap-2'),
      );
      expect(second, NotificationActionOutcome.responded);
      expect(responded.map((request) => request.requestId), <String>['r1']);
      expect(transport.ackedTapIds, <String>['tap-2']);
      await decisionService.dispose();
    });

    test('a press while offline waits inside the bound and sends once when connected', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        asks.observe(_request(requestId: 'r1'));
        var offline = true;
        var sends = 0;
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          respondToAsk: (request, intent, payload) async {
            if (offline) throw StateError('The Agent is not reachable; the response was not sent.');
            sends++;
            responded.add(request);
            respondedIntents.add(intent);
            return true;
          },
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r1'),
                  actionId: 'allow_once',
                  tapId: 'tap-offline',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(transport.ackedTapIds, isEmpty);

        now = now.add(const Duration(seconds: 4));
        async.elapse(const Duration(seconds: 4));
        offline = false;
        now = now.add(const Duration(milliseconds: 300));
        async.elapse(const Duration(milliseconds: 300));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(sends, 1);
        expect(responded.map((request) => request.requestId), <String>['r1']);
        expect(transport.ackedTapIds, <String>['tap-offline']);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('when the bound ends without a sent answer the verified opener opens and acknowledges', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        asks.observe(_request(requestId: 'r1'));
        final verifiedOpened = <String>[];
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          respondToAsk: (_, __, ___) async => throw StateError('offline'),
          openPushSession: (payload, inventory, isStillValid) async {
            verifiedOpened.add(payload.sessionId);
            return true;
          },
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r1'),
                  actionId: 'allow_once',
                  tapId: 'tap-1',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(transport.ackedTapIds, isEmpty);

        now = now.add(const Duration(seconds: 15));
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.opened);
        expect(opened, isEmpty);
        expect(verifiedOpened, <String>['s1']);
        expect(responded, isEmpty);
        expect(transport.ackedTapIds, <String>['tap-1']);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });

    test('an unopenable verified fallback leaves the press unacknowledged', () {
      fakeAsync((async) {
        now = DateTime.utc(2026, 1, 1, 12);
        asks.observe(_request(requestId: 'r1'));
        final verifiedOpened = <String>[];
        final decisionService = buildDecisionService(
          waitTimeout: const Duration(seconds: 15),
          respondToAsk: (_, __, ___) async => throw StateError('offline'),
          openPushSession: (payload, inventory, isStillValid) async {
            verifiedOpened.add(payload.sessionId);
            return false;
          },
        );
        NotificationActionOutcome? outcome;
        unawaited(
          decisionService
              .handleInteraction(
                _push(
                  _notification(requestId: 'r1'),
                  actionId: 'allow_once',
                  tapId: 'tap-1',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();

        now = now.add(const Duration(seconds: 15));
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.dropped);
        expect(opened, isEmpty);
        expect(verifiedOpened, <String>['s1']);
        expect(responded, isEmpty);
        expect(transport.ackedTapIds, isEmpty);
        unawaited(decisionService.dispose());
        async.flushMicrotasks();
      });
    });
  });

  group('MobilePushService cold-start snapshot asks', () {
    for (final testCase in <({String actionId, NotificationActionIntent intent, String label})>[
      (actionId: 'allow_once', intent: NotificationActionIntent.allowOnce, label: 'Allow'),
      (actionId: 'deny', intent: NotificationActionIntent.deny, label: 'Deny'),
    ]) {
      test('a cold-start snapshot reply sends exactly one ${testCase.label}', () {
        fakeAsync((async) {
          final harness = _ColdStartSnapshotHarness();
          unawaited(harness.start());
          async.flushMicrotasks();
          NotificationActionOutcome? outcome;
          unawaited(
            harness.mobile
                .handleInteraction(
                  _push(
                    _notification(sessionId: 's1', requestId: 'r1'),
                    actionId: testCase.actionId,
                    tapId: 'tap-1',
                  ),
                )
                .then((value) => outcome = value),
          );
          async.flushMicrotasks();
          expect(outcome, isNull);
          expect(harness.responded, isEmpty);

          harness.emitHistory(
            sessionId: 's1',
            requestId: 'launch-history',
            pending: <Map<String, dynamic>>[_snapshotAsk(sessionId: 's1', requestId: 'r1')],
          );
          async.flushMicrotasks();

          expect(outcome, NotificationActionOutcome.responded);
          expect(harness.responded, hasLength(1));
          expect(harness.responded.single.requestId, 'r1');
          expect(harness.responded.single.intent, testCase.intent);
          expect(harness.transport.ackedTapIds, <String>['tap-1']);
          unawaited(harness.dispose());
          async.flushMicrotasks();
        });
      });
    }

    test('A loaded: a decision for B leaves A timeline and sends once', () {
      fakeAsync((async) {
        final harness = _ColdStartSnapshotHarness(readAskSessionOnWait: true);
        harness.readinessGate = Completer<void>();
        unawaited(harness.start());
        async.flushMicrotasks();

        unawaited(harness.commands.loadSessionHistory('s-loaded'));
        final launch = harness.historyCommands().single;
        final launchRequestId = (launch['payload'] as Map<String, dynamic>)['request_id'] as String;
        harness.emitHistory(
          sessionId: 's-loaded',
          requestId: launchRequestId,
          messages: <Map<String, dynamic>>[_historyRow('s-loaded', 'Loaded conversation')],
        );
        async.flushMicrotasks();
        expect(harness.store.currentSessionId, 's-loaded');
        expect(harness.store.currentMessages.map((event) => event.text).toList(), <String>[
          'Loaded conversation',
        ]);
        harness.socket.clearCaptured();

        NotificationActionOutcome? outcome;
        unawaited(
          harness.mobile
              .handleInteraction(
                _push(
                  _notification(sessionId: 's-ask', requestId: 'r-ask'),
                  actionId: 'allow_once',
                  tapId: 'tap-ask',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(harness.historyCommands(), isEmpty);

        harness.readinessGate!.complete();
        async.flushMicrotasks();
        expect(harness.historyCommands(), hasLength(1));
        final read = harness.historyCommands().single;
        final readPayload = read['payload'] as Map<String, dynamic>;
        expect(readPayload['session_id'], 's-ask');
        expect(readPayload['limit'], 1);
        final readRequestId = readPayload['request_id'] as String;
        harness.emitHistory(
          sessionId: 's-ask',
          requestId: readRequestId,
          messages: <Map<String, dynamic>>[_historyRow('s-ask', 'Ask conversation')],
          pending: <Map<String, dynamic>>[_snapshotAsk(sessionId: 's-ask', requestId: 'r-ask')],
        );
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(harness.responded, hasLength(1));
        expect(harness.responded.single.requestId, 'r-ask');
        expect(harness.responded.single.intent, NotificationActionIntent.allowOnce);
        expect(harness.transport.ackedTapIds, <String>['tap-ask']);
        expect(harness.store.currentSessionId, 's-loaded');
        expect(harness.store.currentMessages.map((event) => event.text).toList(), <String>[
          'Loaded conversation',
        ]);
        unawaited(harness.dispose());
        async.flushMicrotasks();
      });
    });

    test('A still loading: a decision for B leaves A loading and sends once', () {
      fakeAsync((async) {
        final harness = _ColdStartSnapshotHarness(readAskSessionOnWait: true);
        unawaited(harness.start());
        async.flushMicrotasks();

        var aCompleted = false;
        unawaited(
          harness.commands.loadSessionHistory('s-loading').then((_) => aCompleted = true),
        );
        final launch = harness.historyCommands().single;
        final launchRequestId = (launch['payload'] as Map<String, dynamic>)['request_id'] as String;
        async.flushMicrotasks();
        expect(harness.store.currentSessionId, 's-loading');
        expect(harness.store.currentMessages, isEmpty);
        expect(aCompleted, isFalse);
        harness.socket.clearCaptured();

        NotificationActionOutcome? outcome;
        unawaited(
          harness.mobile
              .handleInteraction(
                _push(
                  _notification(sessionId: 's-ask', requestId: 'r-ask'),
                  actionId: 'allow_once',
                  tapId: 'tap-ask',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(harness.historyCommands(), hasLength(1));
        final read = harness.historyCommands().single;
        final readPayload = read['payload'] as Map<String, dynamic>;
        expect(readPayload['session_id'], 's-ask');
        expect(readPayload['limit'], 1);
        final readRequestId = readPayload['request_id'] as String;
        harness.emitHistory(
          sessionId: 's-ask',
          requestId: readRequestId,
          messages: <Map<String, dynamic>>[_historyRow('s-ask', 'Ask conversation')],
          pending: <Map<String, dynamic>>[_snapshotAsk(sessionId: 's-ask', requestId: 'r-ask')],
        );
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(harness.responded, hasLength(1));
        expect(harness.responded.single.requestId, 'r-ask');
        expect(harness.transport.ackedTapIds, <String>['tap-ask']);
        expect(aCompleted, isFalse);
        expect(harness.store.currentSessionId, 's-loading');
        expect(harness.store.currentMessages, isEmpty);

        harness.emitHistory(
          sessionId: 's-loading',
          requestId: launchRequestId,
          messages: <Map<String, dynamic>>[_historyRow('s-loading', 'Loading conversation')],
        );
        async.flushMicrotasks();
        expect(aCompleted, isTrue);
        expect(harness.responded, hasLength(1));
        expect(harness.store.currentSessionId, 's-loading');
        expect(harness.store.currentMessages.map((event) => event.text).toList(), <String>[
          'Loading conversation',
        ]);
        unawaited(harness.dispose());
        async.flushMicrotasks();
      });
    });

    test('a snapshot without the ask sends nothing and opens the conversation at the bound', () {
      fakeAsync((async) {
        final harness = _ColdStartSnapshotHarness();
        unawaited(harness.start());
        async.flushMicrotasks();
        NotificationActionOutcome? outcome;
        unawaited(
          harness.mobile
              .handleInteraction(
                _push(
                  _notification(sessionId: 's1', requestId: 'r-missing'),
                  actionId: 'allow_once',
                  tapId: 'tap-missing',
                ),
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();
        harness.emitHistory(sessionId: 's1', requestId: 'launch-history');
        async.flushMicrotasks();
        expect(harness.responded, isEmpty);
        expect(outcome, isNull);

        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();

        expect(harness.responded, isEmpty);
        expect(outcome, NotificationActionOutcome.opened);
        expect(harness.verifiedOpened, hasLength(1));
        unawaited(harness.dispose());
        async.flushMicrotasks();
      });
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
      NotificationSeenOwner? seenOwner,
      NotificationPresenceStore? presenceStore,
    }) {
      return MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async => true,
          respondToAsk: (_, __, ___) async => true,
          clock: () => now,
        ),
        readPresence: () => presenceStore?.presence ?? presence,
        seenOwner: seenOwner,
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
          openSession: (_) async => true,
          respondToAsk: (_, __, ___) async => true,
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

    test('result withdrawal removes the matching push copy and leaves asks', () async {
      transport.delivered = <DeliveredPushAsk>[
        ask('s1', 'r1', kind: 'completed', deviceId: 'dev-a'),
        ask('s1', 'r2', kind: 'permission_request', deviceId: 'dev-a'),
        ask('s1', 'r3', kind: 'completed', deviceId: 'dev-b'),
      ];
      final withdrawalService = buildReconcileService();

      // Android delivered entries carry no event id, so the request id decides.
      await withdrawalService.removeMatchingDeliveredAsks(
        sessionId: 's1',
        kind: 'completed',
        eventId: 'result-1',
        requestId: 'r1',
        deviceId: 'dev-a',
      );

      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);
      await withdrawalService.dispose();
    });

    test('terminal whole-session removal still removes asks only', () async {
      transport.delivered = <DeliveredPushAsk>[
        ask('s1', 'r1', kind: 'completed', deviceId: 'dev-a'),
        ask('s1', 'r2', kind: 'permission_request', deviceId: 'dev-a'),
      ];
      final withdrawalService = buildReconcileService();

      await withdrawalService.removeMatchingDeliveredAsks(
        sessionId: 's1',
        allowWholeSession: true,
      );

      expect(transport.removed.map((entry) => entry.kind), <String>['permission_request']);
      await withdrawalService.dispose();
    });

    // Tray-registered finished work (card 1402): a reply that arrived while
    // the app was asleep was never a live event, so the tray entry itself
    // must register the result with the seen owner on open/resume/open.
    ({NotificationPresenceStore store, NotificationSeenOwner owner, List<(NotificationSeenItem, bool)> reports})
    buildSeenHarness({void Function(NotificationSeenItem item, bool seen)? onSeen}) {
      final store = NotificationPresenceStore();
      final reports = <(NotificationSeenItem, bool)>[];
      final owner = NotificationSeenOwner(
        presence: store,
        isPhone: true,
        clock: () => now,
        onSeenChanged: onSeen ?? (item, seen) => reports.add((item, seen)),
      );
      addTearDown(() async {
        owner.dispose();
        await store.dispose();
      });
      return (store: store, owner: owner, reports: reports);
    }

    void showSurface({required NotificationPresenceStore store, required String sessionId, bool atEnd = true}) {
      store.setWindowVisible(true);
      store.reportConversationSurface(deviceId: 'cloud-1', sessionId: sessionId);
      store.reportConversationTail(atEnd);
    }

    test('asleep arrival opened at the end reports seen once and leaves the tray', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 's1');
      transport.delivered = <DeliveredPushAsk>[
        ask('s1', 'r1', kind: 'completed', eventId: 'e1', deviceId: 'cloud-1'),
      ];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports, hasLength(1));
      expect(seen.reports.single.$1.sessionId, 's1');
      expect(seen.reports.single.$1.requestId, 'r1');
      expect(seen.reports.single.$2, isTrue);
      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);

      // A second reconcile over the same tray listing reports nothing again.
      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      expect(seen.reports, hasLength(1));
      expect(transport.removed, hasLength(1));
      await reconcileService.dispose();
    });

    test('opened scrolled up stays until the end is reached, then reports and leaves', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 's1', atEnd: false);
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      expect(seen.reports, isEmpty);
      expect(transport.removed, isEmpty);

      seen.store.reportConversationTail(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports, hasLength(1));
      expect(seen.reports.single.$2, isTrue);
      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);
      await reconcileService.dispose();
    });

    test('another conversation result stays until that conversation opens at its end', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 'other');
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'failed', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      expect(seen.reports, isEmpty);
      expect(transport.removed, isEmpty);

      showSurface(store: seen.store, sessionId: 's1');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports, hasLength(1));
      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);
      await reconcileService.dispose();
    });

    test('seen tray result leaves locally even when the Agent no longer knows it', () async {
      // The seen callback reaches no Agent (restarted, item forgotten): the
      // local tray copy must still leave on this device.
      final seen = buildSeenHarness(onSeen: (_, _) {});
      showSurface(store: seen.store, sessionId: 's1');
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);

      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);
      await reconcileService.dispose();
    });

    test('live and tray registration of the same result are one sighting', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 'other');
      final livePayload = NotificationPayload.fromEvent(<String, dynamic>{
        'event': 'notification.dispatch',
        'event_id': 'e1',
        'session_id': 's1',
        'device_id': 'cloud-1',
        'payload': <String, dynamic>{
          'kind': 'completed',
          'urgency': 'normal',
          'title': 'Done',
          'body': 'Reply ready',
          'deep_link': <String, dynamic>{'session_id': 's1', 'request_id': 'r1'},
        },
      });
      expect(livePayload, isNotNull);
      seen.owner.registerItem(livePayload!);
      transport.delivered = <DeliveredPushAsk>[
        // Android tray rows carry the request id and no event id.
        ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1'),
      ];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      showSurface(store: seen.store, sessionId: 's1');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports.where((report) => report.$2), hasLength(1));
      expect(transport.removed.map((entry) => entry.requestId), <String>['r1']);
      await reconcileService.dispose();
    });

    test('tray read failure or timeout registers and removes nothing', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 's1');

      final failing = _FailingDeliveredTransport();
      final failingService = MobilePushService(
        transport: failing,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async => true,
          respondToAsk: (_, __, ___) async => true,
          clock: () => now,
        ),
        readPresence: () => NotificationPresence.none,
        seenOwner: seen.owner,
        isAppInForeground: () => true,
        isAuthenticated: () => true,
        readSessionKey: () => 'acct-1:1',
        awaitReady: () async => <DeviceConfig>[DeviceConfig(id: 'agent-1', name: 'Remote')],
        deliveredReadTimeout: const Duration(milliseconds: 20),
        clock: () => now,
      );
      await failingService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      expect(seen.reports, isEmpty);
      expect(failing.removedCount, 0);
      await failingService.dispose();

      transport.deliveredGate = Completer<void>();
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1')];
      final timeoutService = buildReconcileService(
        seenOwner: seen.owner,
        presenceStore: seen.store,
        deliveredReadTimeout: const Duration(milliseconds: 20),
      );
      await timeoutService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      expect(seen.reports, isEmpty);
      expect(transport.removed, isEmpty);
      transport.deliveredGate!.complete();
      transport.deliveredGate = null;
      await timeoutService.dispose();
    });

    test('account switch during the tray read reports and removes nothing', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 's1');
      var sessionKey = 'acct-1:1';
      transport.deliveredGate = Completer<void>();
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService(
        seenOwner: seen.owner,
        presenceStore: seen.store,
        readSessionKey: () => sessionKey,
      );

      final pending = reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);
      sessionKey = 'acct-2:2';
      transport.deliveredGate!.complete();
      transport.deliveredGate = null;
      await pending;
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports, isEmpty);
      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('signed out reconcile registers and removes nothing', () async {
      final seen = buildSeenHarness();
      showSurface(store: seen.store, sessionId: 's1');
      authenticated = false;
      transport.delivered = <DeliveredPushAsk>[ask('s1', 'r1', kind: 'completed', deviceId: 'cloud-1')];
      final reconcileService = buildReconcileService(seenOwner: seen.owner, presenceStore: seen.store);

      await reconcileService.reconcileDeliveredAsks();
      await Future<void>.delayed(Duration.zero);

      expect(seen.reports, isEmpty);
      expect(transport.removed, isEmpty);
      expect(transport.callOrder, isNot(contains('delivered')));
      await reconcileService.dispose();
    });
  });

  group('MobilePushService delivered ask state', () {
    const delivered = DeliveredPushAsk(
      handle: 'h',
      sessionId: 's1',
      kind: 'permission_request',
      requestId: 'r1',
    );

    test('unknown or list-only sessions stay unknown', () {
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: false,
          pendingRequestIds: const <String>[],
        ),
        DeliveredAskState.unknown,
      );
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: true,
          pendingStateKnown: false,
          pendingRequestIds: const <String>[],
        ),
        DeliveredAskState.unknown,
      );
    });

    test('an ask moved to the background counts as open before its pending list arrives', () {
      for (final pendingStateKnown in <bool>[true, false]) {
        expect(
          MobilePushService.askState(
            delivered: delivered,
            sessionKnown: true,
            pendingStateKnown: pendingStateKnown,
            awaitingAsk: true,
            pendingRequestIds: const <String>[],
          ),
          DeliveredAskState.pending,
        );
      }
    });

    test('snapshot request identity decides answered, open, newer, and id-less copies', () {
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: true,
          pendingRequestIds: const <String>[],
        ),
        DeliveredAskState.answered,
      );
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: true,
          pendingRequestIds: const <String>['r1'],
        ),
        DeliveredAskState.pending,
      );
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: true,
          pendingRequestIds: const <String>['r2'],
        ),
        DeliveredAskState.answered,
      );
      const idless = DeliveredPushAsk(handle: 'h', sessionId: 's1', kind: 'permission_request');
      expect(
        MobilePushService.askState(
          delivered: idless,
          sessionKnown: true,
          pendingRequestIds: const <String>['r2'],
        ),
        DeliveredAskState.pending,
      );
      expect(
        MobilePushService.askState(
          delivered: delivered,
          sessionKnown: true,
          pendingRequestIds: const <String>['r1'],
          deviceConnected: false,
        ),
        DeliveredAskState.unknown,
      );
    });
  });

  group('MobilePushService authoritative snapshot reconciliation', () {
    late _AskSnapshotHarness harness;

    setUp(() {
      harness = _AskSnapshotHarness();
    });

    tearDown(() {
      harness.dispose();
    });

    MobilePushService buildService({
      DeliveredAskStateResolver? resolveDeliveredAsk,
      String? Function()? readSessionKey,
      Future<List<DeviceConfig>?> Function()? awaitReady,
    }) {
      return MobilePushService(
        transport: transport,
        notifications: notifications,
        actionRouter: NotificationActionRouter(
          readPendingAsk: asks.pendingFor,
          openSession: (_) async => true,
          respondToAsk: (_, __, ___) async => true,
          clock: () => now,
        ),
        readPresence: () => presence,
        isAppInForeground: () => presence.windowVisible,
        isAuthenticated: () => authenticated,
        readSessionKey: readSessionKey ?? () => 'acct-1:1',
        awaitReady: awaitReady ?? () async => <DeviceConfig>[harness.device],
        isAskResolvedByReplay: (ask) => asks.isProvenResolved(
          sessionId: ask.sessionId,
          deviceId: ask.deviceId,
          requestId: ask.requestId,
        ),
        resolveDeliveredAsk: resolveDeliveredAsk ?? harness.resolve,
        clock: () => now,
      );
    }

    test('cold start removes the answered ask snapshot and keeps the open one', () async {
      await harness.hydrateSessionHistory(sessionId: 's-answered', openRequestIds: const <String>[]);
      await harness.hydrateSessionHistory(
        sessionId: 's-open',
        openRequestIds: const <String>['open-1'],
        singletonRequestId: 'open-1',
      );
      transport.delivered = <DeliveredPushAsk>[
        harness.deliveredAsk(sessionId: 's-answered', requestId: 'done-1'),
        harness.deliveredAsk(sessionId: 's-open', requestId: 'open-1'),
      ];
      final reconcileService = buildService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed.map((entry) => entry.requestId), <String>['done-1']);
      await reconcileService.dispose();
    });

    test('resume waits for a fresh snapshot and ignores a pre-resume reply', () async {
      await harness.hydrateSessionHistory(
        sessionId: 's1',
        openRequestIds: const <String>['a1'],
        singletonRequestId: 'a1',
      );
      transport.delivered = <DeliveredPushAsk>[harness.deliveredAsk(sessionId: 's1', requestId: 'a1')];
      final reconcileService = buildService();
      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed, isEmpty);

      await harness.hydrateSessionHistory(
        sessionId: 's1',
        openRequestIds: const <String>[],
        revision: 2,
        beforeReply: () async {
          harness.store.invalidatePendingSnapshots();
        },
      );
      expect(harness.store.attentionStateFor('s1').pendingStateKnown, isFalse);
      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed, isEmpty);

      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[], revision: 3);
      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed.map((entry) => entry.requestId), <String>['a1']);
      await reconcileService.dispose();
    });

    test('an offline device keeps its answered ask until it is connected', () async {
      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[]);
      transport.delivered = <DeliveredPushAsk>[harness.deliveredAsk(sessionId: 's1', requestId: 'a1')];
      harness.deviceConnected = false;
      final reconcileService = buildService();

      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed, isEmpty);

      harness.deviceConnected = true;
      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed.map((entry) => entry.requestId), <String>['a1']);
      await reconcileService.dispose();
    });

    test('a late snapshot keeps the ask until it arrives and then removes the answered copy', () async {
      transport.delivered = <DeliveredPushAsk>[harness.deliveredAsk(sessionId: 's1', requestId: 'a1')];
      final reconcileService = buildService();

      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed, isEmpty);

      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[]);
      await reconcileService.reconcileDeliveredAsks();
      expect(transport.removed.map((entry) => entry.requestId), <String>['a1']);
      await reconcileService.dispose();
    });

    test('a new ask arriving during a snapshot read survives that snapshot', () async {
      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[]);
      await harness.hydrateSessionHistory(
        sessionId: 's1',
        openRequestIds: const <String>[],
        revision: 2,
        beforeReply: () async {
          await harness.deliverLiveAsk('s1', 'a2');
        },
      );
      expect(
        harness.store.attentionStateFor('s1').pendingSuspendedRequests.map((request) => request.requestId),
        <String>['a2'],
      );
      await harness.deliverLiveAsk('s1', 'a3');
      transport.delivered = <DeliveredPushAsk>[
        harness.deliveredAsk(sessionId: 's1', requestId: 'a2'),
        harness.deliveredAsk(sessionId: 's1', requestId: 'a3'),
      ];
      final reconcileService = buildService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('account switch during bootstrap leaves an answered snapshot ask untouched', () async {
      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[]);
      transport.delivered = <DeliveredPushAsk>[harness.deliveredAsk(sessionId: 's1', requestId: 'a1')];
      var sessionKey = 'acct-1:1';
      final gate = Completer<List<DeviceConfig>?>();
      final reconcileService = buildService(
        readSessionKey: () => sessionKey,
        awaitReady: () => gate.future,
      );

      final pending = reconcileService.reconcileDeliveredAsks();
      sessionKey = 'acct-2:2';
      gate.complete(<DeviceConfig>[harness.device]);
      await pending;

      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('opening a conversation with an open ask snapshot removes nothing', () async {
      await harness.hydrateSessionHistory(
        sessionId: 's1',
        openRequestIds: const <String>['a1'],
        singletonRequestId: 'a1',
      );
      transport.delivered = <DeliveredPushAsk>[harness.deliveredAsk(sessionId: 's1', requestId: 'a1')];
      final reconcileService = buildService();

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed, isEmpty);
      await reconcileService.dispose();
    });

    test('two devices decide against only their own snapshots', () async {
      final other = _AskSnapshotHarness(cloudDeviceId: 'cloud-2');
      addTearDown(other.dispose);
      await harness.hydrateSessionHistory(sessionId: 's1', openRequestIds: const <String>[]);
      await other.hydrateSessionHistory(
        sessionId: 's1',
        openRequestIds: const <String>['b1'],
        singletonRequestId: 'b1',
      );
      transport.delivered = <DeliveredPushAsk>[
        harness.deliveredAsk(sessionId: 's1', requestId: 'a1'),
        other.deliveredAsk(sessionId: 's1', requestId: 'b1'),
      ];
      final reconcileService = buildService(
        awaitReady: () async => <DeviceConfig>[harness.device, other.device],
        resolveDeliveredAsk: (ask) =>
            ask.deviceId == harness.cloudDeviceId ? harness.resolve(ask) : other.resolve(ask),
      );

      await reconcileService.reconcileDeliveredAsks();

      expect(transport.removed.map((entry) => entry.deviceId), <String>['cloud-1']);
      await reconcileService.dispose();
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
