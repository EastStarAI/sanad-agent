import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_owner.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

class _ProvenanceClient implements ProviderSetupClient {
  String bindingKey = 'binding-a';
  String? currentBindingKey = 'binding-a';
  bool failBindingLookup = false;
  bool failCurrentLookup = false;
  bool failRead = false;
  Future<void> Function()? bindingGate;
  int bindingLookupCalls = 0;
  int currentLookupCalls = 0;
  int readSnapshotCalls = 0;
  int listInstancesCalls = 0;
  int _sequence = 0;
  final modelUpdatesController = StreamController<ModelCacheUpdateEvent>.broadcast();
  final modelSnapshotsController = StreamController<ModelSnapshotPublication>.broadcast();
  ModelCacheSnapshotDto snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
  List<ProviderInstanceDto> listInstancesResult = const [];
  Future<void> Function()? readGate;

  @override
  int get modelSnapshotStartSequence => _sequence;

  @override
  int get modelSnapshotProvenanceSequence => _sequence;

  int nextTransportSequence() => ++_sequence;

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async {
    bindingLookupCalls += 1;
    final gate = bindingGate;
    if (gate != null) await gate();
    if (failBindingLookup) throw StateError('binding lookup failed');
    return bindingKey;
  }

  @override
  String? modelSnapshotCurrentBindingKey({DeviceConfig? agent}) {
    currentLookupCalls += 1;
    if (failCurrentLookup) throw StateError('current binding lookup failed');
    return currentBindingKey;
  }

