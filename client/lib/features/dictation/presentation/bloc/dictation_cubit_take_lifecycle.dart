part of 'dictation_cubit.dart';

/// One take's resource ownership: capture opening/handoff, synchronous session
/// exit, and the bounded cleanup of the recorder, audio subscription, and
/// transport/event lease captured for that take.
extension _DictationTakeLifecycle on DictationCubit {
  Future<bool> _startCapture(int attempt) async {
    final prior = _captureReleased;
    if (prior != null) {
      await prior.timeout(_cleanupTimeout, onTimeout: () {});
    }
    if (attempt != _attempt) return false;
    if (_capturing) return true;
    _captureOwner = attempt;
    _captureReleased = null;
    _captureOpening = null;
    _capturing = true;
    _captureDrained = Completer<void>();
    _sentChunks = 0;
    final opening = Completer<void>();
    _captureOpening = opening;
    final Stream<List<int>> stream;
    try {
      stream = await _capture.start();
    } on DictationMicrophoneDenied {
      if (!opening.isCompleted) opening.complete();
      if (identical(_captureOpening, opening)) _captureOpening = null;
      if (attempt != _attempt) return false;
      _capturing = false;
      _fail('microphone_denied');
      return false;
    } on Object catch (error) {
      if (!opening.isCompleted) opening.complete();
      if (identical(_captureOpening, opening)) _captureOpening = null;
      if (attempt != _attempt) return false;
      _capturing = false;
      DictationCubit._logger.warning(
        'dictation capture failed: ${error.runtimeType}',
      );
      _fail('microphone_error');
      return false;
    }
    if (!opening.isCompleted) opening.complete();
    if (identical(_captureOpening, opening)) _captureOpening = null;
    if (attempt != _attempt) {
      _capturing = false;
      if (_captureOwner == attempt) {
        final release = _releaseCapture(attempt);
        if (release != null) unawaited(release);
      }
      return false;
    }
    final drained = _captureDrained;
    final stoppedWhileStarting = !state.isRecording || !_capturing;
    _audioSubscription = stream.listen(
      (chunk) {
        if (attempt != _attempt) return;
        // The cap is measured on the audio path, so it needs no timer: a
        // session that sends no audio can grow nothing.
        if (_clock.elapsed > DictationCubit.sessionLimit) {
          unawaited(stopForLimit());
          return;
        }
        _sentChunks++;
        final transport = _transport;
        if (_sentChunks == 1) {
          DictationCubit._logger.info(
            'dictation audio out: first chunk bytes=${chunk.length} '
            'open=${transport?.isOpen ?? false}',
          );
        }
        if (_sessionCommandSent && transport != null) {
          transport.sendAudio(chunk);
        } else if (_pendingAudioBytes + chunk.length >
            DictationCubit.pendingAudioMaxBytes) {
          DictationCubit._logger.warning(
            'dictation audio buffer overflow: '
            'bytes=$_pendingAudioBytes limit=${DictationCubit.pendingAudioMaxBytes}',
          );
          _fail('audio_overflow');
          return;
        } else {
          _pendingAudio.add(chunk);
          _pendingAudioBytes += chunk.length;
        }
        _publishLevel(chunk);
      },
      onError: (Object _) {
        if (attempt != _attempt) return;
        _fail('microphone_error');
      },
      // The recorder closes this stream when it stops, which is the signal that
      // the last frames have been handed over.
      onDone: () {
        if (drained != null && !drained.isCompleted) drained.complete();
      },
      cancelOnError: true,
    );
    if (stoppedWhileStarting) {
      // Stop was pressed while the OS was still opening the microphone. Close
      // it as soon as initialization resolves, but keep any frames it flushed
      // so already-captured speech is still transcribed.
      _capturing = false;
      final release = _releaseCapture(attempt);
      if (release != null) {
        await release.timeout(_cleanupTimeout, onTimeout: () {});
      }
      if (attempt != _attempt) return false;
      if (drained != null && !drained.isCompleted) {
        await drained.future.timeout(_drainTimeout, onTimeout: () {});
      }
      if (attempt != _attempt) return false;
      final subscription = _audioSubscription;
      _audioSubscription = null;
      await _cancelAudioSubscription(subscription);
      if (attempt != _attempt) return false;
      if (_sentChunks == 0) {
        await _reset(clearText: false);
        return false;
      }
    }
    return true;
  }

