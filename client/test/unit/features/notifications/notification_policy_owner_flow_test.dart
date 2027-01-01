import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_reporter.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_collapse_key.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_deep_link.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_quiet_window.dart';
import 'package:sanad_client/features/notifications/presentation/notification_ask_card_presence.dart';

import '../../../helpers/fake_conversation_repository.dart';

class _FakeAdapter implements NotificationPlatformAdapter {
  final List<NotificationPresentationRequest> shown = [];

  @override
  bool get isSupported => true;

  @override
  bool get supportsApprovalActions => true;

  @override
  bool get canOpenSystemSettings => false;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const {},
    Map<NotificationKind, String> kindLabels = const {},
  }) async {}

  @override
  Future<NotificationPermissionStatus> checkPermission() async =>
      NotificationPermissionStatus.granted;

  @override
  Future<NotificationPermissionStatus> requestPermission() async =>
      NotificationPermissionStatus.granted;

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<void> show(NotificationPresentationRequest request) async =>
      shown.add(request);

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async => true;

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> dispose() async {}
}

class _FakeCoordinator extends Fake implements DeviceConnectionCoordinator {
  final changesController = StreamController<void>.broadcast();
  bool ready = true;

  @override
  Stream<void> get changes => changesController.stream;

  @override
  bool isTransportReadyForAgent(DeviceConfig agent) => ready;
}

class _FakeCapabilities extends Fake implements DeviceCapabilitiesStore {
  final controller = StreamController<Map<String, Capability>>.broadcast();
  final Map<String, Capability> cached = {};
  Completer<Capability>? fetchGate;

  @override
  Map<String, Capability> get capabilitiesByAgentId => Map.unmodifiable(cached);

  @override
  Capability getForAgent(String deviceId) =>
      cached[deviceId] ?? const Capability();

  @override
  Future<Capability> ensureFreshForAgent(
    DeviceConfig agent, {
    bool force = false,
  }) async {
    final gate = fetchGate;
    if (gate != null) return gate.future;
    return cached[agent.id] ?? const Capability();
  }

  @override
  Stream<Map<String, Capability>> get onUpdate => controller.stream;
}

final NotificationCopy _copy = NotificationCopy(
  title: 'Fallback title',
  body: 'Fallback body',
  actionLabels: {
    NotificationActionIntent.allowOnce: 'Allow once',
    NotificationActionIntent.allowSession: 'Allow for this session',
    NotificationActionIntent.deny: 'Deny',
    NotificationActionIntent.open: 'Open',
  },
);

NotificationPayload _payload({
  String kind = 'completed',
  String eventId = 'result-1',
  String? requestId = 'r1',
}) {
  final parsedKind = NotificationKind.fromWire(kind)!;
  final collapseKey = NotificationCollapseKey.forAsk(
    sessionId: 's1',
    kind: parsedKind,
  );
  return NotificationPayload(
    eventId: eventId,
    kind: parsedKind,
    urgency: NotificationUrgency.normal,
    deepLink: NotificationDeepLink(sessionId: 's1', requestId: requestId),
    collapseKey: collapseKey,
    notificationId: NotificationCollapseKey.notificationId(collapseKey),
    relayCollapseKey: collapseKey,
    targetScope: NotificationTargetScope.clientInstance,
    targetClientInstanceId: 'd1',
  );
}

Map<String, dynamic> _visibilityQuery({
  String queryId = 'visibility-1',
  String kind = 'permission_request',
  String requestId = 'r1',
  String eventId = 'ask-1',
}) => {
  'type': 'device_event',
  'event': 'notification.visibility_check',
  'event_id': 'env-visibility',
  'session_id': 's1',
  'payload': {
    'protocol': 'sanad.notification',
    'version': 1,
    'session_id': 's1',
    'query_id': queryId,
    'event_id': eventId,
    'request_id': requestId,
    'kind': kind,
  },
};

