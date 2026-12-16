import 'dart:async';
import 'dart:collection';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

part 'provider_model_snapshot_owner_models.dart';

/// App-scoped owner for the complete `model.snapshot` cache, transport
/// admission, publication arbitration, capability invalidation and lifecycle.
///
/// It is deliberately independent from usage and display-name projections so
/// each concern has one ordered acceptance point and can be tested directly.
/// [ProviderUsageCubit] mirrors emitted per-device [ProviderModelSnapshotState]
/// entries into its state and delegates snapshot operations here.
///
/// Cache identity is the canonical logical device, while transport flight
/// identity is the resolved binding key supplied by [ProviderSetupClient].
/// In-flight work is keyed by that binding key, never by an inventory row id.
/// Clearing a flight map only retires acceptance of its result; it does not
/// cancel an already dispatched wire operation.
class ProviderModelSnapshotOwner {
  ProviderModelSnapshotOwner({
    required ProviderSetupClient client,
    required String localDeviceId,
    required Duration freshness,
    required DateTime Function() now,
    required bool Function() isClosed,
    required void Function(String logicalKey, ProviderModelSnapshotState? entry) onEntryChanged,
    void Function(String rowKey, ModelCacheSnapshotDto snapshot)? onAcceptedSnapshot,
    this.maxCachedDevices = 32,
  }) : _client = client,
       _localDeviceId = localDeviceId,
       _freshness = freshness,
       _now = now,
       _isClosed = isClosed,
       _onEntryChanged = onEntryChanged,
       _onAcceptedSnapshot = onAcceptedSnapshot {
    _subscribeToPublications();
    _subscribeToUpdates();
  }

  final ProviderSetupClient _client;
  final String _localDeviceId;
  final Duration _freshness;
  final DateTime Function() _now;
  final bool Function() _isClosed;
  final void Function(String logicalKey, ProviderModelSnapshotState? entry) _onEntryChanged;
  final void Function(String rowKey, ModelCacheSnapshotDto snapshot)? _onAcceptedSnapshot;

  /// Upper bound on retained per-device slots. Idle least-recently-used slots
  /// are evicted once exceeded; a slot with active work is never evicted.
  final int maxCachedDevices;

  final LinkedHashMap<String, _SnapshotSlot> _slots = LinkedHashMap();
  final Map<String, _RawFlight> _rawFlights = {};
  final Map<String, _EnsureFlight> _ensureFlights = {};
  final Map<String, _PendingFollowUp> _pendingFollowUps = {};
  final Map<String, _PendingAdmission> _pendingAdmissions = {};
  StreamSubscription<ModelSnapshotPublication>? _publicationSub;
  StreamSubscription<ModelCacheUpdateEvent>? _updatesSub;
  int _sequence = 0;
  int _rawSequence = 0;
  int _requestOrdinal = 0;
  bool _disposed = false;

  bool get _closed => _disposed || _isClosed();

  /// Number of retained logical-device slots (bounded by [maxCachedDevices]
  /// for idle slots).
  int get cachedDeviceCount => _slots.length;

  int _clientStartSequence() {
    try {
      return _client.modelSnapshotStartSequence;
    } catch (_) {
      return 0;
    }
  }

  /// Resolves the current transport binding for [agent], tolerating fakes or
  /// transport implementations that do not expose a binding key.
  Future<String> _resolveBindingKey(DeviceConfig? agent) async {
    try {
      return await _client.modelSnapshotBindingKey(agent: agent);
    } catch (_) {
      return '';
    }
  }

  String _logicalDeviceId(DeviceConfig? agent) {
    final key = agent?.canonicalDeviceKey;
    if (key != null && key.isNotEmpty) return key;
    return _localDeviceId;
  }

  String _rowDeviceId(DeviceConfig? agent) => agent?.id ?? _localDeviceId;

