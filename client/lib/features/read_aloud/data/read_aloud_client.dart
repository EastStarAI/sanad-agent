import 'dart:async';

import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';
import 'package:uuid/uuid.dart';

/// The voice choice an Agent states for one device: a provider id
/// (`local` or a connection), and its model and voice when known.
typedef StoredReadAloudChoice = ({String providerId, String? model, String? voice});

/// Read-aloud commands and events of one device over its current connection.
class ReadAloudClient {
  ReadAloudClient(this._coordinator) : _commands = DeviceCommandClient(connectionCoordinator: _coordinator);

  static const _voice = 'male';

  /// Bound on the one capability question; an older Agent has no such command.
  static const stateTimeout = Duration(seconds: 3);

  final DeviceConnectionCoordinator _coordinator;
  final DeviceCommandClient _commands;
  ResolvedAgentEndpoint? _endpoint;
  StreamSubscription<Map<String, dynamic>>? _events;
  StreamSubscription<void>? _changes;
  String? _readingId;
  int _commandNumber = 0;

  // The last catalogue answers this run read per device, so the voice window
  // opens on them at once while it reads the list again quietly.
  final Map<String, ReadAloudCatalogue> _catalogues = {};
  final Map<String, Map<String, List<ReadAloudVoice>>> _voices = {};

  /// The last voice catalogue this run read for [deviceId], null until then.
  ReadAloudCatalogue? catalogueFor(String deviceId) => _catalogues[deviceId];

  /// Keeps the catalogue answer [deviceId]'s Agent just sent.
  void rememberCatalogue(String deviceId, ReadAloudCatalogue catalogue) {
    if (_liveDeviceIds?.contains(deviceId) ?? true) _catalogues[deviceId] = catalogue;
  }

  /// The last voices this run read for one model of [deviceId], null until
  /// then; an empty list is a known empty answer.
  List<ReadAloudVoice>? voicesFor(
    String deviceId,
    String providerId,
    String model,
  ) => _voices[deviceId]?['$providerId|$model'];

  /// Keeps the voices answer just read for one model of [deviceId].
  void rememberVoices(
    String deviceId,
    String providerId,
    String model,
    List<ReadAloudVoice> voices,
  ) {
    if (!(_liveDeviceIds?.contains(deviceId) ?? true)) return;
    (_voices[deviceId] ??= {})['$providerId|$model'] = voices;
  }

  Set<String>? _liveDeviceIds;
  int _pickerSession = 0;

  /// Invalidates outstanding picker reads across account resets.
  int get pickerSession => _pickerSession;

  /// A late picker read may not put back a departed device's answers.
  void retainDevices(Set<String> liveDeviceIds, {bool reset = false}) {
    if (reset) _pickerSession++;
    _liveDeviceIds = liveDeviceIds;
    _catalogues.removeWhere((id, _) => reset || !liveDeviceIds.contains(id));
    _voices.removeWhere((id, _) => reset || !liveDeviceIds.contains(id));
  }

  /// Fires when any connection changes, so [isLive] is asked again.
  Stream<void> get connectionChanges => _coordinator.changes;

  /// The Agent is present and its route can carry a command now.
  bool isLive(DeviceConfig device) => device.isOnline && _coordinator.isTransportReadyForAgent(device);

  /// The Agent is reached over the cloud relay, the phone's route.
  bool isCloud(DeviceConfig device) => _coordinator.resolve(device).scope == ConnectionScope.cloud;

  /// Identity of the route the phone uses: the presented device, its wire
  /// target and the connection epoch. Null on the local route and whenever
  /// the cloud route cannot carry a command now.
  Object? cloudRoute(DeviceConfig device) {
    if (!isLive(device) || !isCloud(device)) return null;
    final endpoint = _coordinator.resolve(device);
    return (device.id, endpoint.protocolDeviceId, _coordinator.transportGenerationFor(endpoint));
  }

