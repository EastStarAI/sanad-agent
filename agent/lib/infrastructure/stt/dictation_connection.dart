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
import 'dictation_cloud.dart';
import 'dictation_service.dart';
import 'dictation_session.dart';
import 'hosted_dictation_channel.dart';
import 'stt_engine.dart';
import 'stt_types.dart';

class DictationConnection {
  DictationConnection({
    required this.service,
    required this.transport,
    Duration firstAudioTimeout = DictationSession.firstAudioTimeout,
  }) : _firstAudioTimeout = firstAudioTimeout;

  final DictationService service;
  final DictationChannel transport;

  /// How long a session may wait for its first audio frame.
  final Duration _firstAudioTimeout;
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

  /// Cancellation handle of the acquisition in flight, if any. A cancel
  /// (or teardown) aborts it at once instead of joining the attempt until
  /// its own deadline; cleared once the attempt settles.
  DictationTakeCancel? _pendingTakeCancel;
  bool _sessionReady = false;
  bool _starting = false;
  bool _closed = false;

  /// A stop that arrived before the session could accept commands.
  ///
  /// It is latched, never dropped: once the recognizer is ready the buffered
  /// speech is flushed, then the session drains exactly once and releases the
  /// microphone and the lease.
  bool _stopLatched = false;

  /// Pre-session frames that exceeded the buffer bound are real loss; the
  /// buffered take is kept and transcribed, and the count reaches
  /// `dictation_done.lost_chunks` instead of throwing the session away.
  int _preSessionLostChunks = 0;
  bool _preSessionLossLogged = false;

  /// Bumped whenever this connection abandons the start it is waiting on, so a
  /// model load that finishes afterwards frees its recognizer instead of
  /// publishing a session nobody owns.
  int _startGeneration = 0;

  /// Upper size of one coalesced pre-session frame. 4 MiB therefore becomes at
  /// most 64 chunks, well inside the engine's 200-chunk queue.
  static const int _preSessionFlushChunkBytes = 64 * 1024;

  /// Metadata counters only — never audio content — so a session that decodes
  /// nothing can be traced to the side that dropped the frames.
  int _inChunks = 0;

  Future<void> run() async {
    // Attached from connect, so a source change made elsewhere is broadcast
    // here too — not only to channels that already sent a control command.
    service.control.attachChannel(
      this,
      transport.send,
      announceSource: transport is! HostedDictationChannel,
    );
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
    if (!_preSession.add(chunk)) {
      _preSessionLostChunks++;
      if (!_preSessionLossLogged) {
        _preSessionLossLogged = true;
        _logger.warning(
          'dictation pre-session buffer full: '
          'dropped_bytes=${_preSession.droppedBytes} limit=${_preSession.maxBytes}',
        );
      }
    }
  }

