import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/state/socket_auth_recovery_coordinator.dart';
import 'package:sanad_client/features/auth/domain/auth_refresh_result.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';

import '../../helpers/fake_socket.dart';

class _ResumeAuthService extends AuthService {
  final _tokenController = StreamController<String?>.broadcast();

  @override
  Stream<String?> get accessTokenStream => _tokenController.stream;

  @override
  String? get accessToken => 'existing-access-token';

  @override
  bool get isAuthenticated => true;

  @override
  Future<void> init({String? fallbackDeviceId}) async {}

  @override
  Future<AuthRefreshResult> refreshAccessToken() async =>
      const AuthRefreshResult.success('existing-access-token');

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

class _TestCubit<T> extends Cubit<T> {
  _TestCubit(super.initialState);
  void push(T next) => emit(next);
}

String _requestIdOf(Map<String, dynamic> command) =>
    (command['payload'] as Map<String, dynamic>)['request_id'] as String;

void _replySessions(FakeSanadSocketService socket, String requestId, List<Map<String, dynamic>> sessions) {
  socket.eventRouter.routeEvent({
    'device_id': 'agent-1',
    'event': 'sessions_list',
    'request_id': requestId,
    'payload': {'request_id': requestId, 'sessions': sessions},
  });
}

void _replyHistory(
  FakeSanadSocketService socket,
  String requestId, {
  Map<String, dynamic>? snapshot,
  Map<String, dynamic>? backgroundTasks,
}) {
  socket.eventRouter.routeEvent({
    'device_id': 'agent-1',
    'event': 'session_history',
    'request_id': requestId,
    'payload': {
      'request_id': requestId,
      'messages': const <Map<String, dynamic>>[],
      'has_more': false,
      'has_newer': false,
      'displayed_history_generation': 0,
      if (snapshot != null) 'execution_snapshot': snapshot,
      if (backgroundTasks != null) 'background_tasks': backgroundTasks,
    },
  });
}

void _routeBackgroundCounts(FakeSanadSocketService socket, String sessionId, int running) {
  socket.eventRouter.routeEvent({
    'device_id': 'agent-1',
    'event': 'session.background_tasks_changed',
    'payload': {
      'session_id': sessionId,
      'background_tasks': {'running': running, 'awaiting': 0},
    },
  });
}

void _routeExecution(FakeSanadSocketService socket, String sessionId, String state, int revision) {
  socket.eventRouter.routeEvent({
    'device_id': 'agent-1',
    'event': 'session.execution_state_changed',
    'session_id': sessionId,
    'payload': {
      'session_id': sessionId,
      'state': state,
      'revision': revision,
      'request_id': 'req-$revision',
      'work_item_id': 'wi-$revision',
      'updated_at': '2026-12-30T00:00:00Z',
    },
  });
}

List<Map<String, dynamic>> _requestCommands(FakeSanadSocketService socket) =>
    socket.capturedCommands.where((entry) => entry['request_id'] != null).toList();

Future<void> _hydrateOpenConversation(
  SocketConversationClient client,
  FakeSanadSocketService cloud,
  String sessionId, {
  String deviceId = 'agent-1',
}) async {
  final load = client.loadSessionHistory(sessionId);
  await Future<void>.delayed(Duration.zero);
  final hydration = cloud.capturedCommands.lastWhere(
    (entry) =>
        entry['command'] == 'get_session_history' &&
        (entry['payload'] as Map?)?['session_id'] == sessionId,
  );
  final requestId = _requestIdOf(hydration);
  cloud.eventRouter.routeEvent({
    'device_id': deviceId,
    'event': 'session_history',
    'request_id': requestId,
    'payload': {
      'request_id': requestId,
      'messages': const <Map<String, dynamic>>[],
      'has_more': false,
      'has_newer': false,
      'displayed_history_generation': 0,
      'execution_snapshot': {'session_id': sessionId, 'state': 'idle', 'revision': 1},
    },
  });
  await load;
  await Future<void>.delayed(Duration.zero);
}

class _Harness {
  final FakeSanadSocketService cloud;
  final FakeSanadSocketService local;
  final DeviceConnectionCoordinator coordinator;
  final DeviceCapabilitiesStore capabilities;
  final ConversationClientRegistryImpl registry;
  final DeviceConfig agent;
  late final SocketConversationClient client;

