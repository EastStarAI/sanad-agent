import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/state/background_resume_gate.dart';
import 'package:sanad_client/core/presentation/state/socket_auth_recovery_coordinator.dart';
import 'package:sanad_client/features/auth/domain/auth_refresh_result.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';

import '../../helpers/fake_socket.dart';

const _resumeListTimeout = Duration(milliseconds: 40);
const _openSessionRow = <String, dynamic>{
  'id': 'session-open',
  'device_id': 'agent-1',
  'title': 'Open',
};

class _ResumeAuthService extends AuthService {
  final _tokenController = StreamController<String?>.broadcast();

  _ResumeAuthService() : super();

  @override
  Stream<String?> get accessTokenStream => _tokenController.stream;

  @override
  String? get accessToken => 'existing-access-token';

  @override
  bool get isAuthenticated => true;

  @override
  Future<void> init({String? fallbackDeviceId}) async {}

  @override
  Future<AuthRefreshResult> refreshAccessToken() async {
    return const AuthRefreshResult.success('existing-access-token');
  }

  @override
  Future<void> logout() async {}

  @override
  void dispose() {
    unawaited(_tokenController.close());
    super.dispose();
  }
}

class _ResumeSocketService extends FakeSanadSocketService {
  _ResumeSocketService() : super(hardwareId: 'device-1');

  int connectCalls = 0;
  int disconnectCalls = 0;
  int reconnectCalls = 0;
  bool reuseOnReconnect = true;

  @override
  Future<void> connect() async {
    connectCalls += 1;
    await Future<void>.delayed(Duration.zero);
    setConnected(true);
  }

  @override
  void disconnect() {
    disconnectCalls += 1;
    setConnected(false);
  }

  @override
  Future<bool> reconnect() async {
    reconnectCalls += 1;
    if (reuseOnReconnect && isConnected) return true;
    disconnect();
    await connect();
    return false;
  }
}

class _ResumeHarness {
  final _ResumeAuthService auth;
  final _ResumeSocketService cloud;
  final FakeSanadSocketService local;
  final DeviceConnectionCoordinator connection;
  final DeviceCapabilitiesStore capabilities;
  final ConversationClientRegistryImpl registry;
  final SocketConversationClient client;
  final SocketAuthRecoveryCoordinator recovery;
  final DeviceConfig agent;

  _ResumeHarness({
    required this.auth,
    required this.cloud,
    required this.local,
    required this.connection,
    required this.capabilities,
    required this.registry,
    required this.client,
    required this.recovery,
    required this.agent,
  });

  static Future<_ResumeHarness> create() async {
    final auth = _ResumeAuthService();
    final cloud = _ResumeSocketService()..setConnected(true);
    cloud.autoCapabilitiesPayload = const {
      'background_tools_v1': {'version': 1, 'tools': ['shell_execute'], 'task_source': 1},
    };
    final local = FakeSanadSocketService(hardwareId: 'device-1');
    final connection = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'device-1',
    );
    final capabilities = DeviceCapabilitiesStore(connection);
    final registry = ConversationClientRegistryImpl(connection, capabilities);
    final agent = DeviceConfig(
      id: 'agent-1',
      name: 'Remote',
      hardwareId: 'remote-device',
      isOnline: true,
    );
    final client = registry.getOrCreateConversationClientForAgent(agent)
        as SocketConversationClient;
    final recovery = SocketAuthRecoveryCoordinator(
      authService: auth,
      socketService: cloud,
      resynchronizeOnReusedConnection: () => registry.resynchronizeAfterResume(
        listTimeout: _resumeListTimeout,
      ),
    )..start();

    // Open and hydrate a conversation so the re-sync concurrently refreshes
    // both its session list and its open tail.
    final load = client.loadSessionHistory('session-open');
    await _pump();
    final hydration = cloud.capturedCommands.lastWhere(
      (entry) => entry['command'] == 'get_session_history',
    );
    final hydrationId = _requestIdOf(hydration);
    cloud.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': hydrationId,
      'payload': {
        'request_id': hydrationId,
        'messages': const <Map<String, dynamic>>[],
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
        'execution_snapshot': {
          'session_id': 'session-open',
          'state': 'idle',
          'revision': 1,
        },
      },
    });
    await load;
    await _pump();
    cloud.clearCaptured();

    return _ResumeHarness(
      auth: auth,
      cloud: cloud,
      local: local,
      connection: connection,
      capabilities: capabilities,
      registry: registry,
      client: client,
      recovery: recovery,
      agent: agent,
    );
  }

  List<Map<String, dynamic>> commandsNamed(String name) =>
      cloud.capturedCommands.where((entry) => entry['command'] == name).toList();

  List<Map<String, dynamic>> get requestCommands =>
      cloud.capturedCommands.where((entry) => entry['command'] != null).toList();

  Future<void> replySessions(List<Map<String, dynamic>> sessions) async {
    final request = commandsNamed('get_sessions').last;
    cloud.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': _requestIdOf(request),
      'payload': {'request_id': _requestIdOf(request), 'sessions': sessions},
    });
    await _pump();
  }

  Future<void> replyLatestHistory() async {
    final request = commandsNamed('get_session_history').last;
    cloud.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': _requestIdOf(request),
      'payload': {
        'request_id': _requestIdOf(request),
        'messages': const <Map<String, dynamic>>[],
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
      },
    });
    await _pump();
  }

  void dispose() {
    recovery.dispose();
    registry.dispose();
    capabilities.dispose();
    connection.dispose();
    cloud.dispose();
    local.dispose();
    auth.dispose();
  }
}

