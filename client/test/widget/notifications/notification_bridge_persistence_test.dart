import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart';
import 'package:sanad_client/features/auth/domain/auth_repository.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/web_push_subscription_service.dart';
import 'package:sanad_client/features/notifications/data/notification_preferences_store.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/web_push_subscription.dart';
import 'package:sanad_client/features/notifications/domain/services/web_push_client.dart';
import 'package:sanad_client/features/notifications/infrastructure/mobile_push_transport_unsupported.dart';
import 'package:sanad_client/features/notifications/presentation/bloc/notification_settings_cubit.dart';
import 'package:sanad_client/features/notifications/presentation/notification_bridge.dart';
import 'package:sanad_client/infrastructure/platform/desktop_lifecycle_manager.dart';
import 'package:sanad_client/infrastructure/socket/socket_connection_controller.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_socket.dart';

const String _mine = '11111111-1111-4111-8111-111111111111';

/// The persisted ask history both desktop and mobile read.
const String _seenEventIdsKey = 'notifications_seen_event_ids';

class _RecordingAdapter extends Fake implements NotificationPlatformAdapter {
  final List<NotificationPresentationRequest> shown = <NotificationPresentationRequest>[];
  NotificationPermissionStatus permission = NotificationPermissionStatus.granted;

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
  Future<NotificationPermissionStatus> checkPermission() async => permission;

  @override
  Future<NotificationPermissionStatus> requestPermission() async => permission;

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<void> show(NotificationPresentationRequest request) async => shown.add(request);

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async => true;

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> dispose() async {}
}

class _InertWebPush extends Fake implements WebPushSubscriptionService {
  @override
  Stream<Map<String, dynamic>> get pushEnvelopes => const Stream.empty();

  @override
  Stream<WebPushInteraction> get interactions => const Stream.empty();

  @override
  Stream<WebPushSubscription> get rotations => const Stream.empty();

  @override
  Future<void> onSubscriptionRotated(WebPushSubscription subscription) async {}

  @override
  Map<String, String>? takePendingOpen() => null;
}

class _FakeAuthRepository implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDeviceCubit extends Fake implements DeviceCubit {
  DeviceState currentState = const DeviceNoActive();

  @override
  DeviceState get state => currentState;

  @override
  Stream<DeviceState> get stream => const Stream.empty();

  @override
  Future<void> close() async {}
}

class _FakeGatewayConnectionCubit extends Fake implements GatewayConnectionCubit {
  @override
  GatewayConnectionStatus get state => const GatewayConnectionStatus.initial();

  @override
  Stream<GatewayConnectionStatus> get stream => const Stream.empty();

  @override
  Future<void> close() async {}
}

class _PolicyCapabilities extends DeviceCapabilitiesStore {
  _PolicyCapabilities(super.coordinator, this.capability);

  final Capability capability;

  @override
  Capability getForAgent(String deviceId) => capability;

  @override
  Future<Capability> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async => capability;
}

class _ColdCapabilities extends DeviceCapabilitiesStore {
  _ColdCapabilities(super.coordinator);

  @override
  Map<String, Capability> get capabilitiesByAgentId => const {};

  @override
  Capability getForAgent(String deviceId) => const Capability();

  @override
  Future<Capability> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async =>
      const Capability();
}

Map<String, dynamic> _dispatch({
  String eventId = 'ask-1',
  String requestId = 'r1',
  String step = 'origin',
  String kind = 'permission_request',
  String sessionId = 's1',
  Map<String, dynamic> target = const <String, dynamic>{'scope': 'account'},
}) {
  return <String, dynamic>{
    'type': 'device_event',
    'event': 'notification.dispatch',
    'event_id': 'env-$eventId-$step',
    'session_id': sessionId,
    'request_id': requestId,
    'payload': <String, dynamic>{
      'notification': <String, dynamic>{
        'instruction': 'dispatch',
        'step': step,
        'event_id': eventId,
        'request_id': requestId,
        'kind': kind,
        'urgency': 'high',
        'title': 'Approve',
        'body': 'Run ls',
        'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': requestId},
        'target': target,
      },
    },
  };
}

