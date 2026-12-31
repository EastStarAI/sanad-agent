/// One dictation channel's lifecycle: pre-session buffering, the start/stop
/// latch, the engine lease, and session teardown.
///
/// It lives beside `DictationService` because the service owns readiness,
/// catalog control, and the warm recognizer, while this owns one channel's
/// conversation with them.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import 'dictation_audio_buffer.dart';
import 'dictation_service.dart';
import 'dictation_session.dart';
import 'stt_engine.dart';
import 'stt_types.dart';

class DictationConnection {
  DictationConnection({required this.service, required this.transport});

  final DictationService service;
  final DictationChannel transport;
  final Logger _logger = Logger('DictationConnection');

  /// Microphone frames can arrive before the engine finished loading its
  /// model. Dropping them loses the first words, so they are buffered here
  /// (bounded) and flushed once the session is running.
  final DictationAudioBuffer _preSession = DictationAudioBuffer();

  DictationSession? _session;
  StreamSubscription<DictationMessage>? _commands;
  StreamSubscription<Uint8List>? _audio;
  StreamController<Uint8List>? _audioIn;
  StreamController<DictationMessage>? _sessionCommands;
  Future<void>? _startAttempt;
  bool _sessionReady = false;
  bool _starting = false;
  bool _closed = false;

  /// A stop that arrived before the session could accept commands.
  ///
  /// It is latched, never dropped: once the recognizer is ready the buffered
  /// speech is flushed, then the session drains exactly once and releases the
  /// microphone and the lease.
  bool _stopLatched = false;

  /// The pre-session buffer overflowed; the cause is reported once and the
  /// load is abandoned instead of silently decoding a truncated take.
  bool _overflowed = false;
  bool _overflowReported = false;

  /// Bumped whenever this connection abandons the start it is waiting on, so a
  /// model load that finishes afterwards frees its recognizer instead of
  /// publishing a session nobody owns.
  int _startGeneration = 0;

  /// Metadata counters only — never audio content — so a session that decodes
  /// nothing can be traced to the side that dropped the frames.
  int _inChunks = 0;

  Future<void> run() async {
    transport.send('stt_status', service.statusPayload());
    _commands = transport.commands.listen((message) {
      unawaited(_handleCommand(message));
    });
    _audio = transport.audio.listen(
      _onAudio,
      onError: (Object _) {},
      onDone: () {},
      cancelOnError: false,
    );
    // The socket stays open until the peer closes it; the audio stream done
    // event triggers teardown through the session.
    await transport.audio.drain<void>().catchError((Object _) {});
    await _teardown();
  }

  void _onAudio(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _inChunks++;
    if (_inChunks == 1) {
      _logger.info(
        'dictation audio in: first chunk bytes=${chunk.length} '
        'ready=$_sessionReady closed=$_closed',
      );
    }
    if (_closed) return;
    final controller = _audioIn;
    if (_sessionReady && controller != null && !controller.isClosed) {
      controller.add(chunk);
      return;
    }
    if (!_preSession.add(chunk) && !_overflowReported) {
      _reportPreSessionOverflow();
    }
  }

  void _reportPreSessionOverflow() {
    _overflowReported = true;
    _overflowed = true;
    final limit = _preSession.maxBytes;
    _logger.warning(
      'dictation pre-session buffer full: '
      'dropped_bytes=${_preSession.droppedBytes} limit=$limit',
    );
    transport.send('dictation_error', {
      'code': 'audio_overflow',
      'reason': 'pre_session_buffer_full',
      'message': 'buffered audio exceeded $limit bytes',
    });
    if (_starting) {
      // Abandon the load; the finished engine is disposed and the lease
      // released instead of starting a session with a truncated take.
      _startGeneration++;
      _stopLatched = false;
    } else {
      _preSession.drain();
    }
  }

