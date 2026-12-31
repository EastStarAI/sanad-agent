import 'dart:async';

import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/infrastructure/devices/models/device_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/devices/domain/device_client_registry.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_reporter.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../mocks/mock_socket_service.dart';
import '../../helpers/fake_socket.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeSanadSocketService localSocket;
  late _FakeDeviceRepository repository;
  late _TestDeviceCubit agentCubit;
  late _FakeDeviceClientRegistry clientRegistry;
  late ConversationRepository conversationRepository;
  late _FakeDeviceClient client;
  late DeviceConfig agent;
  late Session session;

  setUp(() {
    socket = FakeSanadSocketService();
    localSocket = FakeSanadSocketService();
    repository = _FakeDeviceRepository();
    clientRegistry = _FakeDeviceClientRegistry();
    agentCubit = _TestDeviceCubit(
      socketService: socket,
      agentRepository: repository,
      agentClientRegistry: clientRegistry,
    );
    conversationRepository = SocketConversationRepository(clientRegistry);
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    session = Session(
      id: 'session-1',
      title: 'First session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    client = _FakeDeviceClient(config: agent, controller: socket, initialSessions: [session]);
    agentCubit.registerClient(agent.id, client);
    repository.seedAgents([agent], activeAgentId: agent.id);
  });

  tearDown(() async {
    await agentCubit.close();
    socket.dispose();
    localSocket.dispose();
  });

  test('does not request sessions before socket is connected', () async {
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(client.getSessionsCalls, 0);
    expect(cubit.state.agentSessions[agent.id], isNull);

    await cubit.close();
  });

  test('loads sessions for agents after socket is connected', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(client.getSessionsCalls, 1);
    expect(cubit.state.agentSessions[agent.id], [session]);
    expect(cubit.state.loadingSessions[agent.id], isNull);

    await cubit.close();
  });

  test('production cache path projects authoritative sections into state', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(cacheStore.activeDeviceId, agent.id);
    expect(cubit.state.agentSessions[agent.id], [session]);

    cacheRepository.applySessionDeleted(agent.id, session.id);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.agentSessions[agent.id], isEmpty);

    await cubit.close();
    cacheStore.dispose();
  });

  test(
    'does not duplicate refreshDeviceSidebar when DeviceCubit adds peer devices without changing active device',
    () async {
      socket.setConnected(true);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
      final cacheStore = ConversationCacheStore();
      final cacheRepository = ConversationCacheRepository(
        cache: cacheStore,
        transport: conversationRepository,
      );

      final cubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
        conversationCacheRepository: cacheRepository,
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final initialCalls = client.getSessionsCalls;
      expect(initialCalls, greaterThan(0));

      // Simulate Cloud Gateway delivering additional peer devices
      final peerAgent = DeviceConfig(id: 'agent-cloud', name: 'CloudDevice', isOnline: true);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent, peerAgent]));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // Call count should NOT have increased because the active device did not change
      expect(client.getSessionsCalls, initialCalls);

      await cubit.close();
      cacheStore.dispose();
    },
  );

  test('the active device coming back Online refreshes a stale workspace list once (Task 124 D5)', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await pumpEventQueue();
    expect(cacheStore.snapshot.contexts[agent.id]!.workspaces.state, ConversationResourceState.ready);

    // A later refresh of the workspace list fails while the sections succeed.
    client.workspacesError = StateError('Failed to get workspaces');
    await cubit.refreshSessions();
    await pumpEventQueue();
    expect(cacheStore.snapshot.contexts[agent.id]!.workspaces.state, ConversationResourceState.staleError);

    // The Agent restarts: the device goes offline, then comes back Online.
    client.workspacesError = null;
    final callsBefore = client.getWorkspacesCalls;
    agentCubit.emitState(
      DeviceActive(activeAgent: agent.copyWith(isOnline: false), agents: [agent.copyWith(isOnline: false)]),
    );
    await pumpEventQueue();
    expect(client.getWorkspacesCalls, callsBefore);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    await pumpEventQueue();

    expect(client.getWorkspacesCalls, callsBefore + 1);
    expect(cacheStore.snapshot.contexts[agent.id]!.workspaces.state, ConversationResourceState.ready);

    // A later Online update with nothing stale issues no request.
    agentCubit.emitState(
      DeviceActive(
        activeAgent: agent.copyWith(name: 'Renamed'),
        agents: [agent],
      ),
    );
    await pumpEventQueue();
    expect(client.getWorkspacesCalls, callsBefore + 1);

    await cubit.close();
    cacheStore.dispose();
  });

  test('production cache path exposes persisted snapshot while device is offline', () async {
    final offlineAgent = agent.copyWith(isOnline: false);
    final cachedSession = session.copyWith(deviceId: offlineAgent.id);
    final cacheStore = ConversationCacheStore();
    final generation = cacheStore.advanceGeneration(offlineAgent.id, null);
    cacheStore.applySectionRefreshed(
      offlineAgent.id,
      null,
      [cachedSession],
      nextCursor: null,
      hasMore: false,
      generation: generation,
    );
    cacheStore.setActiveDevice(offlineAgent.id);
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    agentCubit.emitState(
      DeviceActive(activeAgent: offlineAgent, agents: [offlineAgent]),
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );

    expect(cubit.state.agentSessions[offlineAgent.id], [cachedSession]);
    expect(client.getSessionsCalls, 0);

    await cubit.close();
    cacheStore.dispose();
  });

  test('pending steer acceptance clears only its matching session draft', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    cacheRepository.setSessionDraft(
      agent.id,
      session.id,
      ConversationDraft.empty().copyWith(text: 'steer me'),
    );
    cacheRepository.markSessionDraftAwaitingAcceptance(
      agent.id,
      session.id,
      'steer-request',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);

    cubit.handleGlobalSessionEventForTesting({
      'device_id': agent.id,
      'event': 'session.pending_steer_changed',
      'payload': {
        'session_id': session.id,
        'request_id': 'steer-request',
        'state': 'pending',
        'received_at': DateTime(2026, 1, 2).toIso8601String(),
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cacheRepository.sessionDraft(agent.id, session.id), isNull);

    await cubit.close();
  });

  test('a background result bumps its closed conversation in the sidebar', () async {
    socket.setConnected(true);
    final older = session.copyWith(
      id: 'session-older',
      title: 'Older session',
      lastMessageAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );
    final newer = session.copyWith(
      id: 'session-newer',
      title: 'Newer session',
      lastMessageAt: DateTime.utc(2026, 1, 2),
      updatedAt: DateTime.utc(2026, 1, 2),
    );
    client.initialSessions
      ..clear()
      ..addAll([newer, older]);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await pumpEventQueue();

    expect(
      cubit.state.agentSessions[agent.id]!.map((item) => item.id).take(2),
      ['session-newer', 'session-older'],
    );

    cubit.handleGlobalSessionEventForTesting({
      'device_id': agent.id,
      'event': 'background_result',
      'payload': {
        'session_id': older.id,
        'timestamp': '2026-01-03T00:00:00.000Z',
        'message_id': 'background:task-1',
        'origin_kind': 'background_result',
        'background_task_id': 'task-1',
        'background_task_status': 'done',
      },
    });
    await pumpEventQueue();

    final rows = cubit.state.agentSessions[agent.id]!;
    expect(rows.first.id, 'session-older');
    expect(rows.first.lastMessageAt, DateTime.utc(2026, 1, 3));
    expect(rows.first.updatedAt, DateTime.utc(2026, 1, 3));

    await cubit.close();
    cacheStore.dispose();
  });

  test('does not load sessions for offline agents during bootstrap', () async {
    final offlineAgent = agent.copyWith(id: 'agent-offline', name: 'Computer', isOnline: false);
    final offlineClient = _FakeDeviceClient(config: offlineAgent, controller: socket, initialSessions: const []);
    agentCubit.registerClient(offlineAgent.id, offlineClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent, offlineAgent]));

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(client.getSessionsCalls, 1);
    expect(offlineClient.getSessionsCalls, 0);

    await cubit.close();
  });

  test('does not infer pending permission state from session metadata', () async {
    socket.setConnected(true);
    final pendingSession = session.copyWith(metadata: const {'has_pending_permission_request': true});
    client.initialSessions
      ..clear()
      ..add(pendingSession);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.hasPendingSuspension(agent.id, pendingSession.id), isFalse);

    await cubit.close();
  });

  test('does not infer runtime recovery state from session metadata', () async {
    socket.setConnected(true);
    final blockedSession = session.copyWith(
      metadata: const {
        'has_runtime_recovery_notice': true,
        'runtime_recovery_status': 'blocked',
      },
    );
    client.initialSessions
      ..clear()
      ..add(blockedSession);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.hasPendingSuspension(agent.id, blockedSession.id), isFalse);

    await cubit.close();
  });

  test('SessionSidebarCubit tracks active device from cache repository', () async {
    final secondAgent = DeviceConfig(id: 'agent-2', name: 'Computer');
    final store = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: store,
      transport: conversationRepository,
    );

    final cubit = SessionSidebarCubit(cacheRepository: cacheRepository);

    // No device selected initially.
    expect(cubit.state.activeDeviceId, isNull);

    // Selecting a device updates the sidebar state.
    cacheRepository.selectDevice(agent.id);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.activeDeviceId, agent.id);

    // Switching device updates the active device.
    cacheRepository.selectDevice(secondAgent.id);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.activeDeviceId, secondAgent.id);

    await cubit.close();
  });

  test('reloads sessions when an agent status changes to online', () async {
    socket.setConnected(true);
    final offlineAgent = agent.copyWith(isOnline: false);
    final onlineAgent = agent.copyWith(isOnline: true);

    agentCubit.emitState(DeviceActive(activeAgent: offlineAgent, agents: [offlineAgent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(client.getSessionsCalls, 0);

    agentCubit.emitState(DeviceActive(activeAgent: onlineAgent, agents: [onlineAgent]));
    await Future<void>.delayed(Duration.zero);

    expect(client.getSessionsCalls, 1);

    await cubit.close();
  });

  test('local cache does not refresh through stale cloud-online state while local transport is down', () async {
    socket.setConnected(true);
    final localAgent = DeviceConfig(
      id: 'hardware-1',
      hardwareId: 'hardware-1',
      name: 'Sanad Agent (Macos)',
      isOnline: true,
      metadata: const {'is_local_reachable': false},
    );
    final localClient = _FakeDeviceClient(
      config: localAgent,
      controller: socket,
      initialSessions: [session.copyWith(deviceId: localAgent.id)],
    );
    agentCubit.registerClient(localAgent.id, localClient);
    agentCubit.emitState(DeviceActive(activeAgent: localAgent, agents: [localAgent]));
    final store = ConversationCacheStore()..setActiveDevice(localAgent.id);
    store.applySessionCreated(localAgent.id, session.copyWith(deviceId: localAgent.id));
    final cacheRepository = ConversationCacheRepository(
      cache: store,
      transport: conversationRepository,
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(localClient.getSessionsCalls, 0);
    expect(cacheRepository.sessionsForDevice(localAgent.id), hasLength(1));

    await cubit.close();
    store.dispose();
  });

  test('selectSession defers activation to atomic history loading', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session);

    expect(cubit.state.selectedSession, session);
    expect(client.activatedSessionId, isNull);
    expect(client.loadedHistorySessionIds, isEmpty);

    await cubit.close();
  });

  test('selectSession reports explicit device use without a throttle', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    var used = 0;
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      onDeviceUsed: (_) => used += 1,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session);
    await cubit.selectSession(session);

    expect(used, 2);
    await cubit.close();
  });

  test('opening a conversation on another Agent reports used here to that Agent', () async {
    socket.setConnected(true);
    final other = DeviceConfig(id: 'agent-2', name: 'Other Agent', isOnline: true);
    final otherSession = Session(
      id: 'session-2',
      title: 'Other session',
      deviceId: other.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final otherClient = _FakeDeviceClient(
      config: other,
      controller: socket,
      initialSessions: [otherSession],
    );
    agentCubit.registerClient(other.id, otherClient);
    repository.seedAgents([agent, other], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent, other]));

    final store = NotificationPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: agent.id, sessionId: session.id)
      ..reportConversationTail(true);
    final reported = FakeConversationRepository();
    final coordinator = _OwnerFlowCoordinator();
    final capabilities = _OwnerFlowCapabilities();
    final reporter = NotificationPolicyReporter(
      conversations: reported,
      readDevices: () => [agent, other],
      activeDeviceId: () => agent.id,
      sessionIdsForDevice: (deviceId) =>
          deviceId == agent.id ? {session.id} : {otherSession.id},
      coordinator: coordinator,
      readPresence: () => store.presence,
      isMounted: () => true,
      capabilities: capabilities,
    );
    final owner = NotificationSeenOwner(
      presence: store,
      onDeviceUsed: (deviceId) =>
          unawaited(reporter.reportDeviceUsed(deviceId: deviceId)),
    );
    addTearDown(() {
      owner.dispose();
      reporter.dispose();
      unawaited(store.dispose());
      unawaited(coordinator.changesController.close());
      unawaited(capabilities.controller.close());
    });
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      onDeviceUsed: (deviceId) =>
          store.requestDeviceUsed(deviceId: deviceId),
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(otherSession);
    await Future<void>.delayed(Duration.zero);

    expect(reported.reportedDeviceUsedAgentIds, [other.id]);
    await cubit.close();
  });

  test('sending a message reports explicit device use without a throttle', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    var used = 0;
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      onDeviceUsed: (_) => used += 1,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: cubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await messagesCubit.sendMessage('first');
    await messagesCubit.sendMessage('second');

    expect(used, 2);
    await messagesCubit.close();
    await cubit.close();
  });

  test('adoptForkedSession adds the child and selects it', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);
    await cubit.selectSession(session);

    final child = Session(
      id: 'child-1',
      title: '(1) Test Session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 8, 30),
      updatedAt: DateTime(2026, 8, 30),
    );
    await cubit.adoptForkedSession(child);

    expect(cubit.state.selectedSession?.id, 'child-1');
    expect(
      cubit.state.agentSessions[agent.id]?.map((item) => item.id),
      containsAll([session.id, 'child-1']),
    );
    expect(
      cubit.state.agentSessions[agent.id]?.first.id,
      'child-1',
      reason: 'the adopted fork must appear at the top of the sidebar',
    );

    await cubit.close();
  });

  test('authoritative attention stream toggles sidebar pending state', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    client.emitAttention({
      session.id: SessionAttentionState(
        sessionId: session.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
        runtimeNotice: null,
        pendingSuspendedRequest: DeviceSuspendedRequest.fromJson({
          'request_id': 'permission-1',
          'session_id': session.id,
          'tool_name': 'shell_execute',
        }),
      ),
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.hasPendingSuspension(agent.id, session.id), isTrue);

    client.emitAttention({
      session.id: SessionAttentionState(
        sessionId: session.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
        runtimeNotice: null,
        pendingSuspendedRequest: null,
      ),
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.hasPendingSuspension(agent.id, session.id), isFalse);

    await cubit.close();
  });

  test('a response that was not sent keeps its waiting request', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    final request = DeviceSuspendedRequest.fromJson({
      'request_id': 'permission-keep',
      'session_id': session.id,
      'tool_name': 'shell_execute',
    });
    client.emitAttention({
      session.id: SessionAttentionState(
        sessionId: session.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
        runtimeNotice: null,
        pendingSuspendedRequest: request,
      ),
    });
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.effectivePendingSuspendedRequests.map((r) => r.requestId), ['permission-keep']);

    client.failSuspendedResponses = true;
    final sent = await messagesCubit.respondToSuspendedRequest(
      request,
      SuspendedRequestResponse.skip(request),
    );

    expect(sent, isFalse);
    expect(
      messagesCubit.state.effectivePendingSuspendedRequests.map((r) => r.requestId),
      ['permission-keep'],
      reason: 'an answer that never left the Client may not remove the card from sight',
    );
    expect(messagesCubit.state.error, isNotNull);

    client.failSuspendedResponses = false;
    final retried = await messagesCubit.respondToSuspendedRequest(
      request,
      SuspendedRequestResponse.skip(request),
    );
    expect(retried, isTrue, reason: 'a failed send releases the request for a retry');
    expect(messagesCubit.state.effectivePendingSuspendedRequests, isEmpty);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('a second copy of a waiting card sends nothing while the first is in flight', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    final request = DeviceSuspendedRequest.fromJson({
      'request_id': 'permission-once',
      'session_id': session.id,
      'tool_name': 'shell_execute',
    });
    client.emitAttention({
      session.id: SessionAttentionState(
        sessionId: session.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
        runtimeNotice: null,
        pendingSuspendedRequest: request,
      ),
    });
    await Future<void>.delayed(Duration.zero);

    final gate = Completer<void>();
    client.suspendedResponseGate = gate;
    final first = messagesCubit.respondToSuspendedRequest(
      request,
      const SuspendedRequestResponse(allow: true, scope: 'once'),
    );
    await Future<void>.delayed(Duration.zero);
    final second = messagesCubit.respondToSuspendedRequest(
      request,
      const SuspendedRequestResponse(allow: true, scope: 'once'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(client.suspendedResponses, hasLength(1));
    expect(await second, isFalse, reason: 'the duplicate copy sends nothing');

    gate.complete();
    expect(await first, isTrue);
    expect(client.suspendedResponses, hasLength(1));
    expect(messagesCubit.state.effectivePendingSuspendedRequests, isEmpty);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('SessionMessagesCubit loads history for the selected session', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, session.id);
    expect(client.loadedHistorySessionIds, [session.id]);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('the history read following an Agent switch carries the opening intent', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    final otherAgent = DeviceConfig(id: 'agent-2', name: 'Other', isOnline: true);
    final otherSession = Session(
      id: 'session-2',
      title: 'Other session',
      deviceId: otherAgent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    await sessionCubit.selectSession(otherSession);
    await Future<void>.delayed(Duration.zero);
    client.openedHistorySessionIds.clear();
    client.loadedHistorySessionIds.clear();

    agentCubit.registerClient(otherAgent.id, client);
    agentCubit.emitState(
      DeviceActive(activeAgent: otherAgent, agents: [agent, otherAgent]),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      client.openedHistorySessionIds,
      [otherSession.id],
      reason: 'the read that presents the conversation after the switch '
          'must carry the opening marker, not a plain load',
    );
    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('SessionMessagesCubit coalesces older loads and preserves history on failure', () async {
    socket.setConnected(true);
    client.historyHasMoreValue = true;
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.hasOlderHistory, isTrue);

    final completer = Completer<List<CanonicalEvent>>();
    client.olderHistoryCompleter = completer;
    final first = messagesCubit.loadOlderHistory();
    final second = messagesCubit.loadOlderHistory();
    expect(client.loadedOlderHistorySessionIds, [session.id]);
    completer.complete(const []);
    await Future.wait([first, second]);

    final retainedMessages = messagesCubit.state.messages;
    client.olderHistoryCompleter = null;
    client.olderHistoryError = StateError('network');
    await messagesCubit.loadOlderHistory();

    expect(messagesCubit.state.messages, retainedMessages);
    expect(messagesCubit.state.olderHistoryError, isNotNull);
    expect(messagesCubit.state.hasOlderHistory, isTrue);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('SessionMessagesCubit guards against history loads while transition is in flight', () async {
    socket.setConnected(true);
    client.historyHasMoreValue = true;
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.activeSessionId, session.id);

    // Simulate an in-flight history transition to another session
    final completer = Completer<List<CanonicalEvent>>();
    client.historyCompleter = completer;
    final otherSession = Session(
      id: 'session-2',
      title: 'Session 2',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    final selectFuture = sessionCubit.selectSession(otherSession);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.requestedSessionId, otherSession.id);
    expect(messagesCubit.state.isHistoryLoading, isTrue);

    // Attempting to load older, newer, or anchored history must be ignored during transition
    await messagesCubit.loadOlderHistory();
    await messagesCubit.loadNewerHistory();
    await messagesCubit.loadAnchoredHistory('anchor-event-1');

    expect(client.loadedOlderHistorySessionIds, isEmpty);

    // Complete the transition
    completer.complete(const []);
    await selectFuture;
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, otherSession.id);
    expect(messagesCubit.state.isHistoryLoading, isFalse);
    expect(messagesCubit.state.requestedSessionId, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('replay result projects the authoritative history revision', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    client.replayResult = const TurnReplayResult(
      outcome: 'accepted',
      safety: TurnReplaySafety.safe,
      requiresConfirmation: false,
      historyRevision: 5,
    );
    final accepted = await messagesCubit.replayTurn(
      targetRequestId: 'request-1',
      targetMessageId: 'message-1',
      targetTurnId: 'turn-1',
      action: TurnReplayAction.retry,
    );
    expect(accepted.isAccepted, isTrue);
    expect(sessionCubit.state.selectedSession?.historyRevision, 5);

    client.replayResult = const TurnReplayResult(
      outcome: 'stale_turn_boundary',
      safety: TurnReplaySafety.safe,
      requiresConfirmation: false,
      historyRevision: 9,
    );
    final rejected = await messagesCubit.replayTurn(
      targetRequestId: 'request-2',
      targetMessageId: 'message-2',
      targetTurnId: 'turn-2',
      action: TurnReplayAction.retry,
    );
    expect(rejected.isAccepted, isFalse);
    expect(sessionCubit.state.selectedSession?.historyRevision, 9);
    expect(
      sessionCubit.state.agentSessions.values
          .expand((sessions) => sessions)
          .firstWhere((candidate) => candidate.id == session.id)
          .historyRevision,
      9,
    );

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test(
    'live runtime notice updates active presentation and sidebar without leaking from background sessions',
    () async {
      final background = Session(
        id: 'session-2',
        title: 'Background',
        deviceId: agent.id,
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 2),
      );
      client.initialSessions.add(background);
      socket.setConnected(true);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
      final sessionCubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
      );
      final messagesCubit = SessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        preferencesRepository: FakeDevicePreferencesRepository(),
      );
      await Future<void>.delayed(Duration.zero);
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      const activeNotice = RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'notice-1',
        status: 'blocked',
        reason: 'provider_error',
        title: 'Active recovery',
        actions: ['retry'],
      );
      const backgroundNotice = RuntimeNotice(
        sessionId: 'session-2',
        requestId: 'notice-2',
        status: 'blocked',
        reason: 'provider_error',
        title: 'Background recovery',
        actions: ['retry'],
      );
      client.emitAttention({
        session.id: SessionAttentionState(
          sessionId: session.id,
          executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
          runtimeNotice: activeNotice,
          pendingSuspendedRequest: null,
        ),
        background.id: SessionAttentionState(
          sessionId: background.id,
          executionSnapshot: SessionExecutionSnapshot.virtualIdle(background.id),
          runtimeNotice: backgroundNotice,
          pendingSuspendedRequest: null,
        ),
      });
      await Future<void>.delayed(Duration.zero);

      expect(messagesCubit.state.runtimeNotice, activeNotice);
      expect(
        sessionCubit.state.attentionStateFor(agent.id, background.id)?.runtimeNotice,
        backgroundNotice,
      );

      client.emitAttention({
        session.id: SessionAttentionState(
          sessionId: session.id,
          executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
          runtimeNotice: null,
          pendingSuspendedRequest: null,
        ),
        background.id: SessionAttentionState(
          sessionId: background.id,
          executionSnapshot: SessionExecutionSnapshot.virtualIdle(background.id),
          runtimeNotice: backgroundNotice,
          pendingSuspendedRequest: null,
        ),
      });
      await Future<void>.delayed(Duration.zero);

      expect(messagesCubit.state.runtimeNotice, isNull);
      expect(messagesCubit.state.activeSessionId, session.id);

      await messagesCubit.close();
      await sessionCubit.close();
    },
  );

  test('live attention cannot bypass an atomic history swap', () async {
    final sessionB = Session(
      id: 'session-b',
      title: 'B',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    client.initialSessions.add(sessionB);
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.activeSessionId, session.id);

    final delayedClient = _FakeDelayedClient(
      config: agent,
      controller: socket,
      initialSessions: [session, sessionB],
      historyDelay: Duration.zero,
    );
    agentCubit.registerClient(agent.id, delayedClient);
    await sessionCubit.selectSession(sessionB);
    expect(messagesCubit.state.requestedSessionId, sessionB.id);

    const noticeA = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'notice-a',
      status: 'blocked',
      reason: 'provider_error',
      title: 'A notice',
      actions: ['retry'],
    );
    const noticeB = RuntimeNotice(
      sessionId: 'session-b',
      requestId: 'notice-b',
      status: 'blocked',
      reason: 'provider_error',
      title: 'B notice',
      actions: ['retry'],
    );
    delayedClient.emitAttention({
      session.id: SessionAttentionState(
        sessionId: session.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(session.id),
        runtimeNotice: noticeA,
        pendingSuspendedRequest: null,
      ),
      sessionB.id: SessionAttentionState(
        sessionId: sessionB.id,
        executionSnapshot: SessionExecutionSnapshot.virtualIdle(sessionB.id),
        runtimeNotice: noticeB,
        pendingSuspendedRequest: null,
      ),
    });
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, session.id);
    expect(messagesCubit.state.runtimeNotice, isNull);

    delayedClient.completeHistory();
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, sessionB.id);
    expect(messagesCubit.state.requestedSessionId, isNull);
    expect(messagesCubit.state.runtimeNotice, noticeB);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('switching sessions replaces route and thinking context instead of leaking prior values', () async {
    final richSession = Session(
      id: 'session-rich',
      title: 'Rich context',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
      modelProvider: 'provider-rich',
      model: 'model-rich',
      thinkingMode: 'deep',
    );
    final emptySession = Session(
      id: 'session-empty',
      title: 'Empty context',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 3),
      updatedAt: DateTime(2026, 1, 3),
    );
    final contextClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [richSession, emptySession],
    );
    agentCubit.registerClient(agent.id, contextClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.selectSession(richSession);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.nextMessageProviderId, 'provider-rich');
    expect(messagesCubit.state.nextMessageModel, 'model-rich');
    expect(messagesCubit.state.nextMessageThinkingMode, 'deep');

    await sessionCubit.selectSession(emptySession);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.nextMessageProviderId, isNull);
    expect(messagesCubit.state.nextMessageModel, isNull);
    expect(messagesCubit.state.nextMessageThinkingMode, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('normalizes bridge sessions before selection and history load', () async {
    final computerAgent = DeviceConfig(id: 'agent-computer', name: 'Computer', isOnline: true);
    final computerSession = Session(
      id: 'session-1',
      title: 'Computer session',
      createdAt: DateTime(2026, 1, 3),
      updatedAt: DateTime(2026, 1, 3),
    );
    final computerClient = _FakeDeviceClient(
      config: computerAgent,
      controller: socket,
      initialSessions: [computerSession],
    );

    socket.setConnected(true);
    agentCubit.registerClient(computerAgent.id, computerClient);
    repository.seedAgents([agent, computerAgent], activeAgentId: computerAgent.id);
    agentCubit.emitState(DeviceActive(activeAgent: computerAgent, agents: [agent, computerAgent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    final normalizedSession = sessionCubit.state.agentSessions[computerAgent.id]!.single;
    expect(normalizedSession.deviceId, computerAgent.id);

    await sessionCubit.selectSession(normalizedSession);
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, computerSession.id);
    expect(computerClient.loadedHistorySessionIds, [computerSession.id]);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  // ── Gate E2: Atomic Session Presentation ──

  test('E2: atomic session switch sets requestedSessionId and clears it after history loads', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, isNull);
    expect(messagesCubit.state.requestedSessionId, isNull);
    expect(messagesCubit.state.isHistoryLoading, isFalse);

    await sessionCubit.selectSession(session);

    // After selectSession, microtask queue has: session state listener →
    // _handleSessionStateChange → emit with requestedSessionId →
    // _loadHistoryForAtomicSwap → microtask continuation → atomic swap
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, session.id);
    expect(messagesCubit.state.requestedSessionId, isNull);
    expect(messagesCubit.state.isHistoryLoading, isFalse);
    expect(client.loadedHistorySessionIds, contains(session.id));

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E2: failure during history load keeps presented session and sets error', () async {
    final failingClient = _FakeFailingClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
    );
    agentCubit.registerClient(agent.id, failingClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    // Select the session (fake will throw during loadSessionHistory)
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    // Presented session should remain, error should be set
    expect(messagesCubit.state.activeSessionId, isNull);
    expect(messagesCubit.state.historyLoadError, isNotNull);
    expect(messagesCubit.state.isHistoryLoading, isFalse);
    expect(messagesCubit.state.requestedSessionId, session.id);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E2: failed history load can retry without replacing presentation', () async {
    final retryingClient = _FakeFailOnceClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
    );
    agentCubit.registerClient(agent.id, retryingClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.historyLoadError, isNotNull);
    expect(messagesCubit.state.activeSessionId, isNull);

    messagesCubit.retryHistoryLoad();
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.historyLoadError, isNull);
    expect(messagesCubit.state.requestedSessionId, isNull);
    expect(messagesCubit.state.activeSessionId, session.id);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E2: rapid session switching A→B→C shows only C', () async {
    final sessionA = Session(
      id: 'session-a',
      title: 'A',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final sessionB = Session(
      id: 'session-b',
      title: 'B',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    final sessionC = Session(
      id: 'session-c',
      title: 'C',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 3),
      updatedAt: DateTime(2026, 1, 3),
    );

    final clientA = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [sessionA, sessionB, sessionC],
    );
    agentCubit.registerClient(agent.id, clientA);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    // Rapidly switch A→B→C
    await sessionCubit.selectSession(sessionA);
    await sessionCubit.selectSession(sessionB);
    await sessionCubit.selectSession(sessionC);
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, sessionC.id);
    expect(messagesCubit.state.requestedSessionId, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E2: generation token rejects stale history responses from superseded requests', () async {
    final sessionA = Session(
      id: 'session-a',
      title: 'A',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final sessionB = Session(
      id: 'session-b',
      title: 'B',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );

    final controlledClient = _FakeControlledClient(
      config: agent,
      controller: socket,
      initialSessions: [sessionA, sessionB],
    );
    agentCubit.registerClient(agent.id, controlledClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    // Start selecting session A (won't complete until we resolve the completer)
    unawaited(sessionCubit.selectSession(sessionA));
    // Before history loads for A, switch to B
    await sessionCubit.selectSession(sessionB);
    // Now allow A's history to complete (should be discarded by generation check)
    controlledClient.completeHistory();
    await Future<void>.delayed(Duration.zero);

    // A's stale response must not have set activeSessionId to A
    expect(messagesCubit.state.activeSessionId, sessionB.id);
    expect(messagesCubit.state.requestedSessionId, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E2: delayed loading indicator shown after threshold', () async {
    final delayedClient = _FakeDelayedClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
      historyDelay: Duration.zero,
    );
    agentCubit.registerClient(agent.id, delayedClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.selectSession(session);

    // Before the 300ms threshold, no delayed loading indicator
    expect(messagesCubit.state.isHistoryLoading, isTrue);
    expect(messagesCubit.state.showDelayedLoading, isFalse);

    // Wait past the 300ms threshold
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(messagesCubit.state.showDelayedLoading, isTrue);

    // Complete the history fetch
    delayedClient.completeHistory();
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.showDelayedLoading, isFalse);
    expect(messagesCubit.state.isHistoryLoading, isFalse);
    expect(messagesCubit.state.activeSessionId, session.id);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E3: late history cannot resurrect a session after New Conversation', () async {
    final delayedClient = _FakeDelayedClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
      historyDelay: Duration.zero,
    );
    agentCubit.registerClient(agent.id, delayedClient);

    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.selectSession(session);
    expect(messagesCubit.state.requestedSessionId, session.id);

    await sessionCubit.startNewChat(agent);
    delayedClient.completeHistory();
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, isNull);
    expect(messagesCubit.state.requestedSessionId, isNull);
    expect(messagesCubit.state.visualState.isNewConversation, isTrue);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('E3: deleting retained presentation does not cancel newer requested session', () async {
    final sessionB = Session(
      id: 'session-b',
      title: 'B',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    client.initialSessions.add(sessionB);
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.activeSessionId, session.id);

    final delayedClient = _FakeDelayedClient(
      config: agent,
      controller: socket,
      initialSessions: [session, sessionB],
      historyDelay: Duration.zero,
    );
    agentCubit.registerClient(agent.id, delayedClient);
    await sessionCubit.selectSession(sessionB);
    expect(messagesCubit.state.requestedSessionId, sessionB.id);

    messagesCubit.invalidateDeletedSession(agent.id, session.id);
    delayedClient.completeHistory();
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.activeSessionId, sessionB.id);
    expect(messagesCubit.state.requestedSessionId, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
  });

  test('client sessionCreated stream inserts new sessions without duplicates', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    final newSession = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );

    client.emitSessionCreated(newSession);
    client.emitSessionCreated(newSession);
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id]?.map((t) => t.id), ['session-2', 'session-1']);

    await cubit.close();
  });

  test('processing state follows ProcessingStore snapshots from the repository', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    client.emitProcessing(DeviceProcessingSnapshot(sessionIds: {session.id}));
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.processingSessionIds, {
      agent.id: {session.id},
    });

    client.emitProcessing(const DeviceProcessingSnapshot());
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.processingSessionIds, isEmpty);

    await cubit.close();
  });

  test('switching session keeps processing scoped by agent and session id', () async {
    final secondSession = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    client.initialSessions.add(secondSession);
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    client.emitProcessing(DeviceProcessingSnapshot(sessionIds: {session.id}));
    await Future<void>.delayed(Duration.zero);
    await cubit.selectSession(secondSession);

    expect(cubit.state.selectedSession?.id, secondSession.id);
    expect(cubit.state.isSessionProcessing(agent.id, session.id), isTrue);
    expect(cubit.state.isSessionProcessing(agent.id, secondSession.id), isFalse);

    await cubit.close();
  });

  test('deleteSession removes the row locally without a session-list fetch', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.agentSessions[agent.id], [session]);
    final fetchesBeforeDelete = client.getSessionsCalls;

    await cubit.deleteSession(agent: agent, session: session);

    expect(client.deletedSessionIds, [session.id]);
    expect(
      client.getSessionsCalls,
      fetchesBeforeDelete,
      reason: 'a delete applies locally and never re-walks the session corpus',
    );
    expect(cubit.state.agentSessions[agent.id], isEmpty);

    // The canonical event confirms the same removal idempotently.
    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_deleted',
      'device_id': agent.id,
      'payload': {'session_id': session.id},
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id], isEmpty);
    expect(client.getSessionsCalls, fetchesBeforeDelete);

    await cubit.close();
  });

  test('deleteSession clears selectedSession if it is the one being deleted', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session);
    expect(cubit.state.selectedSession, session);

    client.initialSessions.removeWhere((item) => item.id == session.id);
    await cubit.deleteSession(agent: agent, session: session);

    expect(cubit.state.selectedSession, isNull);
    expect(client.deletedSessionIds, [session.id]);

    await cubit.close();
  });

  test('session_updated applies the workspace and permission keys the Agent owns', () async {
    final clientOwnedSession = session.copyWith(
      metadata: const {'client_owned_key': 'keep-me'},
    );
    final scopedClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [clientOwnedSession],
    );
    agentCubit.registerClient(agent.id, scopedClient);
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'workspace_id': 'exec_root:/worktree',
        'workspace_name': 'worktree',
        'workspace_path': '/worktree',
        'workspace_trust_state': 'untrusted',
        'permission_mode': 'full_access',
        'metadata': {
          'execution_root': '/worktree',
          'allow_all_tools': true,
          'permission_mode': 'full_access',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    final updated = cubit.state.agentSessions[agent.id]?.single;
    expect(updated?.workspaceId, 'exec_root:/worktree');
    expect(updated?.workspacePath, '/worktree');
    expect(updated?.workspaceName, 'worktree');
    expect(updated?.workspaceTrustState, 'untrusted');
    expect(updated?.metadata?['execution_root'], '/worktree');
    expect(updated?.metadata?['allow_all_tools'], isTrue);
    // Agent metadata never replaces the rest of the Client's own metadata.
    expect(updated?.metadata?['client_owned_key'], 'keep-me');

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated moves the notification switch for every device', () async {
    final scopedClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
    );
    agentCubit.registerClient(agent.id, scopedClient);
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      cubit.state.agentSessions[agent.id]?.single.notificationsEnabled,
      isTrue,
      reason: 'a conversation that never chose stays notifiable',
    );

    // Another device turned the conversation off; the Agent projects it.
    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'metadata': {'notifications_enabled': false},
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(
      cubit.state.agentSessions[agent.id]?.single.notificationsEnabled,
      isFalse,
    );

    // And turning it back on follows the same projection.
    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'metadata': {'notifications_enabled': true},
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(
      cubit.state.agentSessions[agent.id]?.single.notificationsEnabled,
      isTrue,
    );

    resolver.dispose();
    await cubit.close();
  });

  test('a partial session_updated keeps the owned workspace and permission keys', () async {
    final runSession = session.copyWith(
      workspaceId: 'exec_root:/worktree',
      workspacePath: '/worktree',
      metadata: const {
        'execution_root': '/worktree',
        'allow_all_tools': true,
        'permission_mode': 'full_access',
      },
    );
    final scopedClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [runSession],
    );
    agentCubit.registerClient(agent.id, scopedClient);
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {'session_id': session.id, 'title': 'Ran a task'},
    });
    await Future<void>.delayed(Duration.zero);

    final updated = cubit.state.agentSessions[agent.id]?.single;
    expect(updated?.title, 'Ran a task');
    expect(updated?.workspaceId, 'exec_root:/worktree');
    expect(updated?.workspacePath, '/worktree');
    expect(updated?.metadata?['allow_all_tools'], isTrue);

    resolver.dispose();
    await cubit.close();
  });

  test('a downgrade followed by a title refresh keeps the durable default mode', () async {
    final runSession = session.copyWith(
      workspaceId: 'exec_root:/worktree',
      workspacePath: '/worktree',
      metadata: const {
        'execution_root': '/worktree',
        'allow_all_tools': true,
        'permission_mode': 'full_access',
      },
    );
    final scopedClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [runSession],
    );
    agentCubit.registerClient(agent.id, scopedClient);
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'permission_mode': 'default_mode',
        'metadata': {
          'execution_root': '/worktree',
          'allow_all_tools': false,
          'permission_mode': 'default_mode',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    // A concurrent title/turn projection must not resurrect the older mode.
    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {'session_id': session.id, 'title': 'Renamed after the turn'},
    });
    await Future<void>.delayed(Duration.zero);

    final updated = cubit.state.agentSessions[agent.id]?.single;
    expect(updated?.title, 'Renamed after the turn');
    expect(updated?.metadata?['allow_all_tools'], isFalse);
    expect(updated?.metadata?['permission_mode'], 'default_mode');
    expect(updated?.workspaceId, 'exec_root:/worktree');

    resolver.dispose();
    await cubit.close();
  });

  test('a selected identity placeholder adopts the authoritative run session', () async {
    final placeholder = Session(
      id: session.id,
      title: 'Loading...',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final authoritative = session.copyWith(
      title: 'Run session',
      workspaceId: 'exec_root:/worktree',
      workspacePath: '/worktree',
      workspaceName: 'worktree',
      metadata: const {
        'execution_root': '/worktree',
        'allow_all_tools': true,
        'permission_mode': 'full_access',
      },
    );
    final scopedClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [session],
    );
    agentCubit.registerClient(agent.id, scopedClient);
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    // A route restore can select nothing but the id before its summary loads.
    cubit.markSessionSelectedSync(placeholder);
    expect(cubit.state.selectedSession?.isIdentityPlaceholder, isTrue);

    expect(cubit.adoptSelectedSession(authoritative), isTrue);
    final selected = cubit.state.selectedSession!;
    expect(selected.isIdentityPlaceholder, isFalse);
    expect(selected.workspaceId, 'exec_root:/worktree');
    expect(selected.workspacePath, '/worktree');
    expect(selected.metadata?['allow_all_tools'], isTrue);

    // An authoritative selection is never replaced by another copy.
    expect(cubit.adoptSelectedSession(authoritative.copyWith(title: 'Other')), isFalse);

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated from the local socket updates the visible session title', () async {
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'title': 'Renamed locally',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id]?.single.title, 'Renamed locally');

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated named by the cloud device id updates the local list row', () async {
    socket.setConnected(true);
    localSocket.setConnected(true);
    final aliasAgent = DeviceConfig(
      id: agent.id,
      name: 'SanadAgent',
      isOnline: true,
      metadata: const {'cloud_device_id': 'cloud-1'},
    );
    agentCubit.emitState(DeviceActive(activeAgent: aliasAgent, agents: [aliasAgent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.agentSessions[agent.id]?.single.title, 'First session');

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': 'cloud-1',
      'payload': {
        'session_id': session.id,
        'title': 'Cloud Named Title',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id]?.single.title, 'Cloud Named Title');

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated by cloud id updates the selected header absent from the list', () async {
    socket.setConnected(true);
    localSocket.setConnected(true);
    final aliasAgent = DeviceConfig(
      id: agent.id,
      name: 'SanadAgent',
      isOnline: true,
      metadata: const {'cloud_device_id': 'cloud-1'},
    );
    agentCubit.emitState(DeviceActive(activeAgent: aliasAgent, agents: [aliasAgent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    final placeholder = Session(
      id: 'delegated-absent',
      deviceId: agent.id,
      title: 'first words of the opener',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    cubit.markSessionSelectedSync(placeholder);

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': 'cloud-1',
      'payload': {
        'session_id': placeholder.id,
        'title': 'Generated Title',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.selectedSession?.title, 'Generated Title');
    // Not shown in the loaded pages: no phantom row is inserted.
    expect(
      cubit.state.agentSessions[agent.id]?.any((s) => s.id == placeholder.id),
      isNot(isTrue),
    );

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated updates a selected placeholder session even when absent from the list', () async {
    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    final placeholder = Session(
      id: 'missing-from-list',
      deviceId: agent.id,
      title: 'Loading...',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    cubit.markSessionSelectedSync(placeholder);
    expect(cubit.state.selectedSession?.title, 'Loading...');

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': placeholder.id,
        'title': 'Real conversation title',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.selectedSession?.title, 'Real conversation title');

    resolver.dispose();
    await cubit.close();
  });

  test('session_updated with thinking_correction clears invalid thinking mode', () async {
    final thinkingSession = session.copyWith(thinkingMode: 'max');
    final thinkingClient = _FakeDeviceClient(
      config: agent,
      controller: socket,
      initialSessions: [thinkingSession],
    );
    agentCubit.registerClient(agent.id, thinkingClient);

    socket.setConnected(true);
    localSocket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final resolver = DeviceConnectionCoordinator(
      cloudSocketService: socket,
      localSocketService: localSocket,
      currentDeviceId: 'test-device-id',
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id]?.single.thinkingMode, 'max');

    localSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': session.id,
        'thinking_correction': {
          'reason': 'thinking_option_unavailable_for_route',
          'previous_selection_id': 'max',
          'corrected_at': '2026-01-01T00:00:00Z',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.agentSessions[agent.id]?.single.thinkingMode, isNull);

    resolver.dispose();
    await cubit.close();
  });

  test('startNewChat for another agent clears that agent previous visible messages', () async {
    final secondAgent = DeviceConfig(id: 'agent-2', name: 'Computer');
    final oldMessage = CanonicalEvent(
      id: 'old-final',
      kind: EventKind.finalAnswer,
      text: 'old conversation',
      timestamp: DateTime(2026, 1, 4),
    );
    final secondClient = _FakeDeviceClient(
      config: secondAgent,
      controller: socket,
      initialSessions: const [],
      initialMessages: [oldMessage],
    );

    socket.setConnected(true);
    agentCubit.registerClient(secondAgent.id, secondClient);
    repository.seedAgents([agent, secondAgent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent, secondAgent]));
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    final messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    await Future<void>.delayed(Duration.zero);

    await sessionCubit.startNewChat(secondAgent);
    await Future<void>.delayed(Duration.zero);

    expect(sessionCubit.state.selectedSession, isNull);
    expect(secondClient.beginNewSessionCalls, 1);
    expect(messagesCubit.state.messages, isEmpty);
    expect(messagesCubit.state.activeSessionId, isNull);

    await messagesCubit.close();
    await sessionCubit.close();
    secondClient.dispose();
  });

  test('resetForLogout clears cached agents and active agent selection', () async {
    repository.seedAgents([agent], activeAgentId: agent.id);

    await agentCubit.resetForLogout();

    expect(repository.agents, isEmpty);
    expect(repository.getActiveAgent(), isNull);
    expect(agentCubit.state, isA<DeviceNoActive>());
  });

  test('resetForLogout retains local clients that remain in the post-logout inventory', () async {
    final localAgent = DeviceConfig(
      id: 'device-1',
      name: 'This device',
      hardwareId: 'device-1',
      isOnline: true,
    );
    final localClient = _FakeDeviceClient(
      config: localAgent,
      controller: socket,
      initialSessions: const [],
    );
    repository.seedAgents([localAgent], activeAgentId: localAgent.id);
    repository.postClearAgents = [localAgent];
    agentCubit.registerClient(localAgent.id, localClient);

    await agentCubit.resetForLogout();

    expect(repository.agents, [localAgent]);
    expect(agentCubit.state, isA<DeviceActive>());
    expect((agentCubit.state as DeviceActive).activeAgent.id, localAgent.id);
    expect((agentCubit.agentClientRegistry as _FakeDeviceClientRegistry).contains(localAgent.id), isTrue);
  });

  test('E3: current session deletion with back stack fallback selects previous session', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final session2 = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );

    final historyCtrl = ConversationHistoryController();
    historyCtrl.setInitial(
      ConversationDestination.session(deviceId: agent.id, sessionId: session.id),
    );
    historyCtrl.navigateTo(
      ConversationDestination.session(deviceId: agent.id, sessionId: session2.id),
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session2);
    expect(cubit.state.selectedSession?.id, 'session-2');

    client.initialSessions.removeWhere((item) => item.id == session2.id);
    await cubit.deleteSession(agent: agent, session: session2);

    expect(cubit.state.selectedSession?.id, session.id);
    expect(historyCtrl.snapshot.current?.sessionId, session.id);

    await cubit.close();
  });

  test('E3: session_deleted event with current session fallback to New Conversation', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final historyCtrl = ConversationHistoryController();
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session);
    expect(cubit.state.selectedSession, session);

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_deleted',
      'device_id': agent.id,
      'payload': {'session_id': session.id},
    });
    await Future<void>.delayed(Duration.zero);

    expect(cubit.state.selectedSession, isNull);
    expect(historyCtrl.snapshot.current?.isNewConversation, isTrue);
    expect(historyCtrl.snapshot.current?.deviceId, agent.id);

    await cubit.close();
  });

  test('E3: non-current session deletion does not affect selectedSession', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final session2 = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    client.initialSessions
      ..clear()
      ..addAll([session, session2]);

    final historyCtrl = ConversationHistoryController();
    historyCtrl.setInitial(
      ConversationDestination.session(deviceId: agent.id, sessionId: session.id),
    );
    historyCtrl.navigateTo(
      ConversationDestination.session(deviceId: agent.id, sessionId: session2.id),
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
    );
    await Future<void>.delayed(Duration.zero);

    await cubit.selectSession(session2);
    expect(cubit.state.selectedSession?.id, 'session-2');

    client.initialSessions.removeWhere((item) => item.id == session.id);
    await cubit.deleteSession(agent: agent, session: session);

    // selectedSession should remain session-2 (non-current deletion)
    expect(cubit.state.selectedSession?.id, 'session-2');
    expect(historyCtrl.snapshot.current?.sessionId, 'session-2');

    await cubit.close();
  });

  test('E4: selectSession syncs with history controller', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final session2 = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );

    final historyCtrl = ConversationHistoryController();
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
    );
    await Future<void>.delayed(Duration.zero);

    // First selection sets initial
    await cubit.selectSession(session);
    expect(historyCtrl.snapshot.current?.sessionId, session.id);
    expect(historyCtrl.snapshot.backStack, isEmpty);

    // Second selection pushes first to back
    await cubit.selectSession(session2);
    expect(historyCtrl.snapshot.current?.sessionId, session2.id);
    expect(historyCtrl.snapshot.backStack.length, 1);
    expect(historyCtrl.snapshot.backStack.last.sessionId, session.id);

    await cubit.close();
  });

  group('Task 122 New Conversation route ownership', () {
    late ConversationCacheStore cacheStore;
    late ConversationCacheRepository cacheRepository;

    Session goSession(String id, {required String model, String? thinkingMode}) => session.copyWith(
      id: id,
      modelProvider: 'provider-go',
      model: model,
      thinkingMode: thinkingMode,
    );

    // Session A: Go glm-5.2 with an explicit High. Session B: the same route
    // with NULL thinking (its chip shows the route default, Max).
    late Session sessionA;
    late Session sessionB;

    Future<SessionCubit> buildCubit() async {
      sessionA = goSession('session-a', model: 'glm-5.2', thinkingMode: 'high');
      sessionB = goSession('session-b', model: 'glm-5.2');
      client.initialSessions.addAll([sessionA, sessionB]);
      socket.setConnected(true);
      agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
      cacheStore = ConversationCacheStore();
      cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);
      final cubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
        conversationCacheRepository: cacheRepository,
      );
      await Future<void>.delayed(Duration.zero);
      return cubit;
    }

    test(
      'D1 (live cases 2 and 4a): startup keeps a persisted complete draft route and its explicit thinking',
      () async {
        final cubit = await buildCubit();
        // The user picked flash and an explicit Low on the draft before the restart.
        cacheStore.setNewConversationDraft(
          agent.id,
          providerId: 'provider-go',
          model: 'deepseek-v4.1-flash',
          thinkingMode: 'low',
        );
        // The last-selected session holds another route.
        final lastSession = goSession('session-pro', model: 'deepseek-v4-pro', thinkingMode: 'high');
        cacheStore.applySessionCreated(agent.id, lastSession);
        cacheStore.recordLastDestination(
          ConversationDestination.session(deviceId: agent.id, sessionId: lastSession.id),
        );
        expect(cubit.state.selectedSession, isNull, reason: 'startup: nothing is open yet');

        await cubit.startNewChat(agent);
        await Future<void>.delayed(Duration.zero);

        final draft = cacheRepository.newConversationDraft(agent.id);
        expect(draft.providerId, 'provider-go');
        expect(draft.model, 'deepseek-v4.1-flash', reason: 'the user-chosen draft route wins over the last session');
        expect(draft.thinkingMode, 'low', reason: 'the explicit draft thinking is never replaced');
        await cubit.close();
      },
    );

    test('D1: startup seeds the draft from the last session only when the draft has no complete route', () async {
      final cubit = await buildCubit();
      final lastSession = goSession('session-pro', model: 'deepseek-v4-pro', thinkingMode: 'high');
      cacheStore.applySessionCreated(agent.id, lastSession);
      cacheStore.recordLastDestination(
        ConversationDestination.session(deviceId: agent.id, sessionId: lastSession.id),
      );

      await cubit.startNewChat(agent);
      await Future<void>.delayed(Duration.zero);

      final draft = cacheRepository.newConversationDraft(agent.id);
      expect(draft.providerId, 'provider-go');
      expect(draft.model, 'deepseek-v4-pro');
      expect(draft.thinkingMode, 'high');
      await cubit.close();
    });

    test('New chat from an open session with an explicit High copies its full route over an existing draft', () async {
      final cubit = await buildCubit();
      cacheStore.setNewConversationDraft(
        agent.id,
        providerId: 'provider-go',
        model: 'deepseek-v4.1-flash',
        thinkingMode: 'low',
      );
      await cubit.selectSession(sessionA);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.selectedSession?.id, sessionA.id);

      await cubit.startNewChat(agent);
      await Future<void>.delayed(Duration.zero);

      final draft = cacheRepository.newConversationDraft(agent.id);
      expect(draft.providerId, 'provider-go');
      expect(draft.model, 'glm-5.2');
      expect(draft.thinkingMode, 'high', reason: "the open session's explicit value is a user choice");
      await cubit.close();
    });

    test('D2: New chat from an open session with NULL thinking carries null, never the route default', () async {
      final cubit = await buildCubit();
      cacheStore.setNewConversationDraft(
        agent.id,
        providerId: 'provider-go',
        model: 'deepseek-v4.1-flash',
        thinkingMode: 'low',
      );
      await cubit.selectSession(sessionB);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.selectedSession?.id, sessionB.id);

      await cubit.startNewChat(agent);
      await Future<void>.delayed(Duration.zero);

      final draft = cacheRepository.newConversationDraft(agent.id);
      expect(draft.providerId, 'provider-go');
      expect(draft.model, 'glm-5.2');
      expect(draft.thinkingMode, isNull, reason: 'the same route default resolves from null');
      await cubit.close();
    });
  });

  test('startNewChat never copies half a route from a provider-less cached session', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    // A cache-decoded session that lost its provider keeps model and thinking.
    final halfRouteSession = session.copyWith(
      model: 'deepseek-v4.1-flash',
      thinkingMode: 'low',
    );
    expect(halfRouteSession.modelProvider, isNull);
    final cacheStore = ConversationCacheStore();
    // The persisted draft holds no complete route of its own (a complete one
    // would win at startup, Task 122 D1), so the cached session seeds it.
    cacheStore.setNewConversationDraft(
      agent.id,
      text: 'keep my draft',
      model: 'stale-model',
      thinkingMode: 'stale-thinking',
    );
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    // Startup: nothing is selected yet and the last-selected session comes
    // from the persisted cache, decoded before the live session list lands.
    cacheStore.applySessionCreated(agent.id, halfRouteSession);
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: halfRouteSession.id,
      ),
    );
    expect(cacheRepository.lastSelectedSession(agent.id)?.model, 'deepseek-v4.1-flash');
    expect(cubit.state.selectedSession, isNull);

    await cubit.startNewChat(agent);
    await Future<void>.delayed(Duration.zero);

    final draft = cacheRepository.newConversationDraft(agent.id);
    expect(draft.text, 'keep my draft');
    expect(draft.providerId, isNull);
    expect(draft.model, isNull);
    expect(draft.thinkingMode, isNull);
    await cubit.close();
  });

  test('startNewChat restores the last selected session context per device', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final contextualSession = session.copyWith(
      workspaceId: 'workspace-a',
      modelProvider: 'provider-a',
      model: 'model-a',
      thinkingMode: 'deep',
    );
    final cacheStore = ConversationCacheStore();
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    cacheStore.applySessionCreated(agent.id, contextualSession);
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: contextualSession.id,
      ),
    );
    cacheStore.setNewConversationDraft(
      agent.id,
      text: 'keep my draft',
      permissionMode: 'fullAccess',
    );
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    cacheStore.applySessionCreated(agent.id, contextualSession);
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: contextualSession.id,
      ),
    );
    await cubit.selectSession(contextualSession);

    await cubit.startNewChat(agent);
    await Future<void>.delayed(Duration.zero);

    final draft = cacheRepository.newConversationDraft(agent.id);
    expect(draft.text, 'keep my draft');
    expect(draft.workspaceId, 'workspace-a');
    expect(draft.providerId, 'provider-a');
    expect(draft.model, 'model-a');
    expect(draft.thinkingMode, 'deep');
    expect(draft.permissionMode, isNull);
    expect(cacheRepository.snapshot.contexts[agent.id]?.lastSelectedSessionId, contextualSession.id);
    expect(
      cacheRepository.lastDestination(agent.id),
      ConversationDestination.newConversation(
        deviceId: agent.id,
        workspaceId: 'workspace-a',
      ),
    );
    expect(cubit.state.selectedSession, isNull);
    expect(client.beginNewSessionCalls, 1);

    // Applying the canonical route after the UI intent must not initialize the
    // same new-conversation presentation a second time.
    await cubit.startNewChat(agent, workspaceId: 'workspace-a');
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.selectedSession, isNull);
    expect(client.beginNewSessionCalls, 1);

    await cubit.close();
  });

  test('workspace New Session overrides only workspace and clears inherited permission', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final contextualSession = session.copyWith(
      workspaceId: 'workspace-a',
      modelProvider: 'provider-a',
      model: 'model-a',
      thinkingMode: 'deep',
    );
    final cacheStore = ConversationCacheStore();
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    cacheStore.applySessionCreated(agent.id, contextualSession);
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: contextualSession.id,
      ),
    );
    cacheStore.setNewConversationDraft(agent.id, permissionMode: 'fullAccess');
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    cacheStore.applySessionCreated(agent.id, contextualSession);
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: contextualSession.id,
      ),
    );
    await cubit.selectSession(contextualSession);

    await cubit.startNewChat(agent, workspaceId: 'workspace-b');

    final draft = cacheRepository.newConversationDraft(agent.id);
    expect(draft.workspaceId, 'workspace-b');
    expect(draft.providerId, 'provider-a');
    expect(draft.model, 'model-a');
    expect(draft.thinkingMode, 'deep');
    expect(draft.permissionMode, isNull);
    expect(
      cacheRepository.lastDestination(agent.id),
      ConversationDestination.newConversation(
        deviceId: agent.id,
        workspaceId: 'workspace-b',
      ),
    );

    await cubit.close();
  });

  test('E4: startNewChat syncs with history controller', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final historyCtrl = ConversationHistoryController();
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
    );
    await Future<void>.delayed(Duration.zero);

    // Select a session first
    await cubit.selectSession(session);
    expect(historyCtrl.snapshot.current?.sessionId, session.id);

    // Start new chat pushes to history
    await cubit.startNewChat(agent);
    expect(historyCtrl.snapshot.current?.isNewConversation, isTrue);
    expect(historyCtrl.snapshot.current?.deviceId, agent.id);
    expect(historyCtrl.snapshot.backStack.length, 1);
    expect(historyCtrl.snapshot.backStack.last.sessionId, session.id);

    await cubit.close();
  });

  test('resolveDeviceDestination is the single resolver for restore and device switch', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);

    // No persisted destination for this device: New Conversation.
    expect(
      cubit.resolveDeviceDestination(agent.id),
      ConversationDestination.newConversation(deviceId: agent.id),
    );

    // A persisted session destination is restored as typed, unchanged.
    final sessionDestination = ConversationDestination.session(
      deviceId: agent.id,
      sessionId: session.id,
    );
    cacheStore.recordLastDestination(sessionDestination);
    expect(cubit.resolveDeviceDestination(agent.id), sessionDestination);

    // A workspace-less New Conversation destination is restored as typed too.
    const newWithoutWorkspace = ConversationDestination.newConversation(deviceId: 'agent-1');
    cacheStore.recordLastDestination(newWithoutWorkspace);
    expect(cubit.resolveDeviceDestination(agent.id), newWithoutWorkspace);

    // The resolver delegates workspace validity to the typed restart source: a
    // preselection the section authoritatively reports as missing is dropped.
    cacheStore.recordLastDestination(
      const ConversationDestination.newConversation(
        deviceId: 'agent-1',
        workspaceId: 'workspace-a',
      ),
    );
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    expect(
      cubit.resolveDeviceDestination(agent.id),
      ConversationDestination.newConversation(deviceId: agent.id),
    );

    await cubit.close();
    cacheStore.dispose();
  });

  test('startNewChat returns the resolved destination including the restored workspace', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final contextualSession = Session(
      id: 'session-context',
      title: 'Context session',
      deviceId: agent.id,
      workspaceId: 'workspace-a',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final cacheStore = ConversationCacheStore();
    cacheStore.applyWorkspacesRefreshed(
      agent.id,
      const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
      generation: cacheStore.advanceWorkspacesGeneration(agent.id),
    );
    cacheStore.applySessionCreated(agent.id, contextualSession);
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    final historyCtrl = ConversationHistoryController();
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    // The construction refresh replaces the section projection from the
    // transport; re-publish the canonical workspace context before the intent.
    cacheStore
      ..applyWorkspacesRefreshed(
        agent.id,
        const [DeviceWorkspace(id: 'workspace-a', name: 'A', path: '/a')],
        generation: cacheStore.advanceWorkspacesGeneration(agent.id),
      )
      ..applySessionCreated(agent.id, contextualSession);
    await cubit.selectSession(contextualSession);

    const expected = ConversationDestination.newConversation(
      deviceId: 'agent-1',
      workspaceId: 'workspace-a',
    );
    final resolved = await cubit.startNewChat(agent);

    // The caller routes with this destination, so the resolved workspace is the
    // presented route instead of a workspace-less location.
    expect(resolved, expected);
    expect(historyCtrl.snapshot.current, expected);
    expect(cacheRepository.lastDestination(agent.id), expected);

    // Re-applying the resolved destination (the canonical route echo) must not
    // create a second destination or a second history entry.
    final repeated = await cubit.startNewChat(agent, workspaceId: resolved!.workspaceId);
    expect(repeated, expected);
    expect(historyCtrl.snapshot.current, expected);
    expect(historyCtrl.snapshot.backStack.length, 1);

    await cubit.close();
    cacheStore.dispose();
  });

  test('switchActiveDevice switches the cache context then records one typed navigation', () async {
    socket.setConnected(true);
    final deviceB = DeviceConfig(id: 'device-b', name: 'Device B', isOnline: true);
    final sessionB = Session(
      id: 'session-b',
      title: 'Session B',
      deviceId: deviceB.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    final deviceBClient = _FakeDeviceClient(
      config: deviceB,
      controller: socket,
      initialSessions: [sessionB],
    );
    agentCubit.registerClient(deviceB.id, deviceBClient);
    repository.seedAgents([agent, deviceB], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent, deviceB]));

    final cacheStore = ConversationCacheStore();
    cacheStore.applySessionCreated(agent.id, session);
    cacheStore.applySessionCreated(deviceB.id, sessionB);
    cacheStore.recordLastDestination(
      ConversationDestination.session(deviceId: agent.id, sessionId: session.id),
    );
    cacheStore.recordLastDestination(
      ConversationDestination.session(deviceId: deviceB.id, sessionId: sessionB.id),
    );
    cacheStore.setActiveDevice(agent.id);
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );

    final deviceASession = ConversationDestination.session(
      deviceId: agent.id,
      sessionId: session.id,
    );
    final historyCtrl = ConversationHistoryController()..setInitial(deviceASession);
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.selectedSession?.id, session.id);

    final deviceBSession = ConversationDestination.session(
      deviceId: deviceB.id,
      sessionId: sessionB.id,
    );
    final resolved = await cubit.switchActiveDevice(deviceB);

    // One typed navigation: cache context, active agent, selection, and history
    // current destination all describe the new device.
    expect(resolved, deviceBSession);
    expect(cacheRepository.activeDeviceId, deviceB.id);
    expect((agentCubit.state as DeviceActive).activeAgent.id, deviceB.id);
    expect(cubit.state.selectedSession?.deviceId, deviceB.id);
    expect(cubit.state.selectedSession?.id, sessionB.id);
    expect(historyCtrl.snapshot.current, deviceBSession);
    expect(historyCtrl.snapshot.backStack, [deviceASession]);

    // Back and Forward then move predictably across devices.
    expect(historyCtrl.goBack(), deviceASession);
    expect(historyCtrl.snapshot.forwardStack, [deviceBSession]);
    expect(historyCtrl.goForward(), deviceBSession);

    await cubit.close();
    deviceBClient.dispose();
    cacheStore.dispose();
  });

  test('E4: restart recovery: cache persists last selected session for HomeScreen restore', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );

    // Simulate last selected session being persisted
    cacheStore.recordLastDestination(
      ConversationDestination.session(
        deviceId: agent.id,
        sessionId: session.id,
      ),
    );

    final historyCtrl = ConversationHistoryController();
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      historyController: historyCtrl,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // Cache has the last selected session id; the session is loaded
    expect(cubit.state.agentSessions[agent.id]?.any((s) => s.id == session.id), isTrue);

    // Simulate HomeScreen restoring the session after restart
    final restoredSession = Session(
      id: session.id,
      title: 'Loading...',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await cubit.selectSession(restoredSession);
    expect(cubit.state.selectedSession?.id, session.id);
    expect(historyCtrl.snapshot.current?.sessionId, session.id);

    await cubit.close();
    cacheStore.dispose();
  });

  test('restart recovery keeps New Conversation selected with or without workspace', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    final destinations = [
      ConversationDestination.newConversation(deviceId: agent.id),
      ConversationDestination.newConversation(
        deviceId: agent.id,
        workspaceId: 'workspace-1',
      ),
    ];

    for (final destination in destinations) {
      final cacheStore = ConversationCacheStore();
      cacheStore.applySessionCreated(agent.id, session);
      cacheStore.recordLastDestination(
        ConversationDestination.session(
          deviceId: agent.id,
          sessionId: session.id,
        ),
      );
      cacheStore.recordLastDestination(destination);
      final cacheRepository = ConversationCacheRepository(
        cache: cacheStore,
        transport: conversationRepository,
      );
      final cubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
        conversationCacheRepository: cacheRepository,
      );

      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.selectedSession, isNull);
      expect(cacheRepository.lastDestination(agent.id), destination);
      expect(
        cacheRepository.snapshot.contexts[agent.id]?.lastSelectedSessionId,
        session.id,
      );

      await cubit.close();
      cacheStore.dispose();
    }
  });

  test('switching devices restores the new device last selected session in the sidebar', () async {
    socket.setConnected(true);

    // Two devices, each with its own session.
    final deviceA = agent;
    final deviceB = DeviceConfig(
      id: 'device-b',
      name: 'Device B',
      isOnline: true,
    );
    final sessionA = session; // belongs to deviceA
    final sessionB = Session(
      id: 'session-b',
      title: 'Session B',
      deviceId: deviceB.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    final cacheStore = ConversationCacheStore();
    cacheStore.applySessionCreated(deviceA.id, sessionA);
    cacheStore.applySessionCreated(deviceB.id, sessionB);
    // Both devices were previously viewing their own session.
    cacheStore.recordLastDestination(
      ConversationDestination.session(deviceId: deviceA.id, sessionId: sessionA.id),
    );
    cacheStore.recordLastDestination(
      ConversationDestination.session(deviceId: deviceB.id, sessionId: sessionB.id),
    );
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );

    // Start active on device A with session A selected.
    agentCubit.emitState(DeviceActive(activeAgent: deviceA, agents: [deviceA, deviceB]));
    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.selectedSession?.id, sessionA.id);
    expect(cubit.state.selectedSession?.deviceId, deviceA.id);

    // Switch the active device to B (cache active device follows).
    cacheRepository.selectDevice(deviceB.id);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // The selection must move to device B's own last session, not stay on A's.
    expect(cubit.state.selectedSession?.deviceId, deviceB.id);
    expect(cubit.state.selectedSession?.id, sessionB.id);

    await cubit.close();
    cacheStore.dispose();
  });

  test('applyThinkingMode updates and clears session projections synchronously', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionWithMode = Session(
      id: 'session-thinking',
      title: 'Thinking Session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      thinkingMode: 'low',
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);
    client.emitSessions([sessionWithMode]);
    await Future<void>.delayed(Duration.zero);
    await cubit.selectSession(sessionWithMode);

    cubit.applyThinkingMode(sessionWithMode.id, 'xhigh');
    expect(cubit.state.selectedSession?.thinkingMode, 'xhigh');
    expect(
      cubit.state.agentSessions[agent.id]?.firstWhere((s) => s.id == sessionWithMode.id).thinkingMode,
      'xhigh',
    );

    cubit.applyThinkingMode(sessionWithMode.id, null);
    expect(cubit.state.selectedSession?.thinkingMode, isNull);
    expect(
      cubit.state.agentSessions[agent.id]?.firstWhere((s) => s.id == sessionWithMode.id).thinkingMode,
      isNull,
    );

    await cubit.close();
  });

  test('session_preferences_updated global event updates session thinkingMode', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final sessionWithMode = Session(
      id: 'session-pref',
      title: 'Pref Session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      thinkingMode: 'low',
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);
    client.emitSessions([sessionWithMode]);
    await Future<void>.delayed(Duration.zero);
    await cubit.selectSession(sessionWithMode);

    cubit.handleGlobalSessionEventForTesting({
      'event': 'session_preferences_updated',
      'device_id': agent.id,
      'payload': {
        'session_id': sessionWithMode.id,
        'thinking_mode': 'high',
      },
    });

    expect(cubit.state.selectedSession?.thinkingMode, 'high');
    expect(
      cubit.state.agentSessions[agent.id]?.firstWhere((s) => s.id == sessionWithMode.id).thinkingMode,
      'high',
    );

    await cubit.close();
  });

  test('applySessionRoutePreferences updates model, provider, and thinkingMode synchronously', () async {
    socket.setConnected(true);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final testSession = Session(
      id: 'session-route-pref',
      title: 'Route Pref Session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      modelProvider: 'initial-provider',
      model: 'initial-model',
      thinkingMode: 'low',
    );

    final cubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    await Future<void>.delayed(Duration.zero);
    client.emitSessions([testSession]);
    await Future<void>.delayed(Duration.zero);
    await cubit.selectSession(testSession);

    cubit.applySessionRoutePreferences(
      testSession.id,
      providerId: 'opencode-go',
      model: 'kimi-k2.7-code',
      thinkingMode: 'high',
    );

    expect(cubit.state.selectedSession?.model, 'kimi-k2.7-code');
    expect(cubit.state.selectedSession?.modelProvider, 'opencode-go');
    expect(cubit.state.selectedSession?.thinkingMode, 'high');
    final storedInAgent = cubit.state.agentSessions[agent.id]?.firstWhere(
      (s) => s.id == testSession.id,
    );
    expect(storedInAgent?.model, 'kimi-k2.7-code');
    expect(storedInAgent?.modelProvider, 'opencode-go');
    expect(storedInAgent?.thinkingMode, 'high');

    await cubit.close();
  });
}