Map<String, dynamic> _dispatchEvent({
  String eventId = 'ask-1',
  String kind = 'permission_request',
  String requestId = 'r1',
}) => {
  'type': 'device_event',
  'event': 'notification.dispatch',
  'event_id': eventId,
  'session_id': 's1',
  'request_id': requestId,
  'payload': {
    'event_id': eventId,
    'request_id': requestId,
    'kind': kind,
    'urgency': 'high',
    'title': 'Approve',
    'body': 'Run ls',
    'deep_link': {'session_id': 's1', 'request_id': requestId},
    'target': {'scope': 'account'},
  },
};

Map<String, dynamic> _seenWithdrawal({
  String eventId = 'ask-1',
  String kind = 'permission_request',
  String requestId = 'r1',
  String reason = 'seen',
}) => {
  'type': 'device_event',
  'event': 'notification.withdraw',
  'event_id': 'env-withdraw',
  'session_id': 's1',
  'payload': {
    'notification': {
      'instruction': 'withdraw',
      'event_id': eventId,
      'request_id': requestId,
      'kind': kind,
      'reason': reason,
    },
  },
};

class _Flow {
  _Flow() {
    coordinator = _FakeCoordinator();
    capabilities = _FakeCapabilities();
    conversations = FakeConversationRepository();
    reporter = NotificationPolicyReporter(
      conversations: conversations,
      readDevices: () => [agent],
      activeDeviceId: () => agent.id,
      sessionIdsForDevice: (deviceId) =>
          deviceId == agent.id ? {'s1'} : const {},
      coordinator: coordinator,
      readPresence: () => store.presence,
      isMounted: () => true,
      capabilities: capabilities,
    );
    store = NotificationPresenceStore();
    owner = NotificationSeenOwner(
      presence: store,
      clock: clock,
      onSeenChanged: (item, seen) =>
          unawaited(reporter.reportItemSeen(item, seen)),
    );
    reporter.isStillSeen = (item) => owner.seesItem(
      sessionId: item.sessionId,
      kind: item.kind,
      requestId: item.requestId,
      eventId: item.eventId,
    );
    reporter.onSeenReportDropped = owner.markUnreported;
    service = NotificationService(
      adapter: adapter,
      eventStreams: const [],
      copyResolver: (NotificationKind kind) => _copy,
      readPreferences: () => const NotificationPreferences(),
      readPermission: () => NotificationPermissionStatus.granted,
      readPresence: () => store.presence,
      actionRouter: NotificationActionRouter(
        readPendingAsk: (String sessionId, {String? deviceId}) => null,
        openSession: (payload) async => true,
        respondToAsk: (
          DeviceSuspendedRequest request,
          NotificationActionIntent intent,
          NotificationPayload payload,
        ) async => true,
      ),
      seenOwner: owner,
      quietWindow: NotificationQuietWindow(
        duration: Duration.zero,
        clock: clock,
      ),
      onVisibilityCheck: (query, seen) => unawaited(
        reporter.reportVisibilityAnswer(
          query.queryId,
          query.sessionId,
          query.kind.wire,
          query.requestId,
          query.eventId,
          seen,
        ),
      ),
      clock: clock,
    );
  }

  final agent = DeviceConfig(id: 'agent-1', name: 'Agent');
  DateTime clock() => DateTime.utc(2026, 1, 1, 12);
  final adapter = _FakeAdapter();
  late final _FakeCoordinator coordinator;
  late final _FakeCapabilities capabilities;
  late final FakeConversationRepository conversations;
  late final NotificationPolicyReporter reporter;
  late final NotificationPresenceStore store;
  late final NotificationSeenOwner owner;
  late final NotificationService service;

  void configureCapable() {
    capabilities.cached[agent.id] =
        const Capability(supportsNotificationPolicy: true);
  }

  void show({bool atEnd = true, Set<String> asks = const {}}) {
    store.setWindowVisible(true);
    store.reportConversationSurface(deviceId: 'd1', sessionId: 's1');
    store.reportConversationTail(atEnd);
    store.reportVisibleAskCards(asks);
    owner.recordDeviceUsed();
  }

