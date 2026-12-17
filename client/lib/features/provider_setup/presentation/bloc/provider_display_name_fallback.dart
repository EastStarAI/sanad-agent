import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_cache.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_snapshot_types.dart';

/// Owns the empty-snapshot `provider.instances.list` fallback for provider
/// display names.
///
/// Names are projected from the owner's accepted snapshot; this owner only
/// resolves them through one list request when that snapshot carries no
/// instance names. Failures (including an empty list) are suppressed once per
/// accepted snapshot authority until explicit force, invalidation, or an
/// Offline->Online edge retries them.
class ProviderDisplayNameFallback {
  ProviderDisplayNameFallback({
    required ProviderSetupClient client,
    required ProviderModelSnapshotCache cache,
    required bool Function() isClosed,
  }) : _client = client,
       _cache = cache,
       _isClosed = isClosed;

  final ProviderSetupClient _client;
  final ProviderModelSnapshotCache _cache;
  final bool Function() _isClosed;

  final Map<String, Future<void>> _inFlight = {};
  final Map<String, String> _inFlightVersion = {};
  final Map<String, String> _suppressed = {};
  final Set<String> _retryAfterFlight = {};

  bool get _closed => _isClosed();

  bool isSuppressed(String logicalKey) => _suppressed.containsKey(logicalKey);

  bool isInFlight(String logicalKey) => _inFlight.containsKey(logicalKey);

  /// Records an Offline->Online edge: clears failure suppression and, when
  /// [armPendingRetry] is true, schedules one post-flight retry if a fallback
  /// request is already pending. Thinking recovery defers list retry itself, so
  /// it disarms the pending flight's immediate retry until it re-evaluates.
  void noteDeviceCameOnline(String logicalKey, {bool armPendingRetry = true}) {
    _suppressed.remove(logicalKey);
    if (!armPendingRetry) {
      _retryAfterFlight.remove(logicalKey);
      return;
    }
    if (_inFlight.containsKey(logicalKey)) _retryAfterFlight.add(logicalKey);
  }

  void onSlotInvalidated(String logicalKey) {
    _suppressed.remove(logicalKey);
    _retryAfterFlight.remove(logicalKey);
  }

  /// Retires fallback suppression when its slot is evicted; late in-flight
  /// results remain rejected by the cache's slot/authority token check.
  void onSlotEvicted(String logicalKey) {
    _suppressed.remove(logicalKey);
    _retryAfterFlight.remove(logicalKey);
  }

  void onAuthorityAccepted(String logicalKey) {
    _retryAfterFlight.remove(logicalKey);
  }

  Future<void> ensure({
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required ModelSnapshotAcceptanceToken? token,
    bool force = false,
  }) async {
    if (_closed || token == null) return;
    if (!_cache.isTokenCurrent(token)) return;
    if (slot.snapshotState.snapshot == null) return;
    if (slot.snapshotState.displayNames.isNotEmpty) return;
    final key = slot.logicalKey;
    final version = '${token.slotId}:${token.authorityVersion}';
    if (!force && _suppressed[key] == version) return;
    final existing = _inFlight[key];
    if (existing != null) {
      if (_inFlightVersion[key] == version) {
        if (force) _retryAfterFlight.add(key);
        return await existing;
      }
      await existing;
      if (identical(_inFlight[key], existing)) {
        unawaited(_inFlight.remove(key));
        _inFlightVersion.remove(key);
      }
      if (_closed || !_cache.isTokenCurrent(token)) return;
      if (slot.snapshotState.displayNames.isNotEmpty) return;
      return ensure(
        slot: slot,
        agent: agent,
        token: token,
        force: force,
      );
    }
    final future = _run(
      slot: slot,
      agent: agent,
      token: token,
      key: key,
      version: version,
    );
    _inFlight[key] = future;
    _inFlightVersion[key] = version;
    unawaited(
      future.whenComplete(() {
        if (identical(_inFlight[key], future)) {
          unawaited(_inFlight.remove(key));
          _inFlightVersion.remove(key);
        }
      }),
    );
    return await future;
  }

  Future<void> _run({
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required ModelSnapshotAcceptanceToken token,
    required String key,
    required String version,
  }) async {
    for (var attempt = 0; attempt < 2; attempt += 1) {
      final resolved = await _attempt(
        slot: slot,
        agent: agent,
        token: token,
        key: key,
      );
      if (resolved) {
        _retryAfterFlight.remove(key);
        return;
      }
      if (_closed || !_cache.isTokenCurrent(token)) {
        _retryAfterFlight.remove(key);
        return;
      }
      if (attempt == 0 && _retryAfterFlight.remove(key)) {
        continue;
      }
      _suppressed[key] = version;
      return;
    }
  }

  Future<bool> _attempt({
    required ProviderModelSnapshotSlot slot,
    required DeviceConfig? agent,
    required ModelSnapshotAcceptanceToken token,
    required String key,
  }) async {
    try {
      final instances = await _client.listInstances(agent: agent);
      if (_closed) return true;
      if (!_cache.isTokenCurrent(token)) return true;
      final names = <String, String>{};
      for (final instance in instances) {
        final id = instance.id.trim();
        final displayName = instance.displayName.trim();
        if (id.isNotEmpty && displayName.isNotEmpty) names[id] = displayName;
      }
      if (!_cache.applyDisplayNamesForToken(token, names)) return true;
      if (names.isNotEmpty) _suppressed.remove(key);
      return names.isNotEmpty;
    } catch (_) {
      if (_closed || !_cache.isTokenCurrent(token)) return true;
      return false;
    }
  }

  void dispose() {
    _inFlight.clear();
    _inFlightVersion.clear();
    _suppressed.clear();
    _retryAfterFlight.clear();
  }
}
