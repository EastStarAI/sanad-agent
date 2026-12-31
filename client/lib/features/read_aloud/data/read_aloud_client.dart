import 'dart:async';

import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Read-aloud commands and events of one device over its current connection.
class ReadAloudClient {
  ReadAloudClient(this._coordinator);

  static const _voice = 'male';

  final DeviceConnectionCoordinator _coordinator;
  ResolvedAgentEndpoint? _endpoint;
  StreamSubscription<Map<String, dynamic>>? _events;
  StreamSubscription<void>? _changes;

  /// Fires when any connection changes, so [isLive] is asked again.
  Stream<void> get connectionChanges => _coordinator.changes;

  /// The Agent is present and its route can carry a command now.
  bool isLive(DeviceConfig device) => device.isOnline && _coordinator.isTransportReadyForAgent(device);

  /// Binds to [device]'s connection; false when it is not connected.
  /// [onLost] fires when that same connection ends, because the Agent then
  /// cancels everything asked over it.
  bool open(
    DeviceConfig device, {
    required void Function(String event, Map<String, dynamic> payload) onEvent,
    required void Function() onLost,
  }) {
    close();
    final endpoint = _coordinator.resolve(device);
    if (!endpoint.socketService.isConnected) return false;
    final generation = _coordinator.transportGenerationFor(endpoint);
    _endpoint = endpoint;
    _events = endpoint.socketService.events.listen((event) {
      final name = event['event'];
      final payload = event['payload'];
      if (name is String && name.startsWith('read_aloud.') && payload is Map) {
        onEvent(name, Map<String, dynamic>.from(payload));
      }
    });
    _changes = _coordinator.changes.listen((_) {
      if (_coordinator.transportGenerationFor(endpoint) != generation) onLost();
    });
    return true;
  }

  void speak(String requestId, String text) =>
      _send('read_aloud.speak', {'request_id': requestId, 'text': text, 'voice': _voice});

  void cancel(String requestId) => _send('read_aloud.cancel', {'request_id': requestId});

  void _send(String command, Map<String, dynamic> payload) {
    final endpoint = _endpoint;
    if (endpoint == null || !endpoint.socketService.isConnected) return;
    endpoint.socketService.sendDeviceCommand(
      deviceId: endpoint.protocolDeviceId,
      command: command,
      payload: payload,
    );
  }

  void close() {
    unawaited(_events?.cancel());
    unawaited(_changes?.cancel());
    _events = null;
    _changes = null;
    _endpoint = null;
  }
}
