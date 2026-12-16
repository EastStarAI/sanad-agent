import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';

import '../../helpers/fake_socket.dart';

/// Real wiring for the no-workspace section resume/reconnect trigger: cache
/// repository, socket repository, conversation registry, socket conversation
/// client, command gateway, and a fake cloud socket.
void main() {
  const deviceId = 'agent-remote-1';
  const workspaceId = 'ws-1';

  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late DeviceCapabilitiesStore capabilitiesStore;
  late ConversationClientRegistryImpl registry;
  late ConversationCacheStore store;
  late ConversationCacheRepository repository;
  late SocketConversationClient client;
  late Set<String> answered;
  late List<DeviceConfig> resynchronizations;
  final device = DeviceConfig(id: deviceId, name: 'Remote', hardwareId: 'remote-device', isOnline: true);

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
    repository = ConversationCacheRepository(cache: store, transport: SocketConversationRepository(registry));
    answered = <String>{};
    resynchronizations = [];
    registry.resynchronizations.listen(resynchronizations.add);
    client = registry.getOrCreateConversationClientForAgent(device) as SocketConversationClient;
  });

  tearDown(() async {
    repository.dispose();
    registry.dispose();
    capabilitiesStore.dispose();
    coordinator.dispose();
    store.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
    await pumpEventQueue();
  });

  List<Map<String, dynamic>> pending(String command) => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == command)
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload
            when !answered.contains(payload['request_id']))
          payload,
  ];

  bool isScopedUnscoped(Map<String, dynamic> payload) =>
      payload['workspace_id'] == null &&
      payload['unscoped_only'] == true &&
      payload['limit'] == 6 &&
      payload['cursor'] == null;

  List<Map<String, dynamic>> scopedUnscopedRequests() => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == 'get_sessions')
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload when isScopedUnscoped(payload))
          payload,
  ];

  List<Map<String, dynamic>> workspaceScopedRequests() => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == 'get_sessions')
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload
            when payload['workspace_id'] == workspaceId)
          payload,
  ];

  bool isLegacyDefault(Map<String, dynamic> payload) =>
      payload['workspace_id'] == null &&
      payload['unscoped_only'] == null &&
      payload['limit'] == 100 &&
      payload['cursor'] == null;

  List<Map<String, dynamic>> legacyDefaultRequests() => [
    for (final entry in cloudSocket.capturedCommands)
      if (entry['command'] == 'get_sessions')
        if (Map<String, dynamic>.from(entry['payload'] as Map) case final payload
            when isLegacyDefault(payload))
          payload,
  ];

  String stampFor(int index) {
    final day = (28 - index).toString().padLeft(2, '0');
    return '2026-12-${day}T00:00:00Z';
  }

  Map<String, dynamic> sessionJson(String id, {String? workspaceId, required String stamp}) => {
    'session_id': id,
    'title': id,
    'created_at': stamp,
    'updated_at': stamp,
    'last_message_at': stamp,
    if (workspaceId != null) 'workspace_id': workspaceId,
  };

  void reply(Map<String, dynamic> request, String event, Map<String, dynamic> body) {
    final requestId = request['request_id'] as String;
    answered.add(requestId);
    cloudSocket.eventRouter.routeEvent({
      'device_id': deviceId,
      'event': event,
      'payload': {'request_id': requestId, ...body},
    });
  }

  Future<void> answerAll({
    List<String> unscopedIds = const ['unscoped-1'],
    List<String> workspaceIds = const ['scoped-1'],
  }) async {
    for (var round = 0; round < 5; round++) {
      for (final request in pending('list_workspaces')) {
        reply(request, 'workspaces_list', {
          'workspaces': [
            {'id': workspaceId, 'name': 'Workspace', 'path': '/w/ws-1'},
          ],
        });
      }
      for (final request in pending('get_sessions')) {
        final scoped = request['workspace_id'] == workspaceId;
        final ids = scoped ? workspaceIds : unscopedIds;
        reply(request, 'sessions_list', {
          'sessions': [
            for (var index = 0; index < ids.length; index++)
              sessionJson(
                ids[index],
                workspaceId: scoped ? workspaceId : null,
                stamp: stampFor(index),
              ),
          ],
          'has_more': false,
        });
      }
      await pumpEventQueue();
    }
  }

  Future<void> loadReadySidebar() async {
    final refresh = repository.refreshDeviceSidebar(device);
    await pumpEventQueue();
    await answerAll();
    await refresh;
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
  }

  List<String> unscopedIds() =>
      store.snapshot.contexts[deviceId]!.unscopedConversations.sessions.map((session) => session.id).toList();

  test('transport drop and re-ready revalidates the unscoped section once with the new row visible', () async {
    await loadReadySidebar();
    expect(unscopedIds(), ['unscoped-1']);
    expect(scopedUnscopedRequests(), hasLength(1));
    final baselineWorkspaceRequests = workspaceScopedRequests().length;
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(resynchronizations.last.id, deviceId);
    expect(scopedUnscopedRequests(), hasLength(2));
    expect(workspaceScopedRequests(), hasLength(baselineWorkspaceRequests));

    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    expect(scopedUnscopedRequests(), hasLength(2));
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });

  test('Online false to true while transport is ready revalidates the unscoped section once', () async {
    await loadReadySidebar();
    expect(scopedUnscopedRequests(), hasLength(1));
    final baselineWorkspaceRequests = workspaceScopedRequests().length;
    final baselineResyncs = resynchronizations.length;

    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs));

    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(scopedUnscopedRequests(), hasLength(2));
    expect(workspaceScopedRequests(), hasLength(baselineWorkspaceRequests));

    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });

  test('Online re-announce while transport is not ready emits no resynchronization and no request', () async {
    await loadReadySidebar();
    final baselineScoped = scopedUnscopedRequests().length;
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs));
    expect(scopedUnscopedRequests(), hasLength(baselineScoped));
    expect(pending('get_sessions'), isEmpty);
  });

  test('a new transport replaces an unanswered scoped section flight and ignores its late reply', () async {
    await loadReadySidebar();
    final baselineScoped = scopedUnscopedRequests().length;
    final baselineWorkspaceRequests = workspaceScopedRequests().length;
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(scopedUnscopedRequests(), hasLength(baselineScoped + 1));
    // Leave the first scoped unscoped request unanswered on this transport.
    final staleRequest = scopedUnscopedRequests().last;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 2));
    expect(
      scopedUnscopedRequests(),
      hasLength(baselineScoped + 2),
      reason: 'a new transport must not join a dead section flight by key alone',
    );
    expect(workspaceScopedRequests(), hasLength(baselineWorkspaceRequests));
    final freshRequest = scopedUnscopedRequests().last;

    // The retired transport's late reply must not own the cache write.
    reply(staleRequest, 'sessions_list', {
      'sessions': [sessionJson('stale-transport', stamp: stampFor(0))],
      'has_more': false,
    });
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[deviceId]!.unscopedConversations.state,
      ConversationResourceState.refreshing,
      reason: 'a retired flight must not finalize the newer transport request',
    );
    expect(unscopedIds(), isNot(contains('stale-transport')));

    reply(freshRequest, 'sessions_list', {
      'sessions': [
        sessionJson('unscoped-2', stamp: stampFor(0)),
        sessionJson('unscoped-1', stamp: stampFor(1)),
      ],
      'has_more': false,
    });
    await pumpEventQueue();
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });

  test('one transport reconnect emits one resync kernel and one bounded request pair', () async {
    await loadReadySidebar();
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(legacyDefaultRequests(), hasLength(1));
    expect(scopedUnscopedRequests(), hasLength(1));

    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });

  test('a settled transport-ready sync does not suppress an Agent-only Online recovery', () async {
    await loadReadySidebar();
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(legacyDefaultRequests(), hasLength(1));
    expect(scopedUnscopedRequests(), hasLength(1));
    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    await pumpEventQueue();

    // Agent-only restart while the Client Gateway transport stayed ready.
    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(
      resynchronizations,
      hasLength(baselineResyncs + 2),
      reason: 'ready sync success cannot prove coverage of a later Agent recovery edge',
    );
    expect(legacyDefaultRequests(), hasLength(2));
    expect(scopedUnscopedRequests(), hasLength(2));
    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
  });

  test('default success does not suppress Online recovery when open history failed', () async {
    await loadReadySidebar();
    client.activateSession('session-1');
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(legacyDefaultRequests(), hasLength(1));
    expect(pending('get_session_history'), hasLength(1));

    for (final request in pending('get_sessions')) {
      reply(request, 'sessions_list', {
        'sessions': [sessionJson('unscoped-1', stamp: stampFor(0))],
        'has_more': false,
      });
    }
    for (final request in pending('get_session_history')) {
      reply(request, 'error', {'code': 'internal', 'message': 'history failed'});
    }
    await pumpEventQueue();

    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 2));
    expect(legacyDefaultRequests(), hasLength(2));
    expect(
      pending('get_session_history'),
      hasLength(1),
      reason: 'Online recovery reissues the failed open-tail refresh',
    );

    for (final request in pending('get_session_history')) {
      reply(request, 'session_history', {
        'messages': <Object>[],
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
      });
    }
    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
  });

  test('default success does not suppress Online recovery when the unscoped section failed', () async {
    await loadReadySidebar();
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 1));

    final defaultRequest = pending('get_sessions').where(isLegacyDefault).single;
    reply(defaultRequest, 'sessions_list', {
      'sessions': [sessionJson('unscoped-1', stamp: stampFor(0))],
      'has_more': false,
    });
    final scopedRequest = pending('get_sessions').where(isScopedUnscoped).single;
    reply(scopedRequest, 'error', {'code': 'internal', 'message': 'section failed'});
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[deviceId]!.unscopedConversations.state,
      ConversationResourceState.staleError,
    );

    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 2));
    expect(
      pending('get_sessions').where(isScopedUnscoped),
      hasLength(1),
      reason: 'Online recovery revalidates the settled failed section',
    );
    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });

  test('a discarded default reply is not recorded as a successful resync list', () async {
    await loadReadySidebar();
    await pumpEventQueue();
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();
    expect(resynchronizations, hasLength(baselineResyncs + 1));
    final heldDefault = legacyDefaultRequests().single;

    // A local mutation invalidates the default snapshot while its reply is held.
    final refresh = client.refreshSessions();
    await pumpEventQueue();
    expect(legacyDefaultRequests(), hasLength(2));

    reply(heldDefault, 'sessions_list', {
      'sessions': [sessionJson('stale-default', stamp: stampFor(0))],
      'has_more': false,
    });
    await pumpEventQueue();
    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    await refresh;
    await pumpEventQueue();

    expect(
      client.lastResyncListSucceeded,
      isFalse,
      reason: 'a current-generation publication is required for list success',
    );
  });

  test('an Online re-announce after an unanswered resync runs the recovery kernel', () async {
    await loadReadySidebar();
    cloudSocket.clearCaptured();
    final baselineResyncs = resynchronizations.length;

    cloudSocket.setConnected(false);
    await pumpEventQueue();
    cloudSocket.setConnected(true);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 1));
    expect(legacyDefaultRequests(), hasLength(1));
    expect(scopedUnscopedRequests(), hasLength(1));
    // Leave the transport-ready kernel unanswered; the re-announce recovers.
    registry.retainClientsFor([device.copyWith(isOnline: false)]);
    await pumpEventQueue();
    registry.retainClientsFor([device.copyWith(isOnline: true)]);
    await pumpEventQueue();

    expect(resynchronizations, hasLength(baselineResyncs + 2));
    expect(legacyDefaultRequests(), hasLength(2));
    expect(scopedUnscopedRequests(), hasLength(1));

    await answerAll(unscopedIds: ['unscoped-2', 'unscoped-1']);
    expect(store.snapshot.contexts[deviceId]!.unscopedConversations.state, ConversationResourceState.ready);
    expect(unscopedIds(), ['unscoped-2', 'unscoped-1']);
  });
}
