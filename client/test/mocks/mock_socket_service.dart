/// Manual fake implementation of [SanadSocketService] for unit tests.
///
/// Instead of using build_runner / @GenerateMocks, this file provides a
/// hand-written [FakeSanadSocketService] that:
///   - Inherits the real [EventRouter] so event routing works in tests.
///   - Captures every [sendDeviceCommand] / [sendToolResult] call.
///   - Exposes [setConnected] to control the [isConnected] state.
///
/// Usage:
/// ```dart
/// final service = FakeSanadSocketService();
/// service.setConnected(true);
/// service.eventRouter.routeEvent({...}); // simulate incoming socket event
/// expect(service.capturedCommands.last['command'], 'think');
/// ```
library;

import 'dart:async';

import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';

class FakeSanadSocketService extends SanadSocketService {
  final List<Map<String, dynamic>> _capturedCommands = [];
  final StreamController<bool> _fakeConnectionStatusController = StreamController<bool>.broadcast();
  final StreamController<SocketLifecycleState> _fakeLifecycleController =
      StreamController<SocketLifecycleState>.broadcast();

  /// All calls to [sendDeviceCommand] and [sendToolResult] recorded here.
  List<Map<String, dynamic>> get capturedCommands => List.unmodifiable(_capturedCommands);

  bool _fakeReady = false;
  final bool _fakeLocalTransport;
  Completer<List<String>>? hostedAdmissionCompleter;
  List<Map<String, dynamic>>? capturedHostedAttachments;
  void Function(int fileIndex, double progress)? lastHostedAttachmentProgress;
  SocketLifecycleState _fakeLifecycleState = SocketLifecycleState.disconnected;
  Map<String, dynamic>? autoCapabilitiesPayload = const <String, dynamic>{};

  /// Null leaves read-aloud state unanswered for tests that control this exchange.
  bool? autoReadAloudAvailable = false;

  /// Null leaves the voice catalogue unanswered; set to answer
  /// `read_aloud.options` with these fields.
  Map<String, dynamic>? autoReadAloudOptions;

  /// Choice fields (`provider_id`, `model`, `voice`) the Agent states in
  /// its `read_aloud.state_result`; null states no choice. A catalogue
  /// select answer rewrites it, as the Agent's stored choice would change.
  Map<String, dynamic>? autoReadAloudChoice;

  /// Answers `read_aloud.voices` (local male/female, else Kore/Puck) and
  /// `read_aloud.select` (echoing the asked choice) so a long press can
  /// run the whole voice sheet against this fake.
  bool autoAnswerReadAloudCatalogue = false;

  FakeSanadSocketService({
    String hardwareId = 'test-device-id',
    bool isLocalTransport = false,
  }) : _fakeLocalTransport = isLocalTransport,
       super(url: 'http://localhost:8000', hardwareId: hardwareId);

  @override
  bool get isLocalTransport => _fakeLocalTransport;

  /// A signed-in account by default; set false to model a signed-out Client.
  bool fakeHasAccessToken = true;

  @override
  bool get hasAccessToken => fakeHasAccessToken;

  @override
  Future<List<String>> admitHostedAttachments({
    required String deviceId,
    required String sessionId,
    required String requestId,
    required List<Map<String, dynamic>> attachments,
    void Function(int fileIndex, double progress)? onProgress,
  }) {
    capturedHostedAttachments = attachments;
    lastHostedAttachmentProgress = onProgress;
    return hostedAdmissionCompleter?.future ??
        Future.value([
          for (var index = 0; index < attachments.length; index++) 'hosted-attachment-$index',
        ]);
  }

  /// Test doubles keep the naive reconnect so their overridden [connect] and
  /// [disconnect] still observe the calls; the production service delegates to
  /// the controller guard instead.
  @override
  Future<bool> reconnect() async {
    disconnect();
    await connect();
    return false;
  }

  /// Manually switch the connected state and notify listeners.
  void setConnected(bool value) {
    _fakeReady = value;
    _fakeLifecycleState = value ? SocketLifecycleState.ready : SocketLifecycleState.disconnected;
    _fakeConnectionStatusController.add(value);
    _fakeLifecycleController.add(_fakeLifecycleState);
  }

  void setLifecycleState(SocketLifecycleState value) {
    _fakeLifecycleState = value;
    _fakeReady = value == SocketLifecycleState.ready;
    _fakeConnectionStatusController.add(_fakeReady);
    _fakeLifecycleController.add(value);
  }

