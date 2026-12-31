/// One dictation session: client transport in, local transcripts out.
///
/// The client only carries microphone PCM and receives transcript events. All
/// recognition happens here, in the daemon.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import 'stt_engine.dart';
import 'stt_types.dart';

/// Commands a client may send over the dictation socket.
enum DictationCommand {
  start,
  stop,
  cancel,
  status,
  install,

  /// Explicitly abandon a running model install.
  ///
  /// It is distinct from [cancel] on purpose: a client that stops a session must
  /// never stop a download, and this is the only command that does.
  cancelInstall,
  select,
  prepareRuntime;

  static DictationCommand? parse(String? name) {
    for (final command in DictationCommand.values) {
      if (command.name == name) return command;
    }
    return null;
  }
}

class DictationMessage {
  const DictationMessage(this.command, this.payload);
  final DictationCommand command;
  final Map<String, dynamic> payload;

  String? get modelId {
    final value = payload['model_id'];
    return value is String && value.isNotEmpty ? value : null;
  }
}

/// The transport contract a dictation session depends on.
///
/// Abstracted so the session can be exercised without a real socket; the
/// production implementation is [WebSocketDictationChannel].
abstract class DictationChannel {
  Stream<Uint8List> get audio;
  Stream<DictationMessage> get commands;
  void send(String event, [Map<String, dynamic> payload = const {}]);
  Future<void> close();

  /// Frames this channel dropped as duplicates before they reached the engine.
  ///
  /// Duplicates are not real loss; they stay in the legacy `dropped_chunks`
  /// count for parity but never in `lost_chunks`.
  int get droppedFrames => 0;

  /// Real audio chunks this channel lost before the engine received them.
  ///
  /// Unlike duplicate relay frames, lost chunks mean the transcript may be
  /// incomplete and are reported in `dictation_done.lost_chunks`.
  int get lostChunks => 0;
}

/// Binary frames are microphone audio; text frames are JSON commands.
class WebSocketDictationChannel implements DictationChannel {
  WebSocketDictationChannel(this._socket) {
    _subscription = _socket.listen(
      (message) {
        if (message is List<int>) {
          _audio.add(
            message is Uint8List ? message : Uint8List.fromList(message),
          );
          return;
        }
        if (message is String) {
          try {
            final decoded = jsonDecode(message);
            if (decoded is! Map) return;
            final command = DictationCommand.parse(decoded['event'] as String?);
            if (command == null) return;
            _commands.add(
              DictationMessage(
                command,
                Map<String, dynamic>.from(decoded)..remove('event'),
              ),
            );
          } on FormatException {
            // Malformed control frames never reach the engine.
          }
        }
      },
      onDone: () {
        _audio.close();
        _commands.close();
      },
      onError: (Object error) {
        _audio.addError(error);
        _commands.addError(error);
      },
      cancelOnError: false,
    );
  }

  final WebSocket _socket;
  final StreamController<Uint8List> _audio =
      StreamController<Uint8List>.broadcast();
  final StreamController<DictationMessage> _commands =
      StreamController<DictationMessage>.broadcast();
  late final StreamSubscription _subscription;
  bool _closed = false;

  @override
  int get droppedFrames => 0;

  @override
  int get lostChunks => 0;

  @override
  Stream<Uint8List> get audio => _audio.stream;

  @override
  Stream<DictationMessage> get commands => _commands.stream;

  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) {
    if (_closed) return;
    _socket.add(jsonEncode({'event': event, ...payload}));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription.cancel();
    await _audio.close();
    await _commands.close();
    try {
      await _socket.close();
    } on Object {
      // The peer may already be gone.
    }
  }
}

/// Binds one transport to one engine session.
class DictationSession {
  DictationSession({
    required this.transport,
    required this.engine,
    required this.modelId,
    this.maxSessionDuration = const Duration(minutes: 5),
    Duration firstAudioTimeout = DictationSession.firstAudioTimeout,
    this.onRelease,
  }) : _firstAudioTimeout = firstAudioTimeout;

