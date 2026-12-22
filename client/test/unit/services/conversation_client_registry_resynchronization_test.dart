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

  test('a hydrated open conversation refreshes history concurrently on the resume resync', () async {
    final cloudSocket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
    final localSocket = FakeSanadSocketService(hardwareId: 'device-1');
    final coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'device-1',
    );
    final capabilitiesStore = DeviceCapabilitiesStore(coordinator);
    final registry = ConversationClientRegistryImpl(coordinator, capabilitiesStore);
    final agent = DeviceConfig(
      id: 'agent-1',
      name: 'Remote',
      hardwareId: 'remote-device',
      isOnline: true,
    );

    final client = registry.getOrCreateConversationClientForAgent(agent);

    // Open an existing conversation through its real hydration path.
    final load = client.loadSessionHistory('session-open');
    await Future<void>.delayed(Duration.zero);
    final hydrationId =
        (cloudSocket.capturedCommands.lastWhere((entry) => entry['command'] == 'get_session_history')['payload']
            as Map)['request_id'] as String;
    cloudSocket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': hydrationId,
      'payload': {
        'request_id': hydrationId,
        'messages': const <Map<String, dynamic>>[],
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
      },
    });
    await load;
    cloudSocket.clearCaptured();

    List<Map<String, dynamic>> commandsNamed(String name) =>
        cloudSocket.capturedCommands.where((entry) => entry['command'] == name).toList();
    String requestIdOf(Map<String, dynamic> command) =>
        (command['payload'] as Map<String, dynamic>)['request_id'] as String;

    cloudSocket.setConnected(false);
    await Future<void>.delayed(Duration.zero);
    cloudSocket.setConnected(true);
    await Future<void>.delayed(Duration.zero);

    expect(commandsNamed('get_sessions'), hasLength(1));
    expect(
      commandsNamed('get_session_history'),
      hasLength(1),
      reason: 'the hydrated open conversation must refresh concurrently with the resync list',
    );
    final listId = requestIdOf(commandsNamed('get_sessions').single);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    cloudSocket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': listId,
      'payload': {
        'request_id': listId,
        'sessions': [
          {'id': 'session-open', 'device_id': 'agent-1', 'title': 'Open conversation'},
        ],
      },
    });
    cloudSocket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': historyId,
      'payload': {
        'request_id': historyId,
        'messages': const <Map<String, dynamic>>[],
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
      },
    });
    await Future<void>.delayed(Duration.zero);

    registry.dispose();
    capabilitiesStore.dispose();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });
}
