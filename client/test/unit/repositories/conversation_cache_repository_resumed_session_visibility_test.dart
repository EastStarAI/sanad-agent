import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_message_submission_coordinator.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

/// Real fake-socket -> SessionCubit -> ConversationCacheRepository path for the
/// resumed-session visibility defect (12-19).
///
/// A live `user_message` for a session absent from every loaded section must
/// revalidate the device's loaded and expanded sections with bounded first
/// pages, coalescing bursts per section (one in flight plus one trailing read)
/// while preserving the plan 548 / #522 / #548 request-count laws.
void main() {
  const deviceId = 'agent-remote-1';
  const workspaceId = 'ws-1';
  const workspaceTwoId = 'ws-2';

  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late DeviceCapabilitiesStore capabilitiesStore;
  late ConversationClientRegistryImpl registry;
  late ConversationCacheStore store;
  late ConversationCacheRepository repository;
  late SocketConversationRepository transport;
  late Set<String> answered;
  late FakeDeviceRepository deviceRepository;
  late FakeDeviceClientRegistry deviceClientRegistry;
  late TestDeviceCubit agentCubit;
  late SessionCubit sessionCubit;

  final device = DeviceConfig(
    id: deviceId,
    name: 'Remote',
    hardwareId: 'remote-device',
    isOnline: true,
  );

  late List<String> workspaceIds;
  late Map<String, List<String>> workspaceSessions;
  late List<String> unscopedSessionIds;
  late bool workspaceHasMore;
  late String? workspaceNextCursor;
  late bool unscopedHasMore;
  late String? unscopedNextCursor;

  setUp(() {
    cloudSocket = FakeSanadSocketService(hardwareId: 'device-1')..setConnected(true);
    localSocket = FakeSanadSocketService(hardwareId: 'device-1');
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'device-1',
    );
    capabilitiesStore = DeviceCapabilitiesStore(coordinator);
    registry = ConversationClientRegistryImpl(coordinator, capabilitiesStore);
    store = ConversationCacheStore();
    transport = SocketConversationRepository(registry);
    repository = ConversationCacheRepository(
      cache: store,
      transport: transport,
      debounceDuration: const Duration(milliseconds: 500),
    );
    answered = <String>{};
    deviceRepository = FakeDeviceRepository();
    deviceClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: cloudSocket,
      agentRepository: deviceRepository,
      agentClientRegistry: deviceClientRegistry,
    );
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: cloudSocket,
      conversationRepository: transport,
      conversationCacheRepository: repository,
    );
    workspaceIds = [workspaceId];
    workspaceSessions = {
      workspaceId: [for (var index = 0; index < 6; index++) 'scoped-${index + 1}'],
    };
    unscopedSessionIds = ['unscoped-1'];
    workspaceHasMore = false;
    workspaceNextCursor = null;
    unscopedHasMore = false;
    unscopedNextCursor = null;
  });

  tearDown(() async {
    await sessionCubit.close();
    repository.dispose();
    registry.dispose();
    capabilitiesStore.dispose();
    coordinator.dispose();
    store.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
    await agentCubit.close();
    deviceRepository.dispose();
    deviceClientRegistry.dispose();
    await pumpEventQueue();
  });

  String stampFor(int index) {
    final day = (28 - index).clamp(1, 31).toString().padLeft(2, '0');
    return '2026-12-${day}T00:00:00Z';
  }

  Map<String, dynamic> sessionJson(String id, {String? workspaceId, required String stamp}) => {
    'session_id': id,
    'title': id,
    'created_at': stamp,
    'updated_at': stamp,
    'last_user_message_at': stamp,
    if (workspaceId != null) 'workspace_id': workspaceId,
  };

  Map<String, dynamic> sessionsBody({
    required List<String> ids,
    String? workspaceId,
    bool hasMore = false,
    String? nextCursor,
  }) => {
    'sessions': [
      for (var index = 0; index < ids.length; index++)
        sessionJson(ids[index], workspaceId: workspaceId, stamp: stampFor(index)),
    ],
    'has_more': hasMore,
    if (nextCursor != null) 'next_cursor': nextCursor,
  };

  List<Map<String, dynamic>> pendingCommands(String command) => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == command)
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload
            when !answered.contains(payload['request_id']))
          payload,
  ];

  void reply(Map<String, dynamic> request, String event, Map<String, dynamic> body) {
    final requestId = request['request_id'] as String;
    answered.add(requestId);
    cloudSocket.eventRouter.routeEvent({
      'device_id': deviceId,
      'event': event,
      'payload': {'request_id': requestId, ...body},
    });
  }

  List<Map<String, dynamic>> sectionRequests({String? workspaceId, bool unscopedOnly = false}) => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == 'get_sessions')
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload
            when payload['limit'] == 6 &&
                payload['cursor'] == null &&
                (unscopedOnly
                    ? payload['workspace_id'] == null && payload['unscoped_only'] == true
                    : payload['workspace_id'] == workspaceId))
          payload,
  ];

  List<Map<String, dynamic>> workspaceSectionRequests([String id = workspaceId]) =>
      sectionRequests(workspaceId: id);

  List<Map<String, dynamic>> unscopedSectionRequests() => sectionRequests(unscopedOnly: true);

  List<String> workspaceRowIds([String id = workspaceId]) => repository
      .sidebarSnapshotFor(deviceId)!
      .conversationGroups
      .firstWhere((group) => group.workspaceId == id)
      .sessions
      .map((session) => session.id)
      .toList();

  List<String> unscopedRowIds() => repository
      .sidebarSnapshotFor(deviceId)!
      .conversationGroups
      .firstWhere((group) => group.isUnscoped)
      .sessions
      .map((session) => session.id)
      .toList();

  Map<String, dynamic> workspaceListBody() => {
    'workspaces': [
      for (final id in workspaceIds) {'id': id, 'name': id, 'path': '/w/$id'},
    ],
  };

  Future<void> answerEveryPending() async {
    for (var round = 0; round < 5; round++) {
      var acted = false;
      for (final request in pendingCommands('list_workspaces').toList()) {
        reply(request, 'workspaces_list', workspaceListBody());
        acted = true;
      }
      await pumpEventQueue();
      for (final request in pendingCommands('get_sessions').toList()) {
        final workspace = request['workspace_id'] as String?;
        if (workspace != null) {
          reply(
            request,
            'sessions_list',
            sessionsBody(
              ids: workspaceSessions[workspace] ?? const [],
              workspaceId: workspace,
              hasMore: workspaceHasMore,
              nextCursor: workspaceNextCursor,
            ),
          );
        } else if (request['unscoped_only'] == true) {
          reply(
            request,
            'sessions_list',
            sessionsBody(
              ids: unscopedSessionIds,
              hasMore: unscopedHasMore,
              nextCursor: unscopedNextCursor,
            ),
          );
        } else {
          reply(request, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
        }
        acted = true;
      }
      await pumpEventQueue();
      if (!acted) break;
    }
  }

  Future<void> loadReadySidebar() async {
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));
    await pumpEventQueue();
    await answerEveryPending();
    await pumpEventQueue();
    final context = store.snapshot.contexts[deviceId]!;
    expect(context.unscopedConversations.state, ConversationResourceState.ready);
    expect(context.workspaceConversationPages[workspaceId]!.state, ConversationResourceState.ready);
    expect(repository.sidebarSnapshotFor(deviceId), isNotNull);
    cloudSocket.clearCaptured();
    await pumpEventQueue();
  }

  Future<Map<String, dynamic>> startHeldWorkspaceRefresh() async {
    unawaited(repository.refreshWorkspaceConversations(device, workspaceId, force: true));
    await pumpEventQueue();
    return workspaceSectionRequests().last;
  }

  void emitUserMessage(
    String sessionId, {
    required String requestId,
    String receivedAt = '2026-12-29T00:00:00Z',
  }) {
    cloudSocket.debugEmitEvent(
      {
        'device_id': deviceId,
        'event': 'user_message',
        'payload': {
          'session_id': sessionId,
          'request_id': requestId,
          'timestamp': receivedAt,
          'metadata': {'received_at': receivedAt},
        },
      },
      route: true,
    );
  }

  void emitExecutionState(
    String sessionId, {
    String state = 'running',
    int revision = 1,
  }) {
    cloudSocket.debugEmitEvent(
      {
        'device_id': deviceId,
        'event': 'session.execution_state_changed',
        'payload': {
          'session_id': sessionId,
          'state': state,
          'work_item_id': state == 'idle' ? null : 'work-$sessionId',
          'request_id': state == 'idle' ? null : 'exec-request-$sessionId',
          'revision': revision,
          'updated_at': '2026-12-29T00:00:00Z',
        },
      },
      route: true,
    );
  }

  test('an unknown-session live user_message revalidates each loaded expanded section once and shows the running row', () async {
    await loadReadySidebar();

    emitExecutionState('old-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);

    emitUserMessage('old-1', requestId: 'req-old-1');
    await pumpEventQueue();

    final workspaceRequests = workspaceSectionRequests();
    final unscopedRequests = unscopedSectionRequests();
    expect(workspaceRequests, hasLength(1));
    expect(unscopedRequests, hasLength(1));
    expect(workspaceRequests.single['limit'], 6);
    expect(workspaceRequests.single['cursor'], isNull);
    expect(unscopedRequests.single['limit'], 6);
    expect(unscopedRequests.single['cursor'], isNull);
    expect(unscopedRequests.single['unscoped_only'], true);
    expect(workspaceRowIds(), isNot(contains('old-1')));

    reply(
      workspaceRequests.single,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    reply(unscopedRequests.single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    expect(workspaceRowIds().first, 'old-1');
    final attention = sessionCubit.state.attentionStateFor(deviceId, 'old-1');
    expect(attention?.executionSnapshot.state, SessionExecutionState.running);
    expect(attention?.visualState, SessionAttentionVisualState.runningOrResuming);
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
  });

  test('a burst of unknown-session events issues no parallel request and exactly one trailing read per section', () async {
    await loadReadySidebar();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    final firstWorkspace = workspaceSectionRequests().single;
    final firstUnscoped = unscopedSectionRequests().single;

    emitUserMessage('old-2', requestId: 'req-2');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));

    // The first authoritative reply contains old-1 but not the later old-2.
    reply(
      firstWorkspace,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    reply(firstUnscoped, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    final workspaceRequests = workspaceSectionRequests();
    final unscopedRequests = unscopedSectionRequests();
    expect(workspaceRequests, hasLength(2));
    expect(unscopedRequests, hasLength(2));
    expect(workspaceRequests.last['request_id'], isNot(firstWorkspace['request_id']));
    expect(workspaceRequests.last['cursor'], isNull);
    expect(unscopedRequests.last['cursor'], isNull);
    expect(workspaceRequests.last['limit'], 6);
    expect(unscopedRequests.last['limit'], 6);

    reply(
      workspaceRequests.last,
      'sessions_list',
      sessionsBody(
        ids: ['old-2', 'old-1', ...workspaceSessions[workspaceId]!.take(4)],
        workspaceId: workspaceId,
      ),
    );
    reply(unscopedRequests.last, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    expect(workspaceRowIds().first, 'old-2');
    expect(workspaceRowIds().sublist(0, 2), ['old-2', 'old-1']);
    expect(workspaceSectionRequests(), hasLength(2));
    expect(unscopedSectionRequests(), hasLength(2));
  });

  test('a second event after completion inside the production debounce window still revalidates', () async {
    await loadReadySidebar();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
    reply(
      workspaceSectionRequests().single,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
    expect(workspaceRowIds().first, 'old-1');

    emitUserMessage('old-2', requestId: 'req-2');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(2));
    expect(unscopedSectionRequests(), hasLength(2));
  });

  test('a pre-existing in-flight section refresh gets one trailing first page after release', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1), reason: 'the pre-existing refresh is still in flight');
    expect(unscopedSectionRequests(), hasLength(1));
    final unscopedRequest = unscopedSectionRequests().single;
    reply(unscopedRequest, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(2));
    final trailing = workspaceSectionRequests().last;
    expect(trailing['cursor'], isNull);
    expect(trailing['limit'], 6);

    reply(
      trailing,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceRowIds().first, 'old-1');
    expect(workspaceSectionRequests(), hasLength(2));
  });

  test('an in-flight explicit Load more is serialized without a new cursor fetch', () async {
    workspaceHasMore = true;
    workspaceNextCursor = 'cursor-1';
    await loadReadySidebar();

    final loadMore = repository.loadMore(device, workspaceId: workspaceId);
    await pumpEventQueue();
    final loadMoreRequest = pendingCommands('get_sessions').single;
    expect(loadMoreRequest['cursor'], 'cursor-1');
    expect(loadMoreRequest['limit'], 10);

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty, reason: 'a first-page refresh must wait for the Load more slot');
    expect(unscopedSectionRequests(), hasLength(1));
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    reply(
      loadMoreRequest,
      'sessions_list',
      sessionsBody(ids: ['scoped-7'], workspaceId: workspaceId, hasMore: false),
    );
    await loadMore;
    await pumpEventQueue();

    expect(workspaceSectionRequests(), hasLength(1));
    final trailing = workspaceSectionRequests().single;
    expect(trailing['cursor'], isNull);
    expect(trailing['limit'], 6);
    expect(
      pendingCommands('get_sessions').where((payload) => payload['cursor'] != null),
      isEmpty,
      reason: 'this trigger never introduces a cursor fetch',
    );

    reply(
      trailing,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceRowIds().first, 'old-1');
    expect(workspaceSectionRequests(), hasLength(1));
  });

  test('a reconnect during unscoped Load more waits for the cursor slot and admits one trailing first page', () async {
    unscopedHasMore = true;
    unscopedNextCursor = 'unscoped-cursor-1';
    await loadReadySidebar();
    repository.setWorkspaceExpansion(deviceId, workspaceId, false);
    await pumpEventQueue();

    final loadMore = repository.loadMore(device, workspaceId: null);
    await pumpEventQueue();
    final cursorRequest = pendingCommands(
      'get_sessions',
    ).singleWhere((payload) => payload['cursor'] == 'unscoped-cursor-1');
    expect(cursorRequest['limit'], 10);
    expect(unscopedSectionRequests(), isEmpty);

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(unscopedSectionRequests(), isEmpty, reason: 'Load more holds the unscoped slot');
    expect(workspaceSectionRequests(), isEmpty);

    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(
      unscopedSectionRequests(),
      isEmpty,
      reason: 'the proven-ready reconnect must not start a parallel first page ahead of held Load more',
    );
    // The reconnect's own default list request is not a section read.
    for (final legacy in pendingCommands(
      'get_sessions',
    ).where((payload) => payload['limit'] == 100).toList()) {
      reply(legacy, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    }
    await pumpEventQueue();

    reply(cursorRequest, 'sessions_list', sessionsBody(ids: ['unscoped-2'], hasMore: false));
    await loadMore;
    await pumpEventQueue();

    final trailing = unscopedSectionRequests();
    expect(trailing, hasLength(1));
    expect(trailing.single['cursor'], isNull);
    expect(trailing.single['limit'], 6);
    expect(trailing.single['unscoped_only'], true);

    reply(trailing.single, 'sessions_list', sessionsBody(ids: ['old-1', 'unscoped-1'], hasMore: false));
    await pumpEventQueue();
    expect(unscopedRowIds().first, 'old-1');
    expect(unscopedSectionRequests(), hasLength(1));
    expect(
      cloudSocket.capturedCommands.where((entry) {
        if (entry['command'] != 'get_sessions') return false;
        return (entry['payload'] as Map)['cursor'] == 'unscoped-cursor-1';
      }),
      hasLength(1),
    );
  });

  test('collapse or device switch before drain issues no request for the hidden section', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    repository.setWorkspaceExpansion(deviceId, workspaceId, false);
    await pumpEventQueue();
    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(workspaceRowIds(), isNot(contains('old-1')));

    // Device switch before any pending drain must not transfer the hidden
    // device's intent to the newly selected device or fetch for the hidden sidebar.
    final secondHeldRefresh = await startHeldWorkspaceRefresh();
    repository.setWorkspaceExpansion(deviceId, workspaceId, true);
    await pumpEventQueue();
    emitUserMessage('old-2', requestId: 'req-2');
    await pumpEventQueue();
    reply(unscopedSectionRequests().last, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    repository.selectDevice('device-b');
    await pumpEventQueue();
    reply(
      secondHeldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(2), reason: 'the second held refresh only');
    expect(
      cloudSocket.capturedCommands.where(
        (entry) => entry['device_id'] != null && entry['device_id'] != deviceId,
      ),
      isEmpty,
    );

    emitUserMessage('old-3', requestId: 'req-3');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(2));
    expect(unscopedSectionRequests(), hasLength(2));
  });

  test('collapsed and not-loaded sections are not requested by the trigger', () async {
    workspaceIds = [workspaceId, workspaceTwoId];
    workspaceSessions[workspaceTwoId] = ['two-1'];
    repository.setWorkspaceExpansion(deviceId, workspaceTwoId, false);
    await loadReadySidebar();
    expect(store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceTwoId], isNull);

    repository.setWorkspaceExpansion(deviceId, workspaceId, false);
    await pumpEventQueue();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(workspaceSectionRequests(workspaceTwoId), isEmpty);
    expect(unscopedSectionRequests(), hasLength(1));
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
  });

  test('a first-load loading section with no prior page is not armed by the trigger', () async {
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));
    await pumpEventQueue();
    for (final request in pendingCommands('list_workspaces').toList()) {
      reply(request, 'workspaces_list', workspaceListBody());
    }
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
    final context = store.snapshot.contexts[deviceId]!;
    expect(context.workspaceConversationPages[workspaceId]!.state, ConversationResourceState.loading);
    expect(context.unscopedConversations.state, ConversationResourceState.loading);

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));

    reply(
      workspaceSectionRequests().single,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
    expect(workspaceRowIds(), isNot(contains('old-1')));
  });

  test('disconnect to ready with pending work satisfies the intent once', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1), reason: 'blocked by disconnect; pending intent retained');

    cloudSocket.setConnected(true);
    await pumpEventQueue();
    final resumedRequests = workspaceSectionRequests();
    expect(resumedRequests, hasLength(2));
    final resumed = resumedRequests.last;
    expect(resumed['cursor'], isNull);
    expect(resumed['limit'], 6);
    reply(
      resumed,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    await answerEveryPending();
    expect(workspaceRowIds().first, 'old-1');
    expect(workspaceSectionRequests(), hasLength(2));
  });

  test('device Offline while the socket stays connected keeps pending intent without reinstalling stale config', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(unscopedSectionRequests(), hasLength(1));
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));

    // The device goes Offline while its cloud socket stays connected, and the
    // registry receives the Offline config before the held section settles.
    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    expect(transport.isDeviceReadyForRefresh(device), isFalse);

    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1), reason: 'the pending drain must retain intent while Offline');
    expect(workspaceRowIds(), isNot(contains('old-1')));

    // Online re-announce drains the retained intent exactly once.
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();
    final resumedRequests = workspaceSectionRequests();
    expect(resumedRequests, hasLength(2));
    reply(
      resumedRequests.last,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    await answerEveryPending();
    expect(workspaceRowIds().first, 'old-1');
    expect(workspaceSectionRequests(), hasLength(2));
  });

  test('a reconnect without pending intent keeps existing resync counts', () async {
    await loadReadySidebar();

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(unscopedSectionRequests(), hasLength(1));
    expect(workspaceSectionRequests(), isEmpty);
    await answerEveryPending();
  });

  test('a functional failure settles to staleError with retry and no request loop', () async {
    await loadReadySidebar();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    final workspaceRequest = workspaceSectionRequests().single;
    final unscopedRequest = unscopedSectionRequests().single;

    reply(workspaceRequest, 'error', {'code': 'internal', 'message': 'section failed'});
    reply(unscopedRequest, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    final page = store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceId]!;
    expect(page.state, ConversationResourceState.staleError);
    expect(page.lastError, isNotNull);
    expect(workspaceRowIds(), workspaceSessions[workspaceId]);
    expect(workspaceSectionRequests(), hasLength(1));

    final retry = repository.refreshWorkspaceConversations(device, workspaceId, force: true);
    await pumpEventQueue();
    final retryRequest = workspaceSectionRequests().last;
    reply(
      retryRequest,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    await retry;
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceId]!.state,
      ConversationResourceState.ready,
    );
    expect(workspaceRowIds().first, 'old-1');
  });

  test('known-session, pending-steer, and local-echo acceptances issue zero requests while applying local updates', () async {
    await loadReadySidebar();

    emitUserMessage('scoped-3', requestId: 'req-known', receivedAt: '2026-12-30T00:00:00Z');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
    expect(workspaceRowIds().first, 'scoped-3');
    expect(
      repository
          .sidebarSnapshotFor(deviceId)!
          .conversationGroups
          .firstWhere((group) => group.workspaceId == workspaceId)
          .sessions
          .first
          .lastMessageAt,
      DateTime.utc(2026, 12, 30),
    );

    // A loaded collapsed section still applies locally without a request.
    repository.setWorkspaceExpansion(deviceId, workspaceId, false);
    emitUserMessage('scoped-4', requestId: 'req-collapsed', receivedAt: '2026-12-31T00:00:00Z');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(workspaceRowIds().first, 'scoped-4');
    repository.setWorkspaceExpansion(deviceId, workspaceId, true);

    // Accepted pending-steer keeps local draft clearing but never fetches.
    repository.setSessionDraft(
      deviceId,
      'old-1',
      ConversationDraft.empty().copyWith(text: 'steer me'),
    );
    repository.markSessionDraftAwaitingAcceptance(deviceId, 'old-1', 'req-steer');
    cloudSocket.debugEmitEvent(
      {
        'device_id': deviceId,
        'event': 'session.pending_steer_changed',
        'payload': {
          'session_id': 'old-1',
          'request_id': 'req-steer',
          'state': 'pending',
          'received_at': '2026-12-30T00:00:00Z',
        },
      },
      route: true,
    );
    await pumpEventQueue();
    expect(repository.sessionDraft(deviceId, 'old-1'), isNull);
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);

    // A Client-echoed send for an off-page session keeps zero requests.
    repository.setSessionDraft(
      deviceId,
      'old-2',
      ConversationDraft.empty().copyWith(text: 'local send'),
    );
    repository.markSessionDraftAwaitingAcceptance(deviceId, 'old-2', 'req-local');
    emitUserMessage('old-2', requestId: 'req-local');
    await pumpEventQueue();
    expect(repository.sessionDraft(deviceId, 'old-2'), isNull);
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
  });

  test('local create, delete, and send events stay at zero session-list requests', () async {
    await loadReadySidebar();

    cloudSocket.debugEmitEvent(
      {
        'device_id': deviceId,
        'event': 'session_created',
        'payload': sessionJson(
          'created-1',
          workspaceId: workspaceId,
          stamp: '2026-12-30T00:00:00Z',
        ),
      },
      route: true,
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
    expect(workspaceRowIds(), contains('created-1'));

    cloudSocket.debugEmitEvent(
      {
        'device_id': deviceId,
        'event': 'session_deleted',
        'payload': {'session_id': 'created-1'},
      },
      route: true,
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
    expect(workspaceRowIds(), isNot(contains('created-1')));

    repository.setSessionDraft(
      deviceId,
      'scoped-2',
      ConversationDraft.empty().copyWith(text: 'local send'),
    );
    repository.markSessionDraftAwaitingAcceptance(deviceId, 'scoped-2', 'req-send');
    emitUserMessage('scoped-2', requestId: 'req-send', receivedAt: '2026-12-30T00:00:00Z');
    await pumpEventQueue();
    expect(repository.sessionDraft(deviceId, 'scoped-2'), isNull);
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
    expect(workspaceRowIds().first, 'scoped-2');
  });

  test('clearDevice retires pending intent so a held reply cannot repopulate or drain', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(unscopedSectionRequests(), hasLength(1));
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));

    repository.clearDevice(deviceId);
    await pumpEventQueue();
    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
    expect(store.snapshot.contexts[deviceId], isNull);

    emitUserMessage('old-2', requestId: 'req-2');
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
  });

  test('dispose retires pending intent before a held reply settles', () async {
    await loadReadySidebar();
    final heldRefresh = await startHeldWorkspaceRefresh();

    emitUserMessage('old-1', requestId: 'req-1');
    await pumpEventQueue();
    expect(unscopedSectionRequests(), hasLength(1));
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));

    repository.dispose();
    reply(
      heldRefresh,
      'sessions_list',
      sessionsBody(ids: workspaceSessions[workspaceId]!, workspaceId: workspaceId),
    );
    await pumpEventQueue();
    expect(workspaceSectionRequests(), hasLength(1));
    expect(unscopedSectionRequests(), hasLength(1));
  });

  test('an actual off-page send records acceptance ownership before its echo issues no request', () async {
    await loadReadySidebar();
    var messagesState = const SessionMessagesState(activeSessionId: 'old-2');
    final submission = SessionMessageSubmissionCoordinator(
      conversationRepository: transport,
      sessionCubit: sessionCubit,
      getCurrentAgent: () => device,
      getState: () => messagesState,
      emit: (next) => messagesState = next,
      nextMessageThinkingByAgentId: const {},
      selectedWorkspaceForAgent: (_) => null,
      requiresWorkspace: (_) => false,
      effectiveProviderFor: (_, __) => null,
      effectiveModelFor: (_, __) => null,
      freshSessionIdsAwaitingFirstTurn: <String>{},
    );

    final sent = await submission.sendMessage('local send');
    expect(sent, isTrue);
    final thinkCommands = cloudSocket.capturedCommands.where((entry) => entry['command'] == 'think').toList();
    expect(thinkCommands, hasLength(1));
    final payload = Map<String, dynamic>.from(thinkCommands.single['payload'] as Map);
    expect(payload['session_id'], 'old-2');
    final requestId = payload['request_id'] as String;
    expect(repository.sessionDraft(deviceId, 'old-2')?.pendingRequestId, requestId);

    emitUserMessage('old-2', requestId: requestId);
    await pumpEventQueue();
    expect(repository.sessionDraft(deviceId, 'old-2'), isNull);
    expect(workspaceSectionRequests(), isEmpty);
    expect(unscopedSectionRequests(), isEmpty);
    expect(messagesState.error, isNull);
  });

  test('event-triggered success does not fetch a collapsed stale page or stale workspace list', () async {
    workspaceIds = [workspaceId, workspaceTwoId];
    workspaceSessions[workspaceTwoId] = ['two-1'];
    await loadReadySidebar();
    expect(
      store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceTwoId]!.state,
      ConversationResourceState.ready,
    );

    repository.setWorkspaceExpansion(deviceId, workspaceTwoId, false);
    await pumpEventQueue();

    final staleTwo = repository.refreshWorkspaceConversations(device, workspaceTwoId, force: true);
    await pumpEventQueue();
    final twoRequest = workspaceSectionRequests(workspaceTwoId).last;
    reply(twoRequest, 'error', {'code': 'internal', 'message': 'two stale'});
    await staleTwo;
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceTwoId]!.state,
      ConversationResourceState.staleError,
    );

    final workspaceRefresh = repository.refreshWorkspaces(device, force: true);
    await pumpEventQueue();
    final workspaceRequest = pendingCommands('list_workspaces').last;
    reply(workspaceRequest, 'error', {'code': 'internal', 'message': 'workspaces stale'});
    await workspaceRefresh;
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[deviceId]!.workspaces.state,
      ConversationResourceState.staleError,
    );

    cloudSocket.clearCaptured();
    await pumpEventQueue();

    emitUserMessage('old-1', requestId: 'req-stale');
    await pumpEventQueue();
    final workspaceRequestsAfterEvent = workspaceSectionRequests();
    expect(workspaceRequestsAfterEvent, hasLength(1));
    expect(pendingCommands('list_workspaces'), isEmpty);
    expect(workspaceSectionRequests(workspaceTwoId), isEmpty);

    reply(
      workspaceRequestsAfterEvent.single,
      'sessions_list',
      sessionsBody(ids: ['old-1', ...workspaceSessions[workspaceId]!.take(5)], workspaceId: workspaceId),
    );
    reply(unscopedSectionRequests().single, 'sessions_list', sessionsBody(ids: unscopedSessionIds));
    await pumpEventQueue();

    expect(workspaceRowIds().first, 'old-1');
    expect(pendingCommands('list_workspaces'), isEmpty);
    expect(workspaceSectionRequests(workspaceTwoId), isEmpty);
    expect(workspaceSectionRequests(), hasLength(1));
    expect(
      store.snapshot.contexts[deviceId]!.workspaces.state,
      ConversationResourceState.staleError,
    );
    expect(
      store.snapshot.contexts[deviceId]!.workspaceConversationPages[workspaceTwoId]!.state,
      ConversationResourceState.staleError,
    );
  });
}