  /// Catalogue replies belong to the exact transport that sent the command.
  Future<Map<String, dynamic>> _catalogue(
    DeviceConfig device,
    String command,
    String expectedEvent,
    Duration timeout, [
    Map<String, dynamic> payload = const {},
  ]) async {
    final endpoint = _coordinator.resolve(device);
    final generation = _coordinator.transportGenerationFor(endpoint);
    final answer = await _commands.requestViaEndpoint(
      endpoint: endpoint,
      device: device,
      command: command,
      expectedEvent: expectedEvent,
      timeout: timeout,
      payload: payload,
    );
    final current = _coordinator.resolve(device);
    if (!isLive(device) ||
        current.scope != endpoint.scope ||
        current.protocolDeviceId != endpoint.protocolDeviceId ||
        _coordinator.transportGenerationFor(current) != generation) {
      throw DeviceCommandException('Connection changed.', code: 'provider_changed');
    }
    return answer;
  }

  /// The open connection goes through the cloud relay.
  bool get isCloudConnected => _endpoint?.scope == ConnectionScope.cloud;

  /// Raw socket events of [device]'s current endpoint, for the window
  /// that follows the daemon-owned voice package install: progress ticks
  /// and the terminal status arrive here whatever request started them,
  /// so a window opened mid-download keeps its bar.
  Stream<Map<String, dynamic>> deviceEvents(DeviceConfig device) => _coordinator.resolve(device).socketService.events;

  /// Runs one `read_aloud.package` action (`install`, `cancel` or
  /// `delete`) and resolves only with its terminal
  /// `read_aloud.package_status`; a refusal completes with the Agent's
  /// typed code. For `install` the answer waits out the download: every
  /// progress tick resets the idle bound, and silence past it means the
  /// Agent knows no package actions (an older Agent).
  Future<Map<String, dynamic>> packageAction(DeviceConfig device, String action) async {
    final endpoint = _coordinator.resolve(device);
    final generation = _coordinator.transportGenerationFor(endpoint);
    final requestId = 'req_${const Uuid().v4()}';
    final completer = Completer<Map<String, dynamic>>();
    late final StreamSubscription<Map<String, dynamic>> subscription;
    Timer? timer;
    void arm() => timer = Timer(Duration(seconds: action == 'install' ? 30 : 15), () {
      if (!completer.isCompleted) {
        completer.completeError(
          DeviceCommandException('Timed out waiting for read_aloud.package on ${device.name}.', code: 'timeout'),
        );
      }
    });
    subscription = endpoint.socketService.events.listen((event) {
      final payload = Map<String, dynamic>.from(event['payload'] as Map? ?? const {});
      if (payload['request_id']?.toString() != requestId) return;
      final name = event['event']?.toString();
      if (name == 'read_aloud.package_progress') {
        timer?.cancel();
        arm();
        return;
      }
      timer?.cancel();
      if (name == 'error') {
        if (!completer.isCompleted) {
          completer.completeError(
            DeviceCommandException(
              payload['message']?.toString() ?? 'Voice package change failed.',
              code: payload['code']?.toString(),
            ),
          );
        }
      } else if (name == 'read_aloud.package_status' && !completer.isCompleted) {
        completer.complete(payload);
      }
    });
    arm();
    endpoint.socketService.sendDeviceCommand(
      deviceId: endpoint.protocolDeviceId,
      command: 'read_aloud.package',
      payload: {'request_id': requestId, 'action': action},
    );
    try {
      final answer = await completer.future;
      final current = _coordinator.resolve(device);
      if (!isLive(device) ||
          current.scope != endpoint.scope ||
          current.protocolDeviceId != endpoint.protocolDeviceId ||
          _coordinator.transportGenerationFor(current) != generation) {
        throw DeviceCommandException('Connection changed.', code: 'provider_changed');
      }
      return answer;
    } finally {
      timer?.cancel();
      unawaited(subscription.cancel());
    }
  }

