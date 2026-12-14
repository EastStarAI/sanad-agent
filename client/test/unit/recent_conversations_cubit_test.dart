import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/recent_conversations_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';

/// A device-scoped failure must never remove the other devices' rows.
class _PartiallyFailingRepository extends FakeConversationRepository {
  final String failingDeviceId;

  _PartiallyFailingRepository(this.failingDeviceId);

  @override
  Future<SessionQueryResult> getSessions(DeviceConfig agent, {SessionQueryRequest? query}) {
    if (agent.id == failingDeviceId) throw StateError('device unreachable');
    return super.getSessions(agent, query: query);
  }
}

/// Records which devices were queried so offline handling is observable.
class _RecordingRepository extends FakeConversationRepository {
  final List<String> queriedDeviceIds = [];
  final Map<String, Completer<SessionQueryResult>> controlled = {};

  @override
  Future<SessionQueryResult> getSessions(DeviceConfig agent, {SessionQueryRequest? query}) {
    queriedDeviceIds.add(agent.id);
    final pending = controlled.remove(agent.id);
    if (pending != null) return pending.future;
    return super.getSessions(agent, query: query);
  }
}

/// Models the transport's session-query cache: the cheap read replays the empty
/// answer that produced an empty window, and only the authoritative read (which
/// invalidates that cache) reaches the inventory.
class _StaleCacheRepository extends FakeConversationRepository {
  int cheapReads = 0;
  int authoritativeReads = 0;

  @override
  Future<SessionQueryResult> getSessions(DeviceConfig agent, {SessionQueryRequest? query}) async {
    cheapReads++;
    return SessionQueryResult(sessions: const [], hasMore: false);
  }

  @override
  Future<SessionQueryResult> refreshSessions(DeviceConfig agent, {SessionQueryRequest? query}) {
    authoritativeReads++;
    return super.getSessions(agent, query: query);
  }
}

/// One device fails its first cheap read and then answers from the cache with no
/// rows, while the authoritative read reaches the inventory: the shape a failed
/// device leaves behind while the other devices keep their rows visible.
class _FlakyRepository extends FakeConversationRepository {
  final String flakyDeviceId;
  bool _failedOnce = false;

  _FlakyRepository(this.flakyDeviceId);

  @override
  Future<SessionQueryResult> getSessions(DeviceConfig agent, {SessionQueryRequest? query}) async {
    if (agent.id == flakyDeviceId && !_failedOnce) {
      _failedOnce = true;
      throw StateError('device unreachable');
    }
    return SessionQueryResult(sessions: const [], hasMore: false);
  }

  @override
  Future<SessionQueryResult> refreshSessions(DeviceConfig agent, {SessionQueryRequest? query}) {
    return super.getSessions(agent, query: query);
  }
}

Session _session(String id, DateTime lastMessageAt, {String? workspaceId}) {
  return Session(
    id: id,
    title: 'Conversation $id',
    workspaceId: workspaceId,
    workspaceName: workspaceId == null ? null : 'Workspace $workspaceId',
    createdAt: lastMessageAt,
    updatedAt: lastMessageAt,
    lastMessageAt: lastMessageAt,
  );
}

