import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../mocks/mock_socket_service.dart';

class _ConnectingSocket extends FakeSanadSocketService {
  _ConnectingSocket() : super(hardwareId: 'device-1', isLocalTransport: true);

  @override
  Future<void> connect() async => setConnected(true);
}

class _SignedOutAuth extends Fake implements AuthCubit {
  @override
  AuthState get state => AuthUnauthenticated();
  @override
  Stream<AuthState> get stream => const Stream.empty();
}

class _SignedInAuth extends Fake implements AuthCubit {
  @override
  AuthState get state => const AuthAuthenticated(
    username: 'user',
    email: 'user@example.com',
    userId: 'user-1',
    accessToken: 'access-token',
    userCredits: 0,
    totalCredits: 0,
  );
  @override
  Stream<AuthState> get stream => const Stream.empty();
}

class _IdleDevices extends Fake implements DeviceCubit {
  @override
  DeviceState get state => const DeviceNoActive();
  @override
  Stream<DeviceState> get stream => const Stream.empty();
}

class _SnapshotDevices extends Fake implements DeviceCubit {
  _SnapshotDevices(this.inventory);

  final List<DeviceConfig> inventory;

  @override
  DeviceState get state => DeviceNoActive(agents: inventory);
  @override
  Stream<DeviceState> get stream => const Stream.empty();
  @override
  Future<List<DeviceConfig>> fetchAgents() async => inventory;
}

/// A running agent whose version is older than the client.
class _OlderRunningAgent implements LocalDaemonController {
  _OlderRunningAgent({this.updateStatus = AgentLifecycleStatus.ready});

  final AgentLifecycleStatus updateStatus;
  final updateTargets = <String>[];
  Completer<void>? updateGate;

  @override
  bool get ownsStoppedAgentLifecycle => true;
  @override
  bool get shouldAutoStart => true;
  @override
  bool isServiceInstalled() => true;
  @override
  Future<bool> isDaemonRunning() async => true;
  @override
  Future<Map<String, dynamic>?> getDaemonHealth() async => {'version': '1.0.15'};
  @override
  Future<String?> getDaemonVersion() async => '1.0.15';
  @override
  Future<bool> install() async => true;
  @override
  Future<bool> restartDaemon() async => true;
  @override
  Future<bool> startDaemon() async => true;
  @override
  Future<bool> stopDaemon() async => true;
  @override
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
    void Function()? onUpdateStarted,
  }) async {
    updateTargets.add(targetVersion);
    onUpdateStarted?.call();
    await updateGate?.future;
    return AgentLifecycleResult(updateStatus);
  }
}

void main() {
  Future<(GatewayConnectionCubit, DeviceConnectionCoordinator)> build(LocalDaemonController daemon) async {
    final coordinator = DeviceConnectionCoordinator(
      cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
      localSocketService: _ConnectingSocket(),
      currentDeviceId: 'device-1',
      daemonController: daemon,
      expectedVersion: '1.0.17',
    );
    final cubit = GatewayConnectionCubit(
      authCubit: _SignedOutAuth(),
      deviceCubit: _IdleDevices(),
      connectionCoordinator: coordinator,
    );
    addTearDown(() async {
      await cubit.close();
      coordinator.dispose();
    });
    return (cubit, coordinator);
  }

  test('bootstrap pairs an older running local agent to the exact client version', () async {
    final daemon = _OlderRunningAgent();
    final (cubit, _) = await build(daemon);

    await cubit.resolveInitialRoute();

    expect(daemon.updateTargets, ['1.0.17'], reason: 'a running agent must not short-circuit version pairing');
  }, skip: !AppPlatform.isDesktop);

  test('a failed pairing still uses the running agent', () async {
    final daemon = _OlderRunningAgent(updateStatus: AgentLifecycleStatus.networkFailed);
    final (cubit, coordinator) = await build(daemon);

    await cubit.resolveInitialRoute();

    expect(daemon.updateTargets, ['1.0.17']);
    expect(coordinator.localSocketService.isConnected, isTrue);
  }, skip: !AppPlatform.isDesktop);

  test('bootstrap surfaces the updating target version only while the update runs', () async {
    final daemon = _OlderRunningAgent()..updateGate = Completer<void>();
    final (cubit, _) = await build(daemon);

    final route = cubit.resolveInitialRoute();
    final updating = await cubit.stream
        .firstWhere((state) => state.localAgentUpdateTargetVersion != null)
        .timeout(const Duration(seconds: 5));
    expect(updating.localAgentUpdateTargetVersion, '1.0.17');
    daemon.updateGate!.complete();
    await route;

    expect(cubit.state.localAgentUpdateTargetVersion, isNull);
  }, skip: !AppPlatform.isDesktop);

  test('the authenticated bootstrap returns the fresh cloud inventory snapshot', () async {
    final inventory = <DeviceConfig>[
      DeviceConfig(id: 'cloud-1', name: 'Remote workstation'),
    ];
    final coordinator = DeviceConnectionCoordinator(
      cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true),
      localSocketService: _ConnectingSocket(),
      currentDeviceId: 'device-1',
      daemonController: _OlderRunningAgent(),
      expectedVersion: '1.0.17',
    );
    final cubit = GatewayConnectionCubit(
      authCubit: _SignedInAuth(),
      deviceCubit: _SnapshotDevices(inventory),
      connectionCoordinator: coordinator,
    );
    addTearDown(() async {
      await cubit.close();
      coordinator.dispose();
    });

    // The snapshot is the answer a cold push tap resolves its origin against;
    // discarding it would let a cached inventory win over the account's.
    expect(await cubit.waitForAuthenticatedBootstrap(), inventory);
  });
}
