part of 'dictation_cubit.dart';

/// Model catalog commands and status reads sent to the daemon for one device.
extension DictationModelCommands on DictationCubit {
  /// Starts (or joins) the model download; the daemon owns its lifetime.
  ///
  /// The local state is a seed, not the truth: the daemon reports the real
  /// install on every `stt_status`, so a press that races a running download is
  /// answered with that truth instead of a second writer.
  Future<void> _installModel(String modelId, {required DeviceConfig device}) async {
    if (state.model.installingModelId == modelId) return;
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    final seeded = _storeModel(
      device.id,
      state.model.copyWith(
        installingModelId: modelId,
        downloadProgress: state.model.installingModelId == null ? 0 : null,
      ),
    );
    _emitState(state.copyWith(model: seeded, modelDeviceId: device.id, clearError: true));
    transport.sendCommand('install', {'model_id': modelId});
  }

  /// Abandons a running install. It is the only thing that stops one: closing
  /// the sheet, switching device, or dropping the socket never does.
  Future<void> _cancelInstallModel({required DeviceConfig device}) async {
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    transport.sendCommand('cancelInstall');
  }

  /// Asks the daemon for the current status/catalog and waits for the reply.
  ///
  /// Overlapping reads for one device join the in-flight read. The reply is
  /// what tells the caller whether a model is installed, so the button decides
  /// "start recording vs open the sheet" from fresh data rather than from an
  /// empty state; the wait is bounded.
  Future<void> _refreshStatus(
    DeviceConfig device, {
    Duration timeout = DictationCubit.statusReplyTimeout,
    bool silent = false,
  }) {
    final inFlight = _statusRefreshes[device.id];
    if (inFlight != null) return inFlight;
    final tracked = _refreshStatusOnce(device, timeout: timeout, silent: silent);
    _statusRefreshes[device.id] = tracked;
    unawaited(
      tracked.then<void>((_) {
        if (identical(_statusRefreshes[device.id], tracked)) {
          _statusRefreshes.remove(device.id)?.ignore();
        }
      }, onError: (Object _, StackTrace __) {
        if (identical(_statusRefreshes[device.id], tracked)) {
          _statusRefreshes.remove(device.id)?.ignore();
        }
      }),
    );
    return tracked;
  }

  Future<void> _refreshStatusOnce(
    DeviceConfig device, {
    required Duration timeout,
    required bool silent,
  }) async {
    _lastCommandDevice = device;
    _beginModelRead(device.id);
    try {
      final transport = await _ensureTransport(device, silent: silent);
      if (transport == null) return;
      final completer = Completer<void>();
      _statusCompleters[device.id] = completer;
      transport.sendCommand('status');
      try {
        await completer.future.timeout(timeout);
      } on TimeoutException {
        DictationCubit._logger.info('dictation status reply timed out');
      } finally {
        if (identical(_statusCompleters[device.id], completer)) {
          _statusCompleters.remove(device.id);
        }
      }
    } finally {
      _endModelRead(device.id);
    }
  }

  Future<void> _selectModel(String modelId, {required DeviceConfig device}) async {
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    transport.sendCommand('select', {'model_id': modelId});
  }

  /// Asks the daemon to delete one installed model that is not in use.
  ///
  /// The daemon refuses the model in use (`model_in_use`) and answers with a
  /// fresh `stt_status` after a delete; the caller watches [lifecycleEvents]
  /// for that answer.
  Future<void> _deleteModel(String modelId, {required DeviceConfig device}) async {
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    transport.sendCommand('deleteModel', {'model_id': modelId});
  }

  /// Asks the daemon to (re)prepare the native dictation runtime.
  ///
  /// The build/download runs detached on the daemon, so this only kicks it off
  /// and then refreshes the status the sheet renders.
  Future<void> _prepareRuntime(DeviceConfig device) async {
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    transport.sendCommand('prepareRuntime');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await _refreshStatus(device);
  }

  /// Re-asks [device] for its model truth after the socket was lost.
  ///
  /// Bounded on purpose: three attempts, three seconds apart, and it stops the
  /// moment a reply arrives, a session starts, or the device is gone. A silent
  /// attempt never raises `connect_failed` — a recovery probe is not a user
  /// action and must not paint an error over the composer.
  Future<void> _recoverModelTruth(DeviceConfig device) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      await _delay(const Duration(seconds: 3));
      if (isClosed || state.isActive) return;
      if (state.model.installingModelId != null) return;
      if (_device != null) return;
      final replies = _statusReplies;
      await _refreshStatus(device, silent: true);
      if (_statusReplies != replies) return;
    }
  }
}
