import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';

/// Owns binding resolution, raw/ensure transport flights, follow-up queues and
/// transport provenance handoff to the cache's single acceptance decision.
class ProviderModelSnapshotScheduler {
  ProviderModelSnapshotScheduler({
    required ProviderSetupClient client,
    required ProviderModelSnapshotCache cache,
    required bool Function() isClosed,
    void Function(ProviderModelSnapshotSlot slot)? onFailureRecorded,
  }) : _client = client,
       _cache = cache,
       _isClosed = isClosed,
       _onFailureRecorded = onFailureRecorded;

  final ProviderSetupClient _client;
  final ProviderModelSnapshotCache _cache;
  final bool Function() _isClosed;
  final void Function(ProviderModelSnapshotSlot slot)? _onFailureRecorded;

  final Map<String, _RawFlight> _rawFlights = {};
  final Map<String, _EnsureFlight> _ensureFlights = {};
  final Map<String, _PendingFollowUp> _pendingFollowUps = {};
  final Set<String> _onlineRetrySlots = {};
  int _rawSequence = 0;
  int _requestOrdinal = 0;

  bool get _closed => _isClosed();

  void noteDeviceCameOnline(String logicalKey) {
    _onlineRetrySlots.add(logicalKey);
  }

  int get clientStartSequence {
    try {
      return _client.modelSnapshotProvenanceSequence;
    } catch (_) {
      try {
        return _client.modelSnapshotStartSequence;
      } catch (_) {
        return 0;
      }
    }
  }

  String logicalDeviceIdFor(DeviceConfig? agent) {
    final key = agent?.canonicalDeviceKey;
    if (key != null && key.isNotEmpty) return key;
    return _cache.localDeviceId;
  }

  void _recordDisplayedOwner(ProviderModelSnapshotSlot slot, String? displayOwnerKey) {
    final owner = displayOwnerKey?.trim();
    if (owner == null || owner.isEmpty) return;
    final state = slot.snapshotState;
    if (state.snapshot == null && state.displayNames.isEmpty) return;
    slot.displayedOwnerKey = owner;
  }

  /// Side-effect-free current transport binding identity, distinguished from
  /// a lookup failure. A client that returns `null` does not model transport
  /// binding provenance (legacy no-key support).
  ({bool ok, String? key}) _currentBindingKey(DeviceConfig? agent) {
    try {
      return (ok: true, key: _client.modelSnapshotCurrentBindingKey(agent: agent));
    } on NoSuchMethodError {
      return (ok: true, key: null);
    } on UnimplementedError {
      return (ok: true, key: null);
    } catch (_) {
      return (ok: false, key: null);
    }
  }

  /// Resolves the transport binding for a dispatch, distinguishing legacy
  /// clients that do not implement binding keys (`''`) from a real lookup
  /// failure (`null`).
  Future<String?> _resolveBindingOrNull(DeviceConfig? agent) async {
    try {
      return await _client.modelSnapshotBindingKey(agent: agent);
    } on NoSuchMethodError {
      return '';
    } on UnimplementedError {
      return '';
    } catch (_) {
      return null;
    }
  }

  /// Whether the slot's accepted snapshot authority was produced on the
  /// current transport binding. Legacy authority with no wire transport key is
  /// retained for compatibility. An unknown current lookup is not a change:
  /// retain previously accepted authority without issuing a request, and never
  /// treat the last dispatched binding as accepted evidence; a client without
  /// binding support keeps the existing legacy path.
  bool _authorityMatchesBinding(ProviderModelSnapshotSlot slot, DeviceConfig? agent) {
    final accepted = slot.acceptedTransportKey;
    if (accepted == null) return true;
    final current = _currentBindingKey(agent);
    if (!current.ok) return true;
    if (current.key == null) return true;
    return current.key == accepted;
  }