  /// How long a session may wait for its first audio frame.
  ///
  /// A session takes the daemon-wide engine lease when it starts, so one that
  /// never receives a frame used to hold the only engine until the Gateway's
  /// route TTL released it (`live-3/RESULT.md`, 03:50:17 → 03:55:47). The window
  /// keys on **zero frames ever**: a user who presses and then thinks is silence
  /// on an open stream, which is legitimate and is never cut off.
  static const Duration firstAudioTimeout = Duration(seconds: 15);

  final DictationChannel transport;
  final SttEngine engine;
  final String modelId;
  final Duration maxSessionDuration;

  /// How long this session may wait for its first frame before it closes.
  final Duration _firstAudioTimeout;

  /// Called instead of disposing the engine when the session ends.
  ///
  /// The service parks the recogniser for a while so the next session does not
  /// pay the model load (Metal shader compilation alone is seconds). When null
  /// the session owns the engine and frees it, which is the old behaviour.
  final Future<void> Function(SttEngine engine)? onRelease;

  final Logger _logger = Logger('DictationSession');

  StreamSubscription<Uint8List>? _audioSubscription;
  StreamSubscription<DictationMessage>? _commandSubscription;
  StreamSubscription<SttEvent>? _eventSubscription;
  final Stopwatch _sessionClock = Stopwatch();

  /// Armed at [start] and disarmed by the first audio frame.
  Timer? _firstAudioTimer;
  bool _firstAudioSeen = false;

  bool _started = false;
  bool _closing = false;
  int _segments = 0;

  /// The in-flight termination.
  ///
  /// A second `close()` (socket teardown racing a `stop` command) must observe
  /// the same termination instead of returning early, so a caller that awaits it
  /// releases the lease only after the engine really finished draining.
  Future<void>? _termination;

  /// Set once the user abandons the take (cancel command or channel close)
  /// while a Stop drain is in flight: late engine output is suppressed.
  bool _interrupted = false;
  bool _interruptStarted = false;

  /// True once a Stop drain's `engine.finish()` has settled (successfully or
  /// by failure); a late close then needs no interrupt cancel.
  bool _drainSettled = false;

  /// Starts forwarding audio and publishing transcript events.
  Future<void> start() async {
    if (_started || _closing) return;
    _started = true;
    _sessionClock.start();
    _armFirstAudioWatchdog();

    // Replay readiness: the recognizer is loaded before this session attached
    // its listener, so the client's loading state would otherwise never end.
    final alreadyReady = engine.ready;
    if (alreadyReady != null) {
      transport.send('dictation_ready', {
        'model_id': alreadyReady.modelId,
        'load_ms': alreadyReady.loadMs,
      });
    }

    _eventSubscription = engine.events.listen((event) {
      if (_interrupted) return;
      switch (event) {
        case SttReadyEvent():
          transport.send('dictation_ready', {
            'model_id': event.modelId,
            'load_ms': event.loadMs,
          });
        case SttPartialEvent():
          transport.send('dictation_partial', {
            'seq': event.seq,
            'text': event.text,
          });
        case SttFinalEvent():
          _segments++;
          _logger.info(
            'dictation final: audio_ms=${event.audioMs} '
            'decode_ms=${event.decodeMs} model=$modelId',
          );
          transport.send('dictation_final', {
            'seq': event.seq,
            'text': event.text,
            'audio_ms': event.audioMs,
            'decode_ms': event.decodeMs,
          });
        case SttDoneEvent():
          final lost = event.droppedChunks + transport.lostChunks;
          final dropped = event.droppedChunks + transport.droppedFrames;
          _logger.info(
            'dictation drained: segments=$_segments '
            'dropped=$dropped lost=$lost model=$modelId',
          );
          transport.send('dictation_done', {
            'segments': _segments,
            'dropped_chunks': dropped,
            'lost_chunks': lost,
          });
        case SttErrorEvent():
          // Codes and counts only: never transcript text or audio.
          _logger.warning(
            'dictation error code=${event.error.code} model=$modelId',
          );
          transport.send('dictation_error', {
            'code': event.error.code,
            'message': event.error.message,
          });
      }
    });

    _audioSubscription = transport.audio.listen(
      (pcm16) {
        if (_closing) return;
        // The first frame is the only proof the producing side is alive; from
        // here the session is bounded by [maxSessionDuration] instead.
        _disarmFirstAudioWatchdog();
        if (_sessionClock.elapsed > maxSessionDuration) {
          unawaited(_stopWithLimit());
          return;
        }
        engine.acceptAudio(pcm16);
      },
      onError: (Object error) {
        _logger.warning('dictation audio stream error: $error');
      },
    );

    _commandSubscription = transport.commands.listen((message) {
      switch (message.command) {
        case DictationCommand.stop:
          unawaited(_stop(drain: true));
        case DictationCommand.cancel:
          unawaited(_stop(drain: false));
        default:
          // start/install/select are owned by the caller's service layer.
          break;
      }
    });
  }

