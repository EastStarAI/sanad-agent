import 'dart:collection';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

/// Bounded LRU cache and single ordered acceptance authority for
/// `model.snapshot` results and publications.
///
/// [ProviderModelSnapshotProvenance] records outlive slots so invalidation and
/// capability cutoffs keep rejecting late deliveries after eviction or a clear
/// that found no slot. Binding resolution and loading never advance a slot's
/// [ModelSnapshotAcceptanceToken]; accepted authority and retirement do.
class ProviderModelSnapshotCache {
  ProviderModelSnapshotCache({
    required String localDeviceId,
    required Duration freshness,
    required DateTime Function() now,
    required bool Function() isClosed,
    required void Function(String logicalKey, ProviderModelSnapshotState? entry) onEntryChanged,
    required int maxCachedDevices,
    void Function(ProviderModelSnapshotSlot slot)? onAuthorityAccepted,
    bool Function(String logicalKey)? hasActiveFlights,
    void Function(String logicalKey)? onSlotEvicted,
  }) : _localDeviceId = localDeviceId,
       _freshness = freshness,
       _now = now,
       _isClosed = isClosed,
       _onEntryChanged = onEntryChanged,
       _maxCachedDevices = maxCachedDevices,
       _onAuthorityAccepted = onAuthorityAccepted,
       _hasActiveFlights = hasActiveFlights,
       _onSlotEvicted = onSlotEvicted;

  final String _localDeviceId;
  final Duration _freshness;
  final DateTime Function() _now;
  final bool Function() _isClosed;
  final void Function(String logicalKey, ProviderModelSnapshotState? entry) _onEntryChanged;
  final int _maxCachedDevices;
  final void Function(ProviderModelSnapshotSlot slot)? _onAuthorityAccepted;
  final bool Function(String logicalKey)? _hasActiveFlights;
  final void Function(String logicalKey)? _onSlotEvicted;

  final LinkedHashMap<String, ProviderModelSnapshotSlot> _slots = LinkedHashMap();
  final Map<String, ProviderModelSnapshotProvenance> _provenance = {};
  int _nextSlotId = 0;
  int _orderSequence = 0;
  bool _disposed = false;

  bool get closed => _disposed || _isClosed();
  int get maxCachedDevices => _maxCachedDevices;
  int get cachedDeviceCount => _slots.length;
  int get slotCount => _slots.length;

  Iterable<ProviderModelSnapshotSlot> get slots => _slots.values;
  Iterable<MapEntry<String, ProviderModelSnapshotProvenance>> get provenances => _provenance.entries;

  ProviderModelSnapshotProvenance provenanceFor(String logicalKey) {
    return _provenance.putIfAbsent(logicalKey, ProviderModelSnapshotProvenance.new);
  }

  ProviderModelSnapshotSlot? peekSlot(String logicalKey) => _slots[logicalKey];

  ProviderModelSnapshotSlot obtainSlot(String logicalKey, {DeviceConfig? agent}) {
    var slot = _slots[logicalKey];
    if (slot != null) {
      _slots.remove(logicalKey);
      _slots[logicalKey] = slot;
      if (agent != null) {
        slot.agent = agent;
        slot.provenance.knownAgent = agent;
      }
      return slot;
    }
    slot = ProviderModelSnapshotSlot(
      slotId: ++_nextSlotId,
      logicalKey: logicalKey,
      provenance: provenanceFor(logicalKey),
    );
    if (agent != null) {
      slot.agent = agent;
      slot.provenance.knownAgent = agent;
    }
    _slots[logicalKey] = slot;
    evictIdleSlotsIfNeeded(protectedKey: logicalKey);
    return slot;
  }

  int allocateOrder() => ++_orderSequence;

  bool isFresh(ProviderModelSnapshotSlot slot) {
    return slot.snapshotState.snapshot != null &&
        slot.snapshotState.fetchedAt != null &&
        slot.snapshotState.isAuthoritative &&
        !slot.snapshotState.hasError &&
        !slot.snapshotState.isLoading &&
        !slot.needsCapabilityRefresh &&
        !slot.snapshotState.isStale(_freshness, now: _now());
  }

  ModelSnapshotAcceptanceToken currentTokenFor(ProviderModelSnapshotSlot slot) {
    return ModelSnapshotAcceptanceToken(
      logicalKey: slot.logicalKey,
      slotId: slot.slotId,
      authorityVersion: slot.provenance.authorityVersion,
    );
  }

  bool isTokenCurrent(ModelSnapshotAcceptanceToken token) {
    final slot = _slots[token.logicalKey];
    if (slot == null || slot.slotId != token.slotId) return false;
    final provenance = _provenance[token.logicalKey];
    return provenance != null && provenance.authorityVersion == token.authorityVersion;
  }

