import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_owner.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

class _FakeOwnerClient implements ProviderSetupClient {
  int modelSnapshotCalls = 0;
  int listInstancesCalls = 0;
  List<ProviderInstanceDto> listInstancesResult = const [];
  Future<List<ProviderInstanceDto>> Function()? listInstancesLatency;
  int _sequence = 0;
  final modelUpdatesController = StreamController<ModelCacheUpdateEvent>.broadcast();
  final modelSnapshotsController = StreamController<ModelSnapshotPublication>.broadcast();
  ModelCacheSnapshotDto snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
  Future<ModelCacheSnapshotDto> Function()? modelSnapshotLatency;

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    listInstancesCalls += 1;
    await listInstancesLatency?.call();
    return listInstancesResult;
  }

  @override
  int get modelSnapshotStartSequence => _sequence;

  @override
  int get modelSnapshotProvenanceSequence => _sequence;

  int nextTransportSequence() => ++_sequence;

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async => 'binding-${agent?.id ?? 'local'}';

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls += 1;
    _sequence += 1;
    final latency = modelSnapshotLatency;
    if (latency != null) return latency();
    return snapshotResult;
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => modelUpdatesController.stream;

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => modelSnapshotsController.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

ModelCacheSnapshotDto _nonEmptySnapshot(String modelId) => ModelCacheSnapshotDto(
  instances: [
    ModelCacheInstanceDto(
      id: 'provider',
      displayName: 'Provider',
      status: 'ready',
      isDefault: true,
      cacheStatus: 'fetched',
      models: [ModelCacheModelDto(id: modelId)],
    ),
  ],
  recent: const [],
);

ProviderModelSnapshotOwner _owner(
  _FakeOwnerClient client, {
  required bool Function() isClosed,
  required void Function(String key, ProviderModelSnapshotState? entry) onEntry,
  int maxCachedDevices = 32,
}) {
  return ProviderModelSnapshotOwner(
    client: client,
    localDeviceId: 'local',
    freshness: const Duration(hours: 1),
    now: () => DateTime.utc(2026, 12, 16, 12),
    isClosed: isClosed,
    onEntryChanged: onEntry,
    maxCachedDevices: maxCachedDevices,
  );
}

DeviceConfig _device(String id) => DeviceConfig(id: id, name: id, hardwareId: id);

