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
    if (deviceId != null &&
        _modelCache.isLive(deviceId) &&
        !(_transportDeviceId == deviceId && _transportGenerationStale)) {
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
    if (target != null && _transportDeviceId == target && _transportGenerationStale) return;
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

/// The per-device generation boundary: the same retention call that clears
/// the picker caches raises generations here, fencing old transports and
/// joined reads without touching a plain reconnect of the same device.
extension DictationModelGenerationBoundary on DictationCubit {
  int _generationFor(String deviceId) =>
      _deviceGenerations.putIfAbsent(deviceId, () => 0);

  bool _generationChanged(String deviceId, int generation) =>
      _generationFor(deviceId) != generation;

  /// True when [generation] is still [deviceId]'s and the caller's own
  /// ownership (a picker window's session, a page's device) still holds.
  bool _commandStillCurrent(
    String deviceId,
    int generation,
    bool Function()? stillCurrent,
  ) =>
      _modelCache.isLive(deviceId) &&
      !_generationChanged(deviceId, generation) &&
      (stillCurrent?.call() ?? true);

  /// Raises [deviceId]'s generation and drops its joined reads of the older
  /// generation, completing their waiters calmly so nothing hangs or errors.
  void _bumpDeviceGeneration(String deviceId) {
    _deviceGenerations[deviceId] = _generationFor(deviceId) + 1;
    _statusRefreshes.remove(deviceId)?.ignore();
    final completer = _statusCompleters.remove(deviceId);
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  /// True when the attached transport was validated under an older
  /// generation than its device's current one.
  bool get _transportGenerationStale {
    final deviceId = _transportDeviceId;
    return deviceId != null && _transportGeneration != _generationFor(deviceId);
  }

  /// A cache retention change drops departed/reset projections from the
  /// visible state too, so reopening a re-added device does not show rows the
  /// boundary already cleared. Reset, removal, and re-adding also raise the
  /// per-device generations above, fencing old transports and joined reads.
  void _onModelCacheChanged() {
    if (isClosed) return;
    final session = _modelCache.pickerSession;
    final live = _modelCache.liveDeviceIds;
    final reset = session != _observedModelCacheSession;
    final previousLive = _observedLiveDeviceIds;
    final toBump = <String>{};
    if (reset) {
      toBump
        ..addAll(_deviceGenerations.keys)
        ..addAll(_statusRefreshes.keys)
        ..addAll(_statusCompleters.keys);
      if (_transportDeviceId != null) toBump.add(_transportDeviceId!);
      if (_lastCommandDevice != null) toBump.add(_lastCommandDevice!.id);
      if (_projectionDeviceId != null) toBump.add(_projectionDeviceId!);
      if (state.modelDeviceId != null) toBump.add(state.modelDeviceId!);
      if (live != null) toBump.addAll(live);
    }
    if (previousLive != null && live != null) {
      toBump.addAll(previousLive.difference(live));
      for (final deviceId in live.difference(previousLive)) {
        if (_deviceGenerations.containsKey(deviceId)) toBump.add(deviceId);
      }
    } else if (previousLive == null && live != null) {
      // Before the first retention every device counted as live, so a known
      // device missing from the first live set was just removed.
      final known = <String>{..._deviceGenerations.keys};
      if (_transportDeviceId != null) known.add(_transportDeviceId!);
      if (_lastCommandDevice != null) known.add(_lastCommandDevice!.id);
      toBump.addAll(known.difference(live));
    }
    for (final deviceId in toBump) {
      _bumpDeviceGeneration(deviceId);
    }
    _observedModelCacheSession = session;
    _observedLiveDeviceIds = live == null ? null : Set<String>.unmodifiable(live);
    if (toBump.contains(_device?.id)) {
      // No final or done from the invalidated transport can finish this take.
      unawaited(_leaveSession(clearText: false, aborted: true));
    }
    final current = _projectionDeviceId ?? state.modelDeviceId;
    final droppedCurrent = current != null && !_modelCache.isLive(current);
    if (!reset && !droppedCurrent) return;
    _projectionDeviceId = null;
    if (state.modelDeviceId == null &&
        state.model == const DictationModelStatus()) {
      return;
    }
    _emitState(
      state.copyWith(
        model: const DictationModelStatus(),
        modelUpdating: false,
      ),
    );
  }
}