  int authorityVersionFor(String logicalKey) => _provenance[logicalKey]?.authorityVersion ?? 0;

  bool hasActiveCatalogWork(String logicalKey, ProviderModelSnapshotSlot slot) {
    return slot.hasActiveWork || (_hasActiveFlights?.call(logicalKey) ?? false);
  }

  bool applyBinding(ProviderModelSnapshotSlot slot, String bindingKey, int ordinal) {
    if (closed) return false;
    if (ordinal < slot.bindingOrdinal && bindingKey != slot.bindingKey) {
      // An older invocation whose binding resolved late cannot resurrect a
      // retired binding over a newer invocation.
      return false;
    }
    if (slot.bindingKey != bindingKey) {
      slot.bindingKey = bindingKey;
      slot.bindingEpoch += 1;
      final intent = slot.recoveryIntent;
      if (intent != null && intent.targetKey == slot.targetKey) {
        slot.recoveryIntent = intent.forSlot(slot);
      }
    }
    if (ordinal > slot.bindingOrdinal) slot.bindingOrdinal = ordinal;
    return true;
  }

  void evictIdleSlotsIfNeeded({String? protectedKey}) {
    if (_slots.length <= _maxCachedDevices) return;
    final candidates = _slots.entries
        .where(
          (entry) =>
              entry.key != protectedKey &&
              !entry.value.hasActiveWork &&
              entry.value.recoveryIntent == null &&
              !(_hasActiveFlights?.call(entry.key) ?? false),
        )
        .toList(growable: false);
    for (final candidate in candidates) {
      if (_slots.length <= _maxCachedDevices) break;
      _slots.remove(candidate.key);
      _onSlotEvicted?.call(candidate.key);
      if (!closed) _onEntryChanged(candidate.key, null);
    }
  }

  void retireForTargetChange(ProviderModelSnapshotSlot slot, int cutoff) {
    slot.provenance.invalidationEpoch += 1;
    slot.provenance.invalidationCutoff = cutoff;
    slot.provenance.authorityVersion += 1;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    slot.acceptedTransportKey = null;
    slot.needsCapabilityRefresh = false;
    slot.recoveryIntent = null;
    slot.targetKey = null;
    slot.providerId = null;
    slot.modelId = null;
    slot.displayedOwnerKey = null;
    // A real route/provider change must never keep the display-only old snapshot.
    if (slot.snapshotState.retainedDisplay != null) {
      slot.snapshotState = slot.snapshotState.copyWith(retainedDisplay: null);
      if (!closed) _onEntryChanged(slot.logicalKey, slot.snapshotState);
    }
  }

  /// Retires accepted snapshot authority produced on a transport binding that
  /// no longer matches the caller, while keeping the logical route target so
  /// the current binding refetches once through the ordered path. The last
  /// accepted snapshot and display names stay only as display-retained copies.
  void retireForBindingChange(
    ProviderModelSnapshotSlot slot,
    int cutoff, {
    String? displayedOwnerKey,
  }) {
    slot.provenance.invalidationEpoch += 1;
    slot.provenance.invalidationCutoff = cutoff;
    slot.provenance.authorityVersion += 1;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    slot.acceptedTransportKey = null;
    slot.needsCapabilityRefresh = false;
    slot.recoveryIntent = null;
    final current = slot.snapshotState;
    final owner = displayedOwnerKey?.trim();
    final hasAccepted = current.snapshot != null || current.displayNames.isNotEmpty;
    final retained = owner == null || owner.isEmpty
        ? current.retainedDisplay
        : hasAccepted
        ? ProviderModelSnapshotDisplay(
            snapshot: current.snapshot,
            displayNames: current.displayNames,
            ownerKey: owner,
          )
        : current.retainedDisplay;
    slot.displayedOwnerKey = null;
    slot.snapshotState = ProviderModelSnapshotState(
      snapshotRevision: current.snapshotRevision,
      retainedDisplay: retained,
    );
    if (!closed) _onEntryChanged(slot.logicalKey, slot.snapshotState);
  }

  bool invalidateDevice({
    required String logicalKey,
    required int cutoff,
    bool notify = true,
  }) {
    final slot = _slots[logicalKey];
    final provenance = provenanceFor(logicalKey);
    provenance.invalidationEpoch += 1;
    provenance.invalidationCutoff = cutoff;
    provenance.capabilityEpoch += 1;
    provenance.authorityVersion += 1;
    if (slot == null) return false;
    final hadEntry = slot.snapshotState.hasCatalogState;
    slot.needsCapabilityRefresh = false;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    slot.acceptedTransportKey = null;
    slot.recoveryIntent = null;
    slot.targetKey = null;
    slot.providerId = null;
    slot.modelId = null;
    slot.displayedOwnerKey = null;
    slot.snapshotState = const ProviderModelSnapshotState();
    if (notify && !closed) _onEntryChanged(logicalKey, null);
    evictIdleSlotsIfNeeded();
    return hadEntry;
  }