void main() {
  test('bounded cache keeps the most recent idle device slots only', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) {
        if (entry == null) {
          entries.remove(key);
        } else {
          entries[key] = entry;
        }
      },
      maxCachedDevices: 2,
    );
    addTearDown(owner.dispose);

    for (final id in ['device-1', 'device-2', 'device-3']) {
      await owner.ensureModelSnapshot(
        agent: _device(id),
        providerId: 'provider',
        modelId: 'model-$id',
      );
    }
    expect(owner.cachedDeviceCount, 2);
    expect(entries.keys, unorderedEquals(<String>['device-2', 'device-3']));
    expect(client.modelSnapshotCalls, 3);

    // Touching device-2 refreshes its recency; device-3 is now least recent.
    await owner.ensureModelSnapshot(
      agent: _device('device-2'),
      providerId: 'provider',
      modelId: 'model-device-2',
    );
    expect(client.modelSnapshotCalls, 3, reason: 'fresh cache hit sends no command');

    await owner.ensureModelSnapshot(
      agent: _device('device-4'),
      providerId: 'provider',
      modelId: 'model-device-4',
    );
    expect(owner.cachedDeviceCount, 2);
    expect(entries.keys, unorderedEquals(<String>['device-2', 'device-4']));
    expect(entries.containsKey('device-3'), isFalse);
  });

  test('closed owner returns early for ensure and catalog ensures', () async {
    final client = _FakeOwnerClient();
    var closed = false;
    final owner = _owner(
      client,
      isClosed: () => closed,
      onEntry: (_, _) {},
    );
    addTearDown(owner.dispose);

    closed = true;
    expect(
      await owner.ensureModelSnapshot(
        agent: _device('device-1'),
        providerId: 'provider',
        modelId: 'model',
      ),
      isNull,
    );
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 0);
    expect(client.listInstancesCalls, 0);
    expect(owner.cachedDeviceCount, 0);
  });

  test('disposed owner returns early without requests or emissions', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    owner.dispose();

    expect(
      await owner.ensureModelSnapshot(
        agent: _device('device-1'),
        providerId: 'provider',
        modelId: 'model',
      ),
      isNull,
    );
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 0);
    expect(client.listInstancesCalls, 0);
    expect(entries, isEmpty);
  });

  test('invalidated provenance survives slot eviction and clear without a slot', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) {
        if (entry == null) {
          entries.remove(key);
        } else {
          entries[key] = entry;
        }
      },
      maxCachedDevices: 2,
    );
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    final external = client.nextTransportSequence();
    owner.invalidate(agent: _device('device-1'));
    await owner.ensureModelSnapshot(
      agent: _device('device-2'),
      providerId: 'provider',
      modelId: 'model',
    );
    await owner.ensureModelSnapshot(
      agent: _device('device-3'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(owner.cachedDeviceCount, 2);

    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-1',
        snapshot: _nonEmptySnapshot('stale-after-eviction'),
        transportKey: 'binding-device-1',
        startSequence: external,
      ),
    );
    await pumpEventQueue();
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      isNot('stale-after-eviction'),
      reason: 'evicting an invalidated slot must not drop its rejection tombstone',
    );

    await owner.ensureModelSnapshot(
      agent: _device('device-4'),
      providerId: 'provider',
      modelId: 'model',
    );
    await owner.ensureModelSnapshot(
      agent: _device('device-5'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(owner.cachedDeviceCount, 2);
    expect(owner.invalidate(agent: _device('device-4')), isTrue);
    await owner.ensureModelSnapshot(
      agent: _device('device-6'),
      providerId: 'provider',
      modelId: 'model',
    );
    await owner.ensureModelSnapshot(
      agent: _device('device-7'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(entries.containsKey('device-4'), isFalse);
    final beforeClear = client.nextTransportSequence();
    expect(
      owner.invalidate(agent: _device('device-4')),
      isFalse,
      reason: 'clear without a retained slot still records invalidation provenance',
    );
    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-4',
        snapshot: _nonEmptySnapshot('stale-after-clear'),
        transportKey: 'binding-device-4',
        startSequence: beforeClear,
      ),
    );
    await pumpEventQueue();
    expect(
      entries['device-4']?.snapshot?.instances.single.models.single.id,
      isNot('stale-after-clear'),
      reason: 'a cleared evicted target must reject a late publication',
    );
  });

  test('real local identity update is attributed without an agent row', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: null,
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);
    client.modelUpdatesController.add(
      const ModelCacheUpdateEvent(
        providerInstanceId: 'provider',
        status: 'updated',
        deviceId: 'local',
      ),
    );
    await pumpEventQueue();
    expect(
      client.modelSnapshotCalls,
      2,
      reason: 'transport-supplied local identity must match the agentless local slot',
    );
  });

  test('attributable publication suppresses the capability follow-up', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);
    final cutoff = client.modelSnapshotProvenanceSequence;
    client.modelUpdatesController.add(
      const ModelCacheUpdateEvent(
        providerInstanceId: 'provider',
        status: 'updated',
        deviceId: 'device-1',
      ),
    );
    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-1',
        snapshot: _nonEmptySnapshot('attributed-model'),
        transportKey: 'binding-device-1',
        startSequence: cutoff + 1,
      ),
    );
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 1);
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'attributed-model',
    );
  });

  test('thinking-only ensure never triggers the empty-snapshot list fallback', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);
    expect(client.listInstancesCalls, 0);
    expect(entries['device-1']?.displayNames, isEmpty);
  });

  test('empty snapshot fallback suppresses blank/failing list once per authority until force or Online', () async {
    final client = _FakeOwnerClient()
      ..listInstancesResult = const [
        ProviderInstanceDto(
          id: ' ',
          templateId: 't',
          displayName: ' ',
          protocol: 'http',
          authMethod: 'api_key',
          status: 'ready',
          isDefault: true,
          configRevision: 1,
          credentialRevision: 1,
        ),
        ProviderInstanceDto(
          id: 'provider',
          templateId: 't',
          displayName: '   ',
          protocol: 'http',
          authMethod: 'api_key',
          status: 'ready',
          isDefault: false,
          configRevision: 1,
          credentialRevision: 1,
        ),
      ];
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 1);
    expect(client.listInstancesCalls, 1, reason: 'one list fallback for the empty snapshot');
    expect(entries['device-1']?.displayNames, isEmpty);

    for (var i = 0; i < 3; i++) {
      await owner.ensureDisplayNames(agent: _device('device-1'));
    }
    expect(client.modelSnapshotCalls, 1);
    expect(client.listInstancesCalls, 1, reason: 'failure suppression holds without force/invalidation');
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(entries['device-1']?.snapshotRevision, 1);

    client.listInstancesResult = const [
      ProviderInstanceDto(
        id: 'provider',
        templateId: 't',
        displayName: 'Fallback Provider',
        protocol: 'http',
        authMethod: 'api_key',
        status: 'ready',
        isDefault: true,
        configRevision: 1,
        credentialRevision: 1,
      ),
    ];
    await owner.ensureDisplayNames(agent: _device('device-1'), force: true);
    expect(client.modelSnapshotCalls, 2);
    expect(client.listInstancesCalls, 2);
    expect(entries['device-1']?.displayNames, {'provider': 'Fallback Provider'});
    expect(
      entries['device-1']?.snapshotRevision,
      1,
      reason: 'fallback names and identical snapshot acceptance never bump snapshotRevision',
    );
  });

  test('Offline->Online recovers a failed targetless catalog snapshot once', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = _nonEmptySnapshot('model'); // non-empty succeeds first
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 1);
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});

    owner.invalidate(agent: _device('device-1'));
    // Simulate a failing empty catalog snapshot without a fallback completion.
    client.snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
    client.listInstancesResult = const [];
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 2);
    expect(client.listInstancesCalls, 1);
    expect(entries['device-1']?.hasError, isFalse);

    // The fallback failure is suppressed, and an Online edge retries once.
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1);
    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 2, reason: 'snapshot itself succeeded; no snapshot refetch');
    expect(client.listInstancesCalls, 2, reason: 'Online clears suppression and retries fallback once');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 2, reason: 'suppressed again after the retry');
  });

  test('Offline->Online retries a suppressed empty-snapshot names list with an active thinking target', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(entries['device-1']?.displayNames, isEmpty);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'empty snapshot triggers the single list fallback');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'suppressed once per accepted snapshot authority');

    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 1, reason: 'Online retries only the list, never a second snapshot');
    expect(client.listInstancesCalls, 2, reason: 'Online clears suppression and retries the names list once');

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 2, reason: 'suppressed again after the Online retry');
  });

  test('Offline->Online recovers a failed thinking read and retries the suppressed names list', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    const emptySnapshot = ModelCacheSnapshotDto(instances: [], recent: []);
    client.snapshotResult = emptySnapshot;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);
    expect(entries['device-1']?.displayNames, isEmpty);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'empty snapshot triggers the single list fallback');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'list failure is suppressed');

    var failRefresh = true;
    client.modelSnapshotLatency = () async {
      if (failRefresh) {
        failRefresh = false;
        throw StateError('offline');
      }
      return emptySnapshot;
    };
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
      force: true,
    );
    expect(client.modelSnapshotCalls, 2);
    expect(entries['device-1']?.hasError, isTrue);

    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(
      client.modelSnapshotCalls,
      3,
      reason: 'Online recovers the failed thinking read instead of being consumed by list recovery',
    );
    expect(
      client.listInstancesCalls,
      2,
      reason: 'list fallback is re-evaluated after the recovered snapshot authority',
    );
    expect(entries['device-1']?.hasError, isFalse);
    expect(entries['device-1']?.snapshot, isNotNull);
  });

  test('Offline->Online while a thinking refresh is pending records recovery before re-evaluating the list', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    const emptySnapshot = ModelCacheSnapshotDto(instances: [], recent: []);
    client.snapshotResult = emptySnapshot;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'empty snapshot triggers the single list fallback');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 1, reason: 'list failure is suppressed');

    final pendingRefresh = Completer<ModelCacheSnapshotDto>();
    var pendingCount = 1;
    client.modelSnapshotLatency = () {
      if (pendingCount > 0) {
        pendingCount -= 1;
        return pendingRefresh.future;
      }
      return Future.value(emptySnapshot);
    };

    final refresh = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
      force: true,
    );
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 2);
    expect(entries['device-1']?.isLoading, isTrue);

    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 2, reason: 'Online while the thinking read is pending issues no parallel snapshot read');
    expect(client.listInstancesCalls, 1, reason: 'list recovery waits for the in-flight thinking read to settle');

    pendingRefresh.completeError(StateError('offline'));
    await refresh;
    await pumpEventQueue();
    expect(
      client.modelSnapshotCalls,
      3,
      reason: 'the Online edge recorded a recovery intent consumed after the pending thinking read fails',
    );
    expect(
      client.listInstancesCalls,
      2,
      reason: 'list fallback is re-evaluated after the recovered snapshot authority',
    );
    expect(entries['device-1']?.hasError, isFalse);
  });

  test('Offline->Online arriving during the first names list flight retries the list once', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    final gate = Completer<List<ProviderInstanceDto>>();
    client
      ..snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: [])
      ..listInstancesResult = const []
      ..listInstancesLatency = (() => gate.future);
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);

    final load = owner.ensureDisplayNames(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.listInstancesCalls, 1);

    owner.noteDeviceCameOnline(agent: _device('device-1'));
    gate.complete(const []);
    await load;
    expect(client.modelSnapshotCalls, 1, reason: 'the edge must not refetch the accepted snapshot');
    expect(client.listInstancesCalls, 2, reason: 'the edge during the first list flight retries the list once');

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.listInstancesCalls, 2, reason: 'the failed retry is suppressed again');
  });

  test('Offline->Online defers a pending list retry until pending thinking settles with names', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    const emptySnapshot = ModelCacheSnapshotDto(instances: [], recent: []);
    client.snapshotResult = emptySnapshot;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(client.modelSnapshotCalls, 1);

    final listGate = Completer<List<ProviderInstanceDto>>();
    var listCallIndex = 0;
    client.listInstancesLatency = () {
      listCallIndex += 1;
      if (listCallIndex == 1) return listGate.future;
      return Future.value(const <ProviderInstanceDto>[]);
    };
    final listLoad = owner.ensureDisplayNames(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.listInstancesCalls, 1);
    expect(entries['device-1']?.displayNames, isEmpty);

    final thinkingGate = Completer<ModelCacheSnapshotDto>();
    client.modelSnapshotLatency = () => thinkingGate.future;
    final thinkingRefresh = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model',
      force: true,
    );
    await pumpEventQueue();
    expect(client.modelSnapshotCalls, 2);
    expect(entries['device-1']?.isLoading, isTrue);

    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();

    listGate.complete(const []);
    await listLoad;
    expect(
      client.listInstancesCalls,
      1,
      reason: 'deferring to thinking recovery must not arm the pending list flight immediate retry',
    );

    const namedSnapshot = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider',
          displayName: 'Provider',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model')],
        ),
      ],
      recent: [],
    );
    thinkingGate.complete(namedSnapshot);
    await thinkingRefresh;
    await pumpEventQueue();

    expect(client.listInstancesCalls, 1, reason: 'thinking names satisfy the catalog without a list retry');
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
  });


  test('publication accepted by the owner updates projected display names', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-1',
        snapshot: _nonEmptySnapshot('published-model'),
        transportKey: 'binding-device-1',
        startSequence: 1,
      ),
    );
    await pumpEventQueue();
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'published-model');
    expect(client.modelSnapshotCalls, 0);
  });

  test('authoritative display-name sync is request-free and identical names are a zero-emit no-op', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final emitted = <ProviderModelSnapshotState?>[];
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) {
        entries[key] = entry;
        emitted.add(entry);
      },
    );
    addTearDown(owner.dispose);

    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {'a': 'Provider A'},
    );
    expect(entries['device-1']?.displayNames, {'a': 'Provider A'});
    expect(entries['device-1']?.snapshot, isNull);
    expect(entries['device-1']?.snapshotRevision, 0);
    expect(client.modelSnapshotCalls, 0);
    expect(client.listInstancesCalls, 0);

    final before = emitted.length;
    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {'a': 'Provider A'},
    );
    expect(emitted.length, before, reason: 'identical names with no active work emit nothing');
  });

  test('authoritative setup name projection is reused by catalog ensure and thinking ensure replaces it', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {'a': 'Provider A'},
    );
    expect(entries['device-1']?.displayNames, {'a': 'Provider A'});
    expect(entries['device-1']?.snapshot, isNull);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 0, reason: 'non-forced catalog ensure reuses the setup projection');
    expect(client.listInstancesCalls, 0);
    expect(entries['device-1']?.displayNames, {'a': 'Provider A'});

    client.snapshotResult = _nonEmptySnapshot('model-1');
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'a',
      modelId: 'model-1',
    );
    expect(client.modelSnapshotCalls, 1, reason: 'thinking ensure still fetches once after authority retires');
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
  });

  test('authoritative empty names after last-instance removal survive catalog ensure until invalidation', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = _nonEmptySnapshot('model-1');
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-1',
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
    expect(client.modelSnapshotCalls, 1);

    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {},
    );
    expect(entries['device-1']?.displayNames, isEmpty);
    expect(entries['device-1']?.snapshot, isNull);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 1, reason: 'empty authoritative projection is reused by catalog ensure');
    expect(client.listInstancesCalls, 0, reason: 'no list fallback for an authoritative empty projection');
    expect(entries['device-1']?.displayNames, isEmpty);

    owner.invalidate(agent: _device('device-1'));
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 2, reason: 'invalidation retires the projection and the next catalog ensure refetches once');
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
  });

  test('clearDevice-style invalidation removes names and snapshot together', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) {
        if (entry == null) {
          entries.remove(key);
        } else {
          entries[key] = entry;
        }
      },
    );
    addTearDown(owner.dispose);

    client.snapshotResult = _nonEmptySnapshot('model');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
    expect(entries['device-1']?.snapshot, isNotNull);

    expect(owner.invalidate(agent: _device('device-1')), isTrue);
    expect(entries.containsKey('device-1'), isFalse);
  });

  test('provider mutation retires thinking authority and next ensure updates both together', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = _nonEmptySnapshot('model-1');
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-1',
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(client.modelSnapshotCalls, 1);

    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {'provider': 'Renamed Provider'},
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Renamed Provider'});
    expect(entries['device-1']?.snapshot, isNull, reason: 'thinking authority is retired with the name change');
    expect(client.modelSnapshotCalls, 1);
    expect(client.listInstancesCalls, 0);

    client.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider',
          displayName: 'Fresh Provider',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-1')],
        ),
      ],
      recent: const [],
    );
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 1, reason: 'catalog ensure reuses the authoritative setup projection');
    expect(client.listInstancesCalls, 0);
    expect(entries['device-1']?.displayNames, {'provider': 'Renamed Provider'});
    expect(entries['device-1']?.snapshot, isNull);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-1',
    );
    expect(client.modelSnapshotCalls, 2, reason: 'thinking ensure re-fetches once after snapshot authority retired');
    expect(entries['device-1']?.displayNames, {'provider': 'Fresh Provider'});
    expect(entries['device-1']?.snapshot?.instances.single.displayName, 'Fresh Provider');
  });

  test('targetless capability update invalidates an authoritative-empty name projection until next ensure', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {'provider': 'Provider'},
    );
    owner.applyAuthoritativeDisplayNames(
      agent: _device('device-1'),
      displayNames: const {},
    );
    expect(entries['device-1']?.hasAuthoritativeDisplayNames, isTrue);
    expect(entries['device-1']?.displayNames, isEmpty);

    client.modelUpdatesController.add(
      const ModelCacheUpdateEvent(
        providerInstanceId: 'provider',
        status: 'updated',
        deviceId: 'device-1',
      ),
    );
    await pumpEventQueue();

    client.snapshotResult = _nonEmptySnapshot('model');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(
      client.modelSnapshotCalls,
      1,
      reason: 'matching updated retires the authoritative-empty projection and catalog ensure refetches once',
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
  });

  test('targetless capability update invalidates names and snapshot until next ensure', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = _nonEmptySnapshot('model');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
    expect(entries['device-1']?.snapshot, isNotNull);

    client.modelUpdatesController.add(
      const ModelCacheUpdateEvent(
        providerInstanceId: 'provider',
        status: 'updated',
        deviceId: 'device-1',
      ),
    );
    await pumpEventQueue();
    expect(entries['device-1']?.snapshot, isNull);
    expect(entries['device-1']?.displayNames, isEmpty);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 2);
    expect(entries['device-1']?.displayNames, {'provider': 'Provider'});
  });

  test('evicted slot retires its fallback suppression before the new slot sees an Online edge', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) {
        if (entry == null) {
          entries.remove(key);
        } else {
          entries[key] = entry;
        }
      },
      maxCachedDevices: 1,
    );
    addTearDown(owner.dispose);

    client.snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.modelSnapshotCalls, 1);
    expect(client.listInstancesCalls, 1, reason: 'failed empty list is suppressed for device-1');

    await owner.ensureModelSnapshot(
      agent: _device('device-2'),
      providerId: 'provider',
      modelId: 'model',
    );
    expect(owner.cachedDeviceCount, 1);
    expect(entries.containsKey('device-1'), isFalse, reason: 'device-1 is evicted by the LRU cap');

    // Re-entry on a new slot accepts an empty snapshot publication only.
    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-1',
        snapshot: const ModelCacheSnapshotDto(instances: [], recent: []),
        transportKey: 'binding-device-1',
        startSequence: client.nextTransportSequence(),
      ),
    );
    await pumpEventQueue();
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(entries['device-1']?.displayNames, isEmpty);
    expect(client.listInstancesCalls, 1, reason: 'publication acceptance performs no list request');

    // A fresh slot that never attempted the fallback must not gain stale
    // suppression from the evicted slot's failed list.
    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(
      client.listInstancesCalls,
      1,
      reason: 'eviction retires fallback suppression; the new slot never ran a fallback list',
    );
  });

  test('closed device clear rejects a late fallback list result', () async {
    final client = _FakeOwnerClient();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(
      client,
      isClosed: () => false,
      onEntry: (key, entry) => entries[key] = entry,
    );
    addTearDown(owner.dispose);

    final gate = Completer<List<ProviderInstanceDto>>();
    client
      ..listInstancesResult = const []
      ..listInstancesLatency = (() => gate.future);
    final load = owner.ensureDisplayNames(agent: _device('device-1'));
    await pumpEventQueue();
    owner.invalidate(agent: _device('device-1'));
    gate.complete(const [
      ProviderInstanceDto(
        id: 'provider',
        templateId: 't',
        displayName: 'Stale Provider',
        protocol: 'http',
        authMethod: 'api_key',
        status: 'ready',
        isDefault: true,
        configRevision: 1,
        credentialRevision: 1,
      ),
    ]);
    await load;
    expect(entries['device-1']?.displayNames ?? const {}, isEmpty);
  });
}