class _TestDeviceCubit extends DeviceCubit {
  _TestDeviceCubit({
    required super.socketService,
    required super.agentRepository,
    required super.agentClientRegistry,
  });

  void registerClient(String deviceId, DeviceClient client) {
    (agentClientRegistry as _FakeDeviceClientRegistry).registerClient(deviceId, client);
  }

  void emitState(DeviceState state) {
    emit(state);
  }
}

class _FakeDeviceClientRegistry implements IDeviceClientRegistry, ConversationClientRegistry {
  final Map<String, DeviceClient> _clientsByAgentId = {};

  void registerClient(String deviceId, DeviceClient client) {
    _clientsByAgentId[deviceId] = client;
  }

  bool contains(String deviceId) => _clientsByAgentId.containsKey(deviceId);

  @override
  DeviceClient getOrCreateClientForAgent(DeviceConfig config) {
    return _clientsByAgentId[config.id]!;
  }

  @override
  ConversationClient getOrCreateConversationClientForAgent(DeviceConfig config) {
    return getOrCreateClientForAgent(config) as ConversationClient;
  }

  @override
  void retainClientsFor(List<DeviceConfig> agents) {
    final liveAgentIds = agents.map((agent) => agent.id).toSet();
    _clientsByAgentId.removeWhere((id, _) => !liveAgentIds.contains(id));
  }

