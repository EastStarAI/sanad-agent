import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/settings/data/device_agent_update_flow.dart';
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
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async => snapshot;

  DeviceSettingsSnapshot snapshot = const DeviceSettingsSnapshot(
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
  final checksByDevice = <String, DeviceUpdateCheckSnapshot>{};
  Completer<void>? applyGate;

  @override
  Future<DeviceUpdateCheckSnapshot> checkForUpdates(DeviceConfig device) async {
    checkCalls += 1;
    return checksByDevice[device.id] ?? nextCheck;
  }

  @override
  Future<Map<String, dynamic>> applyUpdate(DeviceConfig device, {required DeviceUpdateCheckSnapshot check}) async {
    await applyGate?.future;
    return const <String, dynamic>{};
  }

  @override
  Future<DeviceConfig> waitForReconnect({
    required IDeviceRepository inventory,
    required String deviceId,
    String? expectedVersion,
    Duration timeout = const Duration(minutes: 2),
    Duration capabilityRefreshTimeout = DeviceCapabilitiesStore.requestTimeout,
  }) async => DeviceConfig(id: deviceId, name: deviceId);
}

class _StaticDeviceCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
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
  Stream<String> get refreshedDevices => const Stream.empty();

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
    getIt.registerSingleton<DeviceAgentUpdateFlow>(DeviceAgentUpdateFlow(controlClient));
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
    if (getIt.isRegistered<DeviceAgentUpdateFlow>()) {
      await getIt.unregister<DeviceAgentUpdateFlow>();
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

  // This editor owns the saved key only, so a connection's key is nothing it
  // can clear.
  for (final saved in [false, true]) {
    testWidgets('the Serper key editor offers Clear only for its own key: $saved', (
      tester,
    ) async {
      settingsClient.snapshot = DeviceSettingsSnapshot.fromJson({
        'web_search': {
          'provider': 'serper',
          'serper_configured': saved,
          'serper_key_available': true,
          'serper_connection_name': 'My Search',
        },
      });
      await pumpPage(tester, device: device());

      final l10n = AppLocalizations.of(tester.element(find.byType(DeviceOverviewPage)))!;
      expect(find.text(l10n.deviceClearKey), saved ? findsOneWidget : findsNothing);
      final keyField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(DeviceOverviewPage.webSearchCardKey),
          matching: find.byType(TextField),
        ),
      );
      expect(
        keyField.decoration!.hintText,
        saved ? l10n.deviceSerperConfigured : l10n.deviceSerperEnterKey,
      );
    });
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

  testWidgets('a retained outcome from before the page opened is not applied as new', (tester) async {
    final flow = getIt<DeviceAgentUpdateFlow>();
    // Seed a finished run for this device in the shared flow (sidebar-style
    // start), leaving its outcome retained in the flow.
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            captured = context;
            return const Scaffold();
          },
        ),
      ),
    );
    controlClient.nextCheck = const DeviceUpdateCheckSnapshot(
      status: 'update_available',
      currentVersion: '1.0.16',
      availableVersion: '1.0.23',
      confirmationToken: 'token',
      manifestRevision: 'rev-1',
      manifestFingerprint: 'fp-1',
    );
    final run = flow.update(context: captured, device: device(), inventory: agentCubit.agentRepository);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await run;
    expect(flow.lastOutcomeFor('device-1')?.appliedVersion, '1.0.23');
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    // Open the page afterwards and check: the fresh check owns the status.
    controlClient.nextCheck = const DeviceUpdateCheckSnapshot(status: 'up_to_date', currentVersion: '1.0.23');
    await pumpPage(tester, device: device());
    await checkForUpdates(tester);
    expect(find.text('Up to date (1.0.23).'), findsOneWidget);

    // Any later flow notification (here: another device's source-managed
    // check answer) must not resurrect the retained outcome as new.
    controlClient.checksByDevice['device-2'] = const DeviceUpdateCheckSnapshot(
      status: 'source_managed',
      currentVersion: '0.9.0',
    );
    await flow.check(device().copyWith(id: 'device-2', name: 'Other PC'));
    await tester.pump();
    expect(find.text('Up to date (1.0.23).'), findsOneWidget, reason: 'stale retained outcome stays unapplied');
    expect(find.text('Updated to 1.0.23.'), findsNothing);
  });

  testWidgets('the active update phase text wins over the previous status line', (tester) async {
    controlClient.nextCheck = const DeviceUpdateCheckSnapshot(
      status: 'update_available',
      currentVersion: '1.0.16',
      availableVersion: '1.0.23',
      confirmationToken: 'token',
      manifestRevision: 'rev-1',
      manifestFingerprint: 'fp-1',
    );
    await pumpPage(tester, device: device());
    await checkForUpdates(tester);
    expect(find.text('Update available: 1.0.16 → 1.0.23.'), findsOneWidget);

    controlClient.applyGate = Completer<void>();
    final applyButton = find.byKey(const Key('device_apply_update_button'));
    await tester.ensureVisible(applyButton);
    await tester.tap(applyButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
    await tester.pump();
    expect(find.text('Applying update…'), findsOneWidget, reason: 'phase text wins while applying');

    controlClient.applyGate!.complete();
    controlClient.applyGate = null;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Updated to 1.0.23.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 1));
  });
}