  Future<void> _teardown() async {
    if (_closed) return;
    _closed = true;
    _sessionReady = false;
    _stopLatched = false;
    // A publish or a model load in flight must observe the abandonment before
    // the lease is released; teardown waits for it so the engine is disposed
    // first and a new session never overlaps the old one.
    _startGeneration++;
    // The install is daemon-scoped: this connection only stops listening to it.
    // Cancelling here is what used to delete a half-downloaded model merely
    // because a client closed its socket.
    service.control.detachInstallChannel(this);
    await _commands?.cancel();
    _commands = null;
    await _audio?.cancel();
    _audio = null;
    final controller = _audioIn;
    _audioIn = null;
    final sessionCommands = _sessionCommands;
    _sessionCommands = null;
    final starting = _startAttempt;
    if (starting != null) {
      try {
        await starting;
      } on Object {
        // A failed start reports itself to its own channel.
      }
    }
    final session = _session;
    _session = null;
    if (session != null) await session.close();
    if (sessionCommands != null && !sessionCommands.isClosed) {
      await sessionCommands.close();
    }
    if (controller != null && !controller.isClosed) await controller.close();
    // Only the token this connection acquired is released: a status-only,
    // refused, or busy channel closing must never free a live session.
    service.releaseSession(this);
    await transport.close();
  }

  Future<void> _handleCommand(DictationMessage message) async {
    switch (message.command) {
      case DictationCommand.start:
        await _startSession();
      case DictationCommand.stop:
        if (_session != null && _sessionReady) {
          _forwardToSession(message);
          return;
        }
        // The stop arrived before the session could accept commands: latch it
        // and answer a status-only channel honestly.
        _stopLatched = true;
        if (_session == null && !_starting) {
          transport.send('stt_status', service.statusPayload());
        }
      case DictationCommand.cancel:
        if (_session != null && _sessionReady) {
          _forwardToSession(message);
          return;
        }
        // A cancel during a model load abandons that load instead of letting
        // it publish a session afterwards.
        _startGeneration++;
        _stopLatched = false;
        _preSession.drain();
        if (_session == null) {
          transport.send('stt_status', service.statusPayload());
        }
      case DictationCommand.status:
      case DictationCommand.install:
      case DictationCommand.cancelInstall:
      case DictationCommand.select:
      case DictationCommand.prepareRuntime:
        await service.control.handle(
          message,
          owner: this,
          emit: transport.send,
        );
    }
  }

  void _forwardToSession(DictationMessage message) {
    final commands = _sessionCommands;
    if (commands != null && !commands.isClosed) commands.add(message);
  }

  Future<void> _startSession() async {
    // A client may repeat `start` (a double press, or a reconnect) while the
    // recognizer is still loading. The second command must be ignored, not
    // answered with `dictation_busy`, which would look like a stuck session.
    if (_session != null || _starting || _closed) return;
    _starting = true;
    final attempt = _startSessionOnce();
    _startAttempt = attempt;
    try {
      await attempt;
    } finally {
      _starting = false;
      if (identical(_startAttempt, attempt)) _startAttempt = null;
    }
  }

