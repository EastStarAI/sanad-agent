import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_display_name_fallback.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_event_router.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_scheduler.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

export 'provider_model_snapshot_types.dart' show ModelSnapshotAcceptanceToken;

/// Thin app-scoped orchestration for the complete `model.snapshot` cache.
///
/// Binding resolution and transport flight scheduling live in
/// [ProviderModelSnapshotScheduler]; ordered acceptance, bounded LRU retention
/// and persistent invalidation/capability provenance live in
/// [ProviderModelSnapshotCache]; transport event routing lives in
/// [ProviderModelSnapshotEventRouter]; the empty-snapshot display-name list
/// fallback lives in [ProviderDisplayNameFallback]. This owner coordinates
/// their public lifecycle plus one-shot Offline->Online recovery intent. The
/// accepted cache entry is the single authority for provider display names
/// and thinking-control snapshots, keyed by canonical logical device.
class ProviderModelSnapshotOwner {
  ProviderModelSnapshotOwner({
    required ProviderSetupClient client,
    required String localDeviceId,
    required Duration freshness,
    required DateTime Function() now,
    required bool Function() isClosed,
    required void Function(String logicalKey, ProviderModelSnapshotState? entry) onEntryChanged,
    this.maxCachedDevices = 32,
  }) : _localDeviceId = localDeviceId,
       _isClosed = isClosed {
    _cache = ProviderModelSnapshotCache(
      localDeviceId: localDeviceId,
      freshness: freshness,
      now: now,
      isClosed: () => _closed,
      onEntryChanged: onEntryChanged,
      maxCachedDevices: maxCachedDevices,
      onAuthorityAccepted: _handleAuthorityAccepted,
      hasActiveFlights: (logicalKey) => _scheduler.hasActiveActivityForKey(logicalKey),
      onSlotEvicted: _handleSlotEvicted,
    );
    _scheduler = ProviderModelSnapshotScheduler(
      client: client,
      cache: _cache,
      isClosed: () => _closed,
      onFailureRecorded: _handleFailureRecorded,
    );
    _router = ProviderModelSnapshotEventRouter(
      client: client,
      cache: _cache,
      isClosed: () => _closed,
      onCapabilityRefresh: _scheduleCapabilityRefresh,
    );
    _fallback = ProviderDisplayNameFallback(
      client: client,
      cache: _cache,
      isClosed: () => _closed,
    );
  }

  final String _localDeviceId;
  final bool Function() _isClosed;
  final int maxCachedDevices;

  late final ProviderModelSnapshotCache _cache;
  late final ProviderModelSnapshotScheduler _scheduler;
  late final ProviderModelSnapshotEventRouter _router;
  late final ProviderDisplayNameFallback _fallback;
  final Set<String> _catalogOnlineRetry = {};
  final Set<String> _fallbackReevaluationPending = {};
  int _recoverySequence = 0;
  bool _disposed = false;

  bool get _closed => _disposed || _isClosed();

  /// Number of retained logical-device slots (bounded by [maxCachedDevices]
  /// for idle slots).
  int get cachedDeviceCount => _cache.cachedDeviceCount;

  String _logicalDeviceId(DeviceConfig? agent) => _scheduler.logicalDeviceIdFor(agent);

  void _handleAuthorityAccepted(ProviderModelSnapshotSlot slot) {
    _catalogOnlineRetry.remove(slot.logicalKey);
    _fallback.onAuthorityAccepted(slot.logicalKey);
    if (slot.recoveryIntent != null) {
      slot.recoveryIntent = null;
    }
    if (_fallbackReevaluationPending.remove(slot.logicalKey)) {
      _scheduleFallbackReevaluation(slot, slot.agent);
    }
  }

  void _handleSlotEvicted(String logicalKey) {
    _catalogOnlineRetry.remove(logicalKey);
    _fallbackReevaluationPending.remove(logicalKey);
    _fallback.onSlotEvicted(logicalKey);
  }

  void _scheduleFallbackReevaluation(ProviderModelSnapshotSlot slot, DeviceConfig? agent) {
    final logicalKey = slot.logicalKey;
    _fallbackReevaluationPending.remove(logicalKey);
    scheduleMicrotask(() {
      if (_closed) return;
      if (!identical(_cache.peekSlot(logicalKey), slot)) return;
      if (slot.snapshotState.snapshot == null || slot.snapshotState.displayNames.isNotEmpty) {
        return;
      }
      unawaited(
        _fallback.ensure(
          slot: slot,
          agent: agent ?? slot.agent,
          token: _cache.currentTokenFor(slot),
          force: true,
        ),
      );
    });
  }

