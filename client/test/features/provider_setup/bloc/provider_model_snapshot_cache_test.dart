import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

ModelCacheSnapshotDto _snapshot(String modelId) => ModelCacheSnapshotDto(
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

ProviderModelSnapshotCache _cache({
  required Map<String, ProviderModelSnapshotState?> entries,
  int maxCachedDevices = 2,
  List<String>? acceptedRows,
}) {
  return ProviderModelSnapshotCache(
    localDeviceId: 'local',
    freshness: const Duration(hours: 1),
    now: () => DateTime.utc(2026, 12, 16, 12),
    isClosed: () => false,
    onEntryChanged: (key, entry) => entries[key] = entry,
    maxCachedDevices: maxCachedDevices,
    onAcceptedSnapshot: (rowKey, _) => acceptedRows?.add(rowKey),
  );
}

void main() {
  test('binding/loading preserve the acceptance token while authority retires it', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    expect(cache.applyBinding(slot, 'binding-a', 1), isTrue);
    final initial = cache.currentTokenFor(slot);
    expect(initial.authorityVersion, 0);
    expect(cache.isTokenCurrent(initial), isTrue);

    cache.markLoading(slot, resetAuthoritative: false);
    expect(cache.isTokenCurrent(initial), isTrue, reason: 'loading is not accepted authority');

    final first = cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('one'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 1,
      ),
      order: cache.allocateOrder(),
      rowKey: 'local',
      updateDisplayNames: true,
    );
    expect(first.accepted, isTrue);
    expect(cache.isTokenCurrent(initial), isFalse);
    final firstToken = first.token!;
    expect(cache.isTokenCurrent(firstToken), isTrue);

    expect(cache.applyBinding(slot, 'binding-b', 2), isTrue);
    expect(
      cache.isTokenCurrent(firstToken),
      isTrue,
      reason: 'binding resolution alone must not discard a valid catalog fallback',
    );

    final second = cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('two'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-b',
        startSequence: 2,
      ),
      order: cache.allocateOrder(),
      rowKey: 'local',
      updateDisplayNames: true,
    );
    expect(second.accepted, isTrue);
    expect(cache.isTokenCurrent(firstToken), isFalse);
    final secondToken = second.token!;

    cache.markLoading(slot, resetAuthoritative: false);
    expect(cache.isTokenCurrent(secondToken), isTrue);

    expect(cache.invalidateDevice(logicalKey: 'local', cutoff: 2), isTrue);
    expect(cache.isTokenCurrent(secondToken), isFalse);
  });

  test('ordered acceptance rejects an older sequence after a newer authority', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final acceptedRows = <String>[];
    final cache = _cache(entries: entries, acceptedRows: acceptedRows);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    final newer = _snapshot('newer');
    expect(
      cache
          .acceptWithProvenance(
            slot: slot,
            snapshot: newer,
            provenance: const SnapshotTransportProvenance(
              transportKey: 'binding-a',
              startSequence: 5,
            ),
            order: cache.allocateOrder(),
            rowKey: 'local',
            updateDisplayNames: true,
          )
          .accepted,
      isTrue,
    );

    final rejected = cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('older'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 4,
      ),
      order: cache.allocateOrder(),
      rowKey: 'local',
      updateDisplayNames: true,
    );
    expect(rejected.accepted, isFalse);
    expect(identical(slot.snapshotState.snapshot, newer), isTrue);
    expect(acceptedRows, ['local']);
  });

  test('eviction preserves persistent invalidation provenance and never evicts active work', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries, maxCachedDevices: 1);
    addTearDown(cache.dispose);

    final active = cache.obtainSlot('device-1');
    final activeToken = Object();
    active.activeRaw.add(activeToken);
    final protectedSecond = cache.obtainSlot('device-2');
    expect(cache.cachedDeviceCount, 2);
    expect(identical(cache.peekSlot('device-1'), active), isTrue);
    expect(identical(cache.peekSlot('device-2'), protectedSecond), isTrue);

    active.activeRaw.remove(activeToken);
    cache.evictIdleSlotsIfNeeded();
    expect(cache.cachedDeviceCount, 1);

    expect(cache.invalidateDevice(logicalKey: 'device-1', cutoff: 5), isFalse);
    final third = cache.obtainSlot('device-3');
    expect(cache.cachedDeviceCount, 1);
    cache.invalidateDevice(logicalKey: 'device-3', cutoff: 5);
    final recreated = cache.obtainSlot('device-1');
    expect(identical(recreated, third), isFalse);
    final decision = cache.acceptWithProvenance(
      slot: recreated,
      snapshot: _snapshot('stale'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-device-1',
        startSequence: 5,
      ),
      order: cache.allocateOrder(),
      rowKey: 'device-1',
      updateDisplayNames: false,
    );
    expect(decision.shouldRetryAfterCutoff, isTrue);
    expect(cache.peekSlot('device-1')?.snapshotState.snapshot, isNull);
  });

  test('recovery intent migrates to the new binding epoch', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    slot.updateTarget(
      targetKey: 'provider|model',
      providerId: 'provider',
      modelId: 'model',
      agent: null,
    );
    slot.recoveryIntent = ModelSnapshotRecoveryIntent(
      id: 1,
      targetKey: 'provider|model',
      invalidationEpoch: slot.invalidationEpoch,
      bindingEpoch: slot.bindingEpoch,
      capabilityEpoch: slot.capabilityEpoch,
    );
    expect(cache.applyBinding(slot, 'binding-b', 2), isTrue);
    expect(slot.recoveryIntent?.bindingEpoch, slot.bindingEpoch);
    expect(slot.recoveryIntent?.matchesEpochs(slot), isTrue);
  });
}