  _SnapshotSlot _slot(String logicalKey, {DeviceConfig? agent}) {
    var slot = _slots[logicalKey];
    if (slot != null) {
      // Refresh recency for bounded LRU eviction.
      _slots.remove(logicalKey);
      _slots[logicalKey] = slot;
      if (agent != null) slot.agent = agent;
      return slot;
    }
    slot = _SnapshotSlot(logicalKey);
    if (agent != null) slot.agent = agent;
    _slots[logicalKey] = slot;
    _evictIdleSlotsIfNeeded();
    return slot;
  }

  bool _applyBinding(_SnapshotSlot slot, String bindingKey, int ordinal) {
    if (_closed) return false;
    if (ordinal < slot.bindingOrdinal && bindingKey != slot.bindingKey) {
      // An older invocation whose binding resolved late cannot resurrect a
      // retired binding over a newer invocation.
      return false;
    }
    if (slot.bindingKey != bindingKey) {
      slot.bindingKey = bindingKey;
      slot.bindingEpoch += 1;
      slot.version += 1;
    }
    if (ordinal > slot.bindingOrdinal) slot.bindingOrdinal = ordinal;
    return true;
  }

  void _evictIdleSlotsIfNeeded() {
    if (_slots.length <= maxCachedDevices) return;
    final candidates = _slots.entries
        .where(
          (entry) =>
              !entry.value.hasActiveWork &&
              !_hasActiveFlightForKey(entry.key) &&
              !_pendingAdmissions.containsKey(entry.key) &&
              !_pendingAdmissions.keys.any(
                (key) => key.startsWith('${entry.key}|'),
              ),
        )
        .toList();
    for (final candidate in candidates) {
      if (_slots.length <= maxCachedDevices) break;
      _slots.remove(candidate.key);
      if (!_closed) _onEntryChanged(candidate.key, null);
    }
  }

  bool _hasActiveFlightForKey(String logicalKey) {
    if (_rawFlights.values.any(
      (f) => f.logicalKey == logicalKey && !f.completed,
    )) {
      return true;
    }
    if (_ensureFlights.values.any(
      (f) => f.logicalKey == logicalKey && !f.completed,
    )) {
      return true;
    }
    return _pendingFollowUps.keys.any(
      (key) => key.startsWith('$logicalKey|'),
    );
  }

  void _subscribeToPublications() {
    if (_publicationSub != null) return;
    try {
      _publicationSub = _client.modelSnapshots.listen(_handlePublication);
    } catch (_) {
      _publicationSub = null;
    }
  }

  void _subscribeToUpdates() {
    if (_updatesSub != null) return;
    try {
      _updatesSub = _client.modelUpdates.listen(_handleUpdateEvent);
    } catch (_) {
      _updatesSub = null;
    }
  }

  bool _matchesDevice(_SnapshotSlot slot, ModelCacheUpdateEvent event) {
    final agent = slot.agent;
    final eventDevice = event.deviceId?.trim();
    if (agent != null) {
      return eventDevice != null && eventDevice.isNotEmpty && agent.ownsProviderDeviceId(eventDevice);
    }
    return eventDevice == null || eventDevice.isEmpty;
  }

  bool _slotMatchesProvider(_SnapshotSlot slot, String providerId) {
    final targetProvider = slot.providerId;
    if (targetProvider == null || targetProvider.isEmpty) return false;
    return targetProvider == providerId;
  }