  void _handleFailureRecorded(ProviderModelSnapshotSlot slot) {
    if (_closed) return;
    if (slot.targetKey == null && slot.providerId == null && slot.modelId == null) {
      if (_catalogOnlineRetry.remove(slot.logicalKey)) {
        final agent = slot.agent;
        scheduleMicrotask(() {
          if (_closed) return;
          if (!identical(_cache.peekSlot(slot.logicalKey), slot)) return;
          _scheduler.noteDeviceCameOnline(slot.logicalKey);
          unawaited(ensureDisplayNames(agent: agent));
        });
      }
      return;
    }
    final intent = slot.recoveryIntent;
    if (intent == null || !intent.matchesEpochs(slot)) return;
    slot.recoveryIntent = null;
    _scheduleRecoveryEnsure(
      slot: slot,
      targetKey: intent.targetKey,
      invalidationEpoch: intent.invalidationEpoch,
      capabilityEpoch: intent.capabilityEpoch,
      agent: slot.agent,
      providerId: slot.providerId,
      modelId: slot.modelId,
    );
  }

  void _scheduleRecoveryEnsure({
    required ProviderModelSnapshotSlot slot,
    required String targetKey,
    required int invalidationEpoch,
    required int capabilityEpoch,
    required DeviceConfig? agent,
    required String? providerId,
    required String? modelId,
  }) {
    if (providerId == null || modelId == null) return;
    scheduleMicrotask(() async {
      if (_closed) return;
      if (!identical(_cache.peekSlot(slot.logicalKey), slot)) return;
      if (slot.targetKey != targetKey ||
          slot.invalidationEpoch != invalidationEpoch ||
          slot.capabilityEpoch != capabilityEpoch) {
        return;
      }
      await _scheduler.ensureModelSnapshot(
        agent: agent,
        providerId: providerId,
        modelId: modelId,
        force: true,
      );
      if (_closed) return;
      if (!identical(_cache.peekSlot(slot.logicalKey), slot)) return;
      if (_fallbackReevaluationPending.contains(slot.logicalKey)) {
        _scheduleFallbackReevaluation(slot, agent);
      }
    });
  }

  void _scheduleCapabilityRefresh(ProviderModelSnapshotSlot slot) {
    final providerId = slot.providerId;
    final modelId = slot.modelId;
    final agent = slot.agent;
    if (providerId == null || modelId == null || slot.targetKey == null) return;
    scheduleMicrotask(() {
      if (_closed) return;
      if (!identical(_cache.peekSlot(slot.logicalKey), slot)) return;
      if (!slot.needsCapabilityRefresh) return;
      unawaited(
        _scheduler.ensureModelSnapshot(
          agent: agent,
          providerId: providerId,
          modelId: modelId,
          force: true,
        ),
      );
    });
  }