  Future<void> _startSessionOnce() async {
    if (_session != null || _closed) return;
    if (_overflowed) return;
    final generation = _startGeneration;
    service.reloadSettings();
    final readiness = service.readiness();
    if (!readiness.isReady) {
      _stopLatched = false;
      _preSession.drain();
      transport.send('dictation_error', {
        'code': 'unavailable',
        'reason': readiness.reason ?? 'dictation unavailable',
        'message': readiness.reason ?? 'dictation unavailable',
      });
      return;
    }
    final files = service.store.resolve(
      service.settings,
      selectedModelId: service.selectedModelId,
    );
    if (files == null) {
      _stopLatched = false;
      _preSession.drain();
      transport.send('dictation_error', {
        'code': 'model_not_installed',
        'message': 'install a dictation model first',
      });
      return;
    }
    if (!service.acquireSession(this)) {
      _stopLatched = false;
      _preSession.drain();
      _logger.info('dictation refused: another session holds the engine');
      transport.send('dictation_error', {
        'code': 'dictation_busy',
        'message': 'another dictation session is running',
      });
      return;
    }
    final SttEngine engine;
    try {
      engine = await service.acquireEngine(files);
    } on SttException catch (error) {
      // An engine that exists but cannot load is the same class of fact as a
      // missing one, and it is never a daemon failure: rethrowing here reached
      // the process top level, exited 255, and killed every client socket
      // (v1.0.22 on arm64: `libggml.so.0: cannot open shared object file`).
      _stopLatched = false;
      _preSession.drain();
      service.releaseSession(this);
      _publishEngineFailure(error.code, error);
      return;
    } on Object catch (error) {
      // A non-typed failure still must not take the daemon down; it reports the
      // code the readiness path already uses for "cannot dictate here".
      _stopLatched = false;
      _preSession.drain();
      service.releaseSession(this);
      _publishEngineFailure('unavailable', error);
      return;
    }
    if (_closed || generation != _startGeneration) {
      // The channel closed (or cancelled, or overflowed) while the model was
      // loading. Free the recognizer instead of publishing an orphan session,
      // and keep the lease until it is gone.
      _logger.info('dictation start abandoned during load: model=${files.modelId}');
      _stopLatched = false;
      _preSession.drain();
      await engine.dispose();
      service.releaseSession(this);
      return;
    }
    final audioIn = StreamController<Uint8List>(sync: true);
    _audioIn = audioIn;
    final sessionCommands = StreamController<DictationMessage>.broadcast(
      sync: true,
    );
    _sessionCommands = sessionCommands;
    final session = DictationSession(
      transport: _SessionChannel(transport, audioIn.stream, sessionCommands.stream),
      engine: engine,
      modelId: files.modelId,
      // The service owns the recogniser's lifetime now: it parks it warm or
      // frees it according to `stt.model_idle_minutes`.
      onRelease: (finished) => service.releaseEngine(finished, files.modelId),
    );
    _session = session;
    await session.start();
    if (_closed || generation != _startGeneration) {
      _session = null;
      await session.close();
      return;
    }
    _sessionReady = true;
    final pending = _preSession.drain();
    for (final chunk in pending) {
      audioIn.add(chunk);
    }
    if (pending.isNotEmpty) {
      _logger.info(
        'dictation pre-session audio flushed: chunks=${pending.length} '
        'dropped_bytes=${_preSession.droppedBytes}',
      );
    }
    _logger.info('dictation session started: model=${files.modelId}');
    if (_stopLatched) {
      _stopLatched = false;
      _forwardToSession(const DictationMessage(DictationCommand.stop, {}));
    }
  }

  /// Reports a failed engine acquisition as a typed status, never as a crash.
  ///
  /// The two events mirror the missing-runtime path in the same connection: the
  /// status says why this device cannot dictate right now, and `dictation_error`
  /// carries the stable code a client renders. The detail (which library the
  /// loader refused) stays in the local log: a `dictation_error` also travels
  /// over the hosted relay, and a host filesystem path is never part of a wire
  /// payload.
  void _publishEngineFailure(String code, Object error) {
    _logger.warning('dictation engine load failed: $error');
    transport.send(
      'stt_status',
      service.statusPayload(
        readiness: SttReadiness.unavailable(code, isSupported: true),
      ),
    );
    transport.send('dictation_error', {
      'code': code,
      'reason': code,
      'message': code == 'engine_load_failed'
          ? 'the local dictation runtime could not be loaded'
          : 'the local dictation engine is unavailable',
    });
  }
}

/// Wraps the socket channel so a session consumes the connection's audio and
/// post-ready command controllers instead of the raw socket stream.
class _SessionChannel implements DictationChannel {
  _SessionChannel(this._inner, this._audio, this._commands);

  final DictationChannel _inner;
  final Stream<Uint8List> _audio;
  final Stream<DictationMessage> _commands;

  @override
  Stream<Uint8List> get audio => _audio;

  @override
  Stream<DictationMessage> get commands => _commands;

  @override
  int get droppedFrames => _inner.droppedFrames;

  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) =>
      _inner.send(event, payload);

  @override
  Future<void> close() => _inner.close();
}