  @override
  void clear() {
    _clientsByAgentId.clear();
  }

  @override
  void dispose() {
    clear();
  }
}

class _FakeDeviceRepository implements IDeviceRepository {
  @override
  bool get isCloudInventoryPending => true;

  @override
  bool get isInventoryReady => true;

  @override
  bool get hasAuthoritativeInventory => true;

  final _agentsController = StreamController<List<DeviceConfig>>.broadcast();
  List<DeviceConfig> _agents = [];
  String? _activeAgentId;
  List<DeviceConfig>? postClearAgents;

  void seedAgents(List<DeviceConfig> agents, {String? activeAgentId}) {
    _agents = agents;
    _activeAgentId = activeAgentId;
  }

  @override
  List<DeviceConfig> get agents => _agents;

  @override
  Stream<List<DeviceConfig>> get onAgentsUpdate => _agentsController.stream;

  @override
  Future<void> init() async {}

  @override
  Future<List<DeviceConfig>> fetchAgents() async {
    _agentsController.add(_agents);
    return _agents;
  }

  @override
  DeviceConfig? getActiveAgent() {
    final activeAgentId = _activeAgentId;
    if (activeAgentId == null) return null;
    return _agents.where((agent) => agent.id == activeAgentId).firstOrNull;
  }

  @override
  String? getActiveAgentId() => _activeAgentId;