  void _handleUpdateEvent(ModelCacheUpdateEvent event) {
    if (_closed) return;
    if (!event.isUpdated) return;
    final providerId = event.providerInstanceId.trim();
    if (providerId.isEmpty) return;

    final snapshot = _clientStartSequence();
    final matches = <_SnapshotSlot>[];
    for (final slot in _slots.values) {
      if (!_matchesDevice(slot, event)) continue;
      final hasTarget = slot.targetKey != null || slot.providerId != null;
      if (hasTarget && !_slotMatchesProvider(slot, providerId)) continue;
      if (hasTarget ||
          slot.snapshotState.snapshot != null ||
          slot.snapshotState.isLoading ||
          slot.snapshotState.hasError ||
          slot.hasActiveWork) {
        matches.add(slot);
      }
    }
    for (final slot in matches) {
      slot.capabilityEpoch += 1;
      slot.capabilityCutoff = snapshot;
      slot.version += 1;
      slot.acceptedStartSequence = null;
      slot.acceptanceOrder = 0;
      final hasTarget = slot.targetKey != null && slot.providerId != null;
      slot.needsCapabilityRefresh = hasTarget;
      if (hasTarget) {
        // Preserve the prior validated snapshot for display while the
        // capability refresh runs, but make the cache entry non-fresh so no
        // lifecycle or remount can reuse it as current.
        final current = slot.snapshotState;
        if (current.snapshot != null) {
          slot.snapshotState = current.copyWith(fetchedAt: null);
          _emit(slot);
        }
        _cancelPendingAdmissions(slot.logicalKey);
        _scheduleCapabilityRefresh(slot);
      } else if (slot.snapshotState.snapshot != null || slot.snapshotState.isLoading || slot.snapshotState.hasError) {
        slot.snapshotState = const ProviderModelSnapshotState();
        _emit(slot);
      }
    }
  }

  void _scheduleCapabilityRefresh(_SnapshotSlot slot) {
    final logicalKey = slot.logicalKey;
    final providerId = slot.providerId;
    final modelId = slot.modelId;
    final agent = slot.agent;
    if (providerId == null || modelId == null || slot.targetKey == null) {
      return;
    }
    scheduleMicrotask(() {
      if (_closed) return;
      final currentSlot = _slots[logicalKey];
      if (!identical(currentSlot, slot)) return;
      if (!slot.needsCapabilityRefresh) {
        // An attributable post-update publication already satisfied it.
        return;
      }
      unawaited(
        ensureModelSnapshot(
          agent: agent,
          providerId: providerId,
          modelId: modelId,
          force: true,
        ),
      );
    });
  }

  void _handlePublication(ModelSnapshotPublication publication) {
    if (_closed) return;
    final rawDevice = publication.deviceId?.trim();
    final logicalKey = rawDevice == null || rawDevice.isEmpty ? _localDeviceId : rawDevice;
    final slot = _slot(logicalKey);
    final snapshot = publication.snapshot;
    final startSequence = publication.startSequence;

    if (publication.transportKey != null && slot.bindingKey != null && publication.transportKey != slot.bindingKey) {
      // Publication from a retired/resolved-away transport binding.
      return;
    }
    if (slot.invalidationCutoff != null && (startSequence == null || startSequence <= slot.invalidationCutoff!)) {
      return;
    }
    if (slot.needsCapabilityRefresh) {
      final cutoff = slot.capabilityCutoff;
      if (startSequence == null || cutoff == null || startSequence <= cutoff) {
        return;
      }
      slot.needsCapabilityRefresh = false;
    }
    if (startSequence != null && slot.acceptedStartSequence != null && startSequence < slot.acceptedStartSequence!) {
      return;
    }
    final order = ++_sequence;
    final accepted = _acceptSnapshot(
      slot: slot,
      snapshot: snapshot,
      order: order,
      startSequence: startSequence,
      rowKey: null,
      updateDisplayNames: false,
    );
    if (accepted) {
      _evictIdleSlotsIfNeeded();
    }
  }