  /// Asks [device] whether it can read aloud now (`read_aloud.state`). Null
  /// when the route is not the cloud or the Agent does not answer: an older
  /// Agent has no such command, and the Client shows no error.
  Future<bool?> state(DeviceConfig device) async {
    if (!isLive(device) || !isCloud(device)) return null;
    try {
      final answer = await _commands.requestViaEndpoint(
        endpoint: _coordinator.resolve(device),
        device: device,
        command: 'read_aloud.state',
        expectedEvent: 'read_aloud.state_result',
        timeout: stateTimeout,
      );
      final available = answer['available'];
      return available is bool ? available : null;
    } on Object {
      return null;
    }
  }

  /// Asks [device] for its stored voice choice over
  /// `read_aloud.state`/`state_result` (the same answer [state] reads).
  /// Null when the Agent does not answer or states no choice: an older
  /// Agent answers availability only, and no choice may be invented.
  Future<StoredReadAloudChoice?> storedChoice(DeviceConfig device) async {
    if (!isLive(device)) return null;
    try {
      final answer = await _commands.requestViaEndpoint(
        endpoint: _coordinator.resolve(device),
        device: device,
        command: 'read_aloud.state',
        expectedEvent: 'read_aloud.state_result',
        timeout: stateTimeout,
      );
      final providerId = answer['provider_id'];
      if (providerId is! String || providerId.isEmpty) return null;
      final model = answer['model'];
      final voice = answer['voice'];
      return (
        providerId: providerId,
        model: model is String ? model : null,
        voice: voice is String ? voice : null,
      );
    } on Object {
      return null;
    }
  }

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

  /// Starts one reading: a new id and a fresh command counter, so a stale
  /// command of the previous reading can never win in the Agent.
  void beginReading() {
    _readingId = const Uuid().v4();
    _commandNumber = 0;
  }

  /// The voice catalogue of [device]: the local Egyptian row and every
  /// connected cloud provider with its models and voice count (null when
  /// the provider keeps its voices on the account).
  Future<Map<String, dynamic>> options(DeviceConfig device) => _catalogue(
    device,
    'read_aloud.options',
    'read_aloud.options_result',
    const Duration(seconds: 5),
  );

  /// The voices of one [model] of one provider (`local` for the Egyptian
  /// voice). An account provider's list is asked from the account.
  Future<Map<String, dynamic>> voices(
    DeviceConfig device,
    String providerId,
    String model,
  ) => _catalogue(
    device,
    'read_aloud.voices',
    'read_aloud.voices_result',
    const Duration(seconds: 15),
    {'provider_id': providerId, 'model': model},
  );

  /// Stores the chosen voice; resolves only with the Agent's confirmation
  /// payload, so a mark may move only after this completes.
  Future<Map<String, dynamic>> select(
    DeviceConfig device, {
    required String providerId,
    required String model,
    required String voice,
  }) => _catalogue(
    device,
    'read_aloud.select',
    'read_aloud.select_result',
    const Duration(seconds: 15),
    {'provider_id': providerId, 'model': model, 'voice': voice},
  );

  /// Asks for the fixed sample sentence of one voice; the sound arrives
  /// as ordinary `read_aloud.audio` events for [requestId] on the open
  /// connection, and `cancel` stops it.
  void sample(
    String requestId, {
    required String providerId,
    required String model,
    required String voice,
    required String language,
  }) => _send('read_aloud.sample', {
    'request_id': requestId,
    'provider_id': providerId,
    'model': model,
    'voice': voice,
    'language': language,
  });

  void speak(String requestId, String text, {String voice = _voice}) =>
      _send('read_aloud.speak', {'request_id': requestId, 'text': text, 'voice': voice});

  void cancel(String requestId) => _send('read_aloud.cancel', {'request_id': requestId});

  void _send(String command, Map<String, dynamic> payload) {
    final endpoint = _endpoint;
    if (endpoint == null || !endpoint.socketService.isConnected) return;
    final readingId = _readingId;
    endpoint.socketService.sendDeviceCommand(
      deviceId: endpoint.protocolDeviceId,
      command: command,
      payload: {
        ...payload,
        if (readingId != null) 'reading_id': readingId,
        if (readingId != null) 'seq': ++_commandNumber,
      },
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
