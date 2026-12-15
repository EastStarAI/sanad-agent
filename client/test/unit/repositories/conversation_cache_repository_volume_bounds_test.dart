import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import '../../helpers/fake_conversation_repository.dart';

/// Issue #522 volume bounds on the real [ConversationCacheRepository] with a
/// 1,300-session corpus across several workspaces.
///
/// Every request the cache facade issues is counted at the repository boundary,
/// so a serial corpus walk shows up as a request count instead of a timing
/// observation: one section costs one bounded first page, and paging further is
/// only ever an explicit Load more.
void main() {
  final device = DeviceConfig(id: 'device-1', name: 'Test Device', isOnline: true);
  const ws1 = 'ws-1';
  const ws2 = 'ws-2';
  const wsCollapsed = 'ws-collapsed';
  const execRootPath = '/runs/execution-root';
  const firstPageSize = 6;
  const nextPageSize = 10;

  late FakeConversationRepository transport;
  late ConversationCacheStore store;
  late ConversationCacheRepository repository;

  Session session(int order, {String? workspaceId}) {
    final timestamp = DateTime(2026, 1, 1).add(Duration(minutes: order));
    return Session(
      id: 'session-$order',
      title: 'Session $order',
      deviceId: device.id,
      workspaceId: workspaceId,
      createdAt: timestamp,
      updatedAt: timestamp,
      lastMessageAt: timestamp,
    );
  }

  /// 1,300 sessions: 400 in each workspace section, 49 unscoped, and 51
  /// execution-root rows that the unscoped section also owns. The newest row
  /// overall is an execution-root session, so it belongs to the first page.
  void seedCorpus() {
    final sessions = <Session>[];
    var order = 1300;
    for (var index = 0; index < 400; index++) {
      sessions.add(session(order--, workspaceId: ws1));
    }
    for (var index = 0; index < 400; index++) {
      sessions.add(session(order--, workspaceId: ws2));
    }
    for (var index = 0; index < 400; index++) {
      sessions.add(session(order--, workspaceId: wsCollapsed));
    }
    for (var index = 0; index < 51; index++) {
      sessions.add(session(order--, workspaceId: execRootWorkspaceId('$execRootPath-$index')));
    }
    for (var index = 0; index < 49; index++) {
      sessions.add(session(order--));
    }
    expect(sessions, hasLength(1300));
    transport.seedSessions(device, sessions);
  }

  setUp(() {
    transport = FakeConversationRepository();
    transport.workspaces.addAll(const [
      DeviceWorkspace(id: ws1, name: 'Workspace 1', path: '/repo/one'),
      DeviceWorkspace(id: ws2, name: 'Workspace 2', path: '/repo/two'),
      DeviceWorkspace(id: wsCollapsed, name: 'Collapsed', path: '/repo/collapsed'),
    ]);
    store = ConversationCacheStore();
    repository = ConversationCacheRepository(cache: store, transport: transport);
  });

  tearDown(() {
    repository.dispose();
    store.dispose();
  });

  List<SessionQueryRequest> sectionQueries() =>
      transport.refreshSessionQueries.whereType<SessionQueryRequest>().toList();

  int unscopedSectionRequests() =>
      sectionQueries().where((query) => query.workspaceId == null && query.unscopedOnly).length;

  int workspaceSectionRequests(String workspaceId) =>
      sectionQueries().where((query) => query.workspaceId == workspaceId).length;

  test('cold start issues one bounded first page per expanded section and none for collapsed', () async {
    seedCorpus();
    repository.setWorkspaceExpansion(device.id, wsCollapsed, false);

    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();

    final queries = sectionQueries();
    expect(unscopedSectionRequests(), 1);
    expect(workspaceSectionRequests(ws1), 1);
    expect(workspaceSectionRequests(ws2), 1);
    expect(workspaceSectionRequests(wsCollapsed), 0, reason: 'a collapsed section is not fetched at startup');
    expect(queries, hasLength(3));

    for (final query in queries) {
      expect(query.limit, firstPageSize);
      expect(query.cursor, isNull, reason: 'a first page never chains a cursor');
    }
    expect(
      queries.where((query) => query.workspaceId == null).single.unscopedOnly,
      isTrue,
      reason: 'the unscoped read must declare its scope',
    );

    // One page per section, and no cursor continuation anywhere in the corpus.
    expect(
      transport.getSessionQueries.where((query) => query?.cursor != null),
      isEmpty,
      reason: 'no path walks the corpus serially',
    );

    final context = store.snapshot.contexts[device.id]!;
    expect(context.unscopedConversations.sessions.length, lessThanOrEqualTo(firstPageSize));
    expect(context.workspaceConversationPages[ws1]!.sessions.length, firstPageSize);
    expect(context.workspaceConversationPages[ws2]!.sessions.length, firstPageSize);
    expect(context.workspaceConversationPages[wsCollapsed], isNull);
    expect(context.unscopedConversations.hasMore, isTrue);
    expect(context.workspaceConversationPages[ws1]!.hasMore, isTrue);
  });

  test('the unscoped section includes execution-root rows in its first page', () async {
    seedCorpus();

    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();

    final unscoped = store.snapshot.contexts[device.id]!.unscopedConversations;
    final unscopedQuery = sectionQueries().where((query) => query.workspaceId == null).single;
    expect(unscopedQuery.unscopedOnly, isTrue);
    expect(unscopedQuery.cursor, isNull);

    final execRootRows = unscoped.sessions.where((row) => isExecRootWorkspaceId(row.workspaceId));
    expect(execRootRows, isNotEmpty, reason: 'a run session belongs to the unscoped group, not to its own page');
    expect(execRootRows.first.groupWorkspaceId, isNull);
    expect(
      store.snapshot.contexts[device.id]!.workspaceConversationPages.keys.where(isExecRootWorkspaceId),
      isEmpty,
    );
  });

  test('one sidebar action costs at most one request per section, never a 13-page chain', () async {
    seedCorpus();
    repository.setWorkspaceExpansion(device.id, wsCollapsed, false);

    final before = transport.getSessionQueries.length;
    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();

    final requested = transport.getSessionQueries.skip(before).toList();
    final sectionPages = requested.whereType<SessionQueryRequest>().toList();
    // 1,300 sessions at a 100-row page would be a 13-page serial walk.
    expect(sectionPages, hasLength(3), reason: 'one unscoped page plus one page per expanded section');
    expect(sectionPages.where((query) => query.cursor != null), isEmpty);
    for (final query in sectionPages) {
      expect(query.limit, firstPageSize);
    }
    expect(
      requested.where((query) => query == null),
      hasLength(1),
      reason: 'the cold-start publication subscription makes at most one legacy default request',
    );
  });

  test('Load more pages exactly one section without touching another', () async {
    seedCorpus();

    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();
    final context = store.snapshot.contexts[device.id]!;
    expect(context.workspaceConversationPages[ws2]!.sessions.length, firstPageSize);
    final ws2Before = context.workspaceConversationPages[ws2]!.sessions.map((row) => row.id).toList();
    final ws2RequestsBefore = workspaceSectionRequests(ws2);
    final before = transport.getSessionQueries.length;

    await repository.loadMore(device, workspaceId: ws1);
    await pumpEventQueue();

    final requested = transport.getSessionQueries.skip(before).toList();
    expect(requested, hasLength(1), reason: 'Load more is one cursor-bound request');
    final query = requested.single!;
    expect(query.limit, nextPageSize);
    expect(query.cursor, isNotNull);
    expect(query.workspaceId, ws1);
    expect(query.unscopedOnly, isFalse);

    final after = store.snapshot.contexts[device.id]!;
    expect(after.workspaceConversationPages[ws1]!.sessions.length, firstPageSize + nextPageSize);
    expect(after.workspaceConversationPages[ws2]!.sessions.map((row) => row.id), ws2Before);
    expect(workspaceSectionRequests(ws2), ws2RequestsBefore);
  });

  test('reconnect with no stale section issues zero section refreshes', () async {
    seedCorpus();

    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();
    final requestsAfterColdStart = transport.getSessionQueries.length;

    await repository.refreshStaleResources(device);
    await pumpEventQueue();

    expect(transport.getSessionQueries.length, requestsAfterColdStart, reason: 'nothing stale means no request');
  });

  test('reconnect with stale sections issues one bounded page each', () async {
    seedCorpus();
    repository.setWorkspaceExpansion(device.id, wsCollapsed, false);

    await repository.refreshDeviceSidebar(device, force: true);
    await pumpEventQueue();
    expect(workspaceSectionRequests(ws2), 1);

    // Both visible sections time out, so both end in the existing stale surface.
    transport.refreshSessionsHandler = (agent, query) async {
      if (query?.workspaceId == ws1 || query?.workspaceId == ws2) {
        throw StateError('timed out');
      }
      return SessionQueryResult(sessions: const [], hasMore: false);
    };
    await repository.refreshWorkspaceConversations(device, ws1, force: true);
    await repository.refreshWorkspaceConversations(device, ws2, force: true);
    await pumpEventQueue();
    transport.refreshSessionsHandler = null;

    final context = store.snapshot.contexts[device.id]!;
    expect(context.workspaceConversationPages[ws1]!.state, ConversationResourceState.staleError);
    expect(context.workspaceConversationPages[ws2]!.state, ConversationResourceState.staleError);

    final before = transport.getSessionQueries.length;
    await repository.refreshStaleResources(device);
    await pumpEventQueue();

    final requested = transport.getSessionQueries.skip(before).whereType<SessionQueryRequest>().toList();
    expect(requested, hasLength(2), reason: 'one bounded page per stale section and nothing for the rest');
    expect(requested.map((query) => query.workspaceId).toSet(), {ws1, ws2});
    for (final query in requested) {
      expect(query.limit, firstPageSize);
      expect(query.cursor, isNull);
    }
    expect(unscopedSectionRequests(), 1, reason: 'a section that was never stale is not refreshed');
  });
}
