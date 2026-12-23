import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:toastification/toastification.dart';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/settings/data/account_lifecycle_repository.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/device_skills_client.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/features/settings/domain/account_lifecycle.dart';
import 'package:sanad_client/features/settings/domain/capabilities_tab.dart';
import 'package:sanad_client/features/settings/presentation/screens/settings_screen.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../mocks/mock_socket_service.dart';

/// Settings route recreation and custom-server round-trip retain the
/// capabilities tab selection for the lifetime of one launch.
void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late TestDeviceCubit deviceCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheRepository cacheRepository;
  late _StubMcpClient mcpClient;
  late _StubSkillsClient skillsClient;
  late _StubToolGroupsClient groupsClient;
  late _StubDeviceSettingsClient settingsClient;
  late _StubAccountLifecycleRepository accountRepository;
  late DeviceConfig device;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<WorkspaceToolRuntimeContext>(
      WorkspaceToolRuntimeContext(),
    );
    getIt.registerSingleton<CapabilitiesTabMemory>(CapabilitiesTabMemory());
    cloudSocket = FakeSanadSocketService();
    localSocket = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'device-1',
    );
    device = DeviceConfig(
      id: 'agent-1',
      name: 'Test device',
      hardwareId: 'device-1',
      isOnline: true,
    );
    final deviceRepository = FakeDeviceRepository();
    deviceRepository.seedAgents([device], activeAgentId: device.id);
    deviceCubit = TestDeviceCubit(
      socketService: localSocket,
      agentRepository: deviceRepository,
      agentClientRegistry: FakeDeviceClientRegistry(),
    )..emitState(DeviceActive(activeAgent: device, agents: [device]));
    conversationRepository = FakeConversationRepository();
    cacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    getIt.registerSingleton<ConversationCacheRepository>(cacheRepository);
    accountRepository = _StubAccountLifecycleRepository();
    getIt.registerSingleton<AccountLifecycleRepository>(accountRepository);
    mcpClient = _StubMcpClient(coordinator);
    getIt.registerSingleton<McpRuntimeClient>(mcpClient);
    skillsClient = _StubSkillsClient(coordinator);
    getIt.registerSingleton<DeviceSkillsClient>(skillsClient);
    groupsClient = _StubToolGroupsClient(coordinator);
    getIt.registerSingleton<ToolGroupsClient>(groupsClient);
    settingsClient = _StubDeviceSettingsClient(coordinator);
    getIt.registerSingleton<DeviceSettingsClient>(settingsClient);
  });

  tearDown(() async {
    await getIt.reset();
    await deviceCubit.close();
    cacheRepository.dispose();
    await accountRepository.dispose();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    required GoRouter router,
  }) async {
    await tester.pumpWidget(
      Provider<McpRuntimeClient>.value(
        value: mcpClient,
        child: BlocProvider<DeviceCubit>.value(
          value: deviceCubit,
          child: ToastificationWrapper(
            child: MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: const [Locale('en'), Locale('ar')],
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
  }

  GoRouter settingsRouter(String initialLocation) {
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          path: AppRoutes.settings,
          builder: (context, state) => const SettingsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    return router;
  }

  testWidgets('custom-server round trip keeps Connectors selected and reloads nothing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    mcpClient.serverSnapshot = _snapshotWithCustomServer('custom-one');

    await pumpSettings(
      tester,
      router: settingsRouter('/settings?section=capabilities'),
    );

    await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
    await _pumpFrames(tester);
    expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
    expect(getIt<CapabilitiesTabMemory>().selected, CapabilityTab.connectors);

    final catalogBefore = mcpClient.catalogCalls;
    final listBefore = mcpClient.listServersCalls;
    final inspectBefore = mcpClient.inspectCalls;

    await tester.tap(find.byKey(const Key('connectors_manage_custom_servers')));
    await _pumpFrames(tester);
    expect(find.byKey(const Key('mcp_server_management_screen')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mcp_server_management_back')));
    await _pumpFrames(tester);

    expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
    final tabBar = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
    expect(tabBar.controller?.index, CapabilityTab.connectors.index);
    expect(mcpClient.catalogCalls, catalogBefore);
    expect(mcpClient.listServersCalls, listBefore);
    expect(mcpClient.inspectCalls, inspectBefore);
  });

  testWidgets('recreating Settings restores the remembered tab within the launch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpSettings(
      tester,
      router: settingsRouter('/settings?section=capabilities'),
    );
    await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
    await _pumpFrames(tester);
    expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await pumpSettings(
      tester,
      router: settingsRouter('/settings?section=capabilities'),
    );

    expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
    final tabBar = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
    expect(tabBar.controller?.index, CapabilityTab.connectors.index);
  });

  testWidgets('a settled tab tap does not rebuild the Settings screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpSettings(
      tester,
      router: settingsRouter('/settings?section=capabilities'),
    );
    final settingsElement = tester.element(find.byType(SettingsScreen));
    var rebuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      // The hook only fires for elements rebuilt after installation, which is
      // the Settings screen itself when a settled tab change calls host
      // `setState`; the initial mount happened before the hook was installed.
      if (identical(element, settingsElement)) rebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
    await _pumpFrames(tester);

    expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
    expect(rebuilds, 0);
  });

  testWidgets('a route that names a tab still wins over the remembered tab', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    getIt<CapabilitiesTabMemory>().remember(CapabilityTab.connectors);

    await pumpSettings(
      tester,
      router: settingsRouter('/settings?section=capabilities&tab=tools'),
    );

    expect(find.byKey(const Key('capabilities_tool_groups')), findsOneWidget);
    final tabBar = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
    expect(tabBar.controller?.index, CapabilityTab.tools.index);
  });
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

