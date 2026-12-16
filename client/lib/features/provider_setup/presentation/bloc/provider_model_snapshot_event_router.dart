import 'dart:async';

import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';

/// Routes transport update events and snapshot publications into the cache's
/// single acceptance/provenance authority.
class ProviderModelSnapshotEventRouter {
  ProviderModelSnapshotEventRouter({
    required ProviderSetupClient client,
    required ProviderModelSnapshotCache cache,
    required bool Function() isClosed,
    required void Function(ProviderModelSnapshotSlot slot) onCapabilityRefresh,
  }) : _client = client,
       _cache = cache,
       _isClosed = isClosed,
       _onCapabilityRefresh = onCapabilityRefresh {
    _subscribeToPublications();
    _subscribeToUpdates();
  }

  final ProviderSetupClient _client;
  final ProviderModelSnapshotCache _cache;
  final bool Function() _isClosed;
  final void Function(ProviderModelSnapshotSlot slot) _onCapabilityRefresh;
  StreamSubscription<ModelSnapshotPublication>? _publicationSub;
  StreamSubscription<ModelCacheUpdateEvent>? _updatesSub;

  bool get _closed => _isClosed();

  int _clientStartSequence() {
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

  bool _matchesDevice(ProviderModelSnapshotSlot slot, ModelCacheUpdateEvent event) {
    final agent = slot.agent;
    final eventDevice = event.deviceId?.trim();
    if (agent != null) {
      return eventDevice != null && eventDevice.isNotEmpty && agent.ownsProviderDeviceId(eventDevice);
    }
    if (eventDevice == null || eventDevice.isEmpty) return true;
    final local = _cache.localDeviceId.trim();
    return (local.isNotEmpty && eventDevice == local) || eventDevice == slot.logicalKey;
  }

  bool _provenanceMatchesDevice(
    String logicalKey,
    ProviderModelSnapshotProvenance provenance,
    ModelCacheUpdateEvent event,
  ) {
    final eventDevice = event.deviceId?.trim();
    final agent = provenance.knownAgent;
    if (agent != null) {
      return eventDevice != null && eventDevice.isNotEmpty && agent.ownsProviderDeviceId(eventDevice);
    }
    if (eventDevice == null || eventDevice.isEmpty) return true;
    final local = _cache.localDeviceId.trim();
    return (local.isNotEmpty && eventDevice == local) || eventDevice == logicalKey;
  }

  bool _slotMatchesProvider(ProviderModelSnapshotSlot slot, String providerId) {
    final targetProvider = slot.providerId;
    if (targetProvider == null || targetProvider.isEmpty) return false;
    return targetProvider == providerId;
  }

  void _handleUpdateEvent(ModelCacheUpdateEvent event) {
    if (_closed) return;
    if (!event.isUpdated) return;
    final providerId = event.providerInstanceId.trim();
    if (providerId.isEmpty) return;

    final cutoff = _clientStartSequence();
    final matches = <ProviderModelSnapshotSlot>[];
    for (final slot in _cache.slots) {
      if (!_matchesDevice(slot, event)) continue;
      final hasAnyTarget = slot.targetKey != null || slot.providerId != null;
      if (hasAnyTarget && !_slotMatchesProvider(slot, providerId)) continue;
      if (hasAnyTarget ||
          slot.snapshotState.snapshot != null ||
          slot.snapshotState.displayNames.isNotEmpty ||
          slot.snapshotState.isLoading ||
          slot.snapshotState.hasError ||
          slot.hasActiveWork) {
        matches.add(slot);
      }
    }
    for (final slot in matches) {
      final hasTarget = slot.targetKey != null && slot.providerId != null;
      _cache.markCapabilityUpdateForSlot(
        slot,
        cutoff: cutoff,
        hasTarget: hasTarget,
      );
      if (hasTarget) {
        _onCapabilityRefresh(slot);
      }
    }
    for (final entry in _cache.provenances) {
      if (_cache.peekSlot(entry.key) != null) continue;
      if (!_provenanceMatchesDevice(entry.key, entry.value, event)) continue;
      _cache.markCapabilityUpdateForAbsent(entry.key, cutoff: cutoff);
    }
  }

  void _handlePublication(ModelSnapshotPublication publication) {
    if (_closed) return;
    final rawDevice = publication.deviceId?.trim();
    final logicalKey = rawDevice == null || rawDevice.isEmpty ? _cache.localDeviceId : rawDevice;
    final slot = _cache.obtainSlot(logicalKey);
    final decision = _cache.acceptWithProvenance(
      slot: slot,
      snapshot: publication.snapshot,
      provenance: SnapshotTransportProvenance(
        transportKey: publication.transportKey,
        startSequence: publication.startSequence,
      ),
      order: _cache.allocateOrder(),
    );
    if (decision.accepted) {
      _cache.evictIdleSlotsIfNeeded();
    }
  }

  void dispose() {
    final pub = _publicationSub;
    _publicationSub = null;
    if (pub != null) unawaited(pub.cancel());
    final upd = _updatesSub;
    _updatesSub = null;
    if (upd != null) unawaited(upd.cancel());
  }
}