  /// Projects a pending binding lookup into loading when no accepted snapshot
  /// can cover the pending state, so consumers never render the not-reported
  /// state while a lookup is still outstanding.
  void _beginBindingLookup(ProviderModelSnapshotSlot slot, {required bool projectLoading}) {
    slot.pendingLookups += 1;
    if (projectLoading) {
      _cache.markLoading(slot, resetAuthoritative: false);
    }
  }

  /// Clears loading left by a completed lookup that admitted no flight. An
  /// active raw/ensure flight owns its loading state until it settles.
  void _settleLookupLoading(ProviderModelSnapshotSlot slot) {
    if (slot.pendingLookups > 0) return;
    if (slot.activeRaw.isNotEmpty) return;
    if (_ensureFlights.values.any((flight) => flight.logicalKey == slot.logicalKey && !flight.completed)) {
      return;
    }
    _cache.clearLoading(slot);
  }

  /// A failed dispatch binding lookup is terminal for a slot with no accepted
  /// snapshot: end loading and any display-only copy so Retry can render.
  void _settleLookupFailure(ProviderModelSnapshotSlot slot) {
    if (slot.pendingLookups > 0) return;
    if (slot.activeRaw.isNotEmpty) return;
    if (_ensureFlights.values.any((flight) => flight.logicalKey == slot.logicalKey && !flight.completed)) {
      return;
    }
    if (_cache.recordLookupFailure(slot)) {
      _onFailureRecorded?.call(slot);
    } else {
      _cache.clearLoading(slot);
    }
  }

  bool hasActiveActivityForKey(String logicalKey) {
    if (_rawFlights.values.any((flight) => flight.logicalKey == logicalKey && !flight.completed)) {
      return true;
    }
    if (_ensureFlights.values.any((flight) => flight.logicalKey == logicalKey && !flight.completed)) {
      return true;
    }
    return _pendingFollowUps.keys.any((key) => key.startsWith('$logicalKey|'));
  }

  void onSlotInvalidated(String logicalKey) {
    _onlineRetrySlots.remove(logicalKey);
    _ensureFlights.removeWhere((_, flight) => flight.logicalKey == logicalKey);
    _completeFollowUpsFor(logicalKey);
  }

