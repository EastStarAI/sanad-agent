/// Closed PCM segments: the small interface a cloud dictation recognizer needs
/// while the silence segmenter (card 76, 746g2) lands beside it.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One closed stretch of 16 kHz mono PCM16 little-endian audio.
class ClosedPcmSegment {
  const ClosedPcmSegment({required this.pcm16});

  final Uint8List pcm16;

  int get bytes => pcm16.length;

  /// Duration of this segment in milliseconds (16 kHz, 16-bit mono).
  int get audioMs => pcm16.length ~/ 32;
}

/// Splits one dictation take into closed PCM segments.
///
/// A recognizer only sends what this returns, so the silence segmenter can
/// replace the whole-take default without touching the recognizer.
abstract class DictationSegmenter {
  /// Feeds one chunk of PCM16; returns the segments this chunk closed.
  List<ClosedPcmSegment> accept(Uint8List pcm16);

  /// Ends the take; returns the remaining closed segment(s).
  List<ClosedPcmSegment> finish();

  /// Drops the open take (cancel, or the next take on a warm engine).
  void reset();
}

/// Whole-take default: one segment per take, cut only at the provider's byte
/// limit.
///
/// shortcut: one segment per take, replace with the silence segmenter (card
/// 76) once it lands; until then a take stays open until the user stops.
class WholeTakeSegmenter implements DictationSegmenter {
  WholeTakeSegmenter({required this.maxSegmentBytes})
    : assert(maxSegmentBytes > 0 && maxSegmentBytes.isEven);

  /// Largest PCM16 payload of one segment; even so a cut keeps whole frames.
  final int maxSegmentBytes;

  final BytesBuilder _open = BytesBuilder();

  @override
  List<ClosedPcmSegment> accept(Uint8List pcm16) {
    if (pcm16.isNotEmpty) _open.add(pcm16);
    return const <ClosedPcmSegment>[];
  }

  @override
  List<ClosedPcmSegment> finish() {
    final bytes = _open.takeBytes();
    if (bytes.isEmpty) return const <ClosedPcmSegment>[];
    return [
      for (var start = 0; start < bytes.length; start += maxSegmentBytes)
        ClosedPcmSegment(
          pcm16: Uint8List.sublistView(
            bytes,
            start,
            math.min(start + maxSegmentBytes, bytes.length),
          ),
        ),
    ];
  }

  @override
  void reset() => _open.clear();
}