  @override
  void debugEmitAuthFailure(Map<String, dynamic> payload) {
    setLifecycleState(SocketLifecycleState.authFailed);
    super.debugEmitAuthFailure(payload);
  }

  @override
  bool get isConnected => _fakeReady;

  @override
  SocketLifecycleState get lifecycleState => _fakeLifecycleState;

  @override
  Stream<SocketLifecycleState> get lifecycleStateStream => _fakeLifecycleController.stream;

  @override
  Stream<bool> get connectionStatusStream => _fakeConnectionStatusController.stream;

  /// Captures the call; does NOT actually emit to a socket.
  @override
  void sendDeviceCommand({
    required String deviceId,
    required String command,
    Map<String, dynamic>? payload,
    String? requestId,
  }) {
    _capturedCommands.add({
      'device_id': deviceId,
      'command': command,
      if (requestId != null) 'request_id': requestId,
      'payload': payload,
    });
    if (command == 'read_aloud.state' && (autoReadAloudAvailable != null || autoReadAloudChoice != null)) {
      debugEmitEvent({
        'device_id': deviceId,
        'event': 'read_aloud.state_result',
        'payload': {
          'request_id': payload?['request_id'],
          'available': autoReadAloudAvailable,
          ...?autoReadAloudChoice,
        },
      });
    }
    if (command == 'read_aloud.voices' && autoAnswerReadAloudCatalogue) {
      final local = payload?['provider_id'] == 'local';
      debugEmitEvent({
        'device_id': deviceId,
        'event': 'read_aloud.voices_result',
        'payload': {
          'request_id': payload?['request_id'],
          'voices': local
              ? [
                  {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
                  {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
                ]
              : [
                  {'id': 'Kore', 'name': 'Kore'},
                  {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
                ],
        },
      });
    }
    if (command == 'read_aloud.select' && autoAnswerReadAloudCatalogue) {
      autoReadAloudChoice = {
        'provider_id': payload?['provider_id'],
        'model': payload?['model'],
        'voice': payload?['voice'],
      };
      debugEmitEvent({
        'device_id': deviceId,
        'event': 'read_aloud.select_result',
        'payload': {'request_id': payload?['request_id'], ...autoReadAloudChoice!, 'ready': true},
      });
    }
    if (command == 'read_aloud.package' && autoAnswerReadAloudCatalogue) {
      final action = payload?['action'];
      final locals = autoReadAloudOptions?['local_models'];
      if (locals is List && locals.isNotEmpty && locals.first is Map) {
        (locals.first as Map)['installed'] = action != 'delete';
      }
      debugEmitEvent({
        'device_id': deviceId,
        'event': 'read_aloud.package_status',
        'payload': {
          'request_id': payload?['request_id'],
          'installing': false,
          'installed': action != 'delete',
        },
      });
    }
    if (command == 'read_aloud.options' && autoReadAloudOptions != null) {
      debugEmitEvent({
        'device_id': deviceId,
        'event': 'read_aloud.options_result',
        'payload': {'request_id': payload?['request_id'], ...?autoReadAloudOptions},
      });
    }
  }

  /// Captures the call; does NOT actually emit to a socket.
  @override
  void sendToolResult({
    required String runId,
    String? output,
    String? error,
    bool isError = false,
    String? deviceId,
  }) {
    _capturedCommands.add({
      'device_id': deviceId ?? '',
      'command': 'tool_result',
      'payload': {
        'run_id': runId,
        'status': isError ? 'error' : 'success',
        'output': isError ? (error ?? output ?? 'Tool execution failed') : (output ?? ''),
        'isError': isError,
        'hardware_id': hardwareId,
      },
    });
  }

  @override
  void emit(String event, dynamic data) {
    _capturedCommands.add({
      'event': event,
      'data': data,
    });

    if (event == 'get_capabilities' && data is Map<String, dynamic>) {
      unawaited(
        Future<void>.microtask(() {
          debugEmitEvent({
            'type': 'capabilities',
            if (data['device_id'] != null) 'device_id': data['device_id'],
            if (data['request_id'] != null) 'request_id': data['request_id'],
            'payload': autoCapabilitiesPayload,
          });
        }),
      );
    }
  }

  void clearCaptured() => _capturedCommands.clear();

  @override
  void dispose() {
    unawaited(_fakeLifecycleController.close());
    unawaited(_fakeConnectionStatusController.close());
    super.dispose();
  }
}