  void dispose() {
    reporter.dispose();
    owner.dispose();
    unawaited(store.dispose());
    unawaited(service.dispose());
    unawaited(coordinator.changesController.close());
    unawaited(capabilities.controller.close());
  }
}

void main() {
  test('a visibility query seen registers the ask so leaving reports no longer seen', () async {
    final flow = _Flow()..configureCapable();
    addTearDown(flow.dispose);
    flow.show(asks: {'r1'});

    await flow.service.handleEvent(_visibilityQuery());
    await Future<void>.delayed(Duration.zero);

    flow.store.reportVisibleAskCards(const {});
    await Future<void>.delayed(Duration.zero);

    expect(
      flow.conversations.reportedSeenItems.where(
        (report) =>
            report.agentId == flow.agent.id &&
            report.requestId == 'r1' &&
            report.kind == 'permission_request' &&
            !report.seen,
      ),
      isNotEmpty,
      reason: 'the ask registered by the probe must report leaving',
    );
  });

  test('a seen withdrawal keeps the ask tracked so leaving reports no longer seen', () async {
    final flow = _Flow()..configureCapable();
    addTearDown(flow.dispose);
    flow.show();

    await flow.service.handleEvent(_dispatchEvent());
    await Future<void>.delayed(Duration.zero);
    expect(flow.adapter.shown, hasLength(1), reason: 'the unseen ask alerts');

    flow.store.reportVisibleAskCards({'r1'});
    await Future<void>.delayed(Duration.zero);
    expect(
      flow.conversations.reportedSeenItems.any(
        (report) => report.requestId == 'r1' && report.seen,
      ),
      isTrue,
    );

    await flow.service.handleEvent(_seenWithdrawal());
    await Future<void>.delayed(Duration.zero);

    flow.store.reportVisibleAskCards(const {});
    await Future<void>.delayed(Duration.zero);

    expect(
      flow.conversations.reportedSeenItems.where(
        (report) => report.requestId == 'r1' && !report.seen,
      ),
      isNotEmpty,
      reason: 'a temporary seen withdrawal must not drop the ask',
    );
  });

  test('a stale seen report dropped after leaving is generated again on return', () async {
    final flow = _Flow();
    addTearDown(flow.dispose);
    flow.capabilities.fetchGate = Completer<Capability>();
    flow.show(atEnd: true);

    flow.owner.registerItem(_payload());
    await Future<void>.delayed(Duration.zero);
    expect(flow.conversations.reportedSeenItems, isEmpty);

    flow.store.reportConversationTail(false);
    await Future<void>.delayed(Duration.zero);
    flow.capabilities.cached[flow.agent.id] =
        const Capability(supportsNotificationPolicy: true);
    flow.capabilities.fetchGate!.complete(
      const Capability(supportsNotificationPolicy: true),
    );
    flow.capabilities.fetchGate = null;
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(
      flow.conversations.reportedSeenItems,
      isEmpty,
      reason: 'a report from a viewport the user already left must be dropped',
    );

    flow.store.reportConversationTail(true);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(
      flow.conversations.reportedSeenItems.where((report) => report.seen),
      hasLength(1),
      reason: 'returning to the reply must report seen again',
    );
  });

  testWidgets('a visible question card scrolled out of view counts as seen then left', (
    tester,
  ) async {
    final flow = _Flow()..configureCapable();
    addTearDown(flow.dispose);
    flow.show(atEnd: false);
    const request = DeviceSuspendedRequest(
      requestId: 'r1',
      sessionId: 's1',
      toolName: 'system_ask_user',
      permissionClass: 'clarification',
      scope: 'session',
      workspaceId: 'ws-1',
      workspaceName: 'repo',
      workspacePath: '/repo',
      toolInput: {'question': 'Which mode?'},
      tool: {'name': 'system_ask_user'},
    );
    final cardKey = GlobalKey();
    final scrollController = ScrollController(initialScrollOffset: 1000);
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(
      Provider<NotificationPresenceStore>.value(
        value: flow.store,
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: scrollController,
              children: [
                const SizedBox(height: 1000),
                NotificationAskCardPresenceReporter(
                  requests: const [request],
                  cardKeys: {'r1': cardKey},
                  child: SizedBox(key: cardKey, height: 100),
                ),
                const SizedBox(height: 1000),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(flow.store.presence.atEnd, isFalse);
    expect(flow.store.presence.visibleAskRequestIds, contains('r1'));

    await flow.service.handleEvent(
      _dispatchEvent(eventId: 'ask-question', kind: 'user_question'),
    );
    await tester.pump();
    await tester.pump();
    expect(flow.adapter.shown, isEmpty, reason: 'the visible card is already seen');
    expect(
      flow.conversations.reportedSeenItems.where(
        (report) =>
            report.requestId == 'r1' &&
            report.kind == 'user_question' &&
            report.eventId == 'ask-question' &&
            report.seen,
      ),
      isNotEmpty,
    );

    scrollController.jumpTo(0);
    await tester.pump();
    await tester.pump();
    expect(flow.store.presence.visibleAskRequestIds, isEmpty);
    expect(
      flow.conversations.reportedSeenItems.where(
        (report) =>
            report.requestId == 'r1' &&
            report.kind == 'user_question' &&
            report.eventId == 'ask-question' &&
            !report.seen,
      ),
      isNotEmpty,
      reason: 'scrolling the card out of view must report leaving',
    );
    flow.owner.dispose();
  });

  // Study 1400 point 5: reopening/re-presenting the conversation (route
  // change, history load, reporter replacement) must not make the visible
  // question vanish for a moment and report seen, then not seen.
  testWidgets('re-presenting the open conversation keeps the visible question seen', (tester) async {
    final flow = _Flow()..configureCapable();
    addTearDown(flow.dispose);
    flow.show(asks: {'r1'});
    const request = DeviceSuspendedRequest(
      requestId: 'r1',
      sessionId: 's1',
      toolName: 'system_ask_user',
      permissionClass: 'clarification',
      scope: 'session',
      workspaceId: 'ws-1',
      workspaceName: 'repo',
      workspacePath: '/repo',
      toolInput: {'question': 'Which mode?'},
      tool: {'name': 'system_ask_user'},
    );

    Widget surface(String key) => Provider<NotificationPresenceStore>.value(
      value: flow.store,
      child: MaterialApp(
        home: Scaffold(
          body: NotificationAskCardPresenceReporter(
            key: ValueKey<String>(key),
            requests: const [request],
            cardKeys: const {},
            child: const SizedBox(height: 120),
          ),
        ),
      ),
    );

    await tester.pumpWidget(surface('first'));
    await tester.pump();
    await tester.pump();
    await flow.service.handleEvent(
      _dispatchEvent(eventId: 'ask-question-2', kind: 'user_question'),
    );
    await tester.pump();
    await tester.pump();
    expect(
      flow.conversations.reportedSeenItems.where(
        (report) => report.requestId == 'r1' && report.kind == 'user_question' && report.seen,
      ),
      hasLength(1),
    );

    // The route re-presents the same conversation (new surface reporter
    // identity, same session) as history loads.
    flow.store.reportConversationSurface(deviceId: 'd1', sessionId: 's1');
    await tester.pumpWidget(surface('second'));
    await tester.pump();
    await tester.pump();

    expect(
      flow.conversations.reportedSeenItems.where(
        (report) => report.requestId == 'r1' && !report.seen,
      ),
      isEmpty,
      reason: 'a momentary reporter/surface replacement must not report leaving',
    );
    expect(flow.store.presence.visibleAskRequestIds, contains('r1'));
    flow.owner.dispose();
  });
}
