import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_socket.dart';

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

void _replyHistory(FakeSanadSocketService socket, String requestId, {Map<String, dynamic>? snapshot}) {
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

  factory _Harness.create() {
    final cloud = FakeSanadSocketService(hardwareId: 'device-1')
      ..setConnected(true)
      ..autoCapabilitiesPayload = const {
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

  test('a task ending while disconnected clears on the lost connection and stays clear from the first-page row', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 2);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running, 2);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);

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

  test('a count for a conversation outside the reconnected first page is forgotten until its next event', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-2', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-2']?.showsBackgroundPulse ?? false, isFalse);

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

  test('a pre-reset list reply cannot restore a forgotten count or running turn', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    await h.flush();
    final staleList = h.client.getSessions();
    await h.flush();
    final staleId = _requestIdOf(h.commandsNamed('get_sessions').last);

    h.cloud.setConnected(false);
    await h.flush();
    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final freshId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, freshId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Stopped'},
    ]);
    await h.flush();
    _replySessions(h.cloud, staleId, [
      {
        'id': 'session-1',
        'device_id': 'agent-1',
        'title': 'Stopped',
        'background_tasks': {'running': 1},
        'execution_snapshot': {'session_id': 'session-1', 'state': 'running', 'revision': 1},
      },
    ]);
    await staleList;
    await h.flush();
    expect(h.client.isSessionProcessing('session-1'), isFalse);
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);
    h.dispose();
  });

  test('an Agent restart that marked a task interrupted clears its pulse after reconnect', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);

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

  test('a remote device back online forgets counts while the cloud connection stays up', () async {
    final h = _Harness.create();
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-1', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);

    h.registry.retainClientsFor([h.agent.copyWith(isOnline: false)]);
    await h.flush();
    h.registry.retainClientsFor([h.agent.copyWith(isOnline: true)]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.showsBackgroundPulse ?? false, isFalse);
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    _replySessions(h.cloud, listId, [
      {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Stopped'},
    ]);
    await h.flush();
    expect(h.client.currentAttentionStates['session-1']?.backgroundSummary.running ?? 0, 0);
    h.dispose();
  });

  test('a really running task pulses again after reconnect from its row with the same revision', () async {
    final h = _Harness.create();
    await h.flush();
    h.client.activateSession('session-open');
    _routeBackgroundCounts(h.cloud, 'session-open', 1);
    _routeExecution(h.cloud, 'session-open', 'running', 1);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 1);
    expect(h.client.currentAttentionStates['session-open']?.visualState, SessionAttentionVisualState.runningOrResuming);

    h.cloud.setConnected(false);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running ?? 0, 0);
    expect(
      h.client.currentAttentionStates['session-open']?.visualState == SessionAttentionVisualState.runningOrResuming,
      isFalse,
    );

    h.cloud.clearCaptured();
    h.cloud.setConnected(true);
    await h.flush();
    final listId = _requestIdOf(h.commandsNamed('get_sessions').single);
    final historyId = _requestIdOf(h.commandsNamed('get_session_history').single);
    final snapshot = {'session_id': 'session-open', 'state': 'running', 'revision': 1};
    _replySessions(h.cloud, listId, [
      {
        'id': 'session-open',
        'device_id': 'agent-1',
        'title': 'Running',
        'background_tasks': {'running': 1, 'awaiting': 0},
        'execution_snapshot': snapshot,
      },
    ]);
    _replyHistory(h.cloud, historyId, snapshot: snapshot);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 1);
    expect(h.client.currentAttentionStates['session-open']?.visualState, SessionAttentionVisualState.runningOrResuming);
    expect(h.client.isSessionProcessing('session-open'), isTrue);
    h.dispose();
  });

  test('an open conversation outside the reconnected list gets one smallest live read and no tab read', () async {
    final h = _Harness.create();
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
    await h.flush();
    _routeBackgroundCounts(h.cloud, 'session-open', 2);
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running, 2);
    expect(h.client.currentAttentionStates['session-open']?.showsBackgroundPulse, isTrue);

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
    final read = h.commandsNamed('get_background_tasks').single;
    expect((read['payload'] as Map)['session_id'], 'session-open');
    expect((read['payload'] as Map)['limit'], 1);
    final readId = _requestIdOf(read);
    h.cloud.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'background_tasks_list',
      'request_id': readId,
      'payload': {
        'request_id': readId,
        'session_id': 'session-open',
        'live': const <Map<String, dynamic>>[],
        'finished': const <Map<String, dynamic>>[],
        'has_more': false,
      },
    });
    _replyHistory(h.cloud, historyId, snapshot: {'session_id': 'session-open', 'state': 'idle', 'revision': 1});
    await h.flush();
    expect(h.client.currentAttentionStates['session-open']?.backgroundSummary.running ?? 0, 0);
    expect(h.client.currentAttentionStates['session-open']?.showsBackgroundPulse ?? false, isFalse);
    expect(h.commandsNamed('get_background_tasks'), hasLength(1));

    await cubit.close();
    await deviceCubit.close();
    await sessionCubit.close();
    h.dispose();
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