  void markCapabilityUpdateForSlot(
    ProviderModelSnapshotSlot slot, {
    required int cutoff,
    required bool hasTarget,
  }) {
    final provenance = slot.provenance;
    provenance.capabilityEpoch += 1;
    provenance.capabilityCutoff = cutoff;
    provenance.authorityVersion += 1;
    slot.acceptedStartSequence = null;
    slot.acceptanceOrder = 0;
    slot.needsCapabilityRefresh = hasTarget;
    if (hasTarget) {
      final current = slot.snapshotState;
      if (current.snapshot != null) {
        slot.snapshotState = current.copyWith(fetchedAt: null);
        _emit(slot);
      }
      return;
    }
    final state = slot.snapshotState;
    if (state.hasCatalogState || state.retainedDisplay != null) {
      slot.acceptedTransportKey = null;
      slot.snapshotState = const ProviderModelSnapshotState();
      _emit(slot);
    }
  }

  void markCapabilityUpdateForAbsent(String logicalKey, {required int cutoff}) {
    final provenance = provenanceFor(logicalKey);
    provenance.capabilityEpoch += 1;
    provenance.capabilityCutoff = cutoff;
    provenance.authorityVersion += 1;
  }

  /// Provider display names projected from [snapshot], keyed by instance id.
  static Map<String, String> displayNamesFromSnapshot(ModelCacheSnapshotDto snapshot) {
    final names = <String, String>{};
    for (final instance in snapshot.instances) {
      final id = instance.id.trim();
      final displayName = instance.displayName.trim();
      if (id.isNotEmpty && displayName.isNotEmpty) names[id] = displayName;
    }
    return Map<String, String>.unmodifiable(names);
  }

  /// Applies validated empty-snapshot list-fallback names to the slot entry
  /// without advancing [ProviderModelSnapshotState.snapshotRevision], so
  /// thinking selection is not re-applied for a name-only update.
  bool applyDisplayNamesForToken(
    ModelSnapshotAcceptanceToken token,
    Map<String, String> names,
  ) {
    if (closed || !isTokenCurrent(token)) return false;
    final slot = _slots[token.logicalKey];
    if (slot == null || slot.slotId != token.slotId) return false;
    final normalized = Map<String, String>.unmodifiable(names);
    if (_sameDisplayNames(slot.snapshotState.displayNames, normalized)) return true;
    slot.snapshotState = slot.snapshotState.copyWith(displayNames: normalized);
    _emit(slot);
    return true;
  }

  /// Applies authoritative provider-instance names supplied by a successful
  /// setup mutation/load: updates the same slot entry's names and retires its
  /// snapshot authority (epoch/cutoff) so stale flights cannot repopulate
  /// names or thinking options. Name-only state keeps snapshotRevision at 0.
  bool applyAuthoritativeDisplayNames({
    required ProviderModelSnapshotSlot slot,
    required Map<String, String> names,
    required int cutoff,
  }) {
    if (closed) return false;
    final provenance = slot.provenance;
    provenance.invalidationEpoch += 1;
    provenance.invalidationCutoff = cutoff;
    provenance.capabilityEpoch += 1;
    provenance.authorityVersion += 1;
    slot.needsCapabilityRefresh = false;
    slot.acceptanceOrder = 0;
    slot.acceptedStartSequence = null;
    slot.acceptedTransportKey = null;
    slot.recoveryIntent = null;
    slot.targetKey = null;
    slot.providerId = null;
    slot.modelId = null;
    slot.displayedOwnerKey = null;
    slot.snapshotState = ProviderModelSnapshotState(
      displayNames: Map<String, String>.unmodifiable(names),
      hasAuthoritativeDisplayNames: true,
    );
    _emit(slot);
    evictIdleSlotsIfNeeded();
    return true;
  }

