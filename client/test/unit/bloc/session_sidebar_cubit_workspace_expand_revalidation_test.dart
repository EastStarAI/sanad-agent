import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/persistence/conversation_cache_codec.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import '../../helpers/fake_conversation_repository.dart';

/// Workspace expand fetch-admission tests (#510).
///
/// Verifies:
/// - A collapse→expand transition revalidates the section's first page even
///   when the restored cache already reports `ready`.
/// - A `notLoaded` section still performs exactly one lazy first load.
/// - Collapsing issues no request, and repeated expands collapse into one.
/// - The replacement page resets the cursor so newer rows are reachable.
void main() {
  final device = DeviceConfig(id: 'device-1', name: 'Sanad Desktop', isOnline: true);
  const workspace = DeviceWorkspace(id: 'ws-1', name: 'Project A', path: '/tmp/a');

  Session sessionIn(String id, DateTime lastMessageAt) => Session(
    id: id,
    title: id,
    deviceId: device.id,
    workspaceId: workspace.id,
    createdAt: lastMessageAt,
    updatedAt: lastMessageAt,
    lastMessageAt: lastMessageAt,
  );

  /// Encodes and decodes a persisted snapshot into a fresh store, exactly like
  /// startup restore before `runApp`.
  ConversationCacheStore restoreFrom(ConversationCacheStore source) {
    const codec = ConversationCacheCodec();
    final restored = ConversationCacheStore();
    restored.restoreFromSnapshot(codec.decode(codec.encode(source.snapshot)));
    return restored;
  }

  /// Builds a store whose workspace section was loaded in an earlier session
  /// and whose expansion preference is [collapsed].
  ConversationCacheStore persistedSession({required bool collapsed}) {
    final store = ConversationCacheStore();
    store.setActiveDevice(device.id);
    store.applyWorkspacesRefreshed(
      device.id,
      const [workspace],
      generation: store.advanceWorkspacesGeneration(device.id),
    );
    store.applySectionRefreshed(
      device.id,
      workspace.id,
      [sessionIn('old-session', DateTime(2026, 1, 1))],
      nextCursor: null,
      hasMore: false,
      generation: store.advanceGeneration(device.id, workspace.id),
    );
    store.setWorkspaceExpansion(device.id, workspace.id, !collapsed);
    return store;
  }

  test('expanding a restored stale collapsed section refreshes once and surfaces the new row first', () async {
    final store = restoreFrom(persistedSession(collapsed: true));
    final transport = FakeConversationRepository()..workspaces.add(workspace);
    // This row arrived while the app was closed.
    transport.seedSessions(device, [
      sessionIn('old-session', DateTime(2026, 1, 1)),
      sessionIn('arrived-while-closed', DateTime(2026, 3, 1)),
    ]);
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    // Restore is not a fetch intent: the collapsed section stays lazy.
    expect(transport.refreshSessionQueries, isEmpty);
    expect(
      store.snapshot.contexts[device.id]!.workspaceConversationPages[workspace.id]!.state,
      ConversationResourceState.ready,
    );

    await cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await Future<void>.delayed(Duration.zero);

    expect(transport.refreshSessionQueries.length, 1);
    expect(transport.refreshSessionQueries.single!.workspaceId, workspace.id);
    expect(cubit.state.workspaceGroups.single.sessions.first.id, 'arrived-while-closed');
    expect(cubit.state.workspaceGroups.single.sessions.length, 2);
    // Expansion preference survives the refresh.
    expect(store.snapshot.contexts[device.id]!.workspaceExpansion[workspace.id], isFalse);

    await cubit.close();
    await transport.dispose();
  });

  test('a notLoaded section still performs one lazy first load on expand', () async {
    final store = ConversationCacheStore();
    store.setActiveDevice(device.id);
    store.applyWorkspacesRefreshed(
      device.id,
      const [workspace],
      generation: store.advanceWorkspacesGeneration(device.id),
    );
    final transport = FakeConversationRepository()
      ..workspaces.add(workspace)
      ..seedSessions(device, [sessionIn('first-session', DateTime(2026, 1, 1))]);
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    await cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await Future<void>.delayed(Duration.zero);

    expect(transport.refreshSessionQueries.length, 1);
    expect(cubit.state.workspaceGroups.single.sessions.single.id, 'first-session');

    await cubit.close();
    await transport.dispose();
  });

  test('collapsing a workspace issues no request', () async {
    final store = restoreFrom(persistedSession(collapsed: false));
    final transport = FakeConversationRepository()
      ..workspaces.add(workspace)
      ..seedSessions(device, [sessionIn('old-session', DateTime(2026, 1, 1))]);
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    cubit.toggleWorkspaceExpansion(device.id, workspace.id);
    await Future<void>.delayed(Duration.zero);

    expect(store.snapshot.contexts[device.id]!.workspaceExpansion[workspace.id], isFalse);
    expect(transport.refreshSessionQueries, isEmpty);

    await cubit.close();
    await transport.dispose();
  });

  test('expanding twice inside the debounce window issues one request', () async {
    final store = restoreFrom(persistedSession(collapsed: true));
    final transport = FakeConversationRepository()
      ..workspaces.add(workspace)
      ..seedSessions(device, [sessionIn('old-session', DateTime(2026, 1, 1))]);
    final repository = ConversationCacheRepository(
      cache: store,
      transport: transport,
      debounceDuration: const Duration(milliseconds: 500),
    );
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    await cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await Future<void>.delayed(Duration.zero);

    expect(transport.refreshSessionQueries.length, 1);

    await cubit.close();
    await transport.dispose();
  });

  test('expanding while the refresh is in flight reuses the in-flight request', () async {
    final response = Completer<SessionQueryResult>();
    final store = restoreFrom(persistedSession(collapsed: true));
    final transport = FakeConversationRepository()
      ..workspaces.add(workspace)
      ..seedSessions(device, [sessionIn('old-session', DateTime(2026, 1, 1))])
      ..refreshSessionsHandler = ((_, __) => response.future);
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    final first = cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    final second = cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await Future<void>.delayed(Duration.zero);

    expect(transport.refreshSessionQueries.length, 1);

    response.complete(SessionQueryResult(sessions: [sessionIn('old-session', DateTime(2026, 1, 1))], hasMore: false));
    await Future.wait([first, second]);
    await cubit.close();
    await transport.dispose();
  });

  test('the revalidated page resets the cursor so load more appends without duplicates', () async {
    final store = ConversationCacheStore();
    store.setActiveDevice(device.id);
    store.applyWorkspacesRefreshed(
      device.id,
      const [workspace],
      generation: store.advanceWorkspacesGeneration(device.id),
    );
    // The restored cursor points into an old page whose tail is gone from the
    // daemon's newest-first page, so appending to it would hide newer rows.
    store.applySectionRefreshed(
      device.id,
      workspace.id,
      [sessionIn('stale-row', DateTime(2026, 1, 1))],
      nextCursor: 'stale-row',
      hasMore: true,
      generation: store.advanceGeneration(device.id, workspace.id),
    );
    store.setWorkspaceExpansion(device.id, workspace.id, false);

    final transport = FakeConversationRepository()..workspaces.add(workspace);
    transport.seedSessions(device, List.generate(8, (i) => sessionIn('s$i', DateTime(2026, 3, 8 - i))));
    final repository = ConversationCacheRepository(cache: store, transport: transport);
    final cubit = SessionSidebarCubit(cacheRepository: repository);
    await Future<void>.delayed(Duration.zero);

    await cubit.loadWorkspaceConversationsIfNeeded(device, workspace.id);
    await Future<void>.delayed(Duration.zero);

    final refreshed = store.snapshot.contexts[device.id]!.workspaceConversationPages[workspace.id]!;
    expect(refreshed.sessions.length, 6);
    expect(refreshed.hasMore, isTrue);
    expect(refreshed.nextCursor, 's5');

    await cubit.loadMore(device, workspaceId: workspace.id);
    await Future<void>.delayed(Duration.zero);

    final appended = store.snapshot.contexts[device.id]!.workspaceConversationPages[workspace.id]!;
    expect(appended.sessions.map((s) => s.id).toList(), List.generate(8, (i) => 's$i'));
    expect(appended.sessions.map((s) => s.id).toSet().length, appended.sessions.length);
    expect(appended.hasMore, isFalse);

    await cubit.close();
    await transport.dispose();
  });
}