  Future<ModelCacheSnapshotDto?> ensureModelSnapshot({
    DeviceConfig? agent,
    String? providerId,
    String? modelId,
    bool force = false,
  }) {
    if (_closed) return Future.value(null);
    final logicalKey = _logicalDeviceId(agent);
    final rowKey = _rowDeviceId(agent);
    final slot = _slot(logicalKey, agent: agent);
    final targetKey = '${providerId?.trim() ?? ''}|${modelId?.trim() ?? ''}';
    final targetChanged = slot.targetKey != null && slot.targetKey != targetKey;
    final fresh =
        slot.snapshotState.snapshot != null &&
        slot.snapshotState.fetchedAt != null &&
        slot.snapshotState.isAuthoritative &&
        !slot.snapshotState.hasError &&
        !slot.snapshotState.isLoading &&
        !slot.needsCapabilityRefresh &&
        !slot.snapshotState.isStale(_freshness, now: _now());
    if (!force && !targetChanged && fresh) {
      return Future.value(slot.snapshotState.snapshot);
    }
    if (!force &&
        !targetChanged &&
        !slot.needsCapabilityRefresh &&
        !slot.snapshotState.isLoading &&
        slot.snapshotState.hasError) {
      return Future.value(null);
    }

    if (targetChanged) {
      _retireForTargetChange(slot);
    }
    slot.updateTarget(
      targetKey: targetKey,
      providerId: providerId,
      modelId: modelId,
      agent: agent,
    );

    final admissionKey = '$logicalKey|$rowKey|$targetKey';
    final pending = _pendingAdmissions[admissionKey];
    if (pending != null) {
      if (!force) return pending.future;
      return pending.future.then(
        (_) => ensureModelSnapshot(
          agent: agent,
          providerId: providerId,
          modelId: modelId,
          force: true,
        ),
      );
    }

    final admission = _PendingAdmission(
      logicalKey: logicalKey,
      invalidationEpoch: slot.invalidationEpoch,
      ordinal: ++_requestOrdinal,
      resetAuthoritative: targetChanged,
    );
    _pendingAdmissions[admissionKey] = admission;
    slot.pendingLookups += 1;
    final bindingFuture = _resolveBindingKey(agent);
    unawaited(
      bindingFuture.then(
        (bindingKey) {
          slot.pendingLookups -= 1;
          _finishAdmission(
            admission: admission,
            admissionKey: admissionKey,
            slot: slot,
            agent: agent,
            rowKey: rowKey,
            providerId: providerId,
            modelId: modelId,
            targetKey: targetKey,
            bindingKey: bindingKey,
            force: force,
            resetAuthoritative: admission.resetAuthoritative,
          );
        },
        onError: (Object _, StackTrace __) {
          slot.pendingLookups -= 1;
          if (identical(_pendingAdmissions[admissionKey], admission)) {
            _pendingAdmissions.remove(admissionKey);
          }
          if (!admission.completer.isCompleted) {
            admission.completer.complete(null);
          }
        },
      ),
    );
    return admission.future;
  }

  void _finishAdmission({
    required _PendingAdmission admission,
    required String admissionKey,
    required _SnapshotSlot slot,
    required DeviceConfig? agent,
    required String rowKey,
    required String? providerId,
    required String? modelId,
    required String targetKey,
    required String bindingKey,
    required bool force,
    required bool resetAuthoritative,
  }) {
    if (!identical(_pendingAdmissions[admissionKey], admission)) {
      if (!admission.completer.isCompleted) admission.completer.complete(null);
      return;
    }
    _pendingAdmissions.remove(admissionKey);
    if (admission.cancelled ||
        _closed ||
        admission.invalidationEpoch != slot.invalidationEpoch ||
        !identical(_slots[slot.logicalKey], slot)) {
      if (!admission.completer.isCompleted) admission.completer.complete(null);
      return;
    }
    if (!_applyBinding(slot, bindingKey, admission.ordinal)) {
      if (!admission.completer.isCompleted) admission.completer.complete(null);
      return;
    }
    final flightKey = '${slot.logicalKey}|$targetKey|$bindingKey';
    final existingFlight = _ensureFlights[flightKey];
    final Future<ModelCacheSnapshotDto?> resultFuture;
    if (existingFlight != null) {
      final sameTargetAndBinding = existingFlight.bindingKey == bindingKey && existingFlight.targetKey == targetKey;
      if (!force && sameTargetAndBinding && existingFlight.matchesEpochs(slot)) {
        resultFuture = existingFlight.future;
      } else {
        resultFuture = _queueFollowUp(
          existingFlight,
          flightKey: flightKey,
          agent: agent,
          rowKey: rowKey,
          providerId: providerId,
          modelId: modelId,
        );
      }
    } else {
      resultFuture = _startEnsure(
        slot: slot,
        flightKey: flightKey,
        agent: agent,
        rowKey: rowKey,
        providerId: providerId,
        modelId: modelId,
        targetKey: targetKey,
        bindingKey: bindingKey,
        resetAuthoritative: resetAuthoritative,
      );
    }
    unawaited(
      resultFuture.then(
        (value) {
          if (!admission.completer.isCompleted) {
            admission.completer.complete(value);
          }
        },
        onError: (Object _, StackTrace __) {
          if (!admission.completer.isCompleted) {
            admission.completer.complete(null);
          }
        },
      ),
    );
  }