  _Harness._(
    this.cloud,
    this.local,
    this.coordinator,
    this.capabilities,
    this.registry,
    this.agent,
  );

  factory _Harness.create({FakeSanadSocketService? cloudSocket}) {
    final cloud = cloudSocket ?? FakeSanadSocketService(hardwareId: 'device-1');
    if (!cloud.isConnected) cloud.setConnected(true);
    cloud.autoCapabilitiesPayload = const {
      'background_tools_v1': {'version': 1, 'tools': ['shell_execute'], 'task_source': 1},
    };
    final local = FakeSanadSocketService(hardwareId: 'device-1');
    final coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'device-1',
    );
    final capabilities = DeviceCapabilitiesStore(coordinator);
    final registry = ConversationClientRegistryImpl(coordinator, capabilities);
    final agent = DeviceConfig(id: 'agent-1', name: 'Remote', hardwareId: 'remote-device', isOnline: true);
    final harness = _Harness._(cloud, local, coordinator, capabilities, registry, agent);
    harness.client = registry.getOrCreateConversationClientForAgent(agent) as SocketConversationClient;
    return harness;
  }

  Future<void> flush() => Future<void>.delayed(Duration.zero);

  List<Map<String, dynamic>> commandsNamed(String name) =>
      cloud.capturedCommands.where((entry) => entry['command'] == name).toList();

  void dispose() {
    registry.dispose();
    capabilities.dispose();
    coordinator.dispose();
    cloud.dispose();
    local.dispose();
  }
}

class _ResumeHarness {
  final _Harness h;
  final _ResumeSocketService cloud;
  final _ResumeAuthService auth;
  final SocketAuthRecoveryCoordinator recovery;

  _ResumeHarness({
    required this.h,
    required this.cloud,
    required this.auth,
    required this.recovery,
  });

  static Future<_ResumeHarness> create({String Function()? shownAgentId}) async {
    final cloud = _ResumeSocketService()..setConnected(true);
    final h = _Harness.create(cloudSocket: cloud);
    final auth = _ResumeAuthService();
    final recovery = SocketAuthRecoveryCoordinator(
      authService: auth,
      socketService: cloud,
      resynchronizeOnReusedConnection: () =>
          h.registry.resynchronizeAfterResume(agentId: shownAgentId?.call() ?? h.agent.id),
    )..start();
    return _ResumeHarness(h: h, cloud: cloud, auth: auth, recovery: recovery);
  }

  Future<void> resume(Duration backgroundedFor) async {
    recovery.onAppResumed(backgroundedFor: backgroundedFor);
    await Future<void>.delayed(SocketAuthRecoveryCoordinator.resumeDebounce);
    await h.flush();
    await h.flush();
  }