DeviceConfig _device(String id, {bool online = true}) {
  return DeviceConfig(id: id, name: 'Device $id', isOnline: online);
}

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceClientRegistry clientRegistry;
  late TestDeviceCubit deviceCubit;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    clientRegistry = FakeDeviceClientRegistry();
    deviceCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: FakeDeviceRepository(),
      agentClientRegistry: clientRegistry,
    );
    cacheStore = ConversationCacheStore();
    final placeholder = FakeConversationRepository();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: placeholder);
  });

  tearDown(() async {
    await deviceCubit.close();
    socket.dispose();
  });

  Future<RecentConversationsCubit> build(
    FakeConversationRepository repository,
    List<DeviceConfig> devices,
  ) async {
    deviceCubit.emitState(DeviceActive(activeAgent: devices.first, agents: devices));
    final cubit = RecentConversationsCubit(
      repository: repository,
      cacheRepository: cacheRepository,
      deviceCubit: deviceCubit,
    );
    await Future<void>.delayed(Duration.zero);
    return cubit;
  }

  test('merges online devices newest first and de-duplicates by session id', () async {
    final a = _device('a');
    final b = _device('b');
    final repository = FakeConversationRepository();
    repository.seedSessions(a, [
      _session('a-old', DateTime(2026, 1, 1)),
      _session('a-new', DateTime(2026, 1, 5)),
    ]);
    repository.seedSessions(b, [_session('b-mid', DateTime(2026, 1, 3))]);
    final cubit = await build(repository, [a, b]);

    await cubit.refreshAll();

    expect(
      cubit.state.windowItems.map((entry) => entry.conversationId).toList(),
      ['a-new', 'b-mid', 'a-old'],
    );
    expect(cubit.state.items, hasLength(3));
    await cubit.close();
  });

  test('an offline device contributes cached conversations and is never queried', () async {
    final online = _device('online');
    final offline = _device('offline', online: false);
    final repository = _RecordingRepository();
    repository.seedSessions(online, [_session('online-1', DateTime(2026, 1, 5))]);
    cacheStore.setActiveDevice(offline.id);
    cacheStore.applySessionCreated(offline.id, _session('cached-1', DateTime(2026, 1, 4)));
    final cubit = await build(repository, [online, offline]);

    await cubit.refreshAll();

    expect(repository.queriedDeviceIds, ['online']);
    expect(
      cubit.state.windowItems.map((entry) => entry.conversationId).toList(),
      ['online-1', 'cached-1'],
    );
    expect(cubit.state.deviceFailed(offline.id), isFalse);
    await cubit.close();
  });

  test('one failing device keeps the other devices and reports only its own failure', () async {
    final good = _device('good');
    final bad = _device('bad');
    final repository = _PartiallyFailingRepository('bad');
    repository.seedSessions(good, [_session('good-1', DateTime(2026, 1, 5))]);
    repository.seedSessions(bad, [_session('bad-1', DateTime(2026, 1, 6))]);
    final cubit = await build(repository, [good, bad]);

    await cubit.refreshAll();

    expect(cubit.state.windowItems.map((entry) => entry.conversationId).toList(), ['good-1']);
    expect(cubit.state.deviceFailed('bad'), isTrue);
    expect(cubit.state.deviceFailed('good'), isFalse);
    await cubit.close();
  });

  test('a late answer from an older open cannot overwrite the newer list', () async {
    final a = _device('a');
    final repository = _RecordingRepository();
    repository.seedSessions(a, [_session('first', DateTime(2026, 1, 1))]);
    final cubit = await build(repository, [a]);

    final older = Completer<SessionQueryResult>();
    repository.controlled['a'] = older;
    final firstOpen = cubit.refreshAll();

    repository.seedSessions(a, [_session('newer', DateTime(2026, 1, 9))]);
    await cubit.refreshAll();
    expect(cubit.state.windowItems.map((entry) => entry.conversationId).toList(), ['newer']);

    // The superseded answer arrives last and must be ignored.
    older.complete(SessionQueryResult(sessions: [_session('stale', DateTime(2026, 1, 2))], hasMore: false));
    await firstOpen;

    expect(cubit.state.windowItems.map((entry) => entry.conversationId).toList(), ['newer']);
    await cubit.close();
  });

  test('a session that reaches the store after construction appears without a device query', () async {
    final a = _device('a');
    final repository = _RecordingRepository();
    final cubit = await build(repository, [a]);
    expect(cubit.state.windowItems, isEmpty);
    expect(repository.queriedDeviceIds, isEmpty);

    // The sidebar's own section fetch (or a canonical event) puts a conversation
    // in the store while the window is closed. Nothing asked this cubit to
    // refresh, so only the store subscription can surface it.
    cacheStore.applySessionCreated(a.id, _session('sidebar-1', DateTime(2026, 1, 5)));
    await Future<void>.delayed(Duration.zero);

    expect(
      cubit.state.windowItems.map((entry) => entry.conversationId).toList(),
      ['sidebar-1'],
      reason: 'a conversation the store holds is never invisible to the window',
    );
    expect(repository.queriedDeviceIds, isEmpty, reason: 'the store alone answers this state');
    await cubit.close();
  });

  test('a device registry gap never blanks rows the store still holds', () async {
    final a = _device('a');
    final repository = _RecordingRepository();
    cacheStore.setActiveDevice(a.id);
    cacheStore.applySessionCreated(a.id, _session('kept-1', DateTime(2026, 1, 5)));
    final cubit = await build(repository, [a]);
    expect(cubit.state.windowItems, hasLength(1));

    // A reconnect or an inventory fetch that reports no agents is not evidence
    // that the conversations vanished: the daemon still holds them.
    deviceCubit.emitState(const DeviceNoActive(agents: []));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.windowItems, hasLength(1), reason: 'a registry gap must not empty the projection');

    deviceCubit.emitState(DeviceLoading());
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.windowItems, hasLength(1), reason: 'a loading frame must not empty the projection');

    // Opening the window in exactly this state still produces rows and stays
    // honest about the device it cannot reach.
    await cubit.refreshAll();
    expect(cubit.state.windowItems.map((entry) => entry.conversationId).toList(), ['kept-1']);
    expect(repository.queriedDeviceIds, isEmpty, reason: 'no online device means no query');
    await cubit.close();
  });

  test('an empty projection re-reads the device instead of trusting the cached answer', () async {
    final a = _device('a');
    final repository = _StaleCacheRepository();
    repository.seedSessions(a, [_session('fresh-1', DateTime(2026, 1, 5))]);
    final cubit = await build(repository, [a]);
    expect(cubit.state.windowItems, isEmpty);

    // The window is empty: the cheap read is the cache that produced this state,
    // so opening must ask the device for an authoritative answer.
    await cubit.refreshAll();

    expect(repository.cheapReads, 0, reason: 'an empty window must not replay the stale cache');
    expect(repository.authoritativeReads, 1, reason: 'opening an empty window asks the device again');
    expect(
      cubit.state.windowItems.map((entry) => entry.conversationId).toList(),
      ['fresh-1'],
      reason: 'opening an empty window re-reads the device',
    );
    await cubit.close();
  });

  test('a device that failed last time is re-read authoritatively on the next open', () async {
    final cached = _device('cached');
    final flaky = _device('flaky');
    final repository = _FlakyRepository(flaky.id);
    repository.seedSessions(cached, [_session('cached-1', DateTime(2026, 1, 5))]);
    repository.seedSessions(flaky, [_session('flaky-1', DateTime(2026, 1, 6))]);
    // The store already holds one row, so the projection is not empty: only the
    // failed device justifies an authoritative re-read.
    cacheStore.setActiveDevice(cached.id);
    cacheStore.applySessionCreated(cached.id, _session('cached-1', DateTime(2026, 1, 5)));
    final cubit = await build(repository, [cached, flaky]);

    await cubit.refreshAll();
    expect(cubit.state.hasFailedFetch, isTrue);
    expect(cubit.state.windowItems.map((entry) => entry.conversationId).toList(), ['cached-1']);

    // The next open must not replay the answer that hid the device's rows.
    await cubit.refreshAll();
    expect(
      cubit.state.windowItems.map((entry) => entry.conversationId).toList(),
      ['flaky-1', 'cached-1'],
      reason: 'a previously failed device is re-read instead of replayed',
    );
    expect(cubit.state.hasFailedFetch, isFalse);
    await cubit.close();
  });

  test('device refresh transitions through loading to ready', () async {
    final a = _device('a');
    final repository = FakeConversationRepository();
    repository.seedSessions(a, [_session('a-1', DateTime(2026, 1, 5))]);
    final cubit = await build(repository, [a]);

    final states = <ConversationResourceState>[];
    final subscription = cubit.stream.listen(
      (state) => states.add(state.deviceStates[a.id] ?? ConversationResourceState.notLoaded),
    );

    await cubit.refreshDevice(a);

    await Future<void>.delayed(Duration.zero);
    await subscription.cancel();

    expect(states, contains(ConversationResourceState.loading));
    expect(cubit.state.deviceStates[a.id], ConversationResourceState.ready);
    expect(cubit.state.itemsForDevice(a.id), hasLength(1));
    await cubit.close();
  });
}
