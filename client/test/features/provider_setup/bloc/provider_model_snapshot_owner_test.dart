import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_owner.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

class _FakeOwnerClient implements ProviderSetupClient {
  int modelSnapshotCalls = 0;
  int _sequence = 0;

  @override
  int get modelSnapshotStartSequence => _sequence;

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async => 'binding-${agent?.id ?? 'local'}';

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls += 1;
    _sequence += 1;
    return const ModelCacheSnapshotDto(instances: [], recent: []);
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream.empty();

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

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

  test('closed owner returns early for ensure and catalog fetches', () async {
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
    expect(
      await owner.fetchAcceptedSnapshotForCatalog(
        agent: _device('device-1'),
        rowKey: 'device-1',
      ),
      isNull,
    );
    expect(client.modelSnapshotCalls, 0);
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
    expect(
      await owner.fetchAcceptedSnapshotForCatalog(
        agent: _device('device-1'),
        rowKey: 'device-1',
      ),
      isNull,
    );
    expect(client.modelSnapshotCalls, 0);
    expect(entries, isEmpty);
  });
}