  static bool _sameDisplayNames(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  SnapshotAcceptanceDecision acceptWithProvenance({
    required ProviderModelSnapshotSlot slot,
    required ModelCacheSnapshotDto snapshot,
    required SnapshotTransportProvenance provenance,
    required int order,
  }) {
    if (closed) return const SnapshotAcceptanceDecision.rejected();
    if (provenance.transportKey != null && slot.bindingKey != null && provenance.transportKey != slot.bindingKey) {
      return const SnapshotAcceptanceDecision.rejected();
    }
    final startSequence = provenance.startSequence;
    final invalidationCutoff = slot.invalidationCutoff;
    if (_isBeforeCutoff(startSequence, invalidationCutoff)) {
      return const SnapshotAcceptanceDecision.stalePreCutoff();
    }
    if (slot.needsCapabilityRefresh) {
      final capabilityCutoff = slot.capabilityCutoff;
      if (_isBeforeCutoff(startSequence, capabilityCutoff)) {
        return const SnapshotAcceptanceDecision.stalePreCutoff();
      }
    }
    if (startSequence != null && slot.acceptedStartSequence != null && startSequence < slot.acceptedStartSequence!) {
      return const SnapshotAcceptanceDecision.rejected();
    }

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
          displayNames: current.snapshot != null && current.displayNames.isEmpty
              ? displayNamesFromSnapshot(current.snapshot!)
              : current.displayNames,
        );
      }
      final previousStart = slot.acceptedStartSequence;
      final previousOrder = slot.acceptanceOrder;
      final newerAuthority =
          degraded ||
          (startSequence != null && (previousStart == null || startSequence > previousStart)) ||
          (startSequence == null && order > previousOrder);
      if (startSequence != null &&
          (slot.acceptedStartSequence == null || startSequence >= slot.acceptedStartSequence!)) {
        slot.acceptedStartSequence = startSequence;
      }
      if (order > slot.acceptanceOrder) slot.acceptanceOrder = order;
      slot.needsCapabilityRefresh = false;
      if (provenance.transportKey != null) {
        slot.acceptedTransportKey = provenance.transportKey;
      }
      if (newerAuthority) slot.provenance.authorityVersion += 1;
      if (!identical(next, current)) {
        slot.snapshotState = next;
        _emit(slot);
      }
      if (newerAuthority) _onAuthorityAccepted?.call(slot);
      return SnapshotAcceptanceDecision.accepted(currentTokenFor(slot), snapshot);
    }

    // A late future/result must not roll back state already accepted by a
    // newer ordered acceptance (including another raw/publication flight).
    if (slot.acceptanceOrder > order && current.snapshot != null) {
      return const SnapshotAcceptanceDecision.rejected();
    }
    slot.needsCapabilityRefresh = false;
    if (startSequence != null) slot.acceptedStartSequence = startSequence;
    slot.acceptedTransportKey = provenance.transportKey;
    slot.acceptanceOrder = order;
    slot.provenance.authorityVersion += 1;
    slot.snapshotState = ProviderModelSnapshotState(
      snapshot: snapshot,
      fetchedAt: _now(),
      isLoading: false,
      hasError: false,
      isAuthoritative: true,
      snapshotRevision: current.snapshotRevision + 1,
      displayNames: displayNamesFromSnapshot(snapshot),
    );
    _emit(slot);
    _onAuthorityAccepted?.call(slot);
    return SnapshotAcceptanceDecision.accepted(currentTokenFor(slot), snapshot);
  }

  bool _isBeforeCutoff(int? startSequence, int? cutoff) {
    if (cutoff == null) return false;
    if (startSequence == null) return cutoff > 0;
    return startSequence <= cutoff;
  }

  void markLoading(ProviderModelSnapshotSlot slot, {required bool resetAuthoritative}) {
    if (closed) return;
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

  void clearLoading(ProviderModelSnapshotSlot slot) {
    if (closed) return;
    final current = slot.snapshotState;
    if (!current.isLoading) return;
    slot.snapshotState = current.copyWith(isLoading: false);
    _emit(slot);
  }

  bool recordFailure(ProviderModelSnapshotSlot slot, int dispatchOrder) {
    if (closed) return false;
    if (!identical(_slots[slot.logicalKey], slot)) return false;
    final current = slot.snapshotState;
    if (slot.acceptanceOrder > dispatchOrder) {
      // A newer publication/result owns authority; do not mark it failed or
      // roll back its selection state.
      if (current.isLoading || current.retainedDisplay != null) {
        slot.snapshotState = current.copyWith(isLoading: false, retainedDisplay: null);
        _emit(slot);
      }
      return false;
    }
    if (current.isLoading || !current.hasError || current.retainedDisplay != null) {
      slot.snapshotState = current.copyWith(isLoading: false, hasError: true, retainedDisplay: null);
      _emit(slot);
    }
    return true;
  }

  /// Records a terminal dispatch binding-lookup failure for a slot with no
  /// accepted snapshot: loading and any display-only copy end so the failure
  /// state with Retry can render.
  bool recordLookupFailure(ProviderModelSnapshotSlot slot) {
    if (closed) return false;
    final current = slot.snapshotState;
    if (current.snapshot != null) return false;
    final next = current.copyWith(isLoading: false, hasError: true, retainedDisplay: null);
    if (next == current) return false;
    slot.snapshotState = next;
    _emit(slot);
    return true;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _slots.clear();
  }

  void _emit(ProviderModelSnapshotSlot slot) {
    if (closed) return;
    _onEntryChanged(slot.logicalKey, slot.snapshotState);
  }

  String get localDeviceId => _localDeviceId;
}
