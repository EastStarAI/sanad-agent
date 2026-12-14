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
