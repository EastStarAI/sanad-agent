import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/fake_socket.dart';

/// Coordinator test double whose event stream is synchronous, so tests can
/// inject a push while an earlier async activation/capability step is paused.
class _ControllableAppearanceCoordinator extends Fake implements DeviceConnectionCoordinator {
  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final List<Future<ResolvedAgentEndpoint> Function()> _pendingEnsure = [];
  ResolvedAgentEndpoint? nextEndpoint;
  int ensureCalls = 0;

  void enqueueEnsure(Future<ResolvedAgentEndpoint> Function() handler) => _pendingEnsure.add(handler);

  void emitEvent(Map<String, dynamic> event) => _events.add(event);

  @override
  List<Stream<Map<String, dynamic>>> get eventStreams => [_events.stream];

  @override
  Future<ResolvedAgentEndpoint> ensureConnectedEndpointForAgent(DeviceConfig agent) {
    ensureCalls++;
    if (_pendingEnsure.isNotEmpty) return _pendingEnsure.removeAt(0)();
    return Future.value(nextEndpoint!);
  }

  @override
  void dispose() => unawaited(_events.close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final testAgent1 = DeviceConfig(
    id: 'device-1',
    name: 'MacBook Local',
    hardwareId: 'device-1',
    isOnline: true,
  );

  final testAgent2 = DeviceConfig(
    id: 'device-2',
    name: 'Cloud Ubuntu',
    isOnline: true,
  );

  group('AppearanceCubit', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('initializes with default values', () {
      final cubit = AppearanceCubit(const AppearanceState());
      expect(cubit.state.themeStyle, AppThemeStyle.dark);
      expect(cubit.state.primaryColor, AppPrimaryColor.neutral);
      expect(cubit.state.fontFamily, AppFontFamily.defaultFamily);
      expect(cubit.state.fontFamily, AppFontFamily.cairo);
      expect(cubit.state.fontSizeScale, AppFontSizeScale.normal);
      expect(cubit.state.backgroundOption, AppBackgroundOption.defaultTheme);
    });

    test('updates theme style and persists', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.updateThemeStyle(AppThemeStyle.midnight);

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_theme_style'), 'midnight');
      expect(prefs.getInt('theme_mode'), 2); // ThemeMode.dark.index
    });

    test('updates primary color and persists', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.updatePrimaryColor(AppPrimaryColor.purple);

      expect(cubit.state.primaryColor, AppPrimaryColor.purple);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_primary_color'), 'purple');
    });

