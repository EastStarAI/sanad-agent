part of 'provider_usage_cubit.dart';

/// Model-snapshot ownership, caching, single-flight and invalidation shared
/// with the provider usage cubit (Issue #544).
mixin _ProviderModelSnapshotMixin on Cubit<ProviderUsageState> {
  ProviderSetupClient get _client;
  DateTime Function() get _now;
  String get localDeviceId;
  Duration get freshness;

  String _deviceId(DeviceConfig? agent);
  int _currentCatalogRevision(String deviceId);
  void _updateDisplayNamesFromSnapshot({
    required String rowKey,
    required ModelCacheSnapshotDto snapshot,
  });

  /// In-flight raw `model.snapshot` requests keyed by row device id. Catalog
  /// and thinking-control consumers of the same row join one request; alias
  /// rows with unproven wire bindings keep separate flights (PR #593).
  final Map<String, _ModelSnapshotRequest> _modelSnapshotRequests = {};

  /// Thinking-control snapshot admission flights keyed by row device id.
  final Map<String, Future<ModelCacheSnapshotDto?>> _modelSnapshotEnsuresInFlight = {};
  final Map<String, String> _modelSnapshotEnsureLogicalKeys = {};
  final Map<String, String> _modelSnapshotEnsureTargetKeys = {};

  /// Last admitted route target (`provider|model`) per logical device, so a
  /// fresh remount reuses the snapshot while a target change revalidates once.
  final Map<String, String> _modelSnapshotTargets = {};

  /// Monotonic invalidation generations per logical device; late results from
  /// a previous generation are discarded instead of repopulating cache/state.
  final Map<String, int> _modelSnapshotInvalidations = {};

  /// Flight id that produced the currently retained snapshot per logical
  /// device, so catalog and thinking-control joiners do not double-publish the
  /// same flight result.
  final Map<String, String> _modelSnapshotFlightIds = {};

  StreamSubscription<ModelSnapshotPublication>? _modelSnapshotSub;
  int _modelSnapshotSeq = 0;

  /// Owns the model snapshot retained for thinking-control admission.
  ///
  /// Admission, completed-result caching, single-flight and freshness live
  /// here, not in a widget State: repeated mounts/remounts of the same fresh
  /// target reuse the cached snapshot, concurrent callers share one in-flight
  /// request, and only a changed route target, expired freshness, explicit
  /// retry/revalidation or authoritative invalidation issues a new request.
  Future<ModelCacheSnapshotDto?> ensureModelSnapshot({
    DeviceConfig? agent,
    String? providerId,
    String? modelId,
    bool force = false,
  }) {
    final rowKey = _deviceId(agent);
    final logicalKey = _logicalDeviceId(agent);
    final targetKey = '${providerId?.trim() ?? ''}|${modelId?.trim() ?? ''}';
    final entry = state.modelSnapshots[logicalKey];
    final hasSnapshot = entry?.snapshot != null;
    final fresh = hasSnapshot && entry?.fetchedAt != null && !entry!.isStale(freshness, now: _now());
    final wasFailed = entry?.hasError ?? false;
    final hadTarget = _modelSnapshotTargets.containsKey(logicalKey);
    final targetChanged = hadTarget && _modelSnapshotTargets[logicalKey] != targetKey;

    if (!force && !targetChanged && hasSnapshot && fresh && !wasFailed) {
      _modelSnapshotTargets[logicalKey] = targetKey;
      return Future.value(entry.snapshot);
    }
    if (!force && !targetChanged && wasFailed) {
      // The owner already recorded a failed load for this unchanged target;
      // widget lifecycle must not retry it. Explicit Retry, Online recovery,
      // and model updates pass [force].
      return Future.value(null);
    }

    final existingFlight = _modelSnapshotEnsuresInFlight[rowKey];
    final existingTarget = _modelSnapshotEnsureTargetKeys[rowKey];
    if (existingFlight != null && existingTarget == targetKey) {
      _modelSnapshotTargets[logicalKey] = targetKey;
      return existingFlight;
    }
    if (targetChanged) {
      // A changed route target supersedes any older in-flight result for the
      // previous target; bump the snapshot generation and drop its row flight
      // so the newer target issues exactly one fresh request.
      _modelSnapshotInvalidations[logicalKey] = _modelSnapshotInvalidation(logicalKey) + 1;
      _modelSnapshotRequests.remove(rowKey);
      unawaited(_modelSnapshotEnsuresInFlight.remove(rowKey));
      _modelSnapshotEnsureLogicalKeys.remove(rowKey);
      _modelSnapshotEnsureTargetKeys.remove(rowKey);
    }
    _modelSnapshotTargets[logicalKey] = targetKey;

    final future = _runEnsureModelSnapshot(
      agent: agent,
      rowKey: rowKey,
      logicalKey: logicalKey,
      resetAuthoritative: targetChanged,
    );
    _modelSnapshotEnsuresInFlight[rowKey] = future;
    _modelSnapshotEnsureLogicalKeys[rowKey] = logicalKey;
    _modelSnapshotEnsureTargetKeys[rowKey] = targetKey;
    unawaited(
      future.whenComplete(() {
        if (identical(_modelSnapshotEnsuresInFlight[rowKey], future)) {
          unawaited(_modelSnapshotEnsuresInFlight.remove(rowKey));
          _modelSnapshotEnsureLogicalKeys.remove(rowKey);
          _modelSnapshotEnsureTargetKeys.remove(rowKey);
        }
      }),
    );
    return future;
  }

  Future<ModelCacheSnapshotDto?> _runEnsureModelSnapshot({
    required DeviceConfig? agent,
    required String rowKey,
    required String logicalKey,
    required bool resetAuthoritative,
  }) async {
    final invalidation = _modelSnapshotInvalidation(logicalKey);
    final catalogRevision = _currentCatalogRevision(rowKey);
    final existing = state.modelSnapshots[logicalKey];
    final priorSnapshot = existing?.snapshot;

    emit(
      _upsertModelSnapshotState(
        logicalKey,
        (existing ?? const ProviderModelSnapshotState()).copyWith(
          isLoading: true,
          hasError: false,
          isAuthoritative: resetAuthoritative
              ? false
              : (existing?.isAuthoritative ?? false),
        ),
      ),
    );

    try {
      final request = _requestModelSnapshot(
        agent: agent,
        rowKey: rowKey,
        logicalKey: logicalKey,
      );
      final snapshot = await request.future;
      if (isClosed || invalidation != _modelSnapshotInvalidation(logicalKey)) {
        return null;
      }
      _storeModelSnapshotFromRequest(
        logicalKey: logicalKey,
        snapshot: snapshot,
        flightId: request.id,
      );
      if (catalogRevision == _currentCatalogRevision(rowKey)) {
        _updateDisplayNamesFromSnapshot(rowKey: rowKey, snapshot: snapshot);
      }
      return snapshot;
    } catch (_) {
      if (isClosed || invalidation != _modelSnapshotInvalidation(logicalKey)) {
        return null;
      }
      final current = state.modelSnapshots[logicalKey] ?? const ProviderModelSnapshotState();
      final newerPublication = current.snapshot != null && !identical(current.snapshot, priorSnapshot);
      emit(
        _upsertModelSnapshotState(
          logicalKey,
          current.copyWith(
            isLoading: false,
            hasError: newerPublication ? current.hasError : true,
          ),
        ),
      );
      return null;
    }
  }

  ModelCacheSnapshotDto? _storeModelSnapshotFromRequest({
    required String logicalKey,
    required ModelCacheSnapshotDto snapshot,
    required String flightId,
  }) {
    if (isClosed) return snapshot;
    final current = state.modelSnapshots[logicalKey];
    if (current != null && _modelSnapshotFlightIds[logicalKey] == flightId) {
      if (current.isLoading || current.hasError) {
        emit(
          _upsertModelSnapshotState(
            logicalKey,
            current.copyWith(isLoading: false, hasError: false),
          ),
        );
      }
      return snapshot;
    }

    // A concurrent publication for the same accepted snapshot already covered
    // this result; keep its revision so projections apply it exactly once.
    if (current != null &&
        identical(current.snapshot, snapshot) &&
        current.isAuthoritative &&
        !current.isLoading) {
      return snapshot;
    }

    _modelSnapshotFlightIds[logicalKey] = flightId;
    final entry = ProviderModelSnapshotState(
      snapshot: snapshot,
      fetchedAt: _now(),
      isLoading: false,
      hasError: false,
      isAuthoritative: true,
      snapshotRevision: (current?.snapshotRevision ?? 0) + 1,
    );
    emit(_upsertModelSnapshotState(logicalKey, entry));
    return snapshot;
  }

  _ModelSnapshotRequest _requestModelSnapshot({
    required DeviceConfig? agent,
    required String rowKey,
    required String logicalKey,
  }) {
    final existing = _modelSnapshotRequests[rowKey];
    if (existing != null) return existing;

    final id = 'model-snapshot-${++_modelSnapshotSeq}';
    final future = Future<ModelCacheSnapshotDto>.sync(
      () => _client.modelSnapshot(agent: agent),
    );
    final request = _ModelSnapshotRequest(
      id: id,
      rowKey: rowKey,
      logicalKey: logicalKey,
      future: future,
    );
    _modelSnapshotRequests[rowKey] = request;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_modelSnapshotRequests[rowKey], request)) {
          _modelSnapshotRequests.remove(rowKey);
        }
      }),
    );
    return request;
  }

  void _subscribeToModelSnapshots() {
    try {
      _modelSnapshotSub = _client.modelSnapshots.listen(_handleModelSnapshotPublication);
    } catch (_) {
      _modelSnapshotSub = null;
    }
  }

  void _handleModelSnapshotPublication(ModelSnapshotPublication publication) {
    if (isClosed) return;
    final rawId = publication.deviceId?.trim();
    final logicalKey = rawId == null || rawId.isEmpty ? localDeviceId : rawId;
    final current = state.modelSnapshots[logicalKey];
    _modelSnapshotFlightIds[logicalKey] = 'publication-${++_modelSnapshotSeq}';
    final entry = ProviderModelSnapshotState(
      snapshot: publication.snapshot,
      fetchedAt: _now(),
      isLoading: false,
      hasError: false,
      isAuthoritative: true,
      snapshotRevision: (current?.snapshotRevision ?? 0) + 1,
    );
    emit(_upsertModelSnapshotState(logicalKey, entry));
  }

  ProviderUsageState _upsertModelSnapshotState(
    String logicalKey,
    ProviderModelSnapshotState entry,
  ) {
    return state.copyWith(
      modelSnapshots: {...state.modelSnapshots, logicalKey: entry},
    );
  }

  ProviderUsageState _withoutModelSnapshot(ProviderUsageState base, String logicalKey) {
    if (!base.modelSnapshots.containsKey(logicalKey)) return base;
    final next = Map<String, ProviderModelSnapshotState>.from(base.modelSnapshots);
    next.remove(logicalKey);
    return base.copyWith(modelSnapshots: next);
  }

  String _logicalDeviceId(DeviceConfig? agent) {
    final key = agent?.canonicalDeviceKey;
    if (key == null || key.isEmpty) return localDeviceId;
    return key;
  }

  int _modelSnapshotInvalidation(String logicalKey) =>
      _modelSnapshotInvalidations[logicalKey] ?? 0;

  bool _invalidateModelSnapshotInternal(DeviceConfig? agent) {
    final logicalKey = _logicalDeviceId(agent);
    final rowKey = _deviceId(agent);
    _modelSnapshotInvalidations[logicalKey] = _modelSnapshotInvalidation(logicalKey) + 1;
    _modelSnapshotTargets.remove(logicalKey);
    _modelSnapshotFlightIds.remove(logicalKey);
    _modelSnapshotRequests.removeWhere(
      (key, request) => key == rowKey || request.logicalKey == logicalKey,
    );
    _modelSnapshotEnsuresInFlight.removeWhere(
      (key, _) => key == rowKey || _modelSnapshotEnsureLogicalKeys[key] == logicalKey,
    );
    _modelSnapshotEnsureLogicalKeys.removeWhere(
      (key, logical) => key == rowKey || logical == logicalKey,
    );
    _modelSnapshotEnsureTargetKeys.removeWhere(
      (key, _) => key == rowKey || !_modelSnapshotEnsuresInFlight.containsKey(key),
    );
    return state.modelSnapshots.containsKey(logicalKey);
  }

  void _invalidateModelSnapshot({DeviceConfig? agent, bool emitState = true}) {
    final logicalKey = _logicalDeviceId(agent);
    final hadEntry = _invalidateModelSnapshotInternal(agent);
    if (emitState && hadEntry && !isClosed) {
      emit(_withoutModelSnapshot(state, logicalKey));
    }
  }

  void _disposeModelSnapshotCache() {
    _modelSnapshotRequests.clear();
    _modelSnapshotEnsuresInFlight.clear();
    _modelSnapshotEnsureLogicalKeys.clear();
    _modelSnapshotEnsureTargetKeys.clear();
    _modelSnapshotTargets.clear();
    _modelSnapshotInvalidations.clear();
    _modelSnapshotFlightIds.clear();
    final sub = _modelSnapshotSub;
    _modelSnapshotSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }
}

class _ModelSnapshotRequest {
  const _ModelSnapshotRequest({
    required this.id,
    required this.rowKey,
    required this.logicalKey,
    required this.future,
  });

  final String id;
  final String rowKey;
  final String logicalKey;
  final Future<ModelCacheSnapshotDto> future;
}