  /// Flips the session to idle synchronously, settles every wait, then runs
  /// bounded cleanup behind it. The old take token invalidates late answers.
  Future<void> _leaveSession({
    required bool clearText,
    String? errorCode,
    bool aborted = false,
    bool sendCancel = false,
  }) {
    final hasSession = state.isActive || _device != null || _sessionId != null;
    final hasResources = _transport != null ||
        _eventSubscription != null ||
        _audioSubscription != null ||
        _captureOwner != 0;
    if (!hasSession && !hasResources) return Future<void>.value();

    final takeToken = _attempt;
    _attempt++;
    if (sendCancel) _transport?.sendCommand('cancel');
    _clock.stop();
    _lastLevel = 0;
    _capturing = false;
    _stopLatched = false;
    _sessionCommandSent = false;
    _sessionReady = false;
    _pendingAudio.clear();
    _pendingAudioBytes = 0;
    final limitReached = _limitReached;
    _limitReached = false;
    _stopTimer?.cancel();
    _stopTimer = null;

    final audioSubscription = _audioSubscription;
    _audioSubscription = null;
    _captureDrained = null;
    final lease = _takeTransportLease();
    final device = _device;
    _device = null;
    _sessionId = null;

    final effectiveError =
        aborted ? null : (errorCode ?? (limitReached ? 'session_limit' : null));
    _emitState(
      state.copyWith(
        status: DictationStatus.idle,
        // The dictated text belongs to one session and was already inserted
        // into the composer; keeping it here would duplicate it next time.
        segments: const [],
        clearPartialSeq: true,
        partialText: '',
        discardText: clearText,
        level: 0,
        // A session that ends any other way (error, cancel, stop timeout) must
        // also release the send button, never leave it spinning.
        awaitingSend: false,
        errorCode: effectiveError,
        clearError: effectiveError == null,
        sessionNeedsFirstUseSheet: effectiveError == 'model_not_installed',
      ),
    );
    if (device != null) DictationCubit._logger.info('dictation session closed');
    // Resolve the wait only now: the caller may read the composer as soon as it
    // returns, so the session must be idle first.
    final sendResult =
        !aborted && !clearText && _settledText.trim().isNotEmpty;
    _settledText = '';
    _settleSend(sendResult);
    final idle = _idle;
    _idle = null;
    if (idle != null && !idle.isCompleted) idle.complete();

    final captureRelease = _releaseCapture(takeToken);
    return _runCleanup(
      audioSubscription: audioSubscription,
      captureRelease: captureRelease,
      lease: lease,
    );
  }

  _TransportLease? _takeTransportLease() {
    final transport = _transport;
    final subscription = _eventSubscription;
    if (transport == null && subscription == null) {
      _eventTransport = null;
      return null;
    }
    final lease = _TransportLease(
      transport: transport,
      transportEpoch: _transportEpoch,
      subscription: subscription,
    );
    _transport = null;
    _transportDeviceId = null;
    _eventSubscription = null;
    _eventTransport = null;
    _eventEpoch++;
    return lease;
  }

  Future<void>? _releaseCapture(int token) {
    if (_captureOwner != token) {
      return _captureReleasing == token ? _captureReleased : null;
    }
    if (_captureReleasing == token) return _captureReleased;
    _captureReleasing = token;
    final release = Completer<void>();
    _captureReleased = release.future;
    unawaited(_runReleaseCapture(token, release));
    return release.future;
  }

  Future<void> _runReleaseCapture(int token, Completer<void> release) async {
    try {
      final opening = _captureOpening;
      if (opening != null && !opening.isCompleted) {
        await opening.future.timeout(_cleanupTimeout, onTimeout: () {});
      }
      final newerTake = _attempt != token && state.isActive;
      if (!newerTake && _captureOwner == token) {
        try {
          await _capture.stop().timeout(_cleanupTimeout, onTimeout: () {});
        } on Object {
          // Recorder may already be gone; release never blocks the session.
        }
      }
    } finally {
      if (_captureReleasing == token) _captureReleasing = 0;
      if (_captureOwner == token) _captureOwner = 0;
      if (!release.isCompleted) release.complete();
    }
  }

  Future<void> _runCleanup({
    required StreamSubscription<List<int>>? audioSubscription,
    required Future<void>? captureRelease,
    required _TransportLease? lease,
  }) async {
    await Future.wait<void>([
      _cancelAudioSubscription(audioSubscription),
      if (captureRelease != null)
        captureRelease.timeout(_cleanupTimeout, onTimeout: () {}),
      if (lease != null) _finishTransportLease(lease),
    ]);
  }

  Future<void> _cancelAudioSubscription(
    StreamSubscription<List<int>>? subscription,
  ) async {
    if (subscription == null) return;
    try {
      await subscription.cancel().timeout(_cleanupTimeout, onTimeout: () {});
    } on Object {
      // Already closed.
    }
  }

  Future<void> _cancelEventSubscription(
    StreamSubscription<Map<String, dynamic>> subscription,
  ) async {
    try {
      await subscription.cancel().timeout(_cleanupTimeout, onTimeout: () {});
    } on Object {
      // Already closed.
    }
  }

  Future<void> _finishTransportLease(_TransportLease lease) async {
    final subscription = lease.subscription;
    if (subscription != null) await _cancelEventSubscription(subscription);
    final transport = lease.transport;
    if (transport == null) return;
    if (lease.transportEpoch != _transportEpoch) return;
    try {
      await transport.close().timeout(_cleanupTimeout, onTimeout: () {});
    } on Object {
      // Peer may already be gone.
    }
  }
}

class _TransportLease {
  _TransportLease({
    required this.transport,
    required this.transportEpoch,
    required this.subscription,
  });

  final DictationTransport? transport;
  final int transportEpoch;
  final StreamSubscription<Map<String, dynamic>>? subscription;
}