  @override
  Future<ModelSnapshotReadResult> readModelSnapshot({DeviceConfig? agent}) async {
    readSnapshotCalls += 1;
    final start = nextTransportSequence();
    final boundKey = bindingKey;
    final gate = readGate;
    if (gate != null) await gate();
    if (failRead) throw StateError('read failed');
    return ModelSnapshotReadResult(
      snapshot: snapshotResult,
      transportKey: boundKey,
      startSequence: start,
    );
  }

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    nextTransportSequence();
    return snapshotResult;
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    listInstancesCalls += 1;
    return listInstancesResult;
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => modelUpdatesController.stream;

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => modelSnapshotsController.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

ModelCacheSnapshotDto _snapshot(String modelId, {String displayName = 'Provider A'}) => ModelCacheSnapshotDto(
  instances: [
    ModelCacheInstanceDto(
      id: 'provider',
      displayName: displayName,
      status: 'ready',
      isDefault: true,
      cacheStatus: 'fetched',
      models: [ModelCacheModelDto(id: modelId)],
    ),
  ],
  recent: const [],
);

ProviderModelSnapshotOwner _owner(
  _ProvenanceClient client, {
  required void Function(String key, ProviderModelSnapshotState? entry) onEntry,
}) {
  return ProviderModelSnapshotOwner(
    client: client,
    localDeviceId: 'local',
    freshness: const Duration(hours: 1),
    now: () => DateTime.utc(2026, 12, 18, 12),
    isClosed: () => false,
    onEntryChanged: onEntry,
  );
}

DeviceConfig _device(String id) => DeviceConfig(id: id, name: id, hardwareId: id);

void main() {
  test('catalog authority from binding A is not reused for B; one B request resolves both projections', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    // Catalog first while binding A is current.
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 1);
    expect(client.listInstancesCalls, 0, reason: 'named instance skips list fallback');
    expect(entries['device-1']?.displayNames, {'provider': 'Provider A'});

    // Transport switches to binding B while the same logical device and route
    // pair stay equal. Fresh target authority from A must not serve B.
    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    final snapshot = await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-b',
    );
    expect(client.readSnapshotCalls, 2, reason: 'B must fetch once through the ordered path');
    expect(snapshot, isNotNull);
    expect(entries['device-1']?.displayNames, {'provider': 'Provider B'});
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'model-b',
    );
  });

  test('catalog token reuse is qualified: B retires A authority before returning its token', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 1);

    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 2, reason: 'catalog ensure must not reuse A token for B');
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'model-b',
    );
  });

  test('late A result and publication cannot win over B', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a', displayName: 'Provider A')
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    // First request for A stays in flight.
    final gate = Completer<void>();
    client.readGate = () => gate.future;
    final pendingA = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    await pumpEventQueue();
    expect(client.readSnapshotCalls, 1);
    client.readGate = null;

    // Binding B takes over and is admitted while A is still in flight.
    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    final ensuredB = await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-b',
    );
    expect(ensuredB?.instances.single.models.single.id, 'model-b');
    expect(client.readSnapshotCalls, 2);

    // A's late publication carries the retired binding and older sequence.
    client.modelSnapshotsController.add(
      ModelSnapshotPublication(
        deviceId: 'device-1',
        snapshot: _snapshot('model-a', displayName: 'Provider A'),
        transportKey: 'binding-a',
        startSequence: 1,
      ),
    );
    await pumpEventQueue();
    gate.complete();
    await pendingA;
    await pumpEventQueue();
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'model-b',
      reason: 'late A publication/result must not roll back accepted B authority',
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Provider B'});
  });

  test('overlapping catalog and thinking intents on B share one raw request; later catalog hits reuse it', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-b')
      ..currentBindingKey = 'binding-b'
      ..bindingKey = 'binding-b';
    final gate = Completer<void>();
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    client.readGate = () => gate.future;
    final catalog = owner.ensureDisplayNames(agent: _device('device-1'));
    final thinking = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-b',
    );
    await pumpEventQueue();
    expect(client.readSnapshotCalls, 1, reason: 'overlapping intents share one raw request');
    gate.complete();
    await Future.wait([catalog, thinking]);
    expect(client.readSnapshotCalls, 1);
    expect(entries['device-1']?.snapshot, isNotNull);
    expect(entries['device-1']?.displayNames, {'provider': 'Provider A'});

    // A later same-binding catalog hit reuses accepted authority request-free.
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 1);
    expect(client.listInstancesCalls, 0);
  });

  test('repeated failed binding lookups add no requests and never erase accepted binding', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a'
      ..bindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    expect(client.readSnapshotCalls, 1);
    expect(client.bindingLookupCalls, 1);

    // Failed side-effect-free lookups keep same-caller fresh authority cached.
    client.failCurrentLookup = true;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    expect(client.readSnapshotCalls, 1, reason: 'failed lookups never issue per-call requests');
    expect(client.bindingLookupCalls, 1, reason: 'fresh hits never dispatch binding lookups');
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-a');

    // A real transition with a failed dispatch lookup adds no request and does
    // not install an empty binding over the accepted one.
    client
      ..currentBindingKey = 'binding-b'
      ..failCurrentLookup = false
      ..failBindingLookup = true;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    expect(client.readSnapshotCalls, 1);
    expect(client.bindingLookupCalls, 2, reason: 'one attempt for the established transition');
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      isNot('model-a'),
      reason: 'mismatched A authority is never shown as B after a failed lookup',
    );
    expect(entries['device-1']?.hasError, isTrue, reason: 'a failed reload is the failure state');
    expect(entries['device-1']?.retainedDisplay, isNull, reason: 'the retained display ends on failure');

    // The next Online edge resolves the transition without a Retry tap.
    client
      ..failBindingLookup = false
      ..bindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    owner.noteDeviceCameOnline(agent: _device('device-1'));
    await pumpEventQueue();
    expect(client.readSnapshotCalls, 2);
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-b');
  });

  test('Online during a failing binding lookup retries once without a Retry tap', () async {
    final client = _ProvenanceClient()..snapshotResult = _snapshot('model-a');
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);
    final agent = _device('device-1');

    Future<ModelCacheSnapshotDto?> ensure() => owner.ensureModelSnapshot(
      agent: agent,
      providerId: 'provider',
      modelId: 'model-a',
      displayOwnerKey: 'owner-a',
    );
    await ensure();

    final lookup = Completer<void>();
    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B')
      ..bindingGate = () => lookup.future;
    final refresh = ensure();
    owner.noteDeviceCameOnline(agent: agent);
    client.bindingGate = null;
    lookup.completeError(StateError('offline lookup failed after reconnect'));
    expect(await refresh, isNull);
    await pumpEventQueue();

    expect(client.bindingLookupCalls, 3, reason: 'one recovery lookup after the failed lookup');
    expect(client.readSnapshotCalls, 2, reason: 'one replacement read after reconnect');
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-b');
    expect(entries['device-1']?.hasError, isFalse);
    expect(entries['device-1']?.retainedDisplay, isNull);
  });

  test('dispatched-but-unaccepted binding is never used as evidence on failed current lookup', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a'
      ..bindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    expect(client.readSnapshotCalls, 1);
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-a');

    // Dispatch binding B (slot.bindingKey becomes B) while the side-effect-free
    // identity still says A, and fail the read so B is never accepted; accepted
    // provenance stays A.
    client
      ..bindingKey = 'binding-b'
      ..failRead = true
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
      force: true,
    );
    expect(client.readSnapshotCalls, 2);
    expect(client.bindingLookupCalls, 2);
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-a');
    expect(entries['device-1']?.displayNames, {'provider': 'Provider A'});

    // Current lookup is now unknown. The last dispatched binding B must not be
    // treated as evidence: accepted A is retained and no request is added.
    client.failCurrentLookup = true;
    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    expect(
      client.readSnapshotCalls,
      2,
      reason: 'a dispatched-but-unaccepted binding must not cause a retire/refetch on failed lookup',
    );
    expect(client.bindingLookupCalls, 2, reason: 'no dispatch lookup is added');
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'model-a',
      reason: 'previously accepted authority A is retained, not the dispatched B',
    );
    expect(entries['device-1']?.displayNames, {'provider': 'Provider A'});
  });

  test('binding mismatch keeps the last accepted snapshot and names as display only until replacement', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a', displayName: 'Provider A')
      ..bindingKey = 'binding-a'
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
      displayOwnerKey: 'owner-a',
    );
    expect(client.readSnapshotCalls, 1);
    final accepted = entries['device-1']?.snapshot;

    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    final gate = Completer<void>();
    client.readGate = () => gate.future;
    final pending = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
      displayOwnerKey: 'owner-a',
    );
    await pumpEventQueue();
    final retained = entries['device-1'];
    expect(retained?.snapshot, isNull, reason: 'retired authority is not the accepted snapshot');
    expect(retained?.displayNames, isEmpty, reason: 'retained names are display-only');
    expect(retained?.isAuthoritative, isFalse);
    expect(retained?.isLoading, isTrue);
    expect(identical(retained?.retainedDisplay?.snapshot, accepted), isTrue);
    expect(retained?.displaySnapshotFor('owner-a')?.instances.single.models.single.id, 'model-a');
    expect(retained?.visibleDisplayNamesFor('owner-a'), {'provider': 'Provider A'});
    expect(retained?.displaySnapshotFor('owner-b'), isNull, reason: 'another conversation never sees it');
    expect(retained?.visibleDisplayNamesFor('owner-b'), isEmpty);

    gate.complete();
    client.readGate = null;
    await pending;
    expect(entries['device-1']?.retainedDisplay, isNull);
    expect(entries['device-1']?.snapshot?.instances.single.models.single.id, 'model-b');
    expect(entries['device-1']?.displayNames, {'provider': 'Provider B'});
    expect(entries['device-1']?.visibleDisplayNamesFor('owner-a'), {'provider': 'Provider B'});
  });

  test('a route target change drops the display-only retained snapshot', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a', displayName: 'Provider A')
      ..bindingKey = 'binding-a'
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
      displayOwnerKey: 'owner-a',
    );
    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b';
    final refreshGate = Completer<void>();
    client.readGate = () => refreshGate.future;
    final refresh = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
      displayOwnerKey: 'owner-a',
    );
    await pumpEventQueue();
    expect(entries['device-1']?.retainedDisplay, isNotNull);

    final newTarget = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider-2',
      modelId: 'model-c',
    );
    await pumpEventQueue();
    expect(
      entries['device-1']?.retainedDisplay,
      isNull,
      reason: 'a real route/provider change must not keep the old display snapshot',
    );
    expect(entries['device-1']?.displaySnapshotFor('owner-a'), isNull);

    refreshGate.complete();
    client.readGate = null;
    await Future.wait([refresh, newTarget]);
  });

  test('pending binding lookup projects loading on cold and post-retire catalog state', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a'
      ..bindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    final coldGate = Completer<void>();
    client.bindingGate = () => coldGate.future;
    final coldCatalog = owner.ensureDisplayNames(agent: _device('device-1'));
    await pumpEventQueue();
    expect(
      entries['device-1']?.isLoading,
      isTrue,
      reason: 'cold pending binding lookup must project loading so Not reported cannot render',
    );
    coldGate.complete();
    await coldCatalog;
    client.bindingGate = null;
    expect(entries['device-1']?.isLoading, isFalse);
    expect(entries['device-1']?.snapshot, isNotNull);

    final switchGate = Completer<void>();
    client
      ..bindingGate = (() => switchGate.future)
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    final switched = owner.ensureModelSnapshot(
      agent: _device('device-1'),
      providerId: 'provider',
      modelId: 'model-a',
    );
    await pumpEventQueue();
    expect(
      entries['device-1']?.isLoading,
      isTrue,
      reason: 'retired authority plus pending binding lookup must project loading',
    );
    switchGate.complete();
    final result = await switched;
    expect(result?.instances.single.models.single.id, 'model-b');
    expect(entries['device-1']?.isLoading, isFalse);
  });

  test('one side-effect-free binding lookup per catalog ensure on mismatch', () async {
    final client = _ProvenanceClient()
      ..snapshotResult = _snapshot('model-a')
      ..currentBindingKey = 'binding-a';
    final entries = <String, ProviderModelSnapshotState?>{};
    final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
    addTearDown(owner.dispose);

    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 1);
    expect(client.currentLookupCalls, 0, reason: 'legacy/no accepted key needs no current lookup');

    client
      ..bindingKey = 'binding-b'
      ..currentBindingKey = 'binding-b'
      ..snapshotResult = _snapshot('model-b', displayName: 'Provider B');
    final before = client.currentLookupCalls;
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(
      client.currentLookupCalls - before,
      1,
      reason: 'a mismatched catalog ensure performs exactly one side-effect-free lookup',
    );
    expect(client.readSnapshotCalls, 2);
    expect(
      entries['device-1']?.snapshot?.instances.single.models.single.id,
      'model-b',
    );
  });

  test('incomplete thinking pair is rejected before slot mutation or dispatch; catalog still loads', () async {
    final client = _ProvenanceClient()..snapshotResult = _snapshot('model-a');
    final entries = <String, ProviderModelSnapshotState?>{};
    final emitted = <String>[];
    final owner = _owner(
      client,
      onEntry: (key, entry) {
        entries[key] = entry;
        emitted.add(key);
      },
    );
    addTearDown(owner.dispose);

    expect(
      await owner.ensureModelSnapshot(
        agent: _device('device-1'),
        providerId: 'provider',
        modelId: null,
      ),
      isNull,
    );
    expect(
      await owner.ensureModelSnapshot(
        agent: _device('device-1'),
        providerId: '  ',
        modelId: 'model-a',
      ),
      isNull,
    );
    expect(client.readSnapshotCalls, 0);
    expect(client.bindingLookupCalls, 0);
    expect(entries['device-1'], isNull, reason: 'rejected before slot mutation or emission');
    expect(emitted, isEmpty);

    // Catalog without a route still loads.
    await owner.ensureDisplayNames(agent: _device('device-1'));
    expect(client.readSnapshotCalls, 1);
    expect(entries['device-1']?.snapshot, isNotNull);
  });

  test(
    'correct-binding missing descriptor: failed list suppressed, permitted retry adds names but not thinking',
    () async {
      final client = _ProvenanceClient()
        ..snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: [])
        ..currentBindingKey = 'binding-a'
        ..bindingKey = 'binding-a';
      final entries = <String, ProviderModelSnapshotState?>{};
      final owner = _owner(client, onEntry: (key, entry) => entries[key] = entry);
      addTearDown(owner.dispose);

      await owner.ensureModelSnapshot(
        agent: _device('device-1'),
        providerId: 'provider',
        modelId: 'model-a',
      );
      expect(client.readSnapshotCalls, 1);
      // Empty list fallback returns nothing and is suppressed for this authority.
      await owner.ensureDisplayNames(agent: _device('device-1'));
      expect(client.listInstancesCalls, 1);
      await owner.ensureDisplayNames(agent: _device('device-1'));
      expect(client.listInstancesCalls, 1, reason: 'failed fallback stays suppressed');

      // Permitted Online retry succeeds with names only.
      const instance = ProviderInstanceDto(
        id: 'provider',
        templateId: 't',
        displayName: 'Provider Named',
        protocol: 'http',
        authMethod: 'api_key',
        status: 'ready',
        isDefault: true,
        configRevision: 1,
        credentialRevision: 1,
      );
      client.listInstancesResult = const [instance];
      owner.noteDeviceCameOnline(agent: _device('device-1'));
      await pumpEventQueue();
      expect(client.listInstancesCalls, 2);
      expect(entries['device-1']?.displayNames, {'provider': 'Provider Named'});
      expect(
        entries['device-1']?.snapshot?.instances,
        isEmpty,
        reason: 'name fallback never supplies a thinking descriptor',
      );
    },
  );
}
