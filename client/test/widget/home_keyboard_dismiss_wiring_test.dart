import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/home/presentation/keyboard_dismiss_wiring.dart';
import 'package:sanad_client/features/home/presentation/screens/home_screen.dart';
import 'package:sanad_client/features/home/presentation/widgets/home_shell_scaffold.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/devices/models/device_client.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

final DeviceConfig _device = DeviceConfig(id: 'device-a', name: 'Device A', isOnline: true);

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository deviceRepository;
  late FakeDeviceClientRegistry clientRegistry;
  late TestDeviceCubit deviceCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceCapabilitiesCubit capabilitiesCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late _FakeGatewayConnectionCubit gatewayCubit;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late ConversationHistoryController history;
  late ProviderUsageCubit providerUsage;
  late _FakeProviderClient providerClient;
  late List<MethodCall> channelCalls;

  setUp(() async {
    await getIt.reset(dispose: false);
    HomeKeyboardDismissWiring.debugIsIOSOverride = null;
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;

    channelCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      InteractiveKeyboardChannel.channel,
      (MethodCall call) async {
        channelCalls.add(call);
        if (call.method == 'begin') {
          return <String, Object>{'started': true, 'liveInsets': false, 'systemDriven': true};
        }
        if (call.method == 'end') {
          return <String, Object>{'dismissed': false, 'duration': 0};
        }
        if (call.method == 'diagnostics') {
          return <String, Object>{'platform': 'ios'};
        }
        return null;
      },
    );

    socket = FakeSanadSocketService()..setConnected(true);
    deviceRepository = FakeDeviceRepository();
    clientRegistry = FakeDeviceClientRegistry();
    deviceCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: deviceRepository,
      agentClientRegistry: clientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    capabilitiesCubit = DeviceCapabilitiesCubit(capabilities: capabilities, agentCubit: deviceCubit);
    voiceCubit = FakeVoiceStreamCubit();
    gatewayCubit = _FakeGatewayConnectionCubit();
    conversationRepository = FakeConversationRepository()..transportReady = true;
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);
    history = ConversationHistoryController();
    deviceRepository.seedAgents([_device], activeAgentId: _device.id);
    clientRegistry.registerClient(_device.id, _InertDeviceClient(_device, socket));
    deviceCubit.emitState(DeviceActive(activeAgent: _device, agents: [_device]));
    cacheStore.applyWorkspacesRefreshed(
      _device.id,
      const [],
      generation: cacheStore.advanceWorkspacesGeneration(_device.id),
    );
    cacheStore.setActiveDevice(_device.id);

    providerClient = _FakeProviderClient();
    getIt
      ..registerSingleton<ConversationRepository>(conversationRepository)
      ..registerSingleton<ConversationCacheRepository>(cacheRepository)
      ..registerSingleton<IDevicePreferencesRepository>(FakeDevicePreferencesRepository())
      ..registerSingleton<ConversationHistoryController>(history)
      ..registerSingleton<DeviceConnectionCoordinator>(resolver)
      ..registerSingleton<DeviceCapabilitiesStore>(capabilities)
      ..registerSingleton<LocalToolRuntimeService>(LocalToolRuntimeService())
      ..registerSingleton<WorkspaceToolRuntimeContext>(WorkspaceToolRuntimeContext())
      ..registerSingleton<ProviderSetupClient>(providerClient)
      ..registerSingleton<ConversationMediaLoaderResolver>(
        ConversationMediaLoaderResolver(cloudSocketService: socket, hardwareId: _device.id),
      );
    providerUsage = ProviderUsageCubit(localDeviceId: _device.id, client: providerClient);
    getIt.registerSingleton<ProviderUsageCubit>(providerUsage);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      InteractiveKeyboardChannel.channel,
      null,
    );
    HomeKeyboardDismissWiring.debugIsIOSOverride = null;
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    await getIt.reset(dispose: false);
    await providerUsage.close();
    await capabilitiesCubit.close();
    await voiceCubit.close();
    await gatewayCubit.close();
    await deviceCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    socket.dispose();
    history.dispose();
  });

  Widget buildHome({Widget? deviceContent}) {
    return MultiRepositoryProvider(
      providers: [RepositoryProvider<SanadSocketService>.value(value: socket)],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<DeviceCubit>.value(value: deviceCubit),
          BlocProvider<DeviceCapabilitiesCubit>.value(value: capabilitiesCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<GatewayConnectionCubit>.value(value: gatewayCubit),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: HomeScreen(
            destination: deviceContent == null
                ? ConversationDestination.session(deviceId: _device.id, sessionId: 'session-a')
                : null,
            deviceContent: deviceContent,
          ),
        ),
      ),
    );
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    Widget? deviceContent,
    bool keyboardVisible = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = keyboardVisible ? const FakeViewPadding(bottom: 300) : FakeViewPadding.zero;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildHome(deviceContent: deviceContent));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  bool hasActiveRegionCall() => channelCalls.any(
    (MethodCall call) => call.method == 'setRegion' && (call.arguments as Map<Object?, Object?>).containsKey('left'),
  );

  bool isRegionRemoval(MethodCall call) =>
      call.method == 'setRegion' && !(call.arguments as Map<Object?, Object?>).containsKey('left');

  final TargetPlatformVariant ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('Home enables InteractiveKeyboardDismiss only on iOS conversation surfaces', (tester) async {
    HomeKeyboardDismissWiring.debugIsIOSOverride = true;

    await pumpHome(tester);

    final wrapper = tester.widget<InteractiveKeyboardDismiss>(find.byType(InteractiveKeyboardDismiss));
    expect(wrapper.enabled, isTrue);
    expect(hasActiveRegionCall(), isTrue, reason: 'the enabled iOS wrapper registers its shell region');
    expect(channelCalls.where((MethodCall call) => call.method == 'begin' || call.method == 'update'), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  for (final (String label, TargetPlatform platform, bool isDesktop) in [
    ('Android', TargetPlatform.android, false),
    ('desktop', TargetPlatform.macOS, true),
    ('web', TargetPlatform.linux, true),
  ]) {
    testWidgets('Home keeps interactive keyboard disabled with no channel calls on $label', (tester) async {
      AppPlatform.overrideIsDesktop = isDesktop;
      AppPlatform.overrideIsMobile = !isDesktop;
      HomeKeyboardDismissWiring.debugIsIOSOverride = false;

      await pumpHome(tester);
      final wrapper = tester.widget<InteractiveKeyboardDismiss>(find.byType(InteractiveKeyboardDismiss));
      expect(wrapper.enabled, isFalse);

      await tester.dragFrom(const Offset(200, 200), const Offset(0, 200));
      await tester.pump(const Duration(milliseconds: 100));
      expect(channelCalls, isEmpty);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('Schedules deviceContent keeps interactive keyboard disabled with no channel calls', (tester) async {
    HomeKeyboardDismissWiring.debugIsIOSOverride = true;

    await pumpHome(tester, deviceContent: const SizedBox.shrink());
    final wrapper = tester.widget<InteractiveKeyboardDismiss>(find.byType(InteractiveKeyboardDismiss));
    expect(wrapper.enabled, isFalse);

    await tester.dragFrom(const Offset(200, 200), const Offset(0, 200));
    await tester.pump(const Duration(milliseconds: 100));
    expect(channelCalls, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets('disabling the wrapper mid-drag sends cancel + setRegion(null) and no further begin/update', (
    tester,
  ) async {
    HomeKeyboardDismissWiring.debugIsIOSOverride = true;
    await pumpHome(tester, keyboardVisible: true);

    final gesture = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.touch);
    await gesture.moveTo(const Offset(200, 620));
    await tester.pump();
    await tester.pump();
    expect(channelCalls.where((MethodCall call) => call.method == 'begin'), hasLength(1));
    final beginCount = channelCalls.where((MethodCall call) => call.method == 'begin').length;
    final updateCount = channelCalls.where((MethodCall call) => call.method == 'update').length;

    await tester.pumpWidget(buildHome(deviceContent: const SizedBox.shrink()));
    await tester.pump();
    await tester.pump();

    expect(channelCalls.where((MethodCall call) => call.method == 'cancel'), hasLength(1));
    expect(channelCalls.where(isRegionRemoval), isNotEmpty);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(channelCalls.where((MethodCall call) => call.method == 'begin'), hasLength(beginCount));
    expect(channelCalls.where((MethodCall call) => call.method == 'update'), hasLength(updateCount));
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets('disposing the wrapper mid-drag sends cancel + setRegion(null) and no further begin/update', (
    tester,
  ) async {
    HomeKeyboardDismissWiring.debugIsIOSOverride = true;
    await pumpHome(tester, keyboardVisible: true);

    final gesture = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.touch);
    await gesture.moveTo(const Offset(200, 620));
    await tester.pump();
    await tester.pump();
    expect(channelCalls.where((MethodCall call) => call.method == 'begin'), hasLength(1));
    final beginCount = channelCalls.where((MethodCall call) => call.method == 'begin').length;
    final updateCount = channelCalls.where((MethodCall call) => call.method == 'update').length;

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(channelCalls.where((MethodCall call) => call.method == 'cancel'), hasLength(1));
    expect(channelCalls.where(isRegionRemoval), isNotEmpty);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(channelCalls.where((MethodCall call) => call.method == 'begin'), hasLength(beginCount));
    expect(channelCalls.where((MethodCall call) => call.method == 'update'), hasLength(updateCount));
    expect(tester.takeException(), isNull);
  }, variant: ios);

  group('the side drawer never brings the mobile keyboard back', () {
    Future<FocusNode> pumpShell(WidgetTester tester) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: HomeShellScaffold(
            showMenuButton: true,
            drawer: const Drawer(child: SizedBox()),
            body: Center(child: TextField(key: const Key('composer_field'), focusNode: focusNode)),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('composer_field')));
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      return focusNode;
    }

    testWidgets('opened by its button', (tester) async {
      final focusNode = await pumpShell(tester);

      await tester.tap(find.byKey(const Key('nav_menu_btn')));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: 'the drawer takes focus while it is open');

      await tester.tapAt(const Offset(370, 400));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: 'only an explicit composer tap raises the IME again (#488)');
      expect(tester.testTextInput.hasAnyClients, isFalse);
    });

    testWidgets('opened by an edge swipe', (tester) async {
      final focusNode = await pumpShell(tester);

      await tester.dragFrom(const Offset(2, 400), const Offset(360, 0));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: 'the drawer takes focus at drag start');

      await tester.tapAt(const Offset(370, 400));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: 'only an explicit composer tap raises the IME again (#488)');
      expect(tester.testTextInput.hasAnyClients, isFalse);
    });
  });

}

class _InertDeviceClient implements DeviceClient {
  _InertDeviceClient(this.config, this.controller);

  @override
  final DeviceConfig config;

  @override
  final SanadSocketService controller;

  @override
  Stream<Map<String, dynamic>> get events => const Stream.empty();

  @override
  bool get isConnected => false;

  @override
  void sendCommand({required String command, Map<String, dynamic>? payload}) {}

  @override
  Future<Map<String, dynamic>?> request({
    required String command,
    required Map<String, dynamic> payload,
    required String requestId,
    Duration timeout = const Duration(seconds: 10),
  }) async => null;

  @override
  void dispose() {}
}

class _FakeGatewayConnectionCubit extends Fake implements GatewayConnectionCubit {
  final StreamController<GatewayConnectionStatus> _controller = StreamController<GatewayConnectionStatus>.broadcast();

  @override
  GatewayConnectionStatus get state => const GatewayConnectionStatus.initial();

  @override
  Stream<GatewayConnectionStatus> get stream => _controller.stream;

  @override
  Future<void> close() => _controller.close();
}

class _FakeProviderClient extends Fake implements ProviderSetupClient {
  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: true, runtimeReady: true);
}
