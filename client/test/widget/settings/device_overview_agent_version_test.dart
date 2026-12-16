import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/device_overview_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart';

class _FakeDeviceSettingsClient extends DeviceSettingsClient {
  _FakeDeviceSettingsClient(DeviceConnectionCoordinator coordinator)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async =>
      const DeviceSettingsSnapshot(
        cloudConnection: ManagedToggleSetting(
          enabled: false,
          managedExternally: false,
        ),
        computerUse: ManagedToggleSetting(
          enabled: false,
          managedExternally: false,
        ),
        computerUsePermissionsGranted: false,
        webSearchProvider: 'ddg',
        serperConfigured: false,
        webSearchProviderManagedExternally: false,
        serperKeyManagedExternally: false,
        providerAutoFailover: ManagedToggleSetting(
          enabled: false,
          managedExternally: false,
        ),
      );
}

class _FakeDeviceControlClient extends DeviceControlClient {
  _FakeDeviceControlClient(
    DeviceConnectionCoordinator coordinator,
    DeviceCapabilitiesStore capabilities,
  ) : super(
        DeviceCommandClient(connectionCoordinator: coordinator),
        capabilities: capabilities,
      );

  int checkCalls = 0;
  DeviceUpdateCheckSnapshot nextCheck = const DeviceUpdateCheckSnapshot(
    status: 'up_to_date',
    currentVersion: '3.0.0',
  );

  @override
  Future<DeviceUpdateCheckSnapshot> checkForUpdates(DeviceConfig device) async {
    checkCalls += 1;
    return nextCheck;
  }
}

class _StaticDeviceCapabilitiesCubit
    extends Cubit<DeviceCapabilitiesState>
    implements DeviceCapabilitiesCubit {
  @override
  final DeviceCapabilitiesStore capabilities;

  @override
  final DeviceCubit agentCubit;

  _StaticDeviceCapabilitiesCubit({
    required this.capabilities,
    required this.agentCubit,
    required String deviceId,
    required Capability capability,
  }) : super(
         DeviceCapabilitiesState(
           capabilitiesByAgentId: {deviceId: capability},
         ),
       );

  @override
  Future<void> ensureFreshForAgent(
    DeviceConfig agent, {
    bool force = false,
  }) async {}
}

