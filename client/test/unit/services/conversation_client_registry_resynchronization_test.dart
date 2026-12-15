import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';

import '../../helpers/fake_socket.dart';

void main() {
  test('emits one resynchronization per ready sync and none while transport is not ready', () async {
    final cloudSocket = FakeSanadSocketService(hardwareId: 'device-1');
    final localSocket = FakeSanadSocketService(hardwareId: 'device-1');
    final coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'device-1',
    );
    final capabilitiesStore = DeviceCapabilitiesStore(coordinator);
    final registry = ConversationClientRegistryImpl(coordinator, capabilitiesStore);
    final events = <DeviceConfig>[];
    final subscription = registry.resynchronizations.listen(events.add);
    final agent = DeviceConfig(
      id: 'agent-1',
      name: 'Remote',
      hardwareId: 'remote-device',
      isOnline: true,
    );

    registry.getOrCreateConversationClientForAgent(agent);
    expect(events, isEmpty);

    cloudSocket.setConnected(true);
    await Future<void>.delayed(Duration.zero);
    expect(events.map((event) => event.id).toList(), ['agent-1']);

    registry.retainClientsFor([agent.copyWith(isOnline: false)]);
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(1));

    registry.retainClientsFor([agent.copyWith(isOnline: true)]);
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(2));

    registry.retainClientsFor([agent.copyWith(isOnline: true, name: 'Renamed')]);
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(2));

    cloudSocket.setConnected(false);
    await Future<void>.delayed(Duration.zero);
    registry.retainClientsFor([agent.copyWith(isOnline: false)]);
    await Future<void>.delayed(Duration.zero);
    registry.retainClientsFor([agent.copyWith(isOnline: true)]);
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(2));

    await subscription.cancel();
    registry.dispose();
    capabilitiesStore.dispose();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });
}