  @override
  Future<void> setActiveAgent(String? deviceId) async {
    _activeAgentId = deviceId;
  }

  @override
  void createAgent(String name, {String type = 'computer'}) {}

  @override
  Future<void> renameAgent(DeviceConfig device, String name) async {}

  @override
  void deleteAgent(String deviceId) {}

  @override
  Future<void> clearAgents() async {
    _agents = postClearAgents ?? [];
    _activeAgentId = null;
    _agentsController.add(_agents);
  }

  @override
  void dispose() {
    unawaited(_agentsController.close());
  }
}

class _FakeDeviceClient extends DeviceClient implements ConversationClient {
  @override
  final DeviceConfig config;

  @override
  final SanadSocketService controller;

  final List<Session> initialSessions;
  final List<CanonicalEvent> _currentMessages;
  final _eventsController = StreamController<Map<String, dynamic>>.broadcast();
  final _sessionsController = StreamController<List<Session>>.broadcast();
  final _sessionCreatedController = StreamController<Session>.broadcast();
  final _sessionUpdatedController = StreamController<Session>.broadcast();
  final _sessionDeletedController = StreamController<String>.broadcast();
  final _messagesController = StreamController<List<CanonicalEvent>>.broadcast();
  final _queuedMessagesController = StreamController<List<CanonicalEvent>>.broadcast();
  final _processingController = StreamController<DeviceProcessingSnapshot>.broadcast();
  final _pendingSuspendedController = StreamController<DeviceSuspendedRequest?>.broadcast();
  final _runtimeNoticeController = StreamController<RuntimeNotice?>.broadcast();
  final _attentionController = StreamController<Map<String, SessionAttentionState>>.broadcast();
  Map<String, SessionAttentionState> _currentAttentionStates = const {};