McpRuntimeSnapshot _snapshotWithCustomServer(String name) {
  final server = {
    'name': name,
    'source': 'global',
    'config': {'name': name, 'url': 'https://$name.test/mcp'},
  };
  return McpRuntimeSnapshot.fromJson({
    'global': {
      'scope': 'global',
      'document': {'mcpServers': {}},
      'servers': [server],
    },
    'workspace': const {
      'scope': 'workspace',
      'document': {'mcpServers': {}},
      'servers': [],
    },
    'effective': {
      'scope': 'effective',
      'document': {'mcpServers': {}},
      'servers': [server],
    },
  });
}

class _StubAccountLifecycleRepository implements AccountLifecycleRepository {
  final StreamController<void> _changes = StreamController<void>.broadcast();
  final StreamController<bool> _readiness = StreamController<bool>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<bool> get readinessChanges => _readiness.stream;

  @override
  bool get isReady => false;

  @override
  Future<AccountLifecycleSnapshot> fetch() async => const AccountLifecycleSnapshot(
    items: [],
    presenceAvailable: false,
  );

  @override
  Future<AccountRevokeResult> revoke(AccountPrincipal principal) async =>
      const AccountRevokeResult(requestId: 'request-1', currentSessionRevoked: false);

  @override
  Future<AccountDeleteResult> deleteAccount() async =>
      const AccountDeleteResult(requestId: 'request-1');

  @override
  Future<void> dispose() async {
    await _changes.close();
    await _readiness.close();
  }
}

class _StubMcpClient extends McpRuntimeClient {
  _StubMcpClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  McpRuntimeSnapshot serverSnapshot = McpRuntimeSnapshot.fromJson({
    'global': const {'scope': 'global', 'document': {'mcpServers': {}}, 'servers': []},
    'workspace': const {'scope': 'workspace', 'document': {'mcpServers': {}}, 'servers': []},
    'effective': const {'scope': 'effective', 'document': {'mcpServers': {}}, 'servers': []},
  });
  int catalogCalls = 0;
  int listServersCalls = 0;
  int inspectCalls = 0;

  @override
  Future<McpRuntimeSnapshot> listServers({DeviceConfig? device, String? workspaceId}) async {
    listServersCalls++;
    return serverSnapshot;
  }

  @override
  Future<ConnectorCatalogSnapshot> listConnectorCatalog({
    DeviceConfig? device,
    String? workspaceId,
  }) async {
    catalogCalls++;
    return ConnectorCatalogSnapshot.empty;
  }

  @override
  Future<McpServerInspection> inspectServer({
    required String serverName,
    DeviceConfig? device,
    McpConfigScope scope = McpConfigScope.effective,
    String? workspaceId,
    McpServerConfig? draft,
    Map<String, dynamic> secrets = const {},
  }) async {
    inspectCalls++;
    return McpServerInspection(
      name: serverName,
      success: true,
      tools: const [],
      scope: scope,
      workspaceId: workspaceId,
    );
  }
}

class _StubSkillsClient extends DeviceSkillsClient {
  _StubSkillsClient(DeviceConnectionCoordinator coordinator)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  @override
  Future<List<DeviceSkillEntry>> list(DeviceConfig device, {String? workspaceId}) async => const [
    DeviceSkillEntry(name: 'release-notes', origin: 'device', active: true),
  ];
}

class _StubToolGroupsClient extends ToolGroupsClient {
  _StubToolGroupsClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  @override
  Future<ToolGroupSnapshot> list(
    DeviceConfig device, {
    String? workspaceId,
    ToolControlScope scope = ToolControlScope.workspace,
  }) async =>
      ToolGroupSnapshot(
        groups: const [],
        workspaceId: workspaceId,
        scope: scope,
        canWrite: true,
        failClosed: false,
        unresolvedGroupIds: const {},
      );
}

class _StubDeviceSettingsClient extends DeviceSettingsClient {
  _StubDeviceSettingsClient(DeviceConnectionCoordinator coordinator)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async =>
      const DeviceSettingsSnapshot(
        cloudConnection: ManagedToggleSetting(enabled: false, managedExternally: false),
        computerUse: ManagedToggleSetting(enabled: false, managedExternally: false),
        computerUsePermissionsGranted: false,
        webSearchProvider: 'ddg',
        serperConfigured: false,
        webSearchProviderManagedExternally: false,
        serperKeyManagedExternally: false,
        providerAutoFailover: ManagedToggleSetting(enabled: false, managedExternally: false),
      );
}
