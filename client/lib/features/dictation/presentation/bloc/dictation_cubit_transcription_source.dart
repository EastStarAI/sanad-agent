part of 'dictation_cubit.dart';

/// Task 1277: choosing the cloud transcription source over the existing
/// dictation transport. Kept beside the take lifecycle so the cubit file
/// itself stays inside its size ratchet.
extension DictationTranscriptionSourceSelection on DictationCubit {
  /// Chooses one provider connection as the cloud transcription source
  /// (`selectTranscriptionSource`, local_dictation.md contract).
  ///
  /// Sends the command and resolves true only when the daemon answers on
  /// this origin with an `stt_status` naming that provider; a
  /// `dictation_error` or a bounded wait resolves false. Nothing is
  /// retried and no other source is touched.
  Future<bool> selectTranscriptionSource({
    required DeviceConfig device,
    required String providerId,
    String? mode,
    bool Function()? stillCurrent,
  }) async {
    final generation = _generationFor(device.id);
    if (!_commandStillCurrent(device.id, generation, stillCurrent)) return false;
    final transport = await _ensureTransport(device);
    if (transport == null) return false;
    if (!_commandStillCurrent(device.id, generation, stillCurrent)) return false;
    final done = Completer<bool>();
    // A generation bump (account reset, removal, re-adding) drops this wait
    // calmly: the gated transport events of the older generation never
    // reach the lifecycle stream to complete it.
    void settleOnBoundaryChange() {
      if (_commandStillCurrent(device.id, generation, stillCurrent)) return;
      if (!done.isCompleted) done.complete(false);
    }

    _modelCache.addListener(settleOnBoundaryChange);
    late final StreamSubscription<Map<String, dynamic>> subscription;
    subscription = lifecycleEvents.listen((event) {
      if (done.isCompleted) return;
      if (event['event'] == 'dictation_error') {
        done.complete(false);
      } else if (event['event'] == 'stt_status') {
        final source = event['source'];
        if (source is Map && source['provider_id'] == providerId) {
          done.complete(true);
        }
      }
    });
    transport.sendCommand('selectTranscriptionSource', {
      'source': 'cloud',
      'provider_id': providerId,
      if (mode != null) 'mode': mode,
    });
    try {
      return await done.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      DictationCubit._logger.info('transcription source selection timed out');
      return false;
    } finally {
      _modelCache.removeListener(settleOnBoundaryChange);
      await subscription.cancel();
    }
  }
}
