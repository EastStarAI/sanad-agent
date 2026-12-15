import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

class _ControllableResyncTransport implements ConversationRepository, ConversationResynchronizationSource {
  final List<Completer<List<DeviceWorkspace>>> pendingWorkspaces = [];
  final List<Completer<SessionQueryResult>> pendingRefreshSessions = [];
  final List<Completer<SessionQueryResult>> pendingGetSessions = [];

  final List<SessionQueryRequest?> refreshSessionQueries = [];
  final List<SessionQueryRequest?> getSessionQueries = [];
  int getWorkspacesCalls = 0;
  int refreshSessionsCalls = 0;
  int getSessionsCalls = 0;

  final StreamController<DeviceConfig> _resynchronizations = StreamController<DeviceConfig>.broadcast();

  @override
  Stream<DeviceConfig> get resynchronizations => _resynchronizations.stream;

  void emitResynchronization(DeviceConfig device) {
    _resynchronizations.add(device);
  }

  @override
  Future<List<DeviceWorkspace>> getWorkspaces(DeviceConfig agent) {
    getWorkspacesCalls++;
    final completer = Completer<List<DeviceWorkspace>>();
    pendingWorkspaces.add(completer);
    return completer.future;
  }

  @override
  Future<SessionQueryResult> refreshSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  }) {
    refreshSessionsCalls++;
    refreshSessionQueries.add(query);
    final completer = Completer<SessionQueryResult>();
    pendingRefreshSessions.add(completer);
    return completer.future;
  }

  @override
  Future<SessionQueryResult> getSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  }) {
    getSessionsCalls++;
    getSessionQueries.add(query);
    final completer = Completer<SessionQueryResult>();
    pendingGetSessions.add(completer);
    return completer.future;
  }

  @override
  Stream<List<Session>> watchSessions(DeviceConfig agent) => const Stream<List<Session>>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Future<void> dispose() async {
    await _resynchronizations.close();
  }
}

