import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/settings/data/account_lifecycle_repository.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/domain/account_lifecycle.dart';
import 'package:sanad_client/features/settings/domain/capabilities_tab.dart';
import 'package:sanad_client/features/settings/presentation/screens/settings_screen.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/device_overview_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/pump_app.dart';
import '../../mocks/mock_socket_service.dart';
import 'support/models_page_fixtures.dart';

class _RecordingSettingsClient extends DeviceSettingsClient {
  _RecordingSettingsClient(DeviceConnectionCoordinator coordinator)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  final List<String> loads = [];

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async {
    loads.add(device.id);
    return const DeviceSettingsSnapshot(
      cloudConnection: ManagedToggleSetting(
        enabled: true,
        managedExternally: false,
      ),
      computerUse: ManagedToggleSetting(
        enabled: false,
        managedExternally: false,
      ),
      computerUsePermissionsGranted: true,
      webSearchProvider: 'ddg',
      serperConfigured: false,
      webSearchProviderManagedExternally: false,
      serperKeyManagedExternally: false,
      providerAutoFailover: ManagedToggleSetting(
        enabled: true,
        managedExternally: false,
      ),
    );
  }
}

class _StaticCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _StaticCapabilitiesCubit({
    required this.capabilities,
    required this.agentCubit,
    required String deviceId,
  }) : super(
         DeviceCapabilitiesState(
           capabilitiesByAgentId: {deviceId: const Capability()},
         ),
       );

  @override
  final DeviceCapabilitiesStore capabilities;

  @override
  final DeviceCubit agentCubit;

  @override
  Future<void> ensureFreshForAgent(
    DeviceConfig agent, {
    bool force = false,
  }) async {}
}

class _StubAccountLifecycleRepository implements AccountLifecycleRepository {
  final _changes = StreamController<void>.broadcast();
  final _readiness = StreamController<bool>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<bool> get readinessChanges => _readiness.stream;

  @override
  bool get isReady => false;

  @override
  Future<AccountLifecycleSnapshot> fetch() async => const AccountLifecycleSnapshot(items: [], presenceAvailable: false);

  @override
  Future<AccountRevokeResult> revoke(AccountPrincipal principal) async => const AccountRevokeResult(
    requestId: 'request-1',
    currentSessionRevoked: false,
  );

  @override
  Future<AccountDeleteResult> deleteAccount() async => const AccountDeleteResult(requestId: 'request-1');

  @override
  Future<void> dispose() async {
    await _changes.close();
    await _readiness.close();
  }
}

void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late FakeDeviceRepository deviceRepository;
  late TestDeviceCubit deviceCubit;
  late ConversationCacheRepository cacheRepository;
  late _StubAccountLifecycleRepository accountRepository;
  late _RecordingSettingsClient settingsClient;
  late DeviceCapabilitiesStore capabilities;
  late _StaticCapabilitiesCubit capabilitiesCubit;
  late FakeModelsCommands commands;
  late DeviceConfig activeDevice;
  late DeviceConfig selectedDevice;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<CapabilitiesTabMemory>(CapabilitiesTabMemory());
    cloudSocket = FakeSanadSocketService()..setConnected(true);
    localSocket = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'this-hardware',
    );
    activeDevice = DeviceConfig(
      id: 'dev-1',
      name: 'First Device',
      hardwareId: 'hw-1',
      isOnline: true,
    );
    selectedDevice = DeviceConfig(
      id: 'dev-2',
      name: 'Second Device',
      hardwareId: 'hw-2',
      isOnline: true,
    );
    deviceRepository = FakeDeviceRepository();
    deviceRepository.seedAgents(
      [activeDevice, selectedDevice],
      activeAgentId: activeDevice.id,
    );
    deviceCubit =
        TestDeviceCubit(
          socketService: localSocket,
          agentRepository: deviceRepository,
          agentClientRegistry: FakeDeviceClientRegistry(),
        )..emitState(
          DeviceActive(
            activeAgent: activeDevice,
            agents: [activeDevice, selectedDevice],
          ),
        );
    final conversationRepository = FakeConversationRepository();
    cacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    getIt.registerSingleton<ConversationCacheRepository>(cacheRepository);
    accountRepository = _StubAccountLifecycleRepository();
    getIt.registerSingleton<AccountLifecycleRepository>(accountRepository);
    settingsClient = _RecordingSettingsClient(coordinator);
    getIt.registerSingleton<DeviceSettingsClient>(settingsClient);
    capabilities = DeviceCapabilitiesStore(coordinator);
    getIt.registerSingleton<DeviceControlClient>(
      DeviceControlClient(
        DeviceCommandClient(connectionCoordinator: coordinator),
        capabilities: capabilities,
      ),
    );
    getIt.registerSingleton<DeviceConnectionCoordinator>(coordinator);
    commands = FakeModelsCommands(
      response: modelsPayload(page: pageJson()),
    );
    getIt.registerSingleton<ProviderPageClient>(ProviderPageClient(commands));
    capabilitiesCubit = _StaticCapabilitiesCubit(
      capabilities: capabilities,
      agentCubit: deviceCubit,
      deviceId: selectedDevice.id,
    );
  });

  tearDown(() async {
    await getIt.reset();
    await capabilitiesCubit.close();
    await deviceCubit.close();
    cacheRepository.dispose();
    await accountRepository.dispose();
    coordinator.dispose();
    capabilities.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
    deviceRepository.dispose();
  });

  testWidgets('Web search Change opens selected Device Overview at its Web Search card', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/settings?section=providers&device_id=dev-2',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (context, state) => const SettingsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await pumpTestApp(
      tester,
      router: router,
      locale: const Locale('en'),
      agentCubit: deviceCubit,
      deviceCapabilitiesCubit: capabilitiesCubit,
      child: const SizedBox.shrink(),
    );
    await _pumpFrames(tester);

    expect(find.byType(ProvidersPage), findsOneWidget);
    expect(
      tester.widget<ProvidersPage>(find.byType(ProvidersPage)).device.id,
      selectedDevice.id,
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(
      find.text(l10n.modelsAndProvidersCaption(selectedDevice.name)),
      findsOneWidget,
    );
    final change = find.byKey(ModelsPageKeys.taskAction('search'));
    await tester.ensureVisible(change);
    await tester.pump();
    await tester.tap(change);
    await _pumpFrames(tester);

    expect(find.byType(DeviceOverviewPage), findsOneWidget);
    final overview = tester.widget<DeviceOverviewPage>(
      find.byType(DeviceOverviewPage),
    );
    expect(overview.device.id, selectedDevice.id);
    expect(overview.focusWebSearchRequest, greaterThan(0));
    expect(
      find.descendant(
        of: find.byType(DeviceOverviewPage),
        matching: find.text(selectedDevice.name),
      ),
      findsWidgets,
    );
    expect(find.text(l10n.deviceWebSearch), findsOneWidget);
    final card = find.byKey(DeviceOverviewPage.webSearchCardKey);
    expect(card, findsOneWidget);
    final rect = tester.getRect(card);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(844));
    expect(rect.top, lessThan(300));
    expect(settingsClient.loads, contains(selectedDevice.id));
    expect(settingsClient.loads, isNot(contains(activeDevice.id)));
    expect(commands.commands, ['provider.instances.list']);
    expect(commands.payloads.single, {
      ProviderPageClient.includePageField: true,
    });
    expect(router.state.uri.queryParameters['device_id'], selectedDevice.id);
  });
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}