  int getSessionsCalls = 0;
  String? activatedSessionId;
  final List<String> loadedHistorySessionIds = [];
  final List<String> openedHistorySessionIds = [];
  final List<String> loadedOlderHistorySessionIds = [];
  bool historyHasMoreValue = false;
  String? historyNextCursorValue;
  Completer<List<CanonicalEvent>>? olderHistoryCompleter;
  Object? olderHistoryError;
  final List<String> deletedSessionIds = [];
  int beginNewSessionCalls = 0;
  DeviceProcessingSnapshot _processingSnapshot = const DeviceProcessingSnapshot();
  DeviceSuspendedRequest? _pendingSuspendedRequest;
  TurnReplayResult replayResult = const TurnReplayResult(
    outcome: 'accepted',
    safety: TurnReplaySafety.safe,
    requiresConfirmation: false,
  );

  _FakeDeviceClient({
    required this.config,
    required this.controller,
    required this.initialSessions,
    List<CanonicalEvent> initialMessages = const [],
  }) : _currentMessages = List<CanonicalEvent>.from(initialMessages);

  @override
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  @override
  bool get isConnected => controller.isConnected;

  @override
  void sendCommand({
    required String command,
    Map<String, dynamic>? payload,
  }) {}

  @override
  Future<Map<String, dynamic>?> request({
    required String command,
    required Map<String, dynamic> payload,
    required String requestId,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    return null;
  }

  @override
  Stream<List<Session>> get sessions => _sessionsController.stream;

  @override
  Stream<Session> get sessionCreated => _sessionCreatedController.stream;

  @override
  Stream<List<CanonicalEvent>> get messages => _messagesController.stream;

  @override
  Stream<List<CanonicalEvent>> get queuedMessages => _queuedMessagesController.stream;

  @override
  Stream<DeviceProcessingSnapshot> get processing => _processingController.stream;

  @override
  Stream<DeviceSuspendedRequest?> get pendingSuspendedRequest => _pendingSuspendedController.stream;

  @override
  Stream<RuntimeNotice?> get runtimeNotice => _runtimeNoticeController.stream;

  @override
  Stream<StopDraftRecovery> get stopRecoveries => const Stream.empty();

  @override
  Stream<PendingSteerSendNowResult> get pendingSteerSendNowResults => const Stream.empty();

  @override
  Stream<Map<String, SessionAttentionState>> get attentionStates => _attentionController.stream;

  @override
  Stream<Map<String, SessionRouteSnapshot>> get routeSnapshots => const Stream.empty();

  @override
  List<CanonicalEvent> get currentMessages => List.unmodifiable(_currentMessages);

  @override
  List<CanonicalEvent> get currentQueuedMessages => const [];

  @override
  bool get isProcessing => _processingSnapshot.isProcessing;

  @override
  bool get isCurrentConversationProcessing => false;

  @override
  DeviceSuspendedRequest? get currentPendingSuspendedRequest => _pendingSuspendedRequest;

  @override
  RuntimeNotice? get currentRuntimeNotice => null;

  @override
  Map<String, SessionAttentionState> get currentAttentionStates => _currentAttentionStates;

  @override
  void invalidatePendingSnapshots() {}

  @override
  Map<String, SessionRouteSnapshot> get currentRouteSnapshots => const {};

  void emitAttention(Map<String, SessionAttentionState> attention) {
    _currentAttentionStates = Map.unmodifiable(attention);
    _attentionController.add(_currentAttentionStates);
  }

  @override
  bool isSessionProcessing(String? sessionId) => _processingSnapshot.isSessionProcessing(sessionId);

  @override
  void activateSession(String sessionId) {
    activatedSessionId = sessionId;
  }

  @override
  void beginNewSession() {
    beginNewSessionCalls += 1;
    _currentMessages.clear();
    _messagesController.add(currentMessages);
  }

  @override
  Future<String?> sendMessage(
    String message, {
    String? sessionId,
    String? workspaceId,
    String? context,
    String? providerId,
    String? model,
    String? thinkingMode,
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
  }) async => 'test-request';

  @override
  Future<void> steerMessage(
    String message, {
    required String requestId,
    required String sessionId,
  }) async {}

  @override
  Future<String?> deleteQueuedMessage({required String requestId, required String sessionId, String? commandRequestId, String? recoveryOwnerToken}) async => null;

  @override
  Future<String?> cancelPendingSteer({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) async => null;

  @override
  Future<String?> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) async => null;

  @override
  Future<String?> requestToolBackground({
    required String sessionId,
    required String toolCallId,
  }) async => null;

  @override
  Future<String?> cancelToolCall({
    required String sessionId,
    required String toolCallId,
  }) async => null;

  @override
  Future<String?> stop({
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  }) async => requestId;

  @override
  Future<String?> claimStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  }) async => commandRequestId ?? 'claim-$stopRequestId';

  @override
  Future<bool> acknowledgeStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  }) async => true;

  @override
  Stream<StopRecoveryHistorySnapshot> get stopRecoveryHistory => const Stream<StopRecoveryHistorySnapshot>.empty();

  @override
  Future<TurnReplayResult> replayTurn({
    required String sessionId,
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message,
    String? providerInstanceId,
    String? modelId,
    String? thinkingMode,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) async => replayResult;

  @override
  Future<SessionForkResult> forkSession({
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) async => const SessionForkResult(outcome: 'accepted');

  @override
  Future<void> compactSession({
    required String sessionId,
  }) async {}

  @override
  Future<void> retryRuntimeNotice({
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  }) async {}

  @override
  Future<void> continueWithProvider({
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  }) async {}

  @override
  Future<void> updateSessionPreferences({
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  }) async {}

  @override
  Future<SessionSearchPage> searchSessions({
    required String query,
    int limit = 20,
    String? cursor,
  }) async => const SessionSearchPage(hits: [], hasMore: false);

  @override
  Future<SessionQueryResult> getSessions({SessionQueryRequest? query}) async {
    if (!controller.isConnected) {
      return SessionQueryResult(sessions: initialSessions, hasMore: false);
    }
    getSessionsCalls += 1;
    _sessionsController.add(List<Session>.from(initialSessions));
    return SessionQueryResult(sessions: initialSessions, hasMore: false);
  }

  @override
  Future<SessionQueryResult> refreshSessions({SessionQueryRequest? query}) async {
    return getSessions(query: query);
  }

  void emitSessions(List<Session> sessions) {
    _sessionsController.add(List<Session>.from(sessions));
  }

  Completer<List<CanonicalEvent>>? historyCompleter;

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    final completer = historyCompleter;
    if (completer != null) return completer.future;
    return const [];
  }

  @override
  Future<void> querySessionHistory(String sessionId) async {}

  @override
  Future<List<CanonicalEvent>> loadOlderSessionHistory(String sessionId) async {
    loadedOlderHistorySessionIds.add(sessionId);
    final error = olderHistoryError;
    if (error != null) throw error;
    final completer = olderHistoryCompleter;
    if (completer != null) return completer.future;
    return _currentMessages;
  }

  @override
  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) => loadSessionHistory(sessionId);

  @override
  Future<List<CanonicalEvent>> openSessionHistory(String sessionId) {
    openedHistorySessionIds.add(sessionId);
    return loadSessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) {
    openedHistorySessionIds.add(sessionId);
    return loadAnchoredSessionHistory(sessionId, anchorEventId);
  }

  @override
  Future<void> reportConversationOpened(String sessionId) async {}

  @override
  void reportNotificationDeviceUsed({bool announceOnly = false}) {}

  @override
  void reportNotificationVisibilityAnswer({
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) {}

  @override
  void reportNotificationItemSeen({
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) {}

  @override
  Future<List<CanonicalEvent>> loadNewerSessionHistory(String sessionId) async {
    return _currentMessages;
  }

  @override
  bool get historyHasMore => historyHasMoreValue;

  @override
  String? get historyNextCursor => historyNextCursorValue;

  @override
  bool get historyHasNewer => false;

  @override
  String? get historyNextNewerCursor => null;

  @override
  Future<Session> createSession({
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<List<DeviceWorkspace>> getWorkspaces() async {
    getWorkspacesCalls += 1;
    final error = workspacesError;
    if (error != null) throw error;
    return const [];
  }

  int getWorkspacesCalls = 0;
  Object? workspacesError;

  @override
  Future<List<SlashCommandEntry>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) async {
    return const [];
  }

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({
    String? workspaceId,
    String? path,
  }) async {
    return const WorkspaceTreeSnapshot(
      workspaceId: '/repo',
      rootPath: '/repo',
      path: '/repo',
      parentPath: null,
      entries: [],
      truncated: false,
    );
  }

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) async {
    return WorkspaceFileContent.unsupported(path);
  }

  @override
  Future<DeviceWorkspace> createWorkspace({
    String? path,
    String? name,
    String? description,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<DeviceWorkspace> renameWorkspace({
    required String workspaceId,
    required String displayName,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> removeWorkspace({required String workspaceId}) async {
    throw UnimplementedError();
  }

  @override
  Future<DeviceWorkspace> relocateWorkspace({
    required String workspaceId,
    required String newPath,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> createFolder({
    required String parentPath,
    required String name,
  }) async {}

  @override
  Future<void> renameFolder({required String path, required String newName}) async {}

  @override
  Future<void> deleteFolder({required String path}) async {}

  /// When true, answering a waiting request fails as an unreachable Agent
  /// does, before the fake clears or re-emits anything.
  bool failSuspendedResponses = false;
  final List<SuspendedRequestResponse> suspendedResponses = [];
  Completer<void>? suspendedResponseGate;

  @override
  Future<void> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) async {
    suspendedResponses.add(response);
    final gate = suspendedResponseGate;
    if (gate != null) await gate.future;
    if (failSuspendedResponses) {
      throw StateError('The Agent is not reachable; the response was not sent.');
    }
    _pendingSuspendedRequest = response.allow ? null : _pendingSuspendedRequest;
    _pendingSuspendedController.add(_pendingSuspendedRequest);
  }

  @override
  Future<void> updateSessionTitle(String sessionId, String title) async {}

  @override
  Future<void> deleteSession(String sessionId) async {
    deletedSessionIds.add(sessionId);
  }

  void emitSessionCreated(Session session) {
    _sessionCreatedController.add(session);
  }

  void emitProcessing(DeviceProcessingSnapshot snapshot) {
    _processingSnapshot = snapshot;
    _processingController.add(snapshot);
  }

  @override
  Future<WorkspacePolicy> getWorkspacePolicy(String workspacePath) async {
    return const WorkspacePolicy();
  }

  @override
  Future<WorkspacePolicy> setWorkspacePermissionMode({
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  }) async {
    return const WorkspacePolicy();
  }

  @override
  Stream<WorkspacePolicy> watchWorkspacePolicy(String workspaceId) {
    return const Stream.empty();
  }

  @override
  void dispose() {
    unawaited(_eventsController.close());
    unawaited(_sessionsController.close());
    unawaited(_sessionCreatedController.close());
    unawaited(_sessionUpdatedController.close());
    unawaited(_sessionDeletedController.close());
    unawaited(_messagesController.close());
    unawaited(_queuedMessagesController.close());
    unawaited(_processingController.close());
    unawaited(_pendingSuspendedController.close());
    unawaited(_runtimeNoticeController.close());
  }
}

class _FakeFailingClient extends _FakeDeviceClient {
  _FakeFailingClient({
    required super.config,
    required super.controller,
    required super.initialSessions,
  });

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    throw Exception('History load failed');
  }
}

class _FakeFailOnceClient extends _FakeDeviceClient {
  bool _shouldFail = true;

  _FakeFailOnceClient({
    required super.config,
    required super.controller,
    required super.initialSessions,
  });

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    if (_shouldFail) {
      _shouldFail = false;
      throw Exception('History load failed once');
    }
    return const [];
  }
}

class _FakeDelayedClient extends _FakeDeviceClient {
  Duration historyDelay;
  final _historyCompleter = Completer<void>();

  _FakeDelayedClient({
    required super.config,
    required super.controller,
    required super.initialSessions,
    this.historyDelay = const Duration(milliseconds: 500),
  });

  void completeHistory() {
    if (!_historyCompleter.isCompleted) {
      _historyCompleter.complete();
    }
  }

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    await Future<void>.delayed(historyDelay);
    await _historyCompleter.future;
    return const [];
  }
}

class _OwnerFlowCoordinator extends Fake implements DeviceConnectionCoordinator {
  final changesController = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => changesController.stream;

  @override
  bool isTransportReadyForAgent(DeviceConfig agent) => true;
}

class _OwnerFlowCapabilities extends Fake implements DeviceCapabilitiesStore {
  final controller = StreamController<Map<String, Capability>>.broadcast();

  @override
  Map<String, Capability> get capabilitiesByAgentId => const {};

  @override
  Capability getForAgent(String deviceId) =>
      const Capability(supportsNotificationPolicy: true);

  @override
  Future<Capability> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async =>
      const Capability(supportsNotificationPolicy: true);

  @override
  Stream<Map<String, Capability>> get onUpdate => controller.stream;
}

class _FakeControlledClient extends _FakeDeviceClient {
  final _historyCompleter = Completer<void>();

  _FakeControlledClient({
    required super.config,
    required super.controller,
    required super.initialSessions,
  });

  void completeHistory() {
    if (!_historyCompleter.isCompleted) {
      _historyCompleter.complete();
    }
  }

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    await _historyCompleter.future;
    return const [];
  }
}