  void dispose() {
    recovery.dispose();
    auth.dispose();
    h.dispose();
  }
}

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
        'execution_snapshot': {
          'session_id': 'session-open',
          'state': 'waiting',
          'revision': 1,
        },
        'pending_permission_request_ids': const <String>['req-open'],
        'pending_permission_request': {
          'request_id': 'req-open',
          'session_id': 'session-open',
          'tool_name': 'shell_execute',
        },
      },
    });
    await load;
    expect(client.currentAttentionStates['session-open']?.pendingStateKnown, isTrue);
    cloudSocket.clearCaptured();

    List<Map<String, dynamic>> commandsNamed(String name) =>
        cloudSocket.capturedCommands.where((entry) => entry['command'] == name).toList();
    String requestIdOf(Map<String, dynamic> command) =>
        (command['payload'] as Map<String, dynamic>)['request_id'] as String;

    cloudSocket.setConnected(false);
    await Future<void>.delayed(Duration.zero);
    expect(client.currentAttentionStates['session-open']?.pendingStateKnown, isFalse);
    expect(
      client.currentAttentionStates['session-open']?.pendingSuspendedRequests.map((request) => request.requestId),
      <String>['req-open'],
    );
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
        'execution_snapshot': {
          'session_id': 'session-open',
          'state': 'waiting',
          'revision': 1,
        },
        'pending_permission_request_ids': const <String>['req-open'],
        'pending_permission_request': {
          'request_id': 'req-open',
          'session_id': 'session-open',
          'tool_name': 'shell_execute',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentAttentionStates['session-open']?.pendingStateKnown, isTrue);

    registry.dispose();
    capabilitiesStore.dispose();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  test('a task ending while disconnected stays visible until the reconnected list row settles it', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 2);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running, 2);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running, 2);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Stopped'},
    ]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);
    h.dispose();
  });

  test('an old-epoch count outside the reconnected first page clears after the list reply', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-2', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Other'},
    ]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.backgroundSummary.running ?? 0, 0);
    expect(h.commandsNamed('get_background_tasks'), isEmpty);

    _routeBackgroundCounts(h.cloud, 'session-2', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);
    h.dispose();
  });

  test('a pre-reset list reply cannot overwrite the fresh epoch count or running turn', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    _routeExecution(h.cloud, 'session-1', 'running', 3);
    await h.flush();
    final staleList = h.client.getSessions();
    await h.flush();
    final staleId = _requestIdOf(h.commandsNamed('get_sessions').last);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isTrue);
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running, 1);
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final freshId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, freshId, [
      {
        'id': 'session-1',
        'device_id': 'agent-1',
        'title': 'Stopped',
        'execution_snapshot': {'session_id': 'session-1', 'state': 'idle', 'revision': 1},
      },
    ]);
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isFalse);
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    _replySessions(h.cloud, staleId, [
      {
        'id': 'session-1',
        'device_id': 'agent-1',
        'title': 'Stopped',
        'background_tasks': {'running': 1},
        'execution_snapshot': {'session_id': 'session-1', 'state': 'running', 'revision': 3},
      },
    ]);
    await staleList;
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isFalse);
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);
    h.dispose();
  });

  test('an Agent restart that marked a task interrupted clears its pulse from the list row', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {
        'id': 'session-1',
        'device_id': 'agent-1',
        'title': 'Interrupted',
        'execution_snapshot': {'session_id': 'session-1', 'state': 'idle', 'revision': 1},
      },
    ]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);
    h.dispose();
  });

  test('a remote device back online keeps old-epoch counts until its list row settles them', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.registry.retainClientsFor([h.agent.copyWith(isOnline: false)]);
    await h.flush();
    h.registry.retainClientsFor([h.agent.copyWith(isOnline: true)]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Stopped'},
    ]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    h.dispose();
  });

  test('open streaming keeps its running line and Stop while the connection is replaced', () async {
    final h = _Harness.create();
    await h.flush();
    h.client.activateSession('session-open');
    final processing = <bool>[];
    final attention = <SessionAttentionVisualState?>[];
    final processingSub = h.client.processing.listen((snapshot) {
      processing.add(snapshot.isSessionProcessing('session-open'));
    });
    final attentionSub = h.client.attentionStates.listen((states) {
      attention.add(states['session-open']?.visualState);
    });
    addTearDown(processingSub.cancel);
    addTearDown(attentionSub.cancel);
    _routeExecution(h.cloud, 'session-open', 'running', 1);
    _routeBackgroundCounts(h.cloud, 'session-open', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 1);
    expect(h.client.currentAttentionStates['session-open']?.visualState, SessionAttentionVisualState.runningOrResuming);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 1);
    expect(
      h.client.currentAttentionStates['session-open']?.visualState,
      SessionAttentionVisualState.runningOrResuming,
    );

    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    _replySessions(h.cloud, listId, [
      {
        'id': 'session-open',
        'device_id': 'agent-1',
        'title': 'Running',
        'background_tasks': {'running': 1, 'awaiting': 0},
        'execution_snapshot': {'session_id': 'session-open', 'state': 'idle', 'revision': 2},
      },
    ]);
    await h.flush();
    expect(
      h.client.currentAttentionStates['session-open']?.visualState,
      SessionAttentionVisualState.runningOrResuming,
      reason: 'the open conversation is settled by its own tail reply, not its list row',
    );
    expect(h.client.isSessionProcessing('session-open'), isTrue);

    _replyHistory(h.cloud, historyId, snapshot: {'session_id': 'session-open', 'state': 'running', 'revision': 1});
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 1);
    expect(h.client.currentAttentionStates['session-open']?.visualState, SessionAttentionVisualState.runningOrResuming);
    expect(h.client.isSessionProcessing('session-open'), isTrue);
    expect(processing, everyElement(isTrue), reason: 'no idle frame between the lost and settled state');
    expect(attention, everyElement(SessionAttentionVisualState.runningOrResuming));
    expect(attention, isNotEmpty);
    expect(processing, isNotEmpty);
    h.dispose();
  });

  test('a full list row settles an old-epoch running session even at a lower revision', () async {
    final h = _Harness.create();
    await h.flush();
    _routeExecution(h.cloud, 'session-1', 'running', 4);
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isTrue);
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {
        'id': 'session-1',
        'device_id': 'agent-1',
        'title': 'Stopped',
        'execution_snapshot': {'session_id': 'session-1', 'state': 'idle', 'revision': 1},
      },
    ]);
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isFalse);
    h.dispose();
  });

  test('an open conversation outside the reconnected list settles its background summary from its tail with no extra request', () async {
    final h = _Harness.create();
    await h.flush();
    h.client.activateSession('session-open');
    _routeBackgroundCounts(h.cloud, 'session-open', 2);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 2);
    expect(h.client.currentAttentionStates['session-open']?.showsBackgroundPulse, isTrue);
    expect(
      backgroundTaskCountsFromSummary(
        h.client.currentAttentionStates['session-open']!.backgroundSummary,
        waitingRequests: const [],
        backgroundTasks: const [],
      ),
      (running: 2, waiting: 0),
    );

    h.cloud.setConnected(false);
    await h.flush();
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Other'},
    ]);
    await h.flush();
    expect(h.commandsNamed('get_background_tasks'), isEmpty);
    _replyHistory(
      h.cloud,
      historyId,
      snapshot: {'session_id': 'session-open', 'state': 'idle', 'revision': 1},
      backgroundTasks: {'running': 0, 'awaiting': 0},
    );
    await h.flush();
    final state = h.client.currentAttentionStates['session-open']!;
    expect(h.client.isSessionProcessing('session-open'), isFalse);
    expect(state.backgroundSummary.running, 0);
    expect(state.showsBackgroundPulse, isFalse);
    expect(
      backgroundTaskCountsFromSummary(
        state.backgroundSummary,
        waitingRequests: const [],
        backgroundTasks: const [],
      ),
      (running: 0, waiting: 0),
    );
    expect(h.commandsNamed('get_sessions'), hasLength(1));
    expect(h.commandsNamed('get_session_history'), hasLength(1));
    expect(h.commandsNamed('get_background_tasks'), isEmpty);
    h.dispose();
  });

  test('a live background count newer than the open tail reply wins', () async {
    final h = _Harness.create();
    await h.flush();
    h.client.activateSession('session-open');
    _routeBackgroundCounts(h.cloud, 'session-open', 2);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 2);

    h.cloud.setConnected(false);
    await h.flush();
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Other'},
    ]);
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-open', 3);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 3);
    _replyHistory(
      h.cloud,
      historyId,
      snapshot: {'session_id': 'session-open', 'state': 'idle', 'revision': 1},
      backgroundTasks: {'running': 0, 'awaiting': 0},
    );
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 3);
    expect(h.commandsNamed('get_sessions'), hasLength(1));
    expect(h.commandsNamed('get_session_history'), hasLength(1));
    expect(h.commandsNamed('get_background_tasks'), isEmpty);
    h.dispose();
  });

  test('resume after 10s sends nothing; a shown living device sends only its list and open tail', () async {
    final harness = await _ResumeHarness.create();
    addTearDown(harness.dispose);
    await _hydrateOpenConversation(harness.h.client, harness.cloud, 'session-open');
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 10));
    expect(harness.cloud.reconnectCalls, 1);
    expect(harness.h.commandsNamed('get_sessions'), isEmpty);
    expect(harness.h.commandsNamed('get_session_history'), isEmpty);

    await harness.resume(const Duration(seconds: 40));
    expect(harness.cloud.reconnectCalls, 2);
    expect(harness.h.commandsNamed('get_sessions'), hasLength(1));
    expect(harness.h.commandsNamed('get_session_history'), hasLength(1));
    expect(_requestCommands(harness.cloud), hasLength(2));
    expect(harness.h.commandsNamed('get_background_tasks'), isEmpty);
  });

  test('phone return settles an open conversation outside page one from its tail summary with two requests', () async {
    final harness = await _ResumeHarness.create();
    addTearDown(harness.dispose);
    await _hydrateOpenConversation(harness.h.client, harness.cloud, 'session-open');
    _routeBackgroundCounts(harness.cloud, 'session-open', 2);
    await harness.h.flush();
    expect(harness.h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 2);
    expect(harness.h.client.currentAttentionStates['session-open']?.showsBackgroundPulse, isTrue);
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 40));
    expect(_requestCommands(harness.cloud), hasLength(2));
    final listId = _requestIdOf(harness.h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(harness.h.commandsNamed('get_session_history').single);
    _replySessions(harness.cloud, listId, [
      {'id': 'session-other', 'device_id': 'agent-1', 'title': 'Other'},
    ]);
    _replyHistory(
      harness.cloud,
      historyId,
      snapshot: {'session_id': 'session-open', 'state': 'idle', 'revision': 1},
      backgroundTasks: {'running': 0, 'awaiting': 0},
    );
    await harness.h.flush();
    final state = harness.h.client.currentAttentionStates['session-open']!;
    expect(state.backgroundSummary.running, 0);
    expect(state.showsBackgroundPulse, isFalse);
    expect(
      backgroundTaskCountsFromSummary(
        state.backgroundSummary,
        waitingRequests: const [],
        backgroundTasks: const [],
      ),
      (running: 0, waiting: 0),
    );
    expect(harness.h.commandsNamed('get_sessions'), hasLength(1));
    expect(harness.h.commandsNamed('get_session_history'), hasLength(1));
    expect(harness.h.commandsNamed('get_background_tasks'), isEmpty);
  });

  test('an unanswered resume list never disconnects or interrupts the living connection', () async {
    final harness = await _ResumeHarness.create();
    addTearDown(harness.dispose);
    await _hydrateOpenConversation(harness.h.client, harness.cloud, 'session-open');
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 40));
    expect(harness.cloud.reconnectCalls, 1);
    expect(_requestCommands(harness.cloud), hasLength(2));

    await Future<void>.delayed(const Duration(milliseconds: 120));
    await harness.h.flush();
    expect(harness.cloud.disconnectCalls, 0);
    expect(harness.cloud.connectCalls, 0);
    expect(harness.cloud.isConnected, isTrue);
    expect(_requestCommands(harness.cloud), hasLength(2));
    expect(harness.h.commandsNamed('get_sessions'), hasLength(1));
    expect(harness.h.commandsNamed('get_session_history'), hasLength(1));
  });

  test('a resume that opens a new connection runs only that connection two-request sync', () async {
    final harness = await _ResumeHarness.create();
    addTearDown(harness.dispose);
    await _hydrateOpenConversation(harness.h.client, harness.cloud, 'session-open');
    harness.cloud.reuseOnReconnect = false;
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 40));
    expect(harness.cloud.reconnectCalls, 1);
    expect(harness.cloud.connectCalls, 1);
    expect(harness.h.commandsNamed('get_sessions'), hasLength(1));
    expect(harness.h.commandsNamed('get_session_history'), hasLength(1));
    expect(_requestCommands(harness.cloud), hasLength(2));
  });

  test('resume sends requests only for the shown device and not another retained device', () async {
    final harness = await _ResumeHarness.create();
    addTearDown(harness.dispose);
    await _hydrateOpenConversation(harness.h.client, harness.cloud, 'session-open');
    final otherAgent = DeviceConfig(
      id: 'agent-2',
      name: 'Other',
      hardwareId: 'other-device',
      isOnline: true,
    );
    final otherClient = harness.h.registry.getOrCreateConversationClientForAgent(otherAgent)
        as SocketConversationClient;
    await _hydrateOpenConversation(otherClient, harness.cloud, 'session-other', deviceId: 'agent-2');
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 40));
    expect(harness.h.commandsNamed('get_sessions'), hasLength(1));
    expect(harness.h.commandsNamed('get_session_history'), hasLength(1));
    final requests = _requestCommands(harness.cloud);
    expect(requests, hasLength(2));
    expect(requests.map((entry) => entry['device_id']).toSet(), {'agent-1'});
  });

  test('admitted sidebar and open tasks tab add no request to the shown device resume pair', () async {
    late final ConversationCacheRepository cacheRepository;
    final harness = await _ResumeHarness.create(
      shownAgentId: () => cacheRepository.activeDeviceId ?? '',
    );
    addTearDown(harness.dispose);
    final cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: SocketConversationRepository(harness.h.registry),
    );
    addTearDown(cacheRepository.dispose);
    addTearDown(cacheStore.dispose);
    final h = harness.h;
    cacheRepository.selectDevice(h.agent.id);
    await _hydrateOpenConversation(h.client, harness.cloud, 'session-open');

    final refresh = cacheRepository.refreshUnscopedConversations(h.agent);
    await h.flush();
    final baselineList = h.commandsNamed('get_sessions').last;
    _replySessions(harness.cloud, _requestIdOf(baselineList), [
      {'id': 'session-open', 'device_id': 'agent-1', 'title': 'Open'},
    ]);
    await refresh;
    await h.flush();
    expect(cacheStore.snapshot.contexts[h.agent.id]?.unscopedConversations.state, ConversationResourceState.ready);

    final deviceCubit = _TestCubit<DeviceState>(DeviceActive(activeAgent: h.agent, agents: [h.agent]));
    final sessionCubit = _TestCubit<SessionState>(
      SessionState(
        selectedSession: Session(
          id: 'session-open',
          title: 'Open',
          deviceId: 'agent-1',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ),
    );
    final cubit = BackgroundTaskSourceCubit(
      agentStates: deviceCubit.stream,
      agentState: () => deviceCubit.state,
      sessionStates: sessionCubit.stream,
      sessionState: () => sessionCubit.state,
      repository: SocketConversationRepository(h.registry),
      supportsTaskSource: (_) => true,
    );
    cubit.setVisible(true);
    await h.flush();
    final baselineTasks = h.commandsNamed('get_background_tasks').single;
    final baselineTasksId = _requestIdOf(baselineTasks);
    harness.cloud.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'background_tasks_list',
      'request_id': baselineTasksId,
      'payload': {
        'request_id': baselineTasksId,
        'session_id': 'session-open',
        'live': const <Map<String, dynamic>>[],
        'finished': const <Map<String, dynamic>>[],
        'has_more': false,
      },
    });
    await h.flush();
    harness.cloud.clearCaptured();

    await harness.resume(const Duration(seconds: 40));
    expect(_requestCommands(harness.cloud), hasLength(2));
    expect(h.commandsNamed('get_sessions'), hasLength(1));
    expect(h.commandsNamed('get_session_history'), hasLength(1));
    expect(h.commandsNamed('get_background_tasks'), isEmpty);

    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    _replySessions(harness.cloud, listId, [
      {
        'id': 'session-open',
        'device_id': 'agent-1',
        'title': 'Open',
        'background_tasks': {'running': 1, 'awaiting': 0},
      },
    ]);
    _replyHistory(harness.cloud, historyId, snapshot: {'session_id': 'session-open', 'state': 'idle', 'revision': 1});
    await h.flush();
    expect(_requestCommands(harness.cloud), hasLength(2), reason: 'row summary changes do not trigger a tab refresh');
    expect(cacheStore.snapshot.contexts[h.agent.id]?.unscopedConversations.state, ConversationResourceState.ready);

    await cubit.close();
    await deviceCubit.close();
    await sessionCubit.close();
  });

  test('with the tab closed a task start, end and reconnect issue zero get_background_tasks and two requests on reconnect', () async {
    final h = _Harness.create();
    final deviceCubit = _TestCubit<DeviceState>(DeviceActive(activeAgent: h.agent, agents: [h.agent]));
    final sessionCubit = _TestCubit<SessionState>(SessionState());
    final repository = SocketConversationRepository(h.registry);
    final cubit = BackgroundTaskSourceCubit(
      agentStates: deviceCubit.stream,
      agentState: () => deviceCubit.state,
      sessionStates: sessionCubit.stream,
      sessionState: () => sessionCubit.state,
      repository: repository,
      supportsTaskSource: (_) => true,
    );
    await h.flush();
    h.client.activateSession('session-open');
    h.cloud.clearCaptured();

    sessionCubit.push(
      SessionState(
        selectedSession: Session(
          id: 'session-open',
          title: 'Open',
          deviceId: 'agent-1',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ),
    );
    _routeBackgroundCounts(h.cloud, 'session-open', 1);
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-open', 0);
    await h.flush();
    expect(h.commandsNamed('get_background_tasks'), isEmpty);

    h.cloud.setConnected(false);
    await h.flush();
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-open', 'device_id': 'agent-1', 'title': 'Open'},
    ]);
    _replyHistory(h.cloud, historyId);
    await h.flush();
    expect(h.commandsNamed('get_background_tasks'), isEmpty);
    expect(h.commandsNamed('get_sessions'), hasLength(1));
    expect(h.commandsNamed('get_session_history'), hasLength(1));

    await cubit.close();
    await deviceCubit.close();
    await sessionCubit.close();
    h.dispose();
  });
}
