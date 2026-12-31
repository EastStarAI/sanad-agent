import 'package:record/record.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/phone_audio_handoff.dart';

/// Raised when the OS denies microphone access for dictation.
class DictationMicrophoneDenied implements Exception {
  const DictationMicrophoneDenied();

  @override
  String toString() => 'DictationMicrophoneDenied';
}

/// Microphone capture contract, so the session can be exercised without a
/// platform recorder.
abstract class DictationCapture {
  Future<bool> hasPermission();

  /// Opens capture after the caller has obtained microphone permission.
  Future<Stream<List<int>>> start();
  Future<void> stop();
  Future<void> dispose();
}

/// Builds the capture source a new [DictationCubit] uses.
///
/// Production keeps the real microphone. The developer driver entry replaces
/// this once, before `AppProviders` is built, so a driver-run acceptance leg can
/// feed a bounded fixture through the same cubit, resolver, transport, and
/// daemon. It is intentionally a construction-time factory: a cubit captures its
/// capture instance, so replacing the factory later could never affect it.
typedef DictationCaptureFactory = DictationCapture Function();

DictationCaptureFactory dictationCaptureFactory = DictationAudioCapture.new;

/// Microphone capture for dictation: 16 kHz mono PCM16 little-endian.
///
/// Capture is deliberately separate from the voice-call service so dictation
/// never spins up playback, echo cancellation, or a voice audio session.
class DictationAudioCapture implements DictationCapture {
  DictationAudioCapture({AudioRecorder? recorder})
      : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;

  @override
  Future<bool> hasPermission() async {
    try {
      return await _recorder.hasPermission();
    } on Object {
      return false;
    }
  }

  @override
  Future<Stream<List<int>>> start() async {
    final handoff = AppPlatform.isMobile ? PhoneAudioHandoff.shared : null;
    try {
      if (handoff != null) await handoff.startDictation(this);
      if (await _recorder.isRecording()) {
        await _recorder.stop();
      }
      return await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
    } catch (_) {
      handoff?.stopDictation(this);
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    try {
      if (await _recorder.isRecording()) {
        await _recorder.stop();
      }
    } on Object {
      // Device may have gone away mid-session; nothing left to stop.
    } finally {
      if (AppPlatform.isMobile) PhoneAudioHandoff.shared.stopDictation(this);
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    try {
      await _recorder.dispose();
    } on Object {
      // Already disposed.
    }
  }
}
