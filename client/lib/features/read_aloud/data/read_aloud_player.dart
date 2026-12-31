import 'dart:async';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/pcm16.dart';

/// The phone audio session around playback (spoken category + focus, released
/// when the output closes); a no-op off phones, where voice/dictation own theirs.
/// [activate] completes false when focus/activation is denied.
abstract class ReadAloudAudioSession {
  Future<bool> activate();
  Future<void> deactivate();

  /// Emits each time an interruption (call, another app) begins.
  Stream<void> get interruptionBegins;
}

class PhoneReadAloudSession implements ReadAloudAudioSession {
  PhoneReadAloudSession({bool? enabled}) : _enabled = enabled ?? AppPlatform.isMobile;

  final bool _enabled;
  Future<AudioSession>? _session;

  Future<AudioSession> _instance() => _session ??= AudioSession.instance;

  @override
  Future<bool> activate() async {
    if (!_enabled) return true;
    try {
      final session = await _instance();
      // Playback category is required for spokenAudio mode; transient focus
      // pauses other apps and returns focus when deactivated at the end.
      await session.configure(
        const AudioSessionConfiguration.speech().copyWith(
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransient,
          androidWillPauseWhenDucked: true,
        ),
      );
      return await session.setActive(true);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> deactivate() async {
    if (!_enabled) return;
    try {
      await (await _instance()).setActive(false);
    } catch (_) {
      // Best effort: releasing must never break the next owner.
    }
  }

  @override
  Stream<void> get interruptionBegins {
    if (!_enabled) return const Stream.empty();
    // Only the beginning acts; the end never resumes the reading by itself.
    return _instance().asStream().asyncExpand(
      (session) => session.interruptionEventStream.where((event) => event.begin).map((_) {}),
    );
  }
}

/// Speaker output for one sentence at a time. Owns the one phone-session
/// lifetime: a generation-stamped open awaits setup before the first PCM,
/// and a stop/pause/interruption during setup cancels that generation.
class ReadAloudPlayer {
  // Longer than any one sentence, which the text rules cut near 250 characters.
  static const _bufferMilliSec = 120000;

  ReadAloudPlayer({
    AudioStream Function() createStream = getAudioStream,
    ReadAloudAudioSession? session,
  }) : _createStream = createStream,
       _session = session ?? PhoneReadAloudSession();

  final AudioStream Function() _createStream;
  final ReadAloudAudioSession _session;
  AudioStream? _stream;
  int? _sampleRate;
  bool _sessionOn = false;

  /// Bumped by every new open and every stop/supersede; a setup continuation
  /// whose generation is stale releases what it got (once) and plays nothing.
  int _generation = 0;
  int _latestAcquire = 0;
  bool _externalOwner = false;

  /// Queues 16-bit mono PCM after what already plays. On a fresh open the
  /// stream is opened empty, setup is awaited, and only then is PCM queued;
  /// a second sentence on the open stream configures nothing again. False
  /// when the output cannot be opened, the session is denied, or this push
  /// was cancelled by stop/pause/interruption during setup.
  Future<bool> push(Uint8List pcm, int sampleRate) async {
    final stream = _stream ??= _createStream();
    if (_sampleRate != sampleRate) {
      final generation = ++_generation;
      final acquire = ++_latestAcquire;
      _externalOwner = false;
      _closeStream();
      // No recovery threshold: after an underrun the default 100 ms keeps a
      // shorter tail silent for good.
      final opened = stream.init(
        sampleRate: sampleRate,
        channels: 1,
        bufferMilliSec: _bufferMilliSec,
        waitingBufferMilliSec: 0,
      );
      if (opened != 0) return false;
      stream.resume();
      _sampleRate = sampleRate;
      // miniaudio sets and activates its own iOS category on init; awaiting
      // our configuration after init, before any PCM, makes it the last word.
      final granted = await _session.activate();
      if (generation != _generation || acquire != _latestAcquire) {
        // Cancelled or superseded while setting up: if this attempt is still
        // the newest acquire and no voice call/dictation took the session,
        // release what it got exactly once; then play nothing.
        if (granted && acquire == _latestAcquire && !_externalOwner) {
          await _session.deactivate();
        }
        return false;
      }
      if (!granted) {
        _closeStream();
        return false;
      }
      _sessionOn = true;
    }
    return stream.push(pcm16ToFloat32(pcm)) == 0;
  }

  /// A voice call or dictation now owns the session: any pending setup is
  /// cancelled and its late release must never reach the new owner.
  void supersede() {
    _generation++;
    _externalOwner = true;
  }

  /// Silences the output, drops queued sound, cancels any pending setup
  /// generation, and releases an acquired session exactly once.
  void stop() {
    _generation++;
    _closeStream();
    if (_sessionOn) {
      _sessionOn = false;
      unawaited(_session.deactivate());
    }
  }

  void _closeStream() {
    if (_sampleRate == null) return;
    _stream!.uninit();
    _sampleRate = null;
  }
}