  Future<void> _stopWithLimit() async {
    transport.send('dictation_error', {
      'code': 'session_limit',
      'message': 'dictation stopped at the ${maxSessionDuration.inMinutes} min limit',
    });
    await _stop(drain: false);
  }

  /// Closes a session that never received a single frame.
  ///
  /// The lease is daemon-wide (`DictationService.acquireSession`), so a session
  /// whose producer vanished before speaking held the only engine until the
  /// Gateway's route TTL released it — five minutes in the live run. This window
  /// keys on **zero frames ever**: silence on an open stream is legitimate and is
  /// bounded by [maxSessionDuration] instead.
  void _armFirstAudioWatchdog() {
    _firstAudioTimer?.cancel();
    _firstAudioTimer = Timer(_firstAudioTimeout, () {
      _firstAudioTimer = null;
      if (_closing || _firstAudioSeen) return;
      _logger.warning('dictation start timed out: audio_ms=0 model=$modelId');
      unawaited(_stop(drain: false));
    });
  }

  void _disarmFirstAudioWatchdog() {
    if (_firstAudioSeen) return;
    _firstAudioSeen = true;
    _firstAudioTimer?.cancel();
    _firstAudioTimer = null;
  }

  Future<void> _stop({required bool drain}) {
    final existing = _termination;
    if (existing != null) {
      // A cancel (or the channel closing) during a pending Stop drain
      // interrupts that drain once; the original termination still owns
      // teardown exactly once.
      if (!drain) unawaited(_interrupt());
      return existing;
    }
    final termination = _stopOnce(drain: drain);
    _termination = termination;
    return termination;
  }

  /// Interrupts an in-flight drain: cancels the engine once (which settles
  /// its finish wait without posting `finish`) and suppresses its late
  /// output. Never starts a second teardown.
  Future<void> _interrupt() async {
    if (_interruptStarted) return;
    _interruptStarted = true;
    _interrupted = true;
    if (_drainSettled) return;
    try {
      await engine.cancel();
    } on Object catch (error) {
      _logger.warning('dictation interrupt cancel failed: $error');
    }
  }

  Future<void> _stopOnce({required bool drain}) async {
    _closing = true;
    if (!drain) {
      _interrupted = true;
      _interruptStarted = true;
    }
    _firstAudioTimer?.cancel();
    _firstAudioTimer = null;
    _sessionClock.stop();
    if (drain) {
      try {
        await engine.finish();
      } on SttException {
        // The engine already published the typed failure; cleanup below still
        // releases the lease, microphone and transport.
      } finally {
        _drainSettled = true;
      }
    } else {
      await engine.cancel();
    }
    await _audioSubscription?.cancel();
    _audioSubscription = null;
    await _commandSubscription?.cancel();
    _commandSubscription = null;
    final release = onRelease;
    if (release != null) {
      await release(engine);
    } else {
      await engine.dispose();
    }
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await transport.close();
  }

  Future<void> close() => _stop(drain: false);
}
