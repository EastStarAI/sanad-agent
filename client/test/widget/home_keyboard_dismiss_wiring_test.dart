import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/auth/domain/auth_repository.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_connector.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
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
  late AuthCubit authCubit;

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
    authCubit = AuthCubit(authRepository: _FakeAuthRepository());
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
    await authCubit.close();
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
          BlocProvider<AuthCubit>.value(value: authCubit),
          BlocProvider<DeviceCubit>.value(value: deviceCubit),
          BlocProvider<DeviceCapabilitiesCubit>.value(value: capabilitiesCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<GatewayConnectionCubit>.value(value: gatewayCubit),
          BlocProvider<ProviderUsageCubit>.value(value: providerUsage),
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
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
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
            body: Center(
              child: TextField(key: const Key('composer_field'), focusNode: focusNode),
            ),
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

  group('right panel presentation ownership', () {
    void seedSession() {
      conversationRepository.seedSessions(_device, [
        Session(
          id: 'session-a',
          deviceId: _device.id,
          title: 'Session A',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      ]);
    }

    testWidgets('one owner survives 899/900/901 and a dismissed sheet', (tester) async {
      AppPlatform.overrideIsDesktop = true;
      AppPlatform.overrideIsMobile = false;
      HomeKeyboardDismissWiring.debugIsIOSOverride = false;
      seedSession();
      await pumpHome(tester, size: const Size(899, 800));
      await tester.pumpAndSettle();

      final conversation = tester.element(find.byType(MarkdownRenderScope));
      expect(find.byType(RightPanelSheetHost), findsOneWidget);

      // Open the sheet at narrow width and dismiss it: crossing the boundary
      // afterwards must not reopen it or hand it to a second owner.
      await tester.tap(find.byKey(const Key('right_panel_toggle_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('right_panel_sheet_close_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_sheet')), findsNothing);

      for (final width in <double>[900, 901, 899]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(
          identical(tester.element(find.byType(MarkdownRenderScope)), conversation),
          isTrue,
          reason: 'width $width remounted the conversation',
        );
        expect(find.byType(RightPanelSheetHost), findsOneWidget, reason: 'one presentation owner at $width');
        expect(
          find.byKey(const Key('right_panel_sheet')),
          findsNothing,
          reason: 'a dismissed sheet stays dismissed at $width',
        );
      }
    });

    testWidgets('native sheet-to-sheet rotation keeps one owner and one conversation', (tester) async {
      seedSession();
      await pumpHome(tester, size: const Size(899, 800));
      await tester.pumpAndSettle();
      final conversation = tester.element(find.byType(MarkdownRenderScope));

      await tester.tap(find.byKey(const Key('right_panel_toggle_btn')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);

      for (final width in <double>[900, 901, 899]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(
          identical(tester.element(find.byType(MarkdownRenderScope)), conversation),
          isTrue,
          reason: 'width $width remounted the conversation',
        );
        expect(find.byType(RightPanelSheetHost), findsOneWidget, reason: 'one owner at $width');
        expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget, reason: 'the sheet stays at $width');
        expect(find.byKey(const Key('right_panel_dock')), findsNothing, reason: 'native mobile never docks at $width');
      }
    });

    testWidgets('a text-only emission does not rebuild the open details panel', (tester) async {
      AppPlatform.overrideIsDesktop = true;
      AppPlatform.overrideIsMobile = false;
      HomeKeyboardDismissWiring.debugIsIOSOverride = false;
      seedSession();
      await pumpHome(tester, size: const Size(1350, 800));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('right_panel_toggle_btn')));
      // The app bar sits in a DragToMoveArea whose double-tap recognizer holds
      // a single tap until its timeout, exactly as in the running app.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);

      final panel = find.byType(ConversationDetailsConnector);
      expect(panel, findsOneWidget);
      final messagesCubit = BlocProvider.of<SessionMessagesCubit>(tester.element(panel));
      expect(tester.element(panel).dirty, isFalse);

      // A streamed text delta arrives from the repository like a socket event.
      conversationRepository.setMessages(_device, [
        CanonicalEvent(id: 'text-1', kind: EventKind.finalAnswer, timestamp: DateTime(2026, 1, 1), text: 'streamed'),
      ]);
      await tester.idle();

      expect(messagesCubit.state.messages, hasLength(1), reason: 'the emission reached the messages cubit');
      expect(
        tester.element(panel).dirty,
        isFalse,
        reason: 'text-only emissions must not rebuild the details panel',
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeAuthRepository implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

class _FakeProviderClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: true, runtimeReady: true);
}