void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late FakeDeviceRepository agentRepository;
  late TestDeviceCubit agentCubit;
  late _FakeDeviceSettingsClient settingsClient;
  late _FakeDeviceControlClient controlClient;
  late DeviceCapabilitiesStore capabilities;

  setUp(() async {
    cloudSocket = FakeSanadSocketService()..setConnected(true);
    localSocket = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'this-hardware',
      expectedVersion: '1.0.28',
    );
    agentRepository = FakeDeviceRepository();
    agentCubit = TestDeviceCubit(
      socketService: cloudSocket,
      agentRepository: agentRepository,
      agentClientRegistry: FakeDeviceClientRegistry(),
    );
    capabilities = DeviceCapabilitiesStore(coordinator);
    settingsClient = _FakeDeviceSettingsClient(coordinator);
    controlClient = _FakeDeviceControlClient(coordinator, capabilities);
    if (getIt.isRegistered<DeviceSettingsClient>()) {
      await getIt.unregister<DeviceSettingsClient>();
    }
    if (getIt.isRegistered<DeviceControlClient>()) {
      await getIt.unregister<DeviceControlClient>();
    }
    if (getIt.isRegistered<DeviceConnectionCoordinator>()) {
      await getIt.unregister<DeviceConnectionCoordinator>();
    }
    getIt.registerSingleton<DeviceSettingsClient>(settingsClient);
    getIt.registerSingleton<DeviceControlClient>(controlClient);
    getIt.registerSingleton<DeviceConnectionCoordinator>(coordinator);
  });

  tearDown(() async {
    if (getIt.isRegistered<DeviceSettingsClient>()) {
      await getIt.unregister<DeviceSettingsClient>();
    }
    if (getIt.isRegistered<DeviceControlClient>()) {
      await getIt.unregister<DeviceControlClient>();
    }
    if (getIt.isRegistered<DeviceConnectionCoordinator>()) {
      await getIt.unregister<DeviceConnectionCoordinator>();
    }
    await agentCubit.close();
    capabilities.dispose();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
    agentRepository.dispose();
  });

  DeviceConfig device({Map<String, dynamic>? metadata}) => DeviceConfig(
    id: 'device-1',
    name: 'Laptop',
    hardwareId: 'other-hardware',
    isOnline: true,
    metadata: metadata,
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    required DeviceConfig device,
    Capability capability = const Capability(),
    Locale locale = const Locale('en'),
  }) async {
    final capabilitiesCubit = _StaticDeviceCapabilitiesCubit(
      capabilities: capabilities,
      agentCubit: agentCubit,
      deviceId: device.id,
      capability: capability,
    );
    addTearDown(() async {
      if (!capabilitiesCubit.isClosed) await capabilitiesCubit.close();
    });
    await pumpTestApp(
      tester,
      locale: locale,
      agentCubit: agentCubit,
      deviceCapabilitiesCubit: capabilitiesCubit,
      child: DeviceOverviewPage(device: device, isActive: false),
    );
    await tester.pumpAndSettle();
  }

  DetailRow agentVersionRow(WidgetTester tester) => tester.widget<DetailRow>(
    find.byKey(const Key('device_agent_version_row')),
  );

  Future<void> checkForUpdates(WidgetTester tester) async {
    final button = find.byKey(const Key('device_check_updates_button'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('shows the Agent-reported capability version, never the Client version', (
    tester,
  ) async {
    await pumpPage(
      tester,
      device: device(),
      capability: const Capability(agentVersion: '2.0.0'),
    );

    expect(agentVersionRow(tester).value, '2.0.0');
    expect(agentVersionRow(tester).value, isNot('1.0.28'));
  });

  testWidgets('shows the localized unknown state when no Agent version is reported', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await pumpPage(tester, device: device());

    expect(agentVersionRow(tester).value, l10n.deviceAgentVersionUnknown);
    expect(agentVersionRow(tester).value, isNot('1.0.28'));
    expect(agentVersionRow(tester).value, isNot('1.0.0'));
  });

  testWidgets('localizes the unknown Agent version state', (tester) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('ar'));
    await pumpPage(
      tester,
      device: device(),
      locale: const Locale('ar'),
    );

    expect(agentVersionRow(tester).value, l10n.deviceAgentVersionUnknown);
  });

  testWidgets('prefers a non-empty metadata version over capability and update-check versions', (
    tester,
  ) async {
    await pumpPage(
      tester,
      device: device(metadata: const {'version': '1.5.0'}),
      capability: const Capability(agentVersion: '2.0.0'),
    );

    expect(agentVersionRow(tester).value, '1.5.0');

    await checkForUpdates(tester);

    expect(controlClient.checkCalls, 1);
    expect(agentVersionRow(tester).value, '1.5.0');
  });

  testWidgets('ignores a blank metadata version and falls through to the capability', (
    tester,
  ) async {
    await pumpPage(
      tester,
      device: device(metadata: const {'version': '   '}),
      capability: const Capability(agentVersion: '2.0.0'),
    );

    expect(agentVersionRow(tester).value, '2.0.0');
  });

  testWidgets('uses the update-check version only after an explicit check and outranks the cached capability', (
    tester,
  ) async {
    await pumpPage(
      tester,
      device: device(),
      capability: const Capability(agentVersion: '2.0.0'),
    );

    expect(controlClient.checkCalls, 0);
    expect(agentVersionRow(tester).value, '2.0.0');

    await checkForUpdates(tester);

    expect(controlClient.checkCalls, 1);
    expect(agentVersionRow(tester).value, '3.0.0');
  });
}