  void _cancelPendingAdmissions(String logicalKey) {
    final keys = _pendingAdmissions.keys.where((key) => key.startsWith('$logicalKey|')).toList();
    for (final key in keys) {
      final admission = _pendingAdmissions.remove(key);
      if (admission == null) continue;
      admission.cancelled = true;
      if (!admission.completer.isCompleted) {
        admission.completer.complete(null);
      }
    }
  }

  void _retireForTargetChange(_SnapshotSlot slot) {
    slot.invalidationEpoch += 1;
    slot.invalidationCutoff = _clientStartSequence();
    slot.version += 1;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    _cancelPendingAdmissions(slot.logicalKey);
    final followUps = _pendingFollowUps.keys.where((key) => key.startsWith('${slot.logicalKey}|')).toList();
    for (final key in followUps) {
      final pending = _pendingFollowUps.remove(key);
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.complete(null);
      }
    }
    // Target changes may still reach #593's transport dedup, which coalesces
    // same-binding wire flights; removing the owner join slot lets the new
    // target issue its own API call so the fake/transport contract is explicit.
    _rawFlights.removeWhere(
      (_, flight) => flight.logicalKey == slot.logicalKey,
    );
    slot.targetKey = null;
    slot.providerId = null;
    slot.modelId = null;
  }

  Future<ModelCacheSnapshotDto?> _startEnsure({
    required _SnapshotSlot slot,
    required String flightKey,
    required DeviceConfig? agent,
    required String rowKey,
    required String? providerId,
    required String? modelId,
    required String targetKey,
    required String bindingKey,
    required bool resetAuthoritative,
  }) {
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
    _markLoading(slot, resetAuthoritative: resetAuthoritative);
    final future = _runEnsureFlight(
      flight: flight,
      slot: slot,
      agent: agent,
      rowKey: rowKey,
    );
    flight.future = future;
    _ensureFlights[flightKey] = flight;
    unawaited(
      future.whenComplete(() {
        flight.completed = true;
        if (identical(_ensureFlights[flightKey], flight)) {
          _ensureFlights.remove(flightKey);
        }
        _evictIdleSlotsIfNeeded();
      }),
    );
    return future;
  }

  Future<ModelCacheSnapshotDto?> _runEnsureFlight({
    required _EnsureFlight flight,
    required _SnapshotSlot slot,
    required DeviceConfig? agent,
    required String rowKey,
  }) async {
    try {
      final raw = await _requestRaw(
        slot: slot,
        agent: agent,
        rowKey: rowKey,
        invalidationEpoch: flight.invalidationEpoch,
        bindingEpoch: flight.bindingEpoch,
        capabilityEpoch: flight.capabilityEpoch,
      );
      if (raw == null) return null;
      final outcome = await raw.outcome;
      if (_closed) return null;
      final currentSlot = _slots[flight.logicalKey];
      if (!identical(currentSlot, slot)) return null;
      if (!flight.matchesEpochs(slot)) return null;
      if (outcome.snapshot != null && outcome.accepted) {
        return outcome.snapshot;
      }
      if (outcome.error != null) {
        _recordFailure(flight: flight, raw: raw, slot: slot);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<_RawFlight?> _requestRaw({
    required _SnapshotSlot slot,
    required DeviceConfig? agent,
    required String rowKey,
    required int invalidationEpoch,
    required int bindingEpoch,
    required int capabilityEpoch,
  }) async {
    final bindingKey = slot.bindingKey ?? '';
    final key = '${slot.logicalKey}|$bindingKey';
    while (true) {
      if (_closed || !identical(_slots[slot.logicalKey], slot)) return null;
      if (slot.invalidationEpoch != invalidationEpoch ||
          slot.bindingEpoch != bindingEpoch ||
          slot.capabilityEpoch != capabilityEpoch) {
        return null;
      }
      final existing = _rawFlights[key];
      if (existing != null) {
        if (identical(existing.slot, slot) && existing.matchesEpochs(slot)) {
          return existing;
        }
        // A retired same-binding raw flight must finish before a fresh API
        // call, otherwise #593's transport-level dedup would coalesce the new
        // caller into the stale wire flight.
        await existing.done;
        continue;
      }
      final raw = _createRaw(
        slot: slot,
        agent: agent,
        rowKey: rowKey,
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
    required _SnapshotSlot slot,
    required DeviceConfig? agent,
    required String rowKey,
    required String bindingKey,
    required int invalidationEpoch,
    required int bindingEpoch,
    required int capabilityEpoch,
  }) {
    final key = '${slot.logicalKey}|$bindingKey';
    final startBefore = _clientStartSequence();
    final future = Future<ModelCacheSnapshotDto>.sync(
      () => _client.modelSnapshot(agent: agent),
    );
    final startAfter = _clientStartSequence();
    final startSequence = startAfter != startBefore ? startAfter : null;
    final raw = _RawFlight(
      id: ++_rawSequence,
      logicalKey: slot.logicalKey,
      slot: slot,
      rowKey: rowKey,
      bindingKey: bindingKey,
      dispatchOrder: ++_sequence,
      invalidationEpoch: invalidationEpoch,
      bindingEpoch: bindingEpoch,
      capabilityEpoch: capabilityEpoch,
      startSequence: startSequence,
    );
    slot.activeRaw.add(raw);
    final outcome = future.then<_RawOutcome>(
      (snapshot) {
        if (_closed) return const _RawOutcome.rejected();
        final accepted = _acceptFutureResult(raw, slot, snapshot);
        return accepted ? _RawOutcome.accepted(snapshot) : const _RawOutcome.rejected();
      },
      onError: (Object error, StackTrace _) {
        return _RawOutcome.error(error);
      },
    );
    raw.outcome = outcome.whenComplete(() {
      raw.completed = true;
      slot.activeRaw.remove(raw);
      if (identical(_rawFlights[key], raw)) {
        _rawFlights.remove(key);
      }
      if (!raw.doneCompleter.isCompleted) raw.doneCompleter.complete();
    });
    return raw;
  }

  bool _acceptFutureResult(
    _RawFlight raw,
    _SnapshotSlot slot,
    ModelCacheSnapshotDto snapshot,
  ) {
    if (_closed) return false;
    final currentSlot = _slots[slot.logicalKey];
    if (!identical(currentSlot, slot)) return false;
    if (raw.invalidationEpoch != slot.invalidationEpoch) return false;
    if (raw.bindingEpoch != slot.bindingEpoch) return false;
    if (slot.bindingKey != null && raw.bindingKey != slot.bindingKey) {
      return false;
    }
    if (raw.capabilityEpoch != slot.capabilityEpoch) return false;
    if (slot.invalidationCutoff != null &&
        raw.startSequence != null &&
        raw.startSequence! <= slot.invalidationCutoff!) {
      return false;
    }
    if (raw.startSequence != null &&
        slot.acceptedStartSequence != null &&
        raw.startSequence! < slot.acceptedStartSequence!) {
      return false;
    }
    if (slot.acceptanceOrder > raw.dispatchOrder && !identical(slot.snapshotState.snapshot, snapshot)) {
      // A newer accepted publication/result already superseded this flight.
      return false;
    }
    if (slot.needsCapabilityRefresh) {
      final cutoff = slot.capabilityCutoff;
      if (raw.startSequence == null || cutoff == null || raw.startSequence! <= cutoff) {
        return false;
      }
      slot.needsCapabilityRefresh = false;
    }
    return _acceptSnapshot(
      slot: slot,
      snapshot: snapshot,
      order: raw.dispatchOrder,
      startSequence: raw.startSequence,
      rowKey: raw.rowKey,
      updateDisplayNames: true,
    );
  }

  bool _acceptSnapshot({
    required _SnapshotSlot slot,
    required ModelCacheSnapshotDto snapshot,
    required int order,
    int? startSequence,
    required String? rowKey,
    required bool updateDisplayNames,
  }) {
    final current = slot.snapshotState;
    final identicalCurrent = current.snapshot != null && identical(current.snapshot, snapshot);
    if (identicalCurrent) {
      final degraded = !current.isAuthoritative || current.isLoading || current.hasError;
      var next = current;
      if (degraded) {
        next = current.copyWith(
          isLoading: false,
          hasError: false,
          isAuthoritative: true,
          fetchedAt: current.fetchedAt ?? _now(),
          snapshotRevision: current.snapshotRevision + 1,
        );
      }
      if (startSequence != null &&
          (slot.acceptedStartSequence == null || startSequence >= slot.acceptedStartSequence!)) {
        slot.acceptedStartSequence = startSequence;
      }
      if (order > slot.acceptanceOrder) slot.acceptanceOrder = order;
      if (!identical(next, current)) {
        slot.snapshotState = next;
        _emit(slot);
      }
      if (updateDisplayNames && rowKey != null) {
        _onAcceptedSnapshot?.call(rowKey, snapshot);
      }
      return true;
    }
    // A late future/result must not roll back state already accepted by a
    // newer ordered acceptance (including another raw/publication flight).
    if (slot.acceptanceOrder > order && current.snapshot != null) {
      return false;
    }
    if (startSequence != null && slot.acceptedStartSequence != null && startSequence < slot.acceptedStartSequence!) {
      return false;
    }
    if (startSequence != null) {
      slot.acceptedStartSequence = startSequence;
    }
    slot.acceptanceOrder = order;
    slot.needsCapabilityRefresh = false;
    slot.snapshotState = ProviderModelSnapshotState(
      snapshot: snapshot,
      fetchedAt: _now(),
      isLoading: false,
      hasError: false,
      isAuthoritative: true,
      snapshotRevision: current.snapshotRevision + 1,
    );
    _emit(slot);
    if (updateDisplayNames && rowKey != null) {
      _onAcceptedSnapshot?.call(rowKey, snapshot);
    }
    return true;
  }

  void _markLoading(_SnapshotSlot slot, {required bool resetAuthoritative}) {
    if (_closed) return;
    final current = slot.snapshotState;
    final next = current.copyWith(
      isLoading: true,
      hasError: false,
      isAuthoritative: resetAuthoritative ? false : current.isAuthoritative,
    );
    if (next == current) return;
    slot.snapshotState = next;
    _emit(slot);
  }

  void _recordFailure({
    required _EnsureFlight flight,
    required _RawFlight raw,
    required _SnapshotSlot slot,
  }) {
    if (_closed) return;
    final currentSlot = _slots[flight.logicalKey];
    if (!identical(currentSlot, slot)) return;
    if (!flight.matchesEpochs(slot)) return;
    if (!raw.matchesEpochs(slot)) return;
    final current = slot.snapshotState;
    if (slot.acceptanceOrder > raw.dispatchOrder) {
      // A newer publication/result owns authority; do not mark it failed or
      // roll back its selection state.
      if (current.isLoading) {
        slot.snapshotState = current.copyWith(isLoading: false);
        _emit(slot);
      }
      return;
    }
    if (current.isLoading || !current.hasError) {
      slot.snapshotState = current.copyWith(
        isLoading: false,
        hasError: true,
      );
      _emit(slot);
    }
  }

  Future<ModelCacheSnapshotDto?> _queueFollowUp(
    _EnsureFlight existingFlight, {
    required String flightKey,
    required DeviceConfig? agent,
    required String rowKey,
    required String? providerId,
    required String? modelId,
  }) {
    final pending = _pendingFollowUps[flightKey];
    if (pending != null) return pending.completer.future;
    final queued = _PendingFollowUp(
      agent: agent,
      rowKey: rowKey,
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

  /// Marks a device's snapshot cache authoritative-invalidated. The slot is
  /// retained as a bounded retirement tombstone so late publications/results
  /// from the retired generation are rejected.
  bool invalidate({DeviceConfig? agent, bool notify = true}) {
    final logicalKey = _logicalDeviceId(agent);
    final slot = _slots[logicalKey];
    if (slot == null) return false;
    final hadEntry = slot.snapshotState.snapshot != null || slot.snapshotState.isLoading || slot.snapshotState.hasError;
    slot.invalidationEpoch += 1;
    slot.invalidationCutoff = _clientStartSequence();
    slot.capabilityEpoch += 1;
    slot.version += 1;
    slot.targetKey = null;
    slot.providerId = null;
    slot.modelId = null;
    slot.needsCapabilityRefresh = false;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    slot.snapshotState = const ProviderModelSnapshotState();
    _cancelPendingAdmissions(logicalKey);
    _ensureFlights.removeWhere((_, flight) => flight.logicalKey == logicalKey);
    final pendingForDevice = _pendingFollowUps.keys.where((key) => key.startsWith('$logicalKey|')).toList();
    for (final key in pendingForDevice) {
      final pending = _pendingFollowUps.remove(key);
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.complete(null);
      }
    }
    if (notify && !_closed) {
      _onEntryChanged(logicalKey, null);
    }
    _evictIdleSlotsIfNeeded();
    return hadEntry;
  }

  /// Opaque generation token for catalog/display-name writes. A fallback that
  /// awaits another source must abandon its write if this changes.
  int snapshotEpochFor({DeviceConfig? agent, required String rowKey}) {
    final slot = _slots[_logicalDeviceId(agent)];
    return slot?.version ?? 0;
  }

  /// Fetches a snapshot for the display-name catalog through the same
  /// binding-keyed raw flight and ordered acceptance point as thinking
  /// controls. Returns `null` when the result is invalidated/superseded/fails.
  Future<ModelCacheSnapshotDto?> fetchAcceptedSnapshotForCatalog({
    required DeviceConfig? agent,
    required String rowKey,
  }) async {
    if (_closed) return null;
    final logicalKey = _logicalDeviceId(agent);
    final slot = _slot(logicalKey, agent: agent);
    final invalidationEpoch = slot.invalidationEpoch;
    final capabilityEpoch = slot.capabilityEpoch;
    final ordinal = ++_requestOrdinal;
    slot.pendingLookups += 1;
    final bindingKey = await _resolveBindingKey(agent);
    slot.pendingLookups -= 1;
    if (_closed ||
        !identical(_slots[logicalKey], slot) ||
        slot.invalidationEpoch != invalidationEpoch ||
        slot.capabilityEpoch != capabilityEpoch) {
      return null;
    }
    if (!_applyBinding(slot, bindingKey, ordinal)) return null;
    final raw = await _requestRaw(
      slot: slot,
      agent: agent,
      rowKey: rowKey,
      invalidationEpoch: invalidationEpoch,
      bindingEpoch: slot.bindingEpoch,
      capabilityEpoch: capabilityEpoch,
    );
    if (raw == null) return null;
    final outcome = await raw.outcome;
    if (outcome.snapshot == null || !outcome.accepted) return null;
    return outcome.snapshot;
  }

  void _emit(_SnapshotSlot slot) {
    if (_closed) return;
    _onEntryChanged(slot.logicalKey, slot.snapshotState);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final pub = _publicationSub;
    _publicationSub = null;
    if (pub != null) unawaited(pub.cancel());
    final upd = _updatesSub;
    _updatesSub = null;
    if (upd != null) unawaited(upd.cancel());
    for (final pending in _pendingFollowUps.values) {
      if (!pending.completer.isCompleted) pending.completer.complete(null);
    }
    _pendingFollowUps.clear();
    for (final admission in _pendingAdmissions.values) {
      admission.cancelled = true;
      if (!admission.completer.isCompleted) admission.completer.complete(null);
    }
    _pendingAdmissions.clear();
    _ensureFlights.clear();
    _rawFlights.clear();
    for (final slot in _slots.values) {
      slot.activeRaw.clear();
    }
    _slots.clear();
  }
}
