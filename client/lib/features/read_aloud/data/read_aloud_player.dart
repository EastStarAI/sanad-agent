import 'dart:async';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/pcm16.dart';

/// The phone audio session around playback (spoken category + focus, released
/// when the output closes); a no-op off phones, where voice/dictation own theirs.
abstract class ReadAloudAudioSession {
  Future<void> activate();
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
  Future<void> activate() async {
    if (!_enabled) return;
    try {
      final session = await _instance();
      // Playback ignores the silent switch; transient focus pauses other
      // apps and returns focus when deactivated at the end.
      await session.configure(
        const AudioSessionConfiguration.speech().copyWith(
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransient,
          androidWillPauseWhenDucked: true,
        ),
      );
      await session.setActive(true);
    } catch (_) {
      // Best effort: a failed session leaves playback as it was.
    }
  }

  @override
  Future<void> deactivate() async {
    if (!_enabled) return;
    try {
      await (await _instance()).setActive(false);
    } catch (_) {
      // Best effort, as in [activate].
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

/// Speaker output for one sentence at a time.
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

  /// Queues 16-bit mono PCM after what already plays; false when the output
  /// cannot be opened or is full.
  bool push(Uint8List pcm, int sampleRate) {
    final stream = _stream ??= _createStream();
    if (_sampleRate != sampleRate) {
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
      // miniaudio's default config sets iOS PlayAndRecord (obeys the silent
      // switch) and activates it on init; configuring after init, before the
      // first samples, makes Playback + Android focus the last word.
      _sessionOn = true;
      unawaited(_session.activate());
    }
    return stream.push(pcm16ToFloat32(pcm)) == 0;
  }

  /// Silences the output, drops queued sound, and releases the phone session.
  void stop() {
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
