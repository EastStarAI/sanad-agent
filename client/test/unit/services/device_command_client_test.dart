import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import '../../mocks/mock_socket_service.dart';

void main() {
  late FakeSanadSocketService local;
  late FakeSanadSocketService cloud;
  late DeviceConnectionCoordinator coordinator;
  late DeviceCommandClient client;

  setUp(() {
    local = FakeSanadSocketService()..setConnected(true);
    cloud = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'this-hardware',
    );
    client = DeviceCommandClient(connectionCoordinator: coordinator);
  });

  tearDown(() {
    coordinator.dispose();
    local.dispose();
    cloud.dispose();
  });

  test('routes the same protocol command to local or cloud for the target device', () async {
    final localDevice = DeviceConfig(
      id: 'local-device',
      name: 'This device',
      hardwareId: 'this-hardware',
      isOnline: true,
    );
    final cloudDevice = DeviceConfig(
      id: 'cloud-device',
      name: 'Other device',
      hardwareId: 'other-hardware',
      isOnline: true,
    );

    final localFuture = client.request(
      device: localDevice,
      command: 'device.settings.get',
      expectedEvent: 'device.settings.snapshot',
    );
    await Future<void>.delayed(Duration.zero);
    final localPayload = local.capturedCommands.single['payload'] as Map<String, dynamic>;
    local.debugEmitEvent({
      'event': 'device.settings.snapshot',
      'payload': {'request_id': localPayload['request_id'], 'route': 'local'},
    });
    expect((await localFuture)['route'], 'local');
    expect(local.capturedCommands.single['device_id'], localDevice.hardwareId);

    final cloudFuture = client.request(
      device: cloudDevice,
      command: 'device.settings.get',
      expectedEvent: 'device.settings.snapshot',
    );
    await Future<void>.delayed(Duration.zero);
    final cloudCommand = cloud.capturedCommands.singleWhere(
      (entry) => entry['command'] == 'device.settings.get',
    );
    final cloudPayload = cloudCommand['payload'] as Map<String, dynamic>;
    cloud.debugEmitEvent({
      'event': 'device.settings.snapshot',
      'payload': {'request_id': cloudPayload['request_id'], 'route': 'cloud'},
    });
    expect((await cloudFuture)['route'], 'cloud');
    expect(cloudCommand['device_id'], cloudDevice.id);
  });

  test('uses the cloud account id when a merged local row routes over cloud', () async {
    local.setConnected(false);
    final merged = DeviceConfig(
      id: 'this-hardware',
      name: 'This device',
      hardwareId: 'this-hardware',
      metadata: const {'cloud_device_id': 'account-device'},
      isOnline: true,
    );

    final future = client.request(
      device: merged,
      command: 'device.settings.get',
      expectedEvent: 'device.settings.snapshot',
    );
    await Future<void>.delayed(Duration.zero);
    final cloudCommand = cloud.capturedCommands.singleWhere(
      (entry) => entry['command'] == 'device.settings.get',
    );
    final payload = cloudCommand['payload'] as Map<String, dynamic>;
    cloud.debugEmitEvent({
      'event': 'device.settings.snapshot',
      'payload': {'request_id': payload['request_id']},
    });

    await future;
    expect(cloudCommand['device_id'], 'account-device');
  });

  test('fails closed for an offline device without sending a command', () async {
    final offlineCloud = _OfflineSocket()..setConnected(false);
    final offlineLocal = _OfflineSocket()..setConnected(false);
    final offlineCoordinator = DeviceConnectionCoordinator(
      cloudSocketService: offlineCloud,
      localSocketService: offlineLocal,
      currentDeviceId: 'this-hardware',
    );
    final offlineClient = DeviceCommandClient(
      connectionCoordinator: offlineCoordinator,
    );
    addTearDown(() {
      offlineCoordinator.dispose();
      offlineCloud.dispose();
      offlineLocal.dispose();
    });

    await expectLater(
      offlineClient.request(
        device: DeviceConfig(
          id: 'cloud-device',
          name: 'Other device',
          hardwareId: 'other-hardware',
          isOnline: false,
        ),
        command: 'device.update.check',
        expectedEvent: 'device.update.check.result',
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('is not connected'),
        ),
      ),
    );
    expect(offlineCloud.capturedCommands, isEmpty);
    expect(offlineLocal.capturedCommands, isEmpty);
  });

  test('throws a typed timeout DeviceCommandException on command timeout', () async {
    final future = client.request(
      device: DeviceConfig(
        id: 'local-device',
        name: 'This device',
        hardwareId: 'this-hardware',
        isOnline: true,
      ),
      command: 'inspect_mcp_server',
      expectedEvent: 'mcp_server_inspected',
      timeout: const Duration(milliseconds: 5),
    );

    await expectLater(
      future,
      throwsA(
        isA<DeviceCommandException>()
            .having((error) => error.code, 'code', 'timeout')
            .having((error) => error.command, 'command', 'inspect_mcp_server'),
      ),
    );
  });
}

class _OfflineSocket extends FakeSanadSocketService {
  @override
  Future<void> connect() async {}
}
