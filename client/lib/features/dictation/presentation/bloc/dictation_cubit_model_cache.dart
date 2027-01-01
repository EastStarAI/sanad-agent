part of 'dictation_cubit.dart';

/// Per-device model projection memory: the last status answer a device gave
/// in this run of the app, so every picker window opens on the list it
/// already knows for that device and re-reads behind a thin progress line.
extension DictationModelCacheProjection on DictationCubit {
  /// The last status answer read for [deviceId] in this run, or null when
  /// nothing was ever read for that device.
  DictationModelStatus? cachedModelFor(String deviceId) =>
      _modelCache.modelFor(deviceId);

  /// True while at least one status read for [deviceId] is in flight.
  bool modelReadingFor(String deviceId) => (_readingByDevice[deviceId] ?? 0) > 0;

  /// Shows [deviceId]'s last known projection at once, with the updating
  /// flag matching whether a status read for it is in flight.
  void _projectDevice(String deviceId) {
    _projectionDeviceId = deviceId;
    if (isClosed) return;
    final cached = _modelCache.modelFor(deviceId) ?? const DictationModelStatus();
    final updating = (_readingByDevice[deviceId] ?? 0) > 0;
    if (state.modelDeviceId == deviceId &&
        state.modelUpdating == updating &&
        state.model == cached) {
      return;
    }
    _emitState(
      state.copyWith(
        model: cached,
        modelDeviceId: deviceId,
        modelUpdating: updating,
      ),
    );
  }

  /// Marks one status read for [deviceId] as running and projects the cache.
  void _beginModelRead(String deviceId) {
    _readingByDevice[deviceId] = (_readingByDevice[deviceId] ?? 0) + 1;
    _projectDevice(deviceId);
  }

  /// Ends one status read for [deviceId]; the list keeps its content.
  void _endModelRead(String deviceId) {
    final count = (_readingByDevice[deviceId] ?? 1) - 1;
    if (count <= 0) {
      _readingByDevice.remove(deviceId);
    } else {
      _readingByDevice[deviceId] = count;
    }
    if (deviceId == _projectionDeviceId) _projectDevice(deviceId);
  }

  /// Stores [model] as [deviceId]'s answer and returns it. A departed device
  /// never gets its answers written back by a late reply.
  DictationModelStatus _storeModel(String? deviceId, DictationModelStatus model) {
    if (deviceId != null && _modelCache.isLive(deviceId)) {
      _modelCache.remember(deviceId, model);
    }
    return model;
  }

  /// The projection an update from [deviceId] starts from: that device's
  /// own cached answer, never another device's rows.
  DictationModelStatus _modelBaseFor(String? deviceId) {
    if (deviceId == null) return state.model;
    final cached = _modelCache.modelFor(deviceId);
    if (cached != null) return cached;
    return state.modelDeviceId == deviceId ? state.model : const DictationModelStatus();
  }

  /// Writes [model] for [deviceId] into its cache slot and into the visible
  /// state. The window for a device reads its own cached answer whenever the
  /// visible projection belongs to another device.
  void _applyModel(DictationModelStatus model, {String? deviceId}) {
    final target = deviceId ?? _projectionDeviceId ?? _lastCommandDevice?.id;
    if (target != null && !_modelCache.isLive(target)) return;
    final stored = _storeModel(target, model);
    if (isClosed) return;
    _emitState(
      state.copyWith(
        model: stored,
        modelDeviceId: target ?? state.modelDeviceId,
        modelUpdating: target != null && (_readingByDevice[target] ?? 0) > 0,
      ),
    );
  }
}
