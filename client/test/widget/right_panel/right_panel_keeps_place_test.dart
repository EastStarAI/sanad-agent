import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/app_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/auth/domain/auth_repository.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/devices/models/device_client.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart' show FakeVoiceStreamCubit;

/// Drives the real [AppRouter], [LocaleCubit], and [HomeScreen] to verify that
/// the right panel keeps its open state and tabs across Settings round trips
/// (with and without a language change) and across conversation switches.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit deviceCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late _TestConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late ConversationHistoryController history;
  late ProviderUsageCubit providerUsage;
  late _FakeAuthCubit authCubit;
  late LocaleCubit localeCubit;
  late DeviceConfig device;

  const workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project A', path: '/repo/a');
  final sessionA = Session(
    id: 'session-a',
    title: 'Conversation A',
    deviceId: 'device-a',
    workspaceId: workspace.id,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
    lastMessageAt: DateTime(2026, 1, 1),
  );
  final sessionB = Session(
    id: 'session-b',
    title: 'Conversation B',
    deviceId: 'device-a',
    workspaceId: workspace.id,
    createdAt: DateTime(2026, 1, 2),
    updatedAt: DateTime(2026, 1, 2),
    lastMessageAt: DateTime(2026, 1, 2),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await getIt.reset(dispose: false);

    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    deviceCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = _TestConversationRepository()..transportReady = true;
    conversationRepository.workspaces.add(workspace);
    conversationRepository.workspaceTreeSnapshot = const WorkspaceTreeSnapshot(
      workspaceId: 'workspace-1',
      rootPath: '/repo/a',
      path: '/repo/a',
      entries: [
        WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a/a.dart', relativePath: 'a.dart', isDirectory: false, size: 20),
        WorkspaceTreeEntry(name: 'b.dart', path: '/repo/a/b.dart', relativePath: 'b.dart', isDirectory: false, size: 20),
      ],
      truncated: false,
    );
    device = DeviceConfig(id: 'device-a', name: 'Device A', isOnline: true);
    conversationRepository.seedSessions(device, [sessionA, sessionB]);

    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);
    cacheStore.applyWorkspacesRefreshed(
      device.id,
      const [workspace],
      generation: cacheStore.advanceWorkspacesGeneration(device.id),
    );
    cacheStore.applySessionCreated(device.id, sessionA);
    cacheStore.applySessionCreated(device.id, sessionB);
    cacheStore.recordLastDestination(ConversationDestination.session(deviceId: device.id, sessionId: sessionA.id));
    cacheStore.setActiveDevice(device.id);

    history = ConversationHistoryController();
    authCubit = _FakeAuthCubit()..emitState(_authenticatedState());
    localeCubit = LocaleCubit(const Locale('en'));

    agentRepository.seedAgents([device], activeAgentId: device.id);
    agentClientRegistry.registerClient(device.id, _InertDeviceClient(device, socket));
    deviceCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));

    getIt
      ..registerSingleton<ConversationRepository>(conversationRepository)
      ..registerSingleton<ConversationCacheRepository>(cacheRepository)
      ..registerSingleton<IDevicePreferencesRepository>(FakeDevicePreferencesRepository())
      ..registerSingleton<ConversationHistoryController>(history)
      ..registerSingleton<DeviceConnectionCoordinator>(resolver)
      ..registerSingleton<DeviceCapabilitiesStore>(capabilities)
      ..registerSingleton<LocalToolRuntimeService>(LocalToolRuntimeService())
      ..registerSingleton<WorkspaceToolRuntimeContext>(WorkspaceToolRuntimeContext())
      ..registerSingleton<ProviderSetupClient>(_FakeProviderSetupClient())
      ..registerSingleton<ConversationMediaLoaderResolver>(
        ConversationMediaLoaderResolver(cloudSocketService: socket, hardwareId: device.id),
      );
    providerUsage = ProviderUsageCubit(localDeviceId: device.id, client: _FakeProviderSetupClient());
    getIt.registerSingleton<ProviderUsageCubit>(providerUsage);
  });

  tearDown(() async {
    await getIt.reset(dispose: false);
    await localeCubit.close();
    await providerUsage.close();
    await authCubit.close();
    await deviceCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    socket.dispose();
    history.dispose();
  });

  Future<GoRouter> pumpApp(WidgetTester tester, {Size size = const Size(1400, 1000)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final setup = AppRouter.createRouter(
      authCubit,
      initialLocation: AppRoutes.sessionLocation(device.id, sessionA.id),
      historyController: history,
      builders: AppRouterBuilders(
        settingsBuilder: (context, state) => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  key: const Key('test_set_arabic_btn'),
                  onPressed: () => unawaited(context.read<LocaleCubit>().updateLocale(const Locale('ar'))),
                  child: const Text('Arabic'),
                ),
                TextButton(
                  key: const Key('settings_back_to_conversations_btn'),
                  onPressed: () => context.go(AppRoutes.home),
                  child: const Text('Back'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final gatewayCubit = _FakeGatewayConnectionCubit();
    addTearDown(gatewayCubit.dispose);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [RepositoryProvider<SanadSocketService>.value(value: socket)],
        child: MultiBlocProvider(
          providers: [
            ChangeNotifierProvider<RightPanelController>(create: (_) => RightPanelController()),
            BlocProvider<LocaleCubit>.value(value: localeCubit),
            BlocProvider<DeviceCubit>.value(value: deviceCubit),
            BlocProvider<AuthCubit>.value(value: authCubit),
            BlocProvider<GatewayConnectionCubit>.value(value: gatewayCubit),
            BlocProvider<DeviceCapabilitiesCubit>(
              create: (_) => DeviceCapabilitiesCubit(capabilities: capabilities, agentCubit: deviceCubit),
            ),
            BlocProvider<VoiceStreamCubit>.value(value: FakeVoiceStreamCubit()),
            BlocProvider<ProviderUsageCubit>.value(value: providerUsage),
          ],
          child: BlocBuilder<LocaleCubit, Locale>(
            builder: (context, locale) {
              final theme = AppThemes.themeForStyle(AppThemeStyle.dark);
              return MaterialApp.router(
                routerConfig: setup.router,
                theme: theme,
                darkTheme: theme,
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: kSupportedLocales,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return setup.router;
  }

  Future<void> openFileFromPlusMenu(WidgetTester tester, String fileName) async {
    await tester.tap(find.byKey(const Key('right_panel_open_btn')));
    // On macOS, ConversationAppBar wraps the row in DragToMoveArea (with onDoubleTap),
    // so IconButton's onTap waits for kDoubleTapTimeout before firing.
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    await tester.tap(find.byKey(const Key('right_panel_tab_files')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(fileName));
    await tester.pumpAndSettle();
  }

  testWidgets('trip to Settings without language change keeps panel open with its file tab', (tester) async {
    final router = await pumpApp(tester);
    await openFileFromPlusMenu(tester, 'a.dart');
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);

    unawaited(router.push('${AppRoutes.settings}?section=general'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_back_to_conversations_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
  });

  testWidgets('trip to Settings with language change to Arabic keeps panel open with its file tab', (tester) async {
    final router = await pumpApp(tester);
    await openFileFromPlusMenu(tester, 'a.dart');
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);

    unawaited(router.push('${AppRoutes.settings}?section=general'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('test_set_arabic_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_back_to_conversations_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
  });

  testWidgets('replacing Home with Settings via go() and returning keeps panel open with its file tab', (tester) async {
    final router = await pumpApp(tester);
    await openFileFromPlusMenu(tester, 'a.dart');
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);

    router.go(AppRoutes.settings);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_back_to_conversations_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
  });

  testWidgets('switching to another conversation and back keeps each conversation tabs', (tester) async {
    final router = await pumpApp(tester);
    await openFileFromPlusMenu(tester, 'a.dart');
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);

    router.go(AppRoutes.sessionLocation(device.id, sessionB.id));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsNothing);

    await openFileFromPlusMenu(tester, 'b.dart');
    expect(find.byKey(const Key('right_panel_tab_b.dart')), findsOneWidget);

    router.go(AppRoutes.sessionLocation(device.id, sessionA.id));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_b.dart')), findsNothing);
  });

  testWidgets('phone sheet keeps each conversation tabs when switching conversations and back', (tester) async {
    final router = await pumpApp(tester, size: const Size(390, 844));
    await tester.tap(find.byKey(const Key('right_panel_open_btn')));
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('right_panel_tab_files')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);

    router.go(AppRoutes.sessionLocation(device.id, sessionB.id));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);

    router.go(AppRoutes.sessionLocation(device.id, sessionA.id));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
  });

  testWidgets('phone sheet plus menu and tool row open Background tasks when background_tools_v1 is advertised', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    socket.autoCapabilitiesPayload = const {
      'capabilities': {
        'background_tools_v1': {
          'version': 1,
          'tools': ['shell_execute', 'system_ask_user', 'system_request_secret'],
        },
      },
    };
    conversationRepository.setMessages(device, [
      CanonicalEvent(
        id: 'user-1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 1, 1, 11, 59),
        text: 'run sleep',
      ),
      CanonicalEvent(
        id: 'tool-background-1',
        kind: EventKind.toolCall,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 1, 1, 12),
        toolCallId: 'call-1',
        tool: {
          'name': 'shell_execute',
          'input': {'command': 'sleep 10'},
          'output': 'running in background',
        },
        metadata: const {
          'background': {
            'state': 'running',
            'task_id': 'task-1',
            'moved_at': '2026-01-01T12:00:30.000Z',
          },
        },
      ),
    ]);

    await pumpApp(tester, size: const Size(390, 844));
    expect(find.byKey(const Key('tool_background_chip_call-1')), findsOneWidget);
    final openIcon = find.byKey(const Key('tool_open_background_tasks_call-1'));
    expect(openIcon, findsOneWidget);

    // The tool row icon opens the Background tasks tab in the phone sheet.
    await tester.tap(openIcon);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_backgroundTasks')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_sheet_body_backgroundTasks')), findsOneWidget);

    // The plus menu lists Background tasks third after Details and Files.
    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    final details = find.byKey(const Key('right_panel_add_conversationDetails'));
    final files = find.byKey(const Key('right_panel_add_files'));
    final background = find.byKey(const Key('right_panel_add_backgroundTasks'));
    expect(details, findsOneWidget);
    expect(files, findsOneWidget);
    expect(background, findsOneWidget);
    expect(tester.getTopLeft(details).dy, lessThan(tester.getTopLeft(files).dy));
    expect(tester.getTopLeft(files).dy, lessThan(tester.getTopLeft(background).dy));
  });
}

AuthAuthenticated _authenticatedState() => const AuthAuthenticated(
  username: 'ahmed',
  email: 'ahmed@example.com',
  userId: 'user-1',
  accessToken: 'token',
  userCredits: 0,
  totalCredits: 0,
);

class _FakeAuthCubit extends AuthCubit {
  _FakeAuthCubit() : super(authRepository: _NoopAuthRepository());
  final StreamController<AuthState> _stateController = StreamController<AuthState>.broadcast();
  AuthState _state = AuthUnauthenticated();
  @override
  AuthState get state => _state;
  @override
  Stream<AuthState> get stream => _stateController.stream;
  void emitState(AuthState state) {
    _state = state;
    _stateController.add(state);
  }
  @override
  Future<void> close() async {
    await _stateController.close();
    return super.close();
  }
}

class _NoopAuthRepository implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGatewayConnectionCubit extends Fake implements GatewayConnectionCubit {
  final StreamController<GatewayConnectionStatus> _controller = StreamController<GatewayConnectionStatus>.broadcast();
  @override
  GatewayConnectionStatus get state => const GatewayConnectionStatus.initial();
  @override
  Stream<GatewayConnectionStatus> get stream => _controller.stream;
  void dispose() => unawaited(_controller.close());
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

class _FakeProviderSetupClient extends Fake implements ProviderSetupClient {
  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(runtimeReady: true, hasProvider: true);
}

class _TestConversationRepository extends FakeConversationRepository {
  @override
  Future<List<CanonicalEvent>> loadSessionHistory(DeviceConfig agent, String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    await onLoadSessionHistory?.call(agent, sessionId);
    return currentMessages(agent);
  }

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig device,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) async => WorkspaceFileContent(
    state: WorkspaceFileReadState.content,
    path: path,
    content: 'final file = "$path";',
    size: 20,
    revision: 'r1',
  );
}