    test('updates font family and persists', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.updateFontFamily(AppFontFamily.cairo);

      expect(cubit.state.fontFamily, AppFontFamily.cairo);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_font_family'), 'cairo');
    });

    test('updates font size scale and persists', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.updateFontSizeScale(AppFontSizeScale.large);

      expect(cubit.state.fontSizeScale, AppFontSizeScale.large);
      expect(cubit.state.fontSizeScale.factor, 1.15);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_font_size_scale'), 'large');
    });

    test('updates background option and persists', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.updateBackgroundOption(AppBackgroundOption.natureForest);

      expect(cubit.state.backgroundOption, AppBackgroundOption.natureForest);
      expect(cubit.state.backgroundOption.isWallpaper, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_background_option'), 'natureForest');
    });

    test('getSavedAppearance loads last active appearance on cold start', () async {
      SharedPreferences.setMockInitialValues({
        'appearance_last_active_theme_style': 'sepia',
        'appearance_last_active_primary_color': 'blue',
        'appearance_last_active_font_family': 'cairo',
        'appearance_last_active_font_size_scale': 'extraLarge',
        'appearance_last_active_background_option': 'natureMountain',
      });

      final loaded = await AppearanceCubit.getSavedAppearance();
      expect(loaded.themeStyle, AppThemeStyle.sepia);
      expect(loaded.primaryColor, AppPrimaryColor.neutral);
      expect(loaded.fontFamily, AppFontFamily.cairo);
      expect(loaded.fontSizeScale, AppFontSizeScale.extraLarge);
      expect(loaded.backgroundOption, AppBackgroundOption.natureMountain);
    });

    test('getSavedAppearance loads active agent appearance on cold start when available', () async {
      SharedPreferences.setMockInitialValues({
        'active_agent_id': 'device-1',
        'appearance_theme_style_device-1': 'sepia',
        'appearance_primary_color_device-1': 'orange',
      });

      final loaded = await AppearanceCubit.getSavedAppearance();
      expect(loaded.themeStyle, AppThemeStyle.sepia);
      expect(loaded.primaryColor, AppPrimaryColor.orange);
    });

    test('getSavedAppearance returns default appearance when nothing is saved', () async {
      SharedPreferences.setMockInitialValues({});

      final loaded = await AppearanceCubit.getSavedAppearance();
      expect(loaded.themeStyle, AppThemeStyle.dark);
      expect(loaded.primaryColor, AppPrimaryColor.neutral);
      expect(loaded.fontFamily, AppFontFamily.defaultFamily);
      expect(loaded.fontFamily, AppFontFamily.cairo);
    });

    test('multi-agent switching maintains independent visual identities per device', () async {
      final cubit = AppearanceCubit(const AppearanceState());

      // Device 1: set to Sepia and Orange
      await cubit.setActiveAgent(testAgent1);
      await cubit.updateThemeStyle(AppThemeStyle.sepia);
      await cubit.updatePrimaryColor(AppPrimaryColor.orange);
      expect(cubit.state.themeStyle, AppThemeStyle.sepia);
      expect(cubit.state.primaryColor, AppPrimaryColor.orange);

      // Switch to Device 2: with remote appearance (Midnight + Teal)
      await cubit.setActiveAgent(testAgent2, remoteAppearance: {
        'theme_style': 'midnight',
        'primary_color': 'teal',
        'font_family': 'cairo',
      });
      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
      expect(cubit.state.fontFamily, AppFontFamily.cairo);

      // Switch back to Device 1: should restore Device 1 settings from local cache
      await cubit.setActiveAgent(testAgent1);
      expect(cubit.state.themeStyle, AppThemeStyle.sepia);
      expect(cubit.state.primaryColor, AppPrimaryColor.orange);
    });

    test('switching to unconfigured/legacy device falls back to initial default appearance', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      final legacyAgent = DeviceConfig(id: 'legacy-agent', name: 'Old Agent', isOnline: true);

      // Device 1: customize to Sepia + Orange
      await cubit.setActiveAgent(testAgent1);
      await cubit.updateThemeStyle(AppThemeStyle.sepia);
      await cubit.updatePrimaryColor(AppPrimaryColor.orange);
      expect(cubit.state.themeStyle, AppThemeStyle.sepia);

      // Switch to legacy device with no saved preferences and no remote appearance
      await cubit.setActiveAgent(legacyAgent);
      expect(cubit.state.themeStyle, AppThemeStyle.dark);
      expect(cubit.state.primaryColor, AppPrimaryColor.neutral);
      expect(cubit.state.fontFamily, AppFontFamily.defaultFamily);
      expect(cubit.state.fontFamily, AppFontFamily.cairo);
      expect(cubit.state.fontSizeScale, AppFontSizeScale.normal);
      expect(cubit.state.backgroundOption, AppBackgroundOption.defaultTheme);

      // Switch back to Device 1: restores customized appearance
      await cubit.setActiveAgent(testAgent1);
      expect(cubit.state.themeStyle, AppThemeStyle.sepia);
      expect(cubit.state.primaryColor, AppPrimaryColor.orange);
    });

    test('getSavedAppearance for deviceId does not bleed last active keys', () async {
      SharedPreferences.setMockInitialValues({
        'appearance_last_active_theme_style': 'sepia',
        'appearance_last_active_primary_color': 'purple',
      });

      // Cold start without deviceId reads last active keys
      final globalAppearance = await AppearanceCubit.getSavedAppearance();
      expect(globalAppearance.themeStyle, AppThemeStyle.sepia);
      expect(globalAppearance.primaryColor, AppPrimaryColor.purple);

      // When querying for an unconfigured device, strictly return defaults instead of last active keys
      final deviceAppearance = await AppearanceCubit.getSavedAppearance(deviceId: 'unconfigured-device');
      expect(deviceAppearance.themeStyle, AppThemeStyle.dark);
      expect(deviceAppearance.primaryColor, AppPrimaryColor.neutral);
    });

    test('onCapabilitiesReceived updates active device appearance', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.setActiveAgent(testAgent1);

      await cubit.onCapabilitiesReceived('device-1', {
        'theme_style': 'midnight',
        'primary_color': 'cyan',
      });

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.cyan);
    });

    test('importAppearance applies valid JSON map correctly', () async {
      final cubit = AppearanceCubit(const AppearanceState());
      await cubit.importAppearance({
        'theme_style': 'sepia',
        'primary_color': 'rose',
        'font_family': 'inter',
        'font_size': 'large',
        'background_option': 'natureLake',
      });

      expect(cubit.state.themeStyle, AppThemeStyle.sepia);
      expect(cubit.state.primaryColor, AppPrimaryColor.rose);
      expect(cubit.state.fontFamily, AppFontFamily.inter);
      expect(cubit.state.fontSizeScale, AppFontSizeScale.large);
      expect(cubit.state.backgroundOption, AppBackgroundOption.natureLake);

      // Verify toJson roundtrip
      final json = cubit.state.toJson();
      expect(json['theme_style'], 'sepia');
      expect(json['primary_color'], 'rose');
      expect(json['font_family'], 'inter');
      expect(json['font_size'], 'large');
      expect(json['background_option'], 'natureLake');
    });

    test('setActiveAgent dispatches get_appearance via sendDeviceCommand and handles snapshot', () async {
      final fakeSocket = FakeSanadSocketService(hardwareId: 'device-1');
      fakeSocket.setConnected(true);
      final coordinator = createTestResolver(
        localSocket: fakeSocket,
        cloudSocket: fakeSocket,
        currentDeviceId: 'device-1',
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);

      await cubit.setActiveAgent(testAgent1);
      await pumpEventQueue();

      expect(fakeSocket.capturedCommands, isNotEmpty);
      final getCmd = fakeSocket.capturedCommands.firstWhere((cmd) => cmd['command'] == 'get_appearance');
      expect(getCmd['device_id'], 'device-1');

      // Simulate incoming appearance_snapshot event from agent
      fakeSocket.debugEmitEvent({
        'type': 'event',
        'event': 'appearance_snapshot',
        'device_id': 'device-1',
        'payload': {
          'appearance': {
            'theme_style': 'midnight',
            'primary_color': 'teal',
            'font_family': 'cairo',
            'font_size': 'large',
            'background_option': 'natureForest',
          },
        },
      });
      await pumpEventQueue();

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
      expect(cubit.state.fontFamily, AppFontFamily.cairo);
      expect(cubit.state.fontSizeScale, AppFontSizeScale.large);
      expect(cubit.state.backgroundOption, AppBackgroundOption.natureForest);
    });

    test('no saved font preference resolves to the Cairo default', () async {
      expect(AppFontFamily.fromId(null), AppFontFamily.cairo);
      expect(const AppearanceState().fontFamily, AppFontFamily.cairo);
      expect(AppearanceState.fromJson(const {}).fontFamily, AppFontFamily.cairo);

      SharedPreferences.setMockInitialValues({});
      final loaded = await AppearanceCubit.getSavedAppearance(deviceId: 'device-1');
      expect(loaded.fontFamily, AppFontFamily.cairo);
    });

    test('an explicitly saved System Default choice is preserved', () async {
      // The Cairo default never rewrites a stored choice, so a profile that
      // already carries `system` keeps the platform font.
      expect(AppFontFamily.fromId('system'), AppFontFamily.system);
      expect(
        AppearanceState.fromJson(const {'font_family': 'system'}).fontFamily,
        AppFontFamily.system,
      );

      SharedPreferences.setMockInitialValues({
        'appearance_font_family_device-1': 'system',
      });
      final loaded = await AppearanceCubit.getSavedAppearance(deviceId: 'device-1');
      expect(loaded.fontFamily, AppFontFamily.system);
    });

    test('an explicitly saved non-default font choice is preserved', () async {
      SharedPreferences.setMockInitialValues({
        'appearance_font_family_device-1': 'inter',
      });
      final loaded = await AppearanceCubit.getSavedAppearance(deviceId: 'device-1');
      expect(loaded.fontFamily, AppFontFamily.inter);
    });

    test('updating theme style dispatches update_appearance via sendDeviceCommand', () async {
      final fakeSocket = FakeSanadSocketService(hardwareId: 'device-1');
      fakeSocket.setConnected(true);
      final coordinator = createTestResolver(
        localSocket: fakeSocket,
        cloudSocket: fakeSocket,
        currentDeviceId: 'device-1',
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);

      await cubit.setActiveAgent(testAgent1);
      await cubit.updateThemeStyle(AppThemeStyle.sepia);
      await pumpEventQueue();

      final updateCmd = fakeSocket.capturedCommands.firstWhere((cmd) => cmd['command'] == 'update_appearance');
      expect(updateCmd['device_id'], 'device-1');
      final payload = updateCmd['payload'] as Map<String, dynamic>;
      expect((payload['appearance'] as Map)['theme_style'], 'sepia');
    });

    test('setActiveAgent with remoteAppearance still revalidates via get_appearance', () async {
      final fakeSocket = FakeSanadSocketService(hardwareId: 'device-1');
      fakeSocket.setConnected(true);
      final coordinator = createTestResolver(
        localSocket: fakeSocket,
        cloudSocket: fakeSocket,
        currentDeviceId: 'device-1',
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);

      await cubit.setActiveAgent(testAgent1, remoteAppearance: {
        'theme_style': 'light',
        'primary_color': 'green',
      });
      expect(cubit.state.themeStyle, AppThemeStyle.light);
      expect(cubit.state.primaryColor, AppPrimaryColor.green);

      await pumpEventQueue();
      final getCmd = fakeSocket.capturedCommands.firstWhere((cmd) => cmd['command'] == 'get_appearance');
      expect(getCmd, isNotNull);
    });

    test('every same-device activation pulls appearance as main does', () async {
      final fakeSocket = FakeSanadSocketService(hardwareId: 'device-1');
      fakeSocket.setConnected(true);
      final coordinator = createTestResolver(
        localSocket: fakeSocket,
        cloudSocket: fakeSocket,
        currentDeviceId: 'device-1',
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);

      await cubit.setActiveAgent(testAgent1);
      for (var i = 0; i < 4; i++) {
        await cubit.setActiveAgent(testAgent1.copyWith(name: 'MacBook Local $i'));
      }
      await pumpEventQueue();

      List<Map<String, dynamic>> pulls() =>
          fakeSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance').toList();
      expect(pulls(), hasLength(5), reason: 'pull-on-activation is not deduplicated');
      expect(cubit.activeAgent?.name, 'MacBook Local 3');

      // Pushed appearance events stay authoritative without issuing another pull.
      fakeSocket.debugEmitEvent({
        'type': 'event',
        'event': 'appearance_updated',
        'device_id': 'device-1',
        'payload': {
          'appearance': {
            'theme_style': 'midnight',
            'primary_color': 'teal',
          },
        },
      });
      await pumpEventQueue();
      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
      expect(pulls(), hasLength(5));

      // Switching to another device pulls again for that device.
      await cubit.setActiveAgent(testAgent2);
      await pumpEventQueue();
      expect(pulls(), hasLength(6));
    });

    test('same-online cloud to local takeover pulls again with the newly bound target', () async {
      final cloudSocket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
      final localSocket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
      addTearDown(cloudSocket.dispose);
      addTearDown(localSocket.dispose);
      final coordinator = _ControllableAppearanceCoordinator();
      addTearDown(coordinator.dispose);
      final merged = DeviceConfig(
        id: 'device-1',
        name: 'MacBook Local',
        hardwareId: 'device-1',
        metadata: {'cloud_device_id': 'cloud-owner-1'},
        isOnline: true,
      );
      coordinator.enqueueEnsure(
        () async => ResolvedAgentEndpoint(
          agent: merged,
          scope: ConnectionScope.cloud,
          socketService: cloudSocket,
          isLocalReachable: false,
        ),
      );
      coordinator.enqueueEnsure(
        () async => ResolvedAgentEndpoint(
          agent: merged,
          scope: ConnectionScope.local,
          socketService: localSocket,
          isLocalReachable: true,
        ),
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);
      addTearDown(cubit.close);

      await cubit.setActiveAgent(merged);
      await pumpEventQueue();
      expect(
        cloudSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        hasLength(1),
      );
      expect(
        localSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        isEmpty,
      );

      await cubit.setActiveAgent(merged);
      await pumpEventQueue();
      expect(
        localSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        hasLength(1),
        reason: 'the same-Online local binding must not inherit the unanswered cloud pull',
      );
    });

    test('an unavailable pull sends nothing and a later same-online activation still pulls', () async {
      final disconnectedSocket = FakeSanadSocketService(hardwareId: 'device-1');
      final connectedSocket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
      addTearDown(disconnectedSocket.dispose);
      addTearDown(connectedSocket.dispose);
      final coordinator = _ControllableAppearanceCoordinator();
      addTearDown(coordinator.dispose);
      coordinator.nextEndpoint = ResolvedAgentEndpoint(
        agent: testAgent1,
        scope: ConnectionScope.local,
        socketService: disconnectedSocket,
        isLocalReachable: false,
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);
      addTearDown(cubit.close);

      await cubit.setActiveAgent(testAgent1);
      await pumpEventQueue();
      expect(
        connectedSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        isEmpty,
      );

      coordinator.nextEndpoint = ResolvedAgentEndpoint(
        agent: testAgent1,
        scope: ConnectionScope.local,
        socketService: connectedSocket,
        isLocalReachable: true,
      );
      await cubit.setActiveAgent(testAgent1);
      await pumpEventQueue();
      expect(
        connectedSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        hasLength(1),
      );

      await cubit.setActiveAgent(testAgent1);
      await pumpEventQueue();
      expect(
        connectedSocket.capturedCommands.where((cmd) => cmd['command'] == 'get_appearance'),
        hasLength(2),
        reason: 'every activation pulls even when the previous pull was dispatched',
      );
    });

    test('an older activation preference write never touches the newer device keys', () async {
      SharedPreferences.setMockInitialValues({});
      final socketA = FakeSanadSocketService(hardwareId: 'device-a')..setConnected(true);
      final socketB = FakeSanadSocketService(hardwareId: 'device-b')..setConnected(true);
      addTearDown(socketA.dispose);
      addTearDown(socketB.dispose);
      final coordinator = _ControllableAppearanceCoordinator();
      addTearDown(coordinator.dispose);
      final agentA = DeviceConfig(
        id: 'device-a',
        name: 'Device A',
        hardwareId: 'device-a',
        metadata: {'cloud_device_id': 'cloud-a'},
        isOnline: true,
      );
      final agentB = DeviceConfig(
        id: 'device-b',
        name: 'Device B',
        hardwareId: 'device-b',
        metadata: {'cloud_device_id': 'cloud-b'},
        isOnline: true,
      );
      coordinator.enqueueEnsure(
        () async => ResolvedAgentEndpoint(
          agent: agentA,
          scope: ConnectionScope.local,
          socketService: socketA,
          isLocalReachable: true,
        ),
      );
      coordinator.enqueueEnsure(
        () async => ResolvedAgentEndpoint(
          agent: agentB,
          scope: ConnectionScope.cloud,
          socketService: socketB,
          isLocalReachable: false,
        ),
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);
      addTearDown(cubit.close);

      final activationA = cubit.setActiveAgent(
        agentA,
        remoteAppearance: {'theme_style': 'sepia', 'primary_color': 'orange'},
      );
      final activationB = cubit.setActiveAgent(
        agentB,
        remoteAppearance: {'theme_style': 'midnight', 'primary_color': 'teal'},
      );
      await Future.wait([activationA, activationB]);
      await pumpEventQueue();

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance_theme_style_device-a'), 'sepia');
      expect(prefs.getString('appearance_theme_style_cloud-a'), 'sepia');
      expect(prefs.getString('appearance_theme_style_device-b'), 'midnight');
      expect(prefs.getString('appearance_theme_style_cloud-b'), 'midnight');
    });

    test('a delayed cached appearance cannot roll back a newer pushed appearance', () async {
      SharedPreferences.setMockInitialValues({
        'appearance_theme_style_device-2': 'sepia',
        'appearance_primary_color_device-2': 'orange',
      });
      final socket = FakeSanadSocketService(hardwareId: 'device-2')..setConnected(true);
      addTearDown(socket.dispose);
      final coordinator = _ControllableAppearanceCoordinator();
      addTearDown(coordinator.dispose);
      coordinator.nextEndpoint = ResolvedAgentEndpoint(
        agent: testAgent2,
        scope: ConnectionScope.cloud,
        socketService: socket,
        isLocalReachable: false,
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);
      addTearDown(cubit.close);

      final activation = cubit.setActiveAgent(testAgent2);
      coordinator.emitEvent({
        'type': 'event',
        'event': 'appearance_updated',
        'device_id': 'device-2',
        'payload': {
          'appearance': {'theme_style': 'midnight', 'primary_color': 'teal'},
        },
      });
      await activation;
      await pumpEventQueue();

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
    });

    test('a delayed capability completion cannot roll back a newer pushed appearance', () async {
      final socket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
      addTearDown(socket.dispose);
      final coordinator = _ControllableAppearanceCoordinator();
      addTearDown(coordinator.dispose);
      coordinator.nextEndpoint = ResolvedAgentEndpoint(
        agent: testAgent1,
        scope: ConnectionScope.local,
        socketService: socket,
        isLocalReachable: true,
      );
      final cubit = AppearanceCubit(const AppearanceState(), connectionCoordinator: coordinator);
      addTearDown(cubit.close);
      await cubit.setActiveAgent(testAgent1);
      await pumpEventQueue();

      final capability = cubit.onCapabilitiesReceived('device-1', {
        'theme_style': 'sepia',
        'primary_color': 'orange',
      });
      coordinator.emitEvent({
        'type': 'event',
        'event': 'appearance_updated',
        'device_id': 'device-1',
        'payload': {
          'appearance': {'theme_style': 'midnight', 'primary_color': 'teal'},
        },
      });
      await capability;
      await pumpEventQueue();

      expect(cubit.state.themeStyle, AppThemeStyle.midnight);
      expect(cubit.state.primaryColor, AppPrimaryColor.teal);
    });
  });
}