void main() {
  late ConversationCacheStore store;
  late _ControllableResyncTransport transport;
  final device = DeviceConfig(id: 'device-1', name: 'Test Device', isOnline: true);
  const workspaceOne = DeviceWorkspace(id: 'ws-1', name: 'Project A', path: '/tmp/a');
  const workspaceTwo = DeviceWorkspace(id: 'ws-2', name: 'Project B', path: '/tmp/b');

  Session sessionIn(String id, DateTime lastMessageAt, {String? workspaceId}) => Session(
    id: id,
    title: id,
    deviceId: device.id,
    workspaceId: workspaceId,
    createdAt: lastMessageAt,
    updatedAt: lastMessageAt,
    lastMessageAt: lastMessageAt,
  );

  setUp(() {
    store = ConversationCacheStore();
    transport = _ControllableResyncTransport();
  });

  tearDown(() async {
    await transport.dispose();
    store.dispose();
  });

  Future<void> loadReadySidebar(
    ConversationCacheRepository repository, {
    List<Session> unscopedSessions = const [],
  }) async {
    final refresh = repository.refreshDeviceSidebar(device);
    await pumpEventQueue();
    transport.pendingWorkspaces.removeAt(0).complete(const []);
    await pumpEventQueue();
    transport.pendingRefreshSessions
        .removeAt(0)
        .complete(
          SessionQueryResult(sessions: unscopedSessions, hasMore: false),
        );
    await refresh;
  }

  test('a resync refreshes the unscoped section with one bounded scoped first-page query', () async {
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final oldSession = sessionIn('old-unscoped', DateTime.utc(2026, 1, 1));
    await loadReadySidebar(repository, unscopedSessions: [oldSession]);
    expect(transport.refreshSessionQueries, hasLength(1));
    expect(transport.refreshSessionQueries.single!.unscopedOnly, isTrue);
    expect(transport.refreshSessionQueries.single!.limit, 6);

    final newSession = sessionIn('new-unscoped', DateTime.utc(2026, 2, 1));
    transport.emitResynchronization(device);
    await pumpEventQueue();

    expect(transport.refreshSessionQueries, hasLength(2));
    final query = transport.refreshSessionQueries.last!;
    expect(query.workspaceId, isNull);
    expect(query.unscopedOnly, isTrue);
    expect(query.limit, 6);
    expect(query.cursor, isNull);
    expect(query.isDefault, isFalse);
    expect(transport.pendingRefreshSessions, hasLength(1));

    transport.pendingRefreshSessions
        .removeAt(0)
        .complete(
          SessionQueryResult(sessions: [newSession, oldSession], hasMore: false),
        );
    await pumpEventQueue();

    final section = store.snapshot.contexts[device.id]!.unscopedConversations;
    expect(section.state, ConversationResourceState.ready);
    expect(section.sessions.map((session) => session.id).toList(), ['new-unscoped', 'old-unscoped']);
  });

  test('a second resync while the unscoped request is in flight issues no extra request', () async {
    final repository = ConversationCacheRepository(
      cache: store,
      transport: transport,
      debounceDuration: const Duration(milliseconds: 500),
    );
    final oldSession = sessionIn('old-unscoped', DateTime.utc(2026, 1, 1));
    await loadReadySidebar(repository, unscopedSessions: [oldSession]);
    expect(transport.refreshSessionsCalls, 1);

    transport.emitResynchronization(device);
    await pumpEventQueue();
    expect(transport.refreshSessionsCalls, 2, reason: 'resync is forced past the debounce window');
    expect(transport.pendingRefreshSessions, hasLength(1));

    transport.emitResynchronization(device);
    await pumpEventQueue();
    expect(transport.refreshSessionsCalls, 2);
    expect(transport.pendingRefreshSessions, hasLength(1));

    transport.pendingRefreshSessions
        .removeAt(0)
        .complete(
          SessionQueryResult(sessions: [oldSession], hasMore: false),
        );
    await pumpEventQueue();
    expect(
      store.snapshot.contexts[device.id]!.unscopedConversations.state,
      ConversationResourceState.ready,
    );
  });

  test('a failed resync surfaces staleError with cached rows and the next resync recovers', () async {
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final oldSession = sessionIn('old-unscoped', DateTime.utc(2026, 1, 1));
    await loadReadySidebar(repository, unscopedSessions: [oldSession]);

    transport.emitResynchronization(device);
    await pumpEventQueue();
    expect(transport.pendingRefreshSessions, hasLength(1));
    transport.pendingRefreshSessions.removeAt(0).completeError(StateError('timed out'));
    await pumpEventQueue();

    final failed = store.snapshot.contexts[device.id]!.unscopedConversations;
    expect(failed.state, ConversationResourceState.staleError);
    expect(failed.sessions.map((session) => session.id).toList(), ['old-unscoped']);

    final newSession = sessionIn('recovered-unscoped', DateTime.utc(2026, 3, 1));
    transport.emitResynchronization(device);
    await pumpEventQueue();
    expect(transport.refreshSessionQueries, hasLength(3));
    expect(transport.pendingRefreshSessions, hasLength(1));
    transport.pendingRefreshSessions
        .removeAt(0)
        .complete(
          SessionQueryResult(sessions: [newSession, oldSession], hasMore: false),
        );
    await pumpEventQueue();

    final recovered = store.snapshot.contexts[device.id]!.unscopedConversations;
    expect(recovered.state, ConversationResourceState.ready);
    expect(recovered.sessions.map((session) => session.id).toList(), ['recovered-unscoped', 'old-unscoped']);
  });

  test(
    'cold start issues one unscoped request plus expanded workspaces only and ignores resync until admitted',
    () async {
      store.setActiveDevice(device.id);
      store.applyWorkspacesRefreshed(
        device.id,
        const [workspaceOne, workspaceTwo],
        generation: store.advanceWorkspacesGeneration(device.id),
      );
      store.setWorkspaceExpansion(device.id, workspaceTwo.id, false);
      final repository = ConversationCacheRepository(cache: store, transport: transport);
      final oldSession = sessionIn('old-unscoped', DateTime.utc(2026, 1, 1));
      final workspaceSession = sessionIn('ws-session', DateTime.utc(2026, 1, 1), workspaceId: workspaceOne.id);

      final refresh = repository.refreshDeviceSidebar(device);
      await pumpEventQueue();
      expect(transport.refreshSessionQueries, isEmpty);

      // The unscoped fan-out has not started yet: a resync event is ignored.
      transport.emitResynchronization(device);
      await pumpEventQueue();
      expect(transport.refreshSessionQueries, isEmpty);
      expect(transport.pendingRefreshSessions, isEmpty);

      transport.pendingWorkspaces.removeAt(0).complete(const [workspaceOne, workspaceTwo]);
      await pumpEventQueue();

      expect(transport.refreshSessionQueries, hasLength(2));
      final unscopedQueries = transport.refreshSessionQueries.where((query) => query!.unscopedOnly).toList();
      final workspaceQueries = transport.refreshSessionQueries.where((query) => query!.workspaceId != null).toList();
      expect(unscopedQueries, hasLength(1));
      expect(unscopedQueries.single!.workspaceId, isNull);
      expect(unscopedQueries.single!.limit, 6);
      expect(unscopedQueries.single!.cursor, isNull);
      expect(workspaceQueries, hasLength(1));
      expect(workspaceQueries.single!.workspaceId, workspaceOne.id);
      expect(workspaceQueries.single!.limit, 6);

      // A resync while the cold-start fan-out is in flight coalesces.
      transport.emitResynchronization(device);
      await pumpEventQueue();
      expect(transport.refreshSessionQueries, hasLength(2));
      expect(transport.pendingRefreshSessions, hasLength(2));

      final sessionByQuery = {
        unscopedQueries.single!: [oldSession],
        workspaceQueries.single!: [workspaceSession],
      };
      for (final query in transport.refreshSessionQueries) {
        transport.pendingRefreshSessions
            .removeAt(0)
            .complete(
              SessionQueryResult(sessions: sessionByQuery[query]!, hasMore: false),
            );
        await pumpEventQueue();
      }
      await refresh;

      final context = store.snapshot.contexts[device.id]!;
      expect(context.unscopedConversations.state, ConversationResourceState.ready);
      expect(context.unscopedConversations.sessions.single.id, 'old-unscoped');
      expect(context.workspaceConversationPages[workspaceOne.id]!.state, ConversationResourceState.ready);
      expect(context.workspaceConversationPages[workspaceTwo.id], isNull);
      expect(transport.refreshSessionQueries.any((query) => query!.workspaceId == workspaceTwo.id), isFalse);
    },
  );

  test('collapsed workspace stays lazy and expand revalidation remains workspace-scoped', () async {
    store.setActiveDevice(device.id);
    store.applyWorkspacesRefreshed(
      device.id,
      const [workspaceOne, workspaceTwo],
      generation: store.advanceWorkspacesGeneration(device.id),
    );
    store.setWorkspaceExpansion(device.id, workspaceTwo.id, false);
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    addTearDown(cubit.close);
    final oldSession = sessionIn('old-unscoped', DateTime.utc(2026, 1, 1));
    final workspaceSession = sessionIn('ws-two-new', DateTime.utc(2026, 2, 1), workspaceId: workspaceTwo.id);

    final refresh = repository.refreshDeviceSidebar(device);
    await pumpEventQueue();
    transport.pendingWorkspaces.removeAt(0).complete(const [workspaceOne, workspaceTwo]);
    await pumpEventQueue();
    expect(transport.refreshSessionQueries, hasLength(2));
    expect(transport.refreshSessionQueries.any((query) => query!.workspaceId == workspaceTwo.id), isFalse);
    for (final sessions in [
      [oldSession],
      const <Session>[],
    ]) {
      transport.pendingRefreshSessions
          .removeAt(0)
          .complete(
            SessionQueryResult(sessions: sessions, hasMore: false),
          );
      await pumpEventQueue();
    }
    await refresh;

    final expand = cubit.loadWorkspaceConversationsIfNeeded(device, workspaceTwo.id);
    await pumpEventQueue();
    expect(transport.refreshSessionQueries, hasLength(3));
    final expandQuery = transport.refreshSessionQueries.last!;
    expect(expandQuery.workspaceId, workspaceTwo.id);
    expect(expandQuery.unscopedOnly, isFalse);
    expect(expandQuery.limit, 6);
    transport.pendingRefreshSessions
        .removeAt(0)
        .complete(
          SessionQueryResult(sessions: [workspaceSession], hasMore: false),
        );
    await expand;

    final context = store.snapshot.contexts[device.id]!;
    expect(context.workspaceConversationPages[workspaceTwo.id]!.state, ConversationResourceState.ready);
    expect(context.workspaceConversationPages[workspaceTwo.id]!.sessions.single.id, 'ws-two-new');
  });
}
