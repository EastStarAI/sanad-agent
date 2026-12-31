import 'dart:typed_data';

import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:sanad_client/utils/pcm16.dart';

/// Speaker output for one sentence at a time.
class ReadAloudPlayer {
  // Longer than any one sentence, which the text rules cut near 250 characters.
  static const _bufferMilliSec = 120000;

  ReadAloudPlayer({AudioStream Function() createStream = getAudioStream}) : _createStream = createStream;

  final AudioStream Function() _createStream;
  AudioStream? _stream;
  int? _sampleRate;

  /// Queues 16-bit mono PCM after what already plays; false when the output
  /// cannot be opened or is full.
  bool push(Uint8List pcm, int sampleRate) {
    final stream = _stream ??= _createStream();
    if (_sampleRate != sampleRate) {
      stop();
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
    }
    return stream.push(pcm16ToFloat32(pcm)) == 0;
  }

  /// Silences the output at once and drops everything queued.
  void stop() {
    if (_sampleRate == null) return;
    _stream!.uninit();
    _sampleRate = null;
  }
}