  /// Records a device Offline->Online edge for the current logical target.
  ///
  /// While a read is pending the intent is tied to its binding/execution epoch
  /// and consumed once if that request fails; a binding change migrates the
  /// intent to the new epoch. A failed target retries immediately once.
  void noteDeviceCameOnline({DeviceConfig? agent}) {
    if (_closed) return;
    final logicalKey = _logicalDeviceId(agent);
    final slot = _cache.peekSlot(logicalKey);
    if (slot == null) return;
    final fallbackSuppressed = _fallback.isSuppressed(logicalKey);
    final fallbackInFlight = _fallback.isInFlight(logicalKey);
    final activeTarget = slot.targetKey != null &&
        slot.providerId != null &&
        slot.modelId != null;
    final thinkingPending = slot.snapshotState.isLoading || slot.pendingLookups > 0;
    final thinkingFailed = slot.snapshotState.hasError && !thinkingPending;
    final thinkingRecoveryEligible = activeTarget && (thinkingPending || thinkingFailed);
    _fallback.noteDeviceCameOnline(
      logicalKey,
      armPendingRetry: !thinkingRecoveryEligible,
    );
    final retriesEmptySnapshotNames = slot.snapshotState.snapshot != null &&
        slot.snapshotState.displayNames.isEmpty &&
        (fallbackSuppressed || fallbackInFlight);
    if (slot.targetKey == null && slot.providerId == null && slot.modelId == null) {
      final hadError = slot.snapshotState.hasError;
      if (slot.hasActiveWork) {
        _catalogOnlineRetry.add(logicalKey);
        return;
      }
      if (!hadError && !retriesEmptySnapshotNames) return;
      if (hadError) _scheduler.noteDeviceCameOnline(logicalKey);
      scheduleMicrotask(() {
        if (_closed) return;
        if (!identical(_cache.peekSlot(logicalKey), slot)) return;
        if (slot.snapshotState.snapshot != null) {
          if (slot.snapshotState.displayNames.isNotEmpty) return;
          unawaited(
            _fallback.ensure(
              slot: slot,
              agent: agent ?? slot.agent,
              token: _cache.currentTokenFor(slot),
              force: true,
            ),
          );
        } else {
          unawaited(ensureDisplayNames(agent: agent ?? slot.agent));
        }
      });
      return;
    }
    if (thinkingRecoveryEligible) {
      if (retriesEmptySnapshotNames) {
        _fallbackReevaluationPending.add(logicalKey);
      }
      if (thinkingPending) {
        slot.recoveryIntent = ModelSnapshotRecoveryIntent(
          id: ++_recoverySequence,
          targetKey: slot.targetKey!,
          invalidationEpoch: slot.invalidationEpoch,
          bindingEpoch: slot.bindingEpoch,
          capabilityEpoch: slot.capabilityEpoch,
        );
        return;
      }
      slot.recoveryIntent = null;
      _scheduleRecoveryEnsure(
        slot: slot,
        targetKey: slot.targetKey!,
        invalidationEpoch: slot.invalidationEpoch,
        capabilityEpoch: slot.capabilityEpoch,
        agent: agent ?? slot.agent,
        providerId: slot.providerId,
        modelId: slot.modelId,
      );
      return;
    }
    if (retriesEmptySnapshotNames) {
      if (fallbackInFlight) {
        // The pending list flight owns the single retry against the current token.
        return;
      }
      if (slot.hasActiveWork) return;
      scheduleMicrotask(() {
        if (_closed) return;
        if (!identical(_cache.peekSlot(logicalKey), slot)) return;
        if (slot.snapshotState.snapshot == null || slot.snapshotState.displayNames.isNotEmpty) {
          return;
        }
        unawaited(
          _fallback.ensure(
            slot: slot,
            agent: agent ?? slot.agent,
            token: _cache.currentTokenFor(slot),
            force: true,
          ),
        );
      });
      return;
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
    return _scheduler.ensureModelSnapshot(
      agent: agent,
      providerId: providerId,
      modelId: modelId,
      force: force,
      displayOwnerKey: displayOwnerKey,
    );
  }

  /// Ensures provider display names are projected from the accepted owner
  /// entry for [agent]'s canonical logical device.
  ///
  /// An existing accepted snapshot is reused without a request. An empty
  /// snapshot uses the single list-fallback owner (once per authority until
  /// force/invalidation/Online retry). When no snapshot exists, one raw
  /// snapshot read is shared with thinking ensure flights.
  Future<void> ensureDisplayNames({
    DeviceConfig? agent,
    bool force = false,
    String? displayOwnerKey,
  }) async {
    if (_closed) return;
    final logicalKey = _logicalDeviceId(agent);
    final token = await _scheduler.ensureCatalogSnapshot(
      agent: agent,
      force: force,
      displayOwnerKey: displayOwnerKey,
    );
    if (_closed) return;
    final slot = _cache.peekSlot(logicalKey);
    if (slot == null || slot.snapshotState.snapshot == null) return;
    if (slot.snapshotState.displayNames.isNotEmpty) return;
    await _fallback.ensure(
      slot: slot,
      agent: agent,
      token: token,
      force: force,
    );
  }

  /// Applies authoritative provider-instance display names supplied by a
  /// successful setup load/mutation. Identical names with no active catalog
  /// work are a no-op that preserves the accepted snapshot; changed names
  /// update the same entry and retire its snapshot authority so stale flights
  /// and thinking options invalidate together without an extra request.
  void applyAuthoritativeDisplayNames({
    DeviceConfig? agent,
    required Map<String, String> displayNames,
  }) {
    if (_closed) return;
    final logicalKey = _logicalDeviceId(agent);
    final names = Map<String, String>.unmodifiable(
      <String, String>{
        for (final entry in displayNames.entries)
          if (entry.key.trim().isNotEmpty && entry.value.trim().isNotEmpty)
            entry.key: entry.value,
      },
    );
    final pendingFallback = _fallback.isInFlight(logicalKey);
    final slot = _cache.peekSlot(logicalKey);
    if (!pendingFallback) {
      if (slot == null && names.isEmpty) return;
      final sameNames = slot != null && _sameDisplayNames(slot.snapshotState.displayNames, names);
      if (sameNames && !_cache.hasActiveCatalogWork(logicalKey, slot)) return;
    }
    final targetSlot = slot ?? _cache.obtainSlot(logicalKey, agent: agent);
    _fallback.onSlotInvalidated(logicalKey);
    _catalogOnlineRetry.remove(logicalKey);
    _cache.applyAuthoritativeDisplayNames(
      slot: targetSlot,
      names: names,
      cutoff: _scheduler.clientStartSequence,
    );
  }

  static bool _sameDisplayNames(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  /// Marks a device's snapshot cache authoritative-invalidated. The persistent
  /// provenance tombstone outlives slot eviction and is recorded even when no
  /// slot is currently retained.
  bool invalidate({DeviceConfig? agent, bool notify = true}) {
    if (_disposed) return false;
    final logicalKey = _logicalDeviceId(agent);
    final hadEntry = _cache.invalidateDevice(
      logicalKey: logicalKey,
      cutoff: _scheduler.clientStartSequence,
      notify: notify,
    );
    _catalogOnlineRetry.remove(logicalKey);
    _fallbackReevaluationPending.remove(logicalKey);
    _scheduler.onSlotInvalidated(logicalKey);
    _fallback.onSlotInvalidated(logicalKey);
    return hadEntry;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _catalogOnlineRetry.clear();
    _fallbackReevaluationPending.clear();
    _fallback.dispose();
    _router.dispose();
    _scheduler.dispose();
    _cache.dispose();
  }

  String get localDeviceId => _localDeviceId;
}
