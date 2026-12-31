import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

ModelCacheSnapshotDto _snapshot(
  String modelId, {
  String displayName = 'Provider',
}) => ModelCacheSnapshotDto(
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

ProviderModelSnapshotCache _cache({
  required Map<String, ProviderModelSnapshotState?> entries,
  int maxCachedDevices = 2,
}) {
  return ProviderModelSnapshotCache(
    localDeviceId: 'local',
    freshness: const Duration(hours: 1),
    now: () => DateTime.utc(2026, 12, 16, 12),
    isClosed: () => false,
    onEntryChanged: (key, entry) => entries[key] = entry,
    maxCachedDevices: maxCachedDevices,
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
    );
    expect(first.accepted, isTrue);
    expect(slot.snapshotState.displayNames, {'provider': 'Provider'});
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
    );
    expect(second.accepted, isTrue);
    expect(slot.snapshotState.displayNames, {'provider': 'Provider'});
    expect(cache.isTokenCurrent(firstToken), isFalse);
    final secondToken = second.token!;

    cache.markLoading(slot, resetAuthoritative: false);
    expect(cache.isTokenCurrent(secondToken), isTrue);
    expect(cache.applyDisplayNamesForToken(firstToken, const {'provider': 'Stale'}), isFalse);

    expect(cache.invalidateDevice(logicalKey: 'local', cutoff: 2), isTrue);
    expect(cache.isTokenCurrent(secondToken), isFalse);
    expect(cache.applyDisplayNamesForToken(secondToken, const {'provider': 'Stale'}), isFalse);
  });

  test('ordered acceptance rejects an older sequence after a newer authority', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    final newer = _snapshot('newer', displayName: 'Newer Provider');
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
          )
          .accepted,
      isTrue,
    );
    expect(slot.snapshotState.displayNames, {'provider': 'Newer Provider'});

    final rejected = cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('older', displayName: 'Older Provider'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 4,
      ),
      order: cache.allocateOrder(),
    );
    expect(rejected.accepted, isFalse);
    expect(identical(slot.snapshotState.snapshot, newer), isTrue);
    expect(
      slot.snapshotState.displayNames,
      {'provider': 'Newer Provider'},
      reason: 'stale acceptance must not overwrite projected display names',
    );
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
    );
    expect(decision.shouldRetryAfterCutoff, isTrue);
    expect(cache.peekSlot('device-1')?.snapshotState.snapshot, isNull);
    expect(cache.peekSlot('device-1')?.snapshotState.displayNames, isEmpty);
  });

  test('authoritative names update the slot without bumping snapshotRevision and retire authority', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('one'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 1,
      ),
      order: cache.allocateOrder(),
    );
    final acceptedToken = cache.currentTokenFor(slot);
    final acceptedRevision = slot.snapshotState.snapshotRevision;
    expect(slot.snapshotState.displayNames, {'provider': 'Provider'});

    expect(
      cache.applyAuthoritativeDisplayNames(
        slot: slot,
        names: const {'provider': 'Renamed'},
        cutoff: 2,
      ),
      isTrue,
    );
    expect(slot.snapshotState.displayNames, {'provider': 'Renamed'});
    expect(slot.snapshotState.snapshot, isNull);
    expect(slot.snapshotState.snapshotRevision, 0);
    expect(acceptedRevision, greaterThan(0));
    expect(cache.isTokenCurrent(acceptedToken), isFalse);
    expect(cache.hasActiveCatalogWork('local', slot), isFalse);
  });

  test('list fallback names for a current token never bump snapshotRevision', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    final accepted = cache.acceptWithProvenance(
      slot: slot,
      snapshot: const ModelCacheSnapshotDto(instances: [], recent: []),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 1,
      ),
      order: cache.allocateOrder(),
    );
    final token = accepted.token!;
    final revision = slot.snapshotState.snapshotRevision;
    expect(slot.snapshotState.displayNames, isEmpty);

    expect(cache.applyDisplayNamesForToken(token, const {'a': 'Fallback'}), isTrue);
    expect(slot.snapshotState.displayNames, {'a': 'Fallback'});
    expect(slot.snapshotState.snapshotRevision, revision);
  });

  test('binding retirement keeps the last accepted snapshot as display-only and replacement clears it', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    final accepted = _snapshot('one', displayName: 'Provider One');
    expect(
      cache
          .acceptWithProvenance(
            slot: slot,
            snapshot: accepted,
            provenance: const SnapshotTransportProvenance(
              transportKey: 'binding-a',
              startSequence: 1,
            ),
            order: cache.allocateOrder(),
          )
          .accepted,
      isTrue,
    );
    final revision = slot.snapshotState.snapshotRevision;

    cache.retireForBindingChange(slot, 2, displayedOwnerKey: 'owner-a');
    final retired = entries['local']!;
    expect(retired.snapshot, isNull, reason: 'retired authority is not an accepted snapshot');
    expect(retired.displayNames, isEmpty, reason: 'retired names are not accepted names');
    expect(retired.isAuthoritative, isFalse);
    expect(retired.hasCatalogState, isFalse);
    expect(identical(retired.retainedDisplay?.snapshot, accepted), isTrue);
    expect(retired.retainedDisplay?.displayNames, {'provider': 'Provider One'});
    expect(retired.displaySnapshotFor('owner-a'), isNull, reason: 'no display outside a running reload');
    expect(retired.snapshotRevision, revision, reason: 'retiring is not a new acceptance');
    expect(cache.isFresh(slot), isFalse);

    cache.markLoading(slot, resetAuthoritative: false);
    final loading = entries['local']!;
    expect(loading.isLoading, isTrue);
    expect(loading.displaySnapshotFor('owner-a'), same(accepted));
    expect(loading.visibleDisplayNamesFor('owner-a'), {'provider': 'Provider One'});
    expect(loading.displaySnapshotFor('owner-b'), isNull, reason: 'another conversation never sees it');
    expect(loading.visibleDisplayNamesFor('owner-b'), isEmpty);

    expect(cache.applyBinding(slot, 'binding-b', 2), isTrue);
    final replacement = _snapshot('two', displayName: 'Provider Two');
    expect(
      cache
          .acceptWithProvenance(
            slot: slot,
            snapshot: replacement,
            provenance: const SnapshotTransportProvenance(
              transportKey: 'binding-b',
              startSequence: 3,
            ),
            order: cache.allocateOrder(),
          )
          .accepted,
      isTrue,
    );
    expect(slot.snapshotState.retainedDisplay, isNull);
    expect(identical(slot.snapshotState.snapshot, replacement), isTrue);
    expect(slot.snapshotState.displayNames, {'provider': 'Provider Two'});
    expect(slot.snapshotState.snapshotRevision, revision + 1);
  });

  test('target retirement clears the display-only retained snapshot', () {
    final entries = <String, ProviderModelSnapshotState?>{};
    final cache = _cache(entries: entries);
    addTearDown(cache.dispose);

    final slot = cache.obtainSlot('local');
    cache.applyBinding(slot, 'binding-a', 1);
    cache.acceptWithProvenance(
      slot: slot,
      snapshot: _snapshot('one'),
      provenance: const SnapshotTransportProvenance(
        transportKey: 'binding-a',
        startSequence: 1,
      ),
      order: cache.allocateOrder(),
    );
    cache.retireForBindingChange(slot, 2, displayedOwnerKey: 'owner-a');
    expect(slot.snapshotState.retainedDisplay, isNotNull);

    cache.retireForTargetChange(slot, 3);
    expect(slot.snapshotState.retainedDisplay, isNull);
    expect(slot.snapshotState.displaySnapshotFor('owner-a'), isNull);
    expect(entries['local']?.displaySnapshotFor('owner-a'), isNull);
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
