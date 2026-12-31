import 'dart:async';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/pcm16.dart';
import 'package:sanad_client/utils/phone_audio_handoff.dart';

/// The phone audio session around playback (spoken category + focus, released
/// when the output closes); a no-op off phones, where voice/dictation own theirs.
/// [activate] completes false when focus/activation is denied.
abstract class ReadAloudAudioSession {
  Future<bool> activate(bool Function() isCurrent);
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
  Future<bool> activate(bool Function() isCurrent) async {
    if (!_enabled) return true;
    try {
      final session = await _instance();
      if (!isCurrent()) return false;
      // Playback category is required for spokenAudio mode; transient focus
      // pauses other apps and returns focus when deactivated at the end.
      await session.configure(
        const AudioSessionConfiguration.speech().copyWith(
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransient,
          androidWillPauseWhenDucked: true,
        ),
      );
      return isCurrent() && await session.setActive(true);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> deactivate() async {
    if (!_enabled) return;
    try {
      await (await _instance()).setActive(
        false,
        avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
      );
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
    PhoneAudioHandoff? handoff,
    void Function()? onHandoff,
  }) : _createStream = createStream,
       _session = session ?? PhoneReadAloudSession(),
       _handoff = handoff ?? (AppPlatform.isMobile ? PhoneAudioHandoff.shared : null),
       _onHandoff = onHandoff;

  final AudioStream Function() _createStream;
  final ReadAloudAudioSession _session;
  AudioStream? _stream;
  int? _sampleRate;
  final PhoneAudioHandoff? _handoff;
  final void Function()? _onHandoff;
  late final Future<void> Function() _releaseForHandoff = _stopForHandoff;
  Future<bool>? _opening;
  Future<void>? _release;
  bool _sessionOn = false;
  int _generation = 0;

  /// Queues 16-bit mono PCM after what already plays. On a fresh open the
  /// stream is opened empty, setup is awaited, and only then is PCM queued;
  /// a second sentence on the open stream configures nothing again. False
  /// when the output cannot be opened, the session is denied, or this push
  /// was cancelled by stop/pause/interruption during setup.
  Future<bool> push(Uint8List pcm, int sampleRate) async {
    final stream = _stream ??= _createStream();
    if (_sampleRate != sampleRate) {
      final generation = ++_generation;
      final release = _release;
      if (release != null) await release;
      final previous = _handoff?.releaseReading;
      if (previous != null && previous != _releaseForHandoff) await previous();
      if (generation != _generation || (_handoff?.dictating ?? false)) return false;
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
      _handoff?.releaseReading = _releaseForHandoff;
      final opening = _opening = _session.activate(() => generation == _generation);
      final granted = await opening;
      if (generation != _generation) return false;
      _opening = null;
      // Android caches even a denied focus request until it is cleared.
      _sessionOn = true;
      if (!granted) {
        stop();
        return false;
      }
    }
    return stream.push(pcm16ToFloat32(pcm)) == 0;
  }

  Future<void> _stopForHandoff() async {
    if (_sampleRate != null) _onHandoff?.call();
    stop();
    await _release;
  }

  /// Silences immediately; the next audio owner waits for session cleanup.
  void stop() {
    _generation++;
    _closeStream();
    final opening = _opening;
    _opening = null;
    if (opening == null && !_sessionOn) return;
    _sessionOn = false;
    _release = _finishRelease(opening);
  }

  Future<void> _finishRelease(Future<bool>? opening) async {
    try {
      if (opening != null) await opening;
    } finally {
      try {
        await _session.deactivate();
      } finally {
        if (_handoff?.releaseReading == _releaseForHandoff) _handoff!.releaseReading = null;
        _release = null;
      }
    }
  }

  void _closeStream() {
    if (_sampleRate == null) return;
    _stream!.uninit();
    _sampleRate = null;
  }
}