void main() {
  late _RecordingAdapter adapter;
  late FakeSanadSocketService local;
  late FakeSanadSocketService cloud;
  late SharedPreferences preferences;
  late NotificationPresenceStore presence;
  late AuthCubit auth;
  late NotificationSettingsCubit settings;
  late LocaleCubit locale;
  late _FakeDeviceCubit device;
  late _FakeGatewayConnectionCubit gateway;
  late FakeConversationRepository conversations;
  late ConversationCacheStore cache;
  late ConversationCacheRepository cacheRepository;
  late DeviceConnectionCoordinator coordinator;

  setUp(() async {
    await getIt.reset(dispose: false);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    adapter = _RecordingAdapter();
    local = FakeSanadSocketService(hardwareId: 'device-a', isLocalTransport: true);
    cloud = FakeSanadSocketService(hardwareId: 'device-a');
    conversations = FakeConversationRepository();
    cache = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cache, transport: conversations);
    presence = NotificationPresenceStore();
    auth = AuthCubit(authRepository: _FakeAuthRepository());
    settings = NotificationSettingsCubit(
      store: NotificationPreferencesStore(preferences),
      adapter: adapter,
    );
    locale = LocaleCubit(const Locale('en'));
    device = _FakeDeviceCubit();
    gateway = _FakeGatewayConnectionCubit();
    coordinator = createTestResolver(cloudSocket: cloud, localSocket: local);
    getIt
      ..registerSingleton<NotificationPlatformAdapter>(adapter)
      ..registerSingleton<WebPushSubscriptionService>(_InertWebPush())
      ..registerSingleton<SharedPreferences>(preferences)
      ..registerSingleton<DesktopLifecycleManager>(DesktopLifecycleManager())
      ..registerSingleton<DeviceConnectionCoordinator>(coordinator)
      ..registerSingleton<DeviceCapabilitiesStore>(
        _PolicyCapabilities(coordinator, const Capability(supportsNotificationPolicy: true)),
      )
      ..registerSingleton<ConversationRepository>(conversations)
      ..registerSingleton<ConversationCacheRepository>(cacheRepository)
      ..registerSingleton<MobilePushTransport>(const UnsupportedMobilePushTransport());
  });

  tearDown(() async {
    await getIt.reset(dispose: false);
    await auth.close();
    await settings.close();
    await locale.close();
    await device.close();
    await gateway.close();
    await conversations.dispose();
    cache.dispose();
    local.dispose();
    cloud.dispose();
  });

  Future<void> mountBridge(WidgetTester tester, {Widget? child}) async {
    await tester.pumpWidget(
      RepositoryProvider<NotificationPresenceStore>.value(
        value: presence,
        child: MultiBlocProvider(
          providers: <BlocProvider<dynamic>>[
            BlocProvider<AuthCubit>.value(value: auth),
            BlocProvider<DeviceCubit>.value(value: device),
            BlocProvider<GatewayConnectionCubit>.value(value: gateway),
            BlocProvider<LocaleCubit>.value(value: locale),
            BlocProvider<NotificationSettingsCubit>.value(value: settings),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: NotificationBridge(child: child ?? const SizedBox.shrink()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a desktop restart inside the 90 seconds keeps the shown ask on disk', (tester) async {
    await mountBridge(tester);

    local.debugEmitEvent(
      _dispatch(
        step: 'origin',
        target: <String, dynamic>{'scope': 'client_instance', 'client_instance_id': _mine},
      ),
    );
    await tester.pumpAndSettle();

    expect(adapter.shown, hasLength(1));
    expect(
      preferences.getStringList(_seenEventIdsKey),
      contains('ask-1'),
      reason: 'desktop persists what it showed, like the phone',
    );

    // The app closes and opens again inside the escalation window.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await mountBridge(tester);

    local.debugEmitEvent(_dispatch(step: 'escalation'));
    await tester.pumpAndSettle();

    expect(
      adapter.shown,
      hasLength(1),
      reason: 'the restarted desktop must not ring again for the same ask',
    );
  });

  // Notification policy: the Client reports per-item seen/no-longer-seen and
  // last-used device, only to a capability-gated Agent. The old report-on-
  // leaving workaround for pending results is gone.
  group('notification policy reports', () {
    DeviceConfig agent() => DeviceConfig(id: 'agent-1', name: 'Agent', hardwareId: 'device-a');

    Future<void> showConversation(
      WidgetTester tester, {
      String sessionId = 's1',
      String deviceId = 'device-a',
      bool interact = true,
    }) async {
      device.currentState = DeviceActive(activeAgent: agent(), agents: [agent()]);
      cache.setActiveDevice('agent-1');
      local.setConnected(true);
      cloud.setConnected(true);
      await mountBridge(tester, child: const SizedBox.expand());
      presence.setWindowVisible(true);
      presence.reportConversationSurface(deviceId: deviceId, sessionId: sessionId);
      presence.reportConversationTail(true);
      await tester.pumpAndSettle();
      if (interact) {
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('watching a reply reports it seen and suppresses the banner', (tester) async {
      await showConversation(tester);
      expect(conversations.reportedDeviceUsedAgentIds, ['agent-1']);
      expect(
        conversations.reportedDeviceUsedAnnounceOnly,
        [false],
        reason: 'an explicit open is real use, not an announcement',
      );

      local.debugEmitEvent(
        _dispatch(eventId: 'result-1', kind: 'completed', step: 'origin'),
      );
      await tester.pumpAndSettle();

      expect(adapter.shown, isEmpty);
      expect(conversations.reportedSeenItems, hasLength(1));
      final report = conversations.reportedSeenItems.single;
      expect(report.agentId, 'agent-1');
      expect(report.sessionId, 's1');
      expect(report.requestId, 'r1');
      expect(report.kind, 'completed');
      expect(report.eventId, 'result-1');
      expect(report.seen, isTrue);
    });

    testWidgets('restore without action does not report seen and lets the banner through', (tester) async {
      await showConversation(tester, interact: false);

      local.debugEmitEvent(
        _dispatch(eventId: 'result-1', kind: 'completed', step: 'origin'),
      );
      await tester.pumpAndSettle();

      expect(adapter.shown, hasLength(1));
      expect(conversations.reportedSeenItems, isEmpty);
      expect(conversations.reportedDeviceUsedAgentIds, isEmpty);
    });

    testWidgets('ask card leaving reports no longer seen', (tester) async {
      await showConversation(tester);
      presence.reportVisibleAskCards(const {'r1'});
      await tester.pumpAndSettle();

      local.debugEmitEvent(
        _dispatch(eventId: 'ask-1', kind: 'permission_request', step: 'origin'),
      );
      await tester.pumpAndSettle();
      expect(adapter.shown, isEmpty);
      expect(conversations.reportedSeenItems.map((r) => r.seen), [true]);

      presence.reportVisibleAskCards(const {});
      await tester.pumpAndSettle();

      expect(conversations.reportedSeenItems.map((r) => r.seen), [true, false]);
    });

    testWidgets('session cache resolves the owning Agent across two Agents', (tester) async {
      final active = agent();
      final other = DeviceConfig(id: 'agent-b', name: 'Other', hardwareId: 'device-b');
      cacheRepository.applySessionCreated(
        other.id,
        Session(
          id: 's2',
          title: 'Other conversation',
          deviceId: other.id,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      );
      device.currentState = DeviceActive(activeAgent: active, agents: [active, other]);
      cache.setActiveDevice(active.id);
      local.setConnected(true);
      cloud.setConnected(true);
      await mountBridge(tester, child: const SizedBox.expand());
      presence.setWindowVisible(true);
      presence.reportConversationSurface(deviceId: other.id, sessionId: 's2');
      presence.reportConversationTail(true);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      local.debugEmitEvent(
        _dispatch(eventId: 'result-2', kind: 'completed', step: 'origin', sessionId: 's2'),
      );
      await tester.pumpAndSettle();

      expect(conversations.reportedSeenItems, hasLength(1));
      expect(conversations.reportedSeenItems.single.agentId, other.id);
      expect(conversations.reportedDeviceUsedAgentIds, [other.id]);
    });

    testWidgets('an older Agent without the capability receives no reports', (tester) async {
      getIt.unregister<DeviceCapabilitiesStore>();
      getIt.registerSingleton<DeviceCapabilitiesStore>(
        _PolicyCapabilities(coordinator, const Capability()),
      );
      await showConversation(tester);

      local.debugEmitEvent(
        _dispatch(eventId: 'result-1', kind: 'completed', step: 'origin'),
      );
      await tester.pumpAndSettle();

      expect(adapter.shown, isEmpty);
      expect(conversations.reportedSeenItems, isEmpty);
      expect(conversations.reportedDeviceUsedAgentIds, isEmpty);
    });

    testWidgets('leaving without a pending result sends nothing', (tester) async {
      await showConversation(tester, interact: false);

      presence.clearConversationSurface();
      await tester.pumpAndSettle();

      expect(conversations.reportedSeenItems, isEmpty);
    });

    testWidgets('a capable Client announces itself once per connection', (tester) async {
      final active = agent();
      device.currentState = DeviceActive(activeAgent: active, agents: [active]);
      cache.setActiveDevice(active.id);
      await mountBridge(tester);

      cloud.setLifecycleState(SocketLifecycleState.ready);
      await tester.pumpAndSettle();
      expect(conversations.reportedDeviceUsedAgentIds, [active.id]);
      expect(conversations.reportedDeviceUsedAnnounceOnly, [true]);

      cloud.setLifecycleState(SocketLifecycleState.ready);
      await tester.pumpAndSettle();
      expect(
        conversations.reportedDeviceUsedAgentIds,
        [active.id],
        reason: 'one announcement per connection',
      );
      expect(
        conversations.reportedDeviceUsedAnnounceOnly,
        [true],
        reason: 'the repeated ready event is not a second announcement',
      );
    });

    testWidgets('a cold capability cache open keeps a real owner unseen result alive', (tester) async {
      final active = agent();
      getIt.unregister<DeviceCapabilitiesStore>();
      final cold = _ColdCapabilities(coordinator);
      getIt.registerSingleton<DeviceCapabilitiesStore>(cold);
      addTearDown(cold.dispose);
      device.currentState = DeviceActive(activeAgent: active, agents: [active]);
      cache.setActiveDevice(active.id);
      local.setConnected(true);
      await mountBridge(tester, child: const SizedBox.expand());
      presence
        ..setWindowVisible(true)
        ..reportConversationSurface(deviceId: 'device-a', sessionId: 's1')
        ..reportConversationTail(false);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      local.debugEmitEvent(
        _dispatch(eventId: 'result-1', kind: 'completed', step: 'origin'),
      );
      await tester.pumpAndSettle();
      expect(adapter.shown, hasLength(1));
      expect(conversations.reportedSeenItems, isEmpty);

      final opened = SocketConversationClient(
        config: active,
        socketService: local,
        capabilitiesStore: cold,
      );
      addTearDown(opened.dispose);
      final open = opened.openAnchoredSessionHistory('s1', 'anchor-1');
      await tester.pump();
      final command = local.capturedCommands.lastWhere(
        (entry) => entry['command'] == 'get_session_history',
      );
      final requestId =
          (command['payload'] as Map<String, dynamic>)['request_id'] as String;
      local.eventRouter.routeEvent({
        'device_id': 'device-a',
        'event': 'session_history',
        'request_id': requestId,
        'payload': {
          'request_id': requestId,
          'messages': const [],
          'has_more': false,
          'has_newer': false,
          'displayed_history_generation': 0,
        },
      });
      await tester.pump();
      await open;

      expect((command['payload'] as Map)['conversation_opened'], isNull);
      expect(conversations.reportedSeenItems, isEmpty);
    });
  });
}
