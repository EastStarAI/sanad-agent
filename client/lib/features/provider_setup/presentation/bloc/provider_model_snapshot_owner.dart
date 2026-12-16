import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_event_router.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_scheduler.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

export 'provider_model_snapshot_types.dart' show ModelSnapshotAcceptanceToken, ModelSnapshotCatalogAcceptance;

/// Thin app-scoped orchestration for the complete `model.snapshot` cache.
///
/// Binding resolution and transport flight scheduling live in
/// [ProviderModelSnapshotScheduler]; ordered acceptance, bounded LRU retention
/// and persistent invalidation/capability provenance live in
/// [ProviderModelSnapshotCache]; transport event routing lives in
/// [ProviderModelSnapshotEventRouter]. This owner coordinates their public
/// lifecycle plus one-shot Offline->Online recovery intent.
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
  }) : _localDeviceId = localDeviceId,
       _isClosed = isClosed {
    _cache = ProviderModelSnapshotCache(
      localDeviceId: localDeviceId,
      freshness: freshness,
      now: now,
      isClosed: () => _closed,
      onEntryChanged: onEntryChanged,
      maxCachedDevices: maxCachedDevices,
      onAcceptedSnapshot: onAcceptedSnapshot,
      onAuthorityAccepted: _handleAuthorityAccepted,
      hasActiveFlights: (logicalKey) => _scheduler.hasActiveActivityForKey(logicalKey),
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
  }

  final String _localDeviceId;
  final bool Function() _isClosed;
  final int maxCachedDevices;

  late final ProviderModelSnapshotCache _cache;
  late final ProviderModelSnapshotScheduler _scheduler;
  late final ProviderModelSnapshotEventRouter _router;
  int _recoverySequence = 0;
  bool _disposed = false;

  bool get _closed => _disposed || _isClosed();

  /// Number of retained logical-device slots (bounded by [maxCachedDevices]
  /// for idle slots).
  int get cachedDeviceCount => _cache.cachedDeviceCount;

  String _logicalDeviceId(DeviceConfig? agent) => _scheduler.logicalDeviceIdFor(agent);

  void _handleAuthorityAccepted(ProviderModelSnapshotSlot slot) {
    if (slot.recoveryIntent != null) {
      slot.recoveryIntent = null;
    }
  }

  void _handleFailureRecorded(ProviderModelSnapshotSlot slot) {
    if (_closed) return;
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
    scheduleMicrotask(() {
      if (_closed) return;
      if (!identical(_cache.peekSlot(slot.logicalKey), slot)) return;
      if (slot.targetKey != targetKey ||
          slot.invalidationEpoch != invalidationEpoch ||
          slot.capabilityEpoch != capabilityEpoch) {
        return;
      }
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
    if (slot == null || slot.targetKey == null || slot.providerId == null || slot.modelId == null) {
      return;
    }
    if (slot.snapshotState.isLoading || slot.pendingLookups > 0) {
      slot.recoveryIntent = ModelSnapshotRecoveryIntent(
        id: ++_recoverySequence,
        targetKey: slot.targetKey!,
        invalidationEpoch: slot.invalidationEpoch,
        bindingEpoch: slot.bindingEpoch,
        capabilityEpoch: slot.capabilityEpoch,
      );
      return;
    }
    if (slot.snapshotState.hasError) {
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
    }
  }

  Future<ModelCacheSnapshotDto?> ensureModelSnapshot({
    DeviceConfig? agent,
    String? providerId,
    String? modelId,
    bool force = false,
  }) async {
    if (_closed) return null;
    return _scheduler.ensureModelSnapshot(
      agent: agent,
      providerId: providerId,
      modelId: modelId,
      force: force,
    );
  }

  /// Fetches a snapshot for the display-name catalog through the shared
  /// binding-keyed raw flight and ordered acceptance point, returning both the
  /// accepted snapshot and its exact authority-generation token.
  Future<ModelSnapshotCatalogAcceptance?> fetchAcceptedSnapshotForCatalog({
    required DeviceConfig? agent,
    required String rowKey,
  }) async {
    if (_closed) return null;
    return _scheduler.fetchAcceptedSnapshotForCatalog(agent: agent, rowKey: rowKey);
  }

  bool isAcceptanceTokenCurrent(ModelSnapshotAcceptanceToken token) {
    return !_closed && _cache.isTokenCurrent(token);
  }

  /// Opaque generation value for callers that only need equality; catalog
  /// consumers should hold the [ModelSnapshotCatalogAcceptance.token] instead.
  int snapshotEpochFor({DeviceConfig? agent, required String rowKey}) {
    return _cache.authorityVersionFor(_logicalDeviceId(agent));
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
    _scheduler.onSlotInvalidated(logicalKey);
    return hadEntry;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _router.dispose();
    _scheduler.dispose();
    _cache.dispose();
  }

  String get localDeviceId => _localDeviceId;
}