  void _completeFollowUpsFor(String logicalKey) {
    final keys = _pendingFollowUps.keys.where((key) => key.startsWith('$logicalKey|')).toList(growable: false);
    for (final key in keys) {
      final pending = _pendingFollowUps.remove(key);
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.complete(null);
      }
    }
  }

  Future<ModelCacheSnapshotDto?> ensureModelSnapshot({
    DeviceConfig? agent,
    String? providerId,
    String? modelId,
    bool force = false,
    String? displayOwnerKey,
  }) async {
    if (_closed) return null;
    // An incomplete thinking pair is not a target: reject it before mutating
    // the slot or dispatching a request. The catalog path still loads a
    // snapshot without a route.
    final normalizedProviderId = providerId?.trim();
    final normalizedModelId = modelId?.trim();
    if (normalizedProviderId == null ||
        normalizedProviderId.isEmpty ||
        normalizedModelId == null ||
        normalizedModelId.isEmpty) {
      return null;
    }
    final logicalKey = logicalDeviceIdFor(agent);
    final slot = _cache.obtainSlot(logicalKey, agent: agent);
    final targetKey = '$normalizedProviderId|$normalizedModelId';
    final targetChanged = slot.targetKey != null && slot.targetKey != targetKey;
    final bindingMismatch = slot.snapshotState.hasCatalogState && !_authorityMatchesBinding(slot, agent);
    final fresh = !targetChanged && !bindingMismatch && _cache.isFresh(slot) && slot.snapshotState.snapshot != null;
    if (!force && fresh) {
      // A catalog or external publication can populate the slot without a
      // thinking target. Register the admitted target/agent here so the next
      // route change and matching capability events observe this route, while
      // keeping the fresh hit request-free and free of connection work.
      slot.updateTarget(
        targetKey: targetKey,
        providerId: providerId,
        modelId: modelId,
        agent: agent,
      );
      _recordDisplayedOwner(slot, displayOwnerKey);
      return slot.snapshotState.snapshot;
    }
    final onlineRetry = _onlineRetrySlots.remove(slot.logicalKey);
    if (!force &&
        !onlineRetry &&
        !targetChanged &&
        !bindingMismatch &&
        !slot.needsCapabilityRefresh &&
        !slot.snapshotState.isLoading &&
        slot.snapshotState.hasError) {
      return null;
    }

    if (targetChanged) {
      _cache.retireForTargetChange(slot, clientStartSequence);
      _completeFollowUpsFor(slot.logicalKey);
      _rawFlights.removeWhere((_, flight) => flight.logicalKey == slot.logicalKey);
    } else if (bindingMismatch) {
      // Authority produced under a different transport binding must not be
      // shown or allowed to win for the current caller. Retire it so the
      // current binding fetches once through the normal ordered path.
      _cache.retireForBindingChange(
        slot,
        clientStartSequence,
        displayedOwnerKey: slot.displayedOwnerKey,
      );
      _completeFollowUpsFor(slot.logicalKey);
    }
    slot.updateTarget(
      targetKey: targetKey,
      providerId: providerId,
      modelId: modelId,
      agent: agent,
    );

    final invalidationEpoch = slot.invalidationEpoch;
    final capabilityEpoch = slot.capabilityEpoch;
    final ordinal = ++_requestOrdinal;
    _beginBindingLookup(
      slot,
      projectLoading: slot.snapshotState.snapshot == null || targetChanged,
    );
    String? bindingKey;
    try {
      bindingKey = await _resolveBindingOrNull(agent);
    } finally {
      slot.pendingLookups -= 1;
    }
    if (_closed ||
        !identical(_cache.peekSlot(logicalKey), slot) ||
        slot.invalidationEpoch != invalidationEpoch ||
        slot.capabilityEpoch != capabilityEpoch ||
        slot.targetKey != targetKey) {
      _settleLookupLoading(slot);
      return null;
    }
    if (bindingKey == null) {
      // Lookup failure is not no-key support: never install `''` over a known
      // binding or treat unknown evidence as another caller's binding.
      _settleLookupFailure(slot);
      return null;
    }
    if (!_cache.applyBinding(slot, bindingKey, ordinal)) {
      _settleLookupLoading(slot);
      return null;
    }

    final flightKey = '${slot.logicalKey}|$targetKey|$bindingKey';
    final existingFlight = _ensureFlights[flightKey];
    if (existingFlight != null) {
      final sameTargetAndBinding = existingFlight.bindingKey == bindingKey && existingFlight.targetKey == targetKey;
      if (!force && sameTargetAndBinding && existingFlight.matchesEpochs(slot)) {
        final result = await existingFlight.future;
        if (result != null) _recordDisplayedOwner(slot, displayOwnerKey);
        return result;
      }
      final result = await _queueFollowUp(
        existingFlight,
        flightKey: flightKey,
        agent: agent,
        providerId: providerId,
        modelId: modelId,
      );
      if (result != null) _recordDisplayedOwner(slot, displayOwnerKey);
      return result;
    }
    final result = await _startEnsure(
      slot: slot,
      flightKey: flightKey,
      agent: agent,
      providerId: providerId,
      modelId: modelId,
      targetKey: targetKey,
      bindingKey: bindingKey,
      resetAuthoritative: targetChanged,
    );
    if (result != null) _recordDisplayedOwner(slot, displayOwnerKey);
    return result;
  }

  /// Ensures one accepted snapshot for the display-name catalog without
  /// inventing a thinking target or revalidating an existing snapshot for
  /// freshness. Request admission is shared with ensure flights through the
  /// binding-keyed raw flight map.
  Future<ModelSnapshotAcceptanceToken?> ensureCatalogSnapshot({
    DeviceConfig? agent,
    bool force = false,
    String? displayOwnerKey,
  }) async {
    if (_closed) return null;
    final logicalKey = logicalDeviceIdFor(agent);
    final slot = _cache.obtainSlot(logicalKey, agent: agent);
    final authorityMatchesBinding = _authorityMatchesBinding(slot, agent);
    if (!force &&
        (slot.snapshotState.snapshot != null || slot.snapshotState.hasAuthoritativeDisplayNames) &&
        (slot.snapshotState.snapshot == null || authorityMatchesBinding)) {
      _recordDisplayedOwner(slot, displayOwnerKey);
      return _cache.currentTokenFor(slot);
    }
    final bindingMismatch = slot.snapshotState.hasCatalogState && !authorityMatchesBinding;
    final onlineRetry = _onlineRetrySlots.remove(slot.logicalKey);
    if (!force && !onlineRetry && !bindingMismatch) {
      final targetless = slot.targetKey == null && slot.providerId == null && slot.modelId == null;
      if (targetless && !slot.needsCapabilityRefresh && !slot.snapshotState.isLoading && slot.snapshotState.hasError) {
        return null;
      }
    }
    if (bindingMismatch) {
      _cache.retireForBindingChange(
        slot,
        clientStartSequence,
        displayedOwnerKey: slot.displayedOwnerKey,
      );
    }
    final invalidationEpoch = slot.invalidationEpoch;
    final capabilityEpoch = slot.capabilityEpoch;
    final ordinal = ++_requestOrdinal;
    _beginBindingLookup(
      slot,
      projectLoading: slot.snapshotState.snapshot == null,
    );
    String? bindingKey;
    try {
      bindingKey = await _resolveBindingOrNull(agent);
    } finally {
      slot.pendingLookups -= 1;
    }
    if (_closed ||
        !identical(_cache.peekSlot(logicalKey), slot) ||
        slot.invalidationEpoch != invalidationEpoch ||
        slot.capabilityEpoch != capabilityEpoch) {
      _settleLookupLoading(slot);
      return null;
    }
    if (bindingKey == null) {
      // Lookup failure is not no-key support: never install `''` over a known
      // binding, never bless mismatched authority, and add no per-rebuild
      // request.
      _settleLookupFailure(slot);
      return null;
    }
    if (!_cache.applyBinding(slot, bindingKey, ordinal)) {
      _settleLookupLoading(slot);
      return null;
    }
    if (!force && (slot.snapshotState.snapshot != null || slot.snapshotState.hasAuthoritativeDisplayNames)) {
      _settleLookupLoading(slot);
      _recordDisplayedOwner(slot, displayOwnerKey);
      return _cache.currentTokenFor(slot);
    }
    final raw = await _requestRaw(
      slot: slot,
      agent: agent,
      invalidationEpoch: invalidationEpoch,
      bindingEpoch: slot.bindingEpoch,
      capabilityEpoch: capabilityEpoch,
      force: force,
    );
    if (raw == null) return null;
    final outcome = await raw.outcome;
    if (_closed) return null;
    if (outcome.snapshot != null && outcome.accepted) {
      _recordDisplayedOwner(slot, displayOwnerKey);
      return outcome.token ?? _cache.currentTokenFor(slot);
    }
    if (outcome.error != null && raw.matchesEpochs(slot)) {
      final recorded = _cache.recordFailure(slot, raw.dispatchOrder);
      if (recorded) _onFailureRecorded?.call(slot);
    }
    return null;
  }

  Future<ModelCacheSnapshotDto?> _startEnsure({
    required ProviderModelSnapshotSlot slot,
    required String flightKey,
    required DeviceConfig? agent,
    required String? providerId,
    required String? modelId,
    required String targetKey,
    required String bindingKey,
    required bool resetAuthoritative,
  }) async {
    if (_closed) return Future.value(null);
    final flight = _EnsureFlight(
      id: ++_rawSequence,
      logicalKey: slot.logicalKey,
      slot: slot,
      targetKey: targetKey,
      bindingKey: bindingKey,
      invalidationEpoch: slot.invalidationEpoch,
      bindingEpoch: slot.bindingEpoch,
      capabilityEpoch: slot.capabilityEpoch,
    );
    _cache.markLoading(slot, resetAuthoritative: resetAuthoritative);
    final future = _runEnsureFlight(
      flight: flight,
      slot: slot,
      agent: agent,
      providerId: providerId,
      modelId: modelId,
    );
    flight.future = future;
    _ensureFlights[flightKey] = flight;
    unawaited(
      future.whenComplete(() {
        flight.completed = true;
        if (identical(_ensureFlights[flightKey], flight)) {
          _ensureFlights.remove(flightKey);
        }
        _cache.evictIdleSlotsIfNeeded();
      }),
    );
    return future;
  }

  Future<ModelCacheSnapshotDto?> _runEnsureFlight({
    required _EnsureFlight flight,
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required String? providerId,
    required String? modelId,
  }) async {
    for (var attempt = 0; attempt < 2; attempt += 1) {
      try {
        final raw = await _requestRaw(
          slot: slot,
          agent: agent,
          invalidationEpoch: flight.invalidationEpoch,
          bindingEpoch: flight.bindingEpoch,
          capabilityEpoch: flight.capabilityEpoch,
          force: false,
        );
        if (raw == null) return null;
        final outcome = await raw.outcome;
        if (_closed) return null;
        final currentSlot = _cache.peekSlot(flight.logicalKey);
        if (!identical(currentSlot, slot)) return null;
        if (!flight.matchesEpochs(slot)) return null;
        if (outcome.snapshot != null && outcome.accepted) {
          return outcome.snapshot;
        }
        if (outcome.error != null) {
          if (raw.matchesEpochs(slot)) {
            final recorded = _cache.recordFailure(slot, raw.dispatchOrder);
            if (recorded) _onFailureRecorded?.call(slot);
          }
          return null;
        }
        if (outcome.stalePreCutoff && attempt == 0 && slot.targetKey == flight.targetKey) {
          // Let the stale wire flight retire before issuing one post-cutoff
          // follow-up through the normal scheduler path.
          await raw.done;
          await Future<void>.microtask(() {});
          continue;
        }
        return null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<_RawFlight?> _requestRaw({
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required int invalidationEpoch,
    required int bindingEpoch,
    required int capabilityEpoch,
    required bool force,
  }) async {
    final bindingKey = slot.bindingKey ?? '';
    final key = '${slot.logicalKey}|$bindingKey';
    while (true) {
      if (_closed || !identical(_cache.peekSlot(slot.logicalKey), slot)) return null;
      if (slot.invalidationEpoch != invalidationEpoch ||
          slot.bindingEpoch != bindingEpoch ||
          slot.capabilityEpoch != capabilityEpoch) {
        return null;
      }
      final existing = _rawFlights[key];
      if (existing != null) {
        if (!force && identical(existing.slot, slot) && existing.matchesEpochs(slot)) {
          return existing;
        }
        // A retired same-binding raw flight must finish before a fresh API
        // call, otherwise #593's transport-level dedup would coalesce the new
        // caller into the stale wire flight.
        await existing.done;
        await Future<void>.microtask(() {});
        continue;
      }
      final raw = _createRaw(
        slot: slot,
        agent: agent,
        bindingKey: bindingKey,
        invalidationEpoch: invalidationEpoch,
        bindingEpoch: bindingEpoch,
        capabilityEpoch: capabilityEpoch,
      );
      _rawFlights[key] = raw;
      return raw;
    }
  }

  _RawFlight _createRaw({
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required String bindingKey,
    required int invalidationEpoch,
    required int bindingEpoch,
    required int capabilityEpoch,
  }) {
    final key = '${slot.logicalKey}|$bindingKey';
    final raw = _RawFlight(
      id: ++_rawSequence,
      logicalKey: slot.logicalKey,
      slot: slot,
      bindingKey: bindingKey,
      dispatchOrder: _cache.allocateOrder(),
      invalidationEpoch: invalidationEpoch,
      bindingEpoch: bindingEpoch,
      capabilityEpoch: capabilityEpoch,
    );
    slot.activeRaw.add(raw);
    final Future<ModelSnapshotReadResult> readFuture;
    try {
      readFuture = _readWithProvenance(agent);
    } catch (error) {
      raw.outcome = Future<_RawOutcome>.value(_RawOutcome.error(error));
      _finishRaw(raw, slot, key);
      return raw;
    }
    final resultFuture = readFuture.then<_RawOutcome>(
      (result) {
        if (_closed) return const _RawOutcome.rejected();
        final currentSlot = _cache.peekSlot(slot.logicalKey);
        if (!identical(currentSlot, slot) || !raw.matchesEpochs(slot)) {
          return const _RawOutcome.rejected();
        }
        final decision = _cache.acceptWithProvenance(
          slot: slot,
          snapshot: result.snapshot,
          provenance: SnapshotTransportProvenance(
            transportKey: result.transportKey,
            startSequence: result.startSequence,
          ),
          order: raw.dispatchOrder,
        );
        if (decision.accepted) {
          return _RawOutcome.accepted(result.snapshot, decision.token);
        }
        if (decision.shouldRetryAfterCutoff) {
          return const _RawOutcome.stalePreCutoff();
        }
        return const _RawOutcome.rejected();
      },
      onError: (Object error, StackTrace _) => _RawOutcome.error(error),
    );
    raw.outcome = resultFuture.whenComplete(() {
      _finishRaw(raw, slot, key);
    });
    return raw;
  }

  void _finishRaw(_RawFlight raw, ProviderModelSnapshotSlot slot, String key) {
    raw.completed = true;
    slot.activeRaw.remove(raw);
    if (identical(_rawFlights[key], raw)) {
      _rawFlights.remove(key);
    }
    if (!raw.doneCompleter.isCompleted) raw.doneCompleter.complete();
  }

  Future<ModelSnapshotReadResult> _readWithProvenance(DeviceConfig? agent) async {
    try {
      return await _client.readModelSnapshot(agent: agent);
    } on NoSuchMethodError {
      return _legacyRead(agent);
    } on UnimplementedError {
      return _legacyRead(agent);
    }
  }

  Future<ModelSnapshotReadResult> _legacyRead(DeviceConfig? agent) async {
    final before = _legacyApiSequence();
    final snapshot = await _client.modelSnapshot(agent: agent);
    final after = _legacyApiSequence();
    return ModelSnapshotReadResult(
      snapshot: snapshot,
      startSequence: after != before ? after : null,
    );
  }

  int _legacyApiSequence() {
    try {
      return _client.modelSnapshotStartSequence;
    } catch (_) {
      return 0;
    }
  }

  Future<ModelCacheSnapshotDto?> _queueFollowUp(
    _EnsureFlight existingFlight, {
    required String flightKey,
    required DeviceConfig? agent,
    required String? providerId,
    required String? modelId,
  }) {
    final pending = _pendingFollowUps[flightKey];
    if (pending != null) return pending.completer.future;
    final queued = _PendingFollowUp(
      agent: agent,
      providerId: providerId,
      modelId: modelId,
    );
    _pendingFollowUps[flightKey] = queued;
    unawaited(
      existingFlight.future.whenComplete(() async {
        // Let the completed ensure's own cleanup release the map entry and any
        // retired raw flight before dispatching the fresh follow-up call.
        await Future<void>.microtask(() {});
        if (!identical(_pendingFollowUps[flightKey], queued)) return;
        _pendingFollowUps.remove(flightKey);
        if (_closed) {
          if (!queued.completer.isCompleted) queued.completer.complete(null);
          return;
        }
        final ModelCacheSnapshotDto? result;
        try {
          result = await ensureModelSnapshot(
            agent: queued.agent,
            providerId: queued.providerId,
            modelId: queued.modelId,
            force: true,
          );
        } catch (_) {
          if (!queued.completer.isCompleted) queued.completer.complete(null);
          return;
        }
        if (!queued.completer.isCompleted) queued.completer.complete(result);
      }),
    );
    return queued.completer.future;
  }

  void dispose() {
    for (final pending in _pendingFollowUps.values) {
      if (!pending.completer.isCompleted) pending.completer.complete(null);
    }
    _pendingFollowUps.clear();
    _onlineRetrySlots.clear();
    for (final slot in _cache.slots) {
      slot.activeRaw.clear();
    }
    _ensureFlights.clear();
    _rawFlights.clear();
  }
}

class _RawFlight {
  _RawFlight({
    required this.id,
    required this.logicalKey,
    required this.slot,
    required this.bindingKey,
    required this.dispatchOrder,
    required this.invalidationEpoch,
    required this.bindingEpoch,
    required this.capabilityEpoch,
  });

  final int id;
  final String logicalKey;
  final ProviderModelSnapshotSlot slot;
  final String bindingKey;
  final int dispatchOrder;
  final int invalidationEpoch;
  final int bindingEpoch;
  final int capabilityEpoch;
  final Completer<void> doneCompleter = Completer<void>();
  late Future<_RawOutcome> outcome;
  bool completed = false;

  Future<void> get done => doneCompleter.future;

  bool matchesEpochs(ProviderModelSnapshotSlot current) {
    return identical(current, slot) &&
        invalidationEpoch == current.invalidationEpoch &&
        bindingEpoch == current.bindingEpoch &&
        capabilityEpoch == current.capabilityEpoch;
  }
}

class _RawOutcome {
  const _RawOutcome.accepted(this.snapshot, this.token) : accepted = true, error = null, stalePreCutoff = false;
  const _RawOutcome.rejected() : snapshot = null, token = null, accepted = false, error = null, stalePreCutoff = false;
  const _RawOutcome.stalePreCutoff()
    : snapshot = null,
      token = null,
      accepted = false,
      error = null,
      stalePreCutoff = true;
  const _RawOutcome.error(this.error) : snapshot = null, token = null, accepted = false, stalePreCutoff = false;

  final ModelCacheSnapshotDto? snapshot;
  final ModelSnapshotAcceptanceToken? token;
  final bool accepted;
  final Object? error;
  final bool stalePreCutoff;
}

class _EnsureFlight {
  _EnsureFlight({
    required this.id,
    required this.logicalKey,
    required this.slot,
    required this.targetKey,
    required this.bindingKey,
    required this.invalidationEpoch,
    required this.bindingEpoch,
    required this.capabilityEpoch,
  });

  final int id;
  final String logicalKey;
  final ProviderModelSnapshotSlot slot;
  final String targetKey;
  final String bindingKey;
  final int invalidationEpoch;
  final int bindingEpoch;
  final int capabilityEpoch;
  late Future<ModelCacheSnapshotDto?> future;
  bool completed = false;

  bool matchesEpochs(ProviderModelSnapshotSlot current) {
    return identical(current, slot) &&
        invalidationEpoch == current.invalidationEpoch &&
        bindingEpoch == current.bindingEpoch &&
        capabilityEpoch == current.capabilityEpoch;
  }
}

class _PendingFollowUp {
  _PendingFollowUp({
    required this.agent,
    required this.providerId,
    required this.modelId,
  });

  final DeviceConfig? agent;
  final String? providerId;
  final String? modelId;
  final Completer<ModelCacheSnapshotDto?> completer = Completer<ModelCacheSnapshotDto?>();
}