String _requestIdOf(Map<String, dynamic> command) =>
    (command['payload'] as Map<String, dynamic>)['request_id'] as String;

Future<void> _pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  group('background resume re-sync', () {
    test('returns after 10s without a re-sync request', () async {
      final harness = await _ResumeHarness.create();
      addTearDown(harness.dispose);

      harness.recovery.onAppResumed(backgroundedFor: const Duration(seconds: 10));
      await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
      await _pump();

      expect(harness.cloud.reconnectCalls, 1);
      expect(harness.commandsNamed('get_sessions'), isEmpty);
      expect(harness.commandsNamed('get_session_history'), isEmpty);
    });

    test('a living connection after 40s runs the existing two-request re-sync once', () async {
      final harness = await _ResumeHarness.create();
      addTearDown(harness.dispose);

      harness.recovery.onAppResumed(backgroundedFor: const Duration(seconds: 40));
      await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
      await _pump();

      expect(harness.cloud.reconnectCalls, 1);
      expect(harness.commandsNamed('get_sessions'), hasLength(1));
      expect(harness.commandsNamed('get_session_history'), hasLength(1));
      expect(harness.requestCommands, hasLength(2));

      await harness.replySessions(const <Map<String, dynamic>>[_openSessionRow]);
      await harness.replyLatestHistory();
    });

    test('an unanswered list after 40s disconnects and reconnects into the usual re-sync', () async {
      final harness = await _ResumeHarness.create();
      addTearDown(harness.dispose);

      harness.recovery.onAppResumed(backgroundedFor: const Duration(seconds: 40));
      await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
      await _pump();
      expect(harness.requestCommands, hasLength(2));

      await Future<void>.delayed(_resumeListTimeout + const Duration(milliseconds: 20));
      await _pump();

      expect(harness.cloud.disconnectCalls, greaterThanOrEqualTo(1));
      expect(harness.cloud.connectCalls, 1);
      expect(harness.requestCommands, hasLength(4));
      expect(harness.commandsNamed('get_sessions'), hasLength(2));
      expect(harness.commandsNamed('get_session_history'), hasLength(2));
      final reconnectRequestIds = harness.requestCommands
          .skip(2)
          .map(_requestIdOf)
          .toSet();
      expect(reconnectRequestIds, hasLength(2));

      await harness.replySessions(const <Map<String, dynamic>>[_openSessionRow]);
      await harness.replyLatestHistory();
    });

    test('a reconnect that opens a new connection runs only its two-request re-sync', () async {
      final harness = await _ResumeHarness.create();
      addTearDown(harness.dispose);
      harness.cloud.reuseOnReconnect = false;

      harness.recovery.onAppResumed(backgroundedFor: const Duration(seconds: 40));
      await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
      await _pump();

      expect(harness.cloud.reconnectCalls, 1);
      expect(harness.requestCommands, hasLength(2));
      expect(harness.commandsNamed('get_sessions'), hasLength(1));
      expect(harness.commandsNamed('get_session_history'), hasLength(1));

      await harness.replySessions(const <Map<String, dynamic>>[_openSessionRow]);
      await harness.replyLatestHistory();
    });

    test('the gate reports elapsed mobile/web real background and ignores inactive', () async {
      var now = DateTime.utc(2026, 12, 30, 10);
      final gate = BackgroundResumeGate(now: () => now);

      expect(
        gate.onLifecycleState(AppLifecycleState.inactive, isMobile: true, isWeb: false),
        isNull,
      );
      expect(
        gate.onLifecycleState(AppLifecycleState.resumed, isMobile: true, isWeb: false),
        isNull,
      );
      gate.onLifecycleState(AppLifecycleState.hidden, isMobile: true, isWeb: false);
      now = now.add(const Duration(seconds: 40));
      gate.onLifecycleState(AppLifecycleState.paused, isMobile: true, isWeb: false);
      now = now.add(const Duration(seconds: 5));

      expect(
        gate.onLifecycleState(AppLifecycleState.resumed, isMobile: true, isWeb: false),
        const Duration(seconds: 45),
      );
    });

    test('a desktop hidden window return signals no resume and sends no requests', () async {
      var now = DateTime.utc(2026, 12, 30, 10);
      final gate = BackgroundResumeGate(now: () => now);
      final harness = await _ResumeHarness.create();
      addTearDown(harness.dispose);

      gate.onLifecycleState(AppLifecycleState.hidden, isMobile: false, isWeb: false);
      now = now.add(const Duration(seconds: 40));
      final backgroundedFor = gate.onLifecycleState(
        AppLifecycleState.resumed,
        isMobile: false,
        isWeb: false,
      );
      if (backgroundedFor != null) {
        harness.recovery.onAppResumed(backgroundedFor: backgroundedFor);
      }
      await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
      await _pump();

      expect(backgroundedFor, isNull);
      expect(harness.cloud.reconnectCalls, 0);
      expect(harness.commandsNamed('get_sessions'), isEmpty);
      expect(harness.commandsNamed('get_session_history'), isEmpty);
    });
  });
}