  /// Abandons a start before the session exists and closes the transport.
  ///
  /// The hosted relay keeps a channel as its live session until that channel
  /// closes, so leaving it open answered the next press `dictation_busy` for an
  /// hour. Clearing the buffer and latch also keeps a reused socket clean.
  Future<void> _abandonStart() async {
    _stopLatched = false;
    _preSession.drain();
    await transport.close();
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
    _pendingTakeCancel?.cancel();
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
        await _startSession(message);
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
        // A cancel during a model load abandons that load and closes the
        // transport, so the next press is never answered `dictation_busy`.
        _startGeneration++;
        _pendingTakeCancel?.cancel();
        if (_session == null) {
          transport.send('stt_status', service.statusPayload());
          await _abandonStart();
        } else {
          _stopLatched = false;
          _preSession.drain();
        }
      case DictationCommand.status:
      case DictationCommand.install:
      case DictationCommand.cancelInstall:
      case DictationCommand.select:
      case DictationCommand.selectTranscriptionSource:
      case DictationCommand.deleteModel:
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

  Future<void> _startSession(DictationMessage message) async {
    // A client may repeat `start` (a double press, or a reconnect) while the
    // recognizer is still loading. The second command must be ignored, not
    // answered with `dictation_busy`, which would look like a stuck session.
    if (_session != null || _starting || _closed) return;
    _starting = true;
    final attempt = _startSessionOnce(message);
    _startAttempt = attempt;
    try {
      await attempt;
    } finally {
      _starting = false;
      if (identical(_startAttempt, attempt)) _startAttempt = null;
    }
  }

  Future<void> _startSessionOnce(DictationMessage message) async {
    if (_session != null || _closed) return;
    final generation = _startGeneration;
    service.reloadSettings();
    // One snapshot decides this take: the named source is compared against
    // it and its exact target runs to the end — a switch landing after this
    // read (even while the engine starts) never reroutes the audio.
    final snapshot = service.snapshotDictationTarget();
    // The caller names the source it saw (`source` + `provider_id` on
    // `start`). A cloud source with the field missing or different is
    // refused before any engine or lease exists: no capture is consumed and
    // no audio leaves to a provider the user never saw — the source may have
    // changed on this or another device since the row was rendered. An
    // internal source without the field works as before, so older Clients
    // keep working and can never start a cloud take unaware. There is no
    // fallback to another source, ever.
    final matches = service.matchesNamedSourceIn(
      snapshot.state,
      source: message.transcriptionSource,
      providerId: message.transcriptionProviderId,
    );
    if (!snapshot.state.isInvalid && !matches) {
      transport.send('dictation_error', {
        'code': 'source_changed',
        'message':
            'the transcription source changed; review the current source '
            'before pressing the microphone again',
        'source': service.transcriptionSourcePayloadFor(snapshot.state),
      });
      await _abandonStart();
      return;
    }
    final readiness = service.readiness(snapshot: snapshot);
    if (!readiness.isReady) {
      transport.send('dictation_error', {
        'code': 'unavailable',
        'reason': readiness.reason ?? 'dictation unavailable',
        'message': readiness.reason ?? 'dictation unavailable',
      });
      await _abandonStart();
      return;
    }
    final target = snapshot.target;
    if (target == null) {
      transport.send('dictation_error', {
        'code': 'model_not_installed',
        'message': 'install a dictation model first',
      });
      await _abandonStart();
      return;
    }
    if (!service.acquireSession(this)) {
      _logger.info('dictation refused: another session holds the engine');
      transport.send('dictation_error', {
        'code': 'dictation_busy',
        'message': 'another dictation session is running',
      });
      await _abandonStart();
      return;
    }
    final takeCancel = DictationTakeCancel();
    _pendingTakeCancel = takeCancel;
    final SttEngine engine;
    try {
      engine = await service.acquireDictationTarget(
        target,
        takeCancel: takeCancel,
      );
    } on SttException catch (error) {
      // An engine that exists but cannot load is the same class of fact as a
      // missing one, and it is never a daemon failure: rethrowing here reached
      // the process top level, exited 255, and killed every client socket
      // (v1.0.22 on arm64: `libggml.so.0: cannot open shared object file`).
      // A take the user already abandoned (× during the load) publishes
      // nothing: its late startup error must never reach a dead channel.
      service.releaseSession(this);
      if (!_closed && generation == _startGeneration) {
        _publishEngineFailure(error.code, error);
      }
      await _abandonStart();
      return;
    } on Object catch (error) {
      // A non-typed failure still must not take the daemon down; it reports the
      // code the readiness path already uses for "cannot dictate here".
      service.releaseSession(this);
      if (!_closed && generation == _startGeneration) {
        _publishEngineFailure('unavailable', error);
      }
      await _abandonStart();
      return;
    } finally {
      if (identical(_pendingTakeCancel, takeCancel)) {
        _pendingTakeCancel = null;
      }
    }
    if (_closed || generation != _startGeneration) {
      // The channel closed (or cancelled, or overflowed) while the model was
      // loading. Free the recognizer instead of publishing an orphan session,
      // and keep the lease until it is gone.
      _logger.info(
        'dictation start abandoned during load: model=${target.modelId}',
      );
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
      firstAudioTimeout: _firstAudioTimeout,
      // A streaming cloud take reports a vanished audio producer by its
      // typed cause; local and batch takes keep their silent closure.
      reportFirstAudioTimeout:
          target.cloud?.mode == CloudDictationMode.streaming,
      transport: _SessionChannel(
        transport,
        audioIn.stream,
        sessionCommands.stream,
        preSessionLostChunks: () => _preSessionLostChunks,
      ),
      engine: engine,
      modelId: target.modelId,
      // The service owns the recogniser's lifetime now: it parks it warm or
      // frees it according to `stt.model_idle_minutes`.
      onRelease: (finished) => service.releaseEngine(finished, target.modelId),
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
    final frames = _coalescePreSession(pending);
    for (final frame in frames) {
      audioIn.add(frame);
    }
    if (pending.isNotEmpty) {
      _logger.info(
        'dictation pre-session audio flushed: chunks=${pending.length} '
        'frames=${frames.length} '
        'dropped_bytes=${_preSession.droppedBytes} '
        'lost_chunks=$_preSessionLostChunks',
      );
    }
    _logger.info('dictation session started: model=${target.modelId}');
    if (_stopLatched) {
      _stopLatched = false;
      _forwardToSession(const DictationMessage(DictationCommand.stop, {}));
    }
  }

  /// Joins pre-session PCM chunks into at most [_preSessionFlushChunkBytes]
  /// frames so a valid 4 MiB buffer cannot overflow the engine's 200-chunk
  /// queue. Order is preserved and live audio is fed only after these frames.
  List<Uint8List> _coalescePreSession(List<Uint8List> chunks) {
    final frames = <Uint8List>[];
    var builder = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      builder.add(chunk);
      if (builder.length >= _preSessionFlushChunkBytes) {
        frames.add(builder.takeBytes());
        builder = BytesBuilder(copy: false);
      }
    }
    if (builder.length > 0) frames.add(builder.takeBytes());
    return frames;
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
  _SessionChannel(
    this._inner,
    this._audio,
    this._commands, {
    int Function()? preSessionLostChunks,
  }) : _preSessionLostChunks = preSessionLostChunks ?? (() => 0);

  final DictationChannel _inner;
  final Stream<Uint8List> _audio;
  final Stream<DictationMessage> _commands;
  final int Function() _preSessionLostChunks;

  @override
  Stream<Uint8List> get audio => _audio;

  @override
  Stream<DictationMessage> get commands => _commands;

  @override
  int get droppedFrames => _inner.droppedFrames;

  @override
  int get lostChunks => _inner.lostChunks + _preSessionLostChunks();

  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) =>
      _inner.send(event, payload);

  @override
  Future<void> close() => _inner.close();
}
