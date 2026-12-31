/// Pure speech/pause segmenter shared by local and cloud dictation.
///
/// Frames (PCM samples plus a speech probability for that frame) go in and
/// closed speech segments come out. It has no native or transport dependency:
/// the whisper.cpp path feeds it Silero VAD probabilities, and a cloud batch
/// recognizer can feed it any frame-level VAD carrying the same contract.
///
/// Policy (Issue 420, D4–D6):
/// * short pauses (< [pause]) stay in the audio;
/// * a long pause keeps about [keptBreak] as a natural break and drops the rest;
/// * leading and trailing silence is dropped;
/// * a long pause flushes only when the segment has at least [minSpeech] of
///   speech **and** is at least [encoderFloor] long;
/// * below [encoderFloor] the cost guard wins over both thresholds: a short
///   segment flushes only when the dropped pause can repay the floor;
/// * continuous speech is never split by the VAD, only by the [maxGroup]
///   ceiling that keeps whisper groups under its 30 s decoder window.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One analysis frame: PCM samples and the VAD probability of that frame.
class SpeechFrame {
  const SpeechFrame({required this.samples, required this.speechProbability});

  final Float32List samples;
  final double speechProbability;
}

/// A closed segment ready to decode; [speechSamples] excludes pauses/breaks.
class SpeechSegment {
  const SpeechSegment({required this.samples, required this.speechSamples});

  final Float32List samples;
  final int speechSamples;
}

class _Piece {
  const _Piece(this.samples, this.isSpeech);

  final Float32List samples;
  final bool isSpeech;
}

/// Silence policy D4, flush rule D5, and cost guard D6 over a frame stream.
class SilenceSegmenter {
  SilenceSegmenter({
    this.sampleRate = 16000,
    this.pause = const Duration(seconds: 1),
    this.minSpeech = const Duration(seconds: 4),
    this.keptBreak = const Duration(seconds: 1),
    this.maxGroup = const Duration(seconds: 24),
    this.encoderFloor = const Duration(milliseconds: 8960),
    this.speechThreshold = 0.5,
  }) : _pauseSamples = _samplesOf(pause, sampleRate),
       _minSpeechSamples = _samplesOf(minSpeech, sampleRate),
       _keptBreakSamples = _samplesOf(keptBreak, sampleRate),
       _maxGroupSamples = _samplesOf(maxGroup, sampleRate),
       _encoderFloorSamples = _samplesOf(encoderFloor, sampleRate);

  final int sampleRate;

  /// `S`: a pause at least this long is a long pause.
  final Duration pause;

  /// `M`: minimum speech in a segment for a pause flush above the floor.
  final Duration minSpeech;

  /// `B`: part of a long pause kept as the natural break in the audio.
  final Duration keptBreak;

  /// `G`: live group ceiling (24 s keeps whisper under its 30 s window).
  final Duration maxGroup;

  /// `F`: encoder floor (448 mel frames = 8.96 s) the cost guard measures.
  final Duration encoderFloor;

  /// Minimum VAD probability that counts a frame as speech.
  final double speechThreshold;

  final int _pauseSamples;
  final int _minSpeechSamples;
  final int _keptBreakSamples;
  final int _maxGroupSamples;
  final int _encoderFloorSamples;

  List<_Piece> _open = <_Piece>[];
  int _openSamples = 0;
  int _openSpeechSamples = 0;
  final List<Float32List> _pendingPause = <Float32List>[];
  int _pendingPauseSamples = 0;
  bool _active = false;
  bool _pausedLong = false;

  /// Decisions happen once the pause is long enough for both S and B.
  int get _decisionSamples => math.max(_pauseSamples, _keptBreakSamples);

  /// Feeds one frame and returns every segment this frame closed.
  List<SpeechSegment> addFrame(SpeechFrame frame) {
    if (frame.samples.isEmpty) return const <SpeechSegment>[];
    final out = <SpeechSegment>[];
    if (frame.speechProbability >= speechThreshold) {
      _onSpeech(frame.samples, out);
    } else {
      _onSilence(frame.samples, out);
    }
    return out;
  }

  /// Flushes the remaining open speech with trailing silence dropped.
  List<SpeechSegment> finish() {
    final out = <SpeechSegment>[];
    if (_active && _openSpeechSamples > 0 && _openSamples > 0) {
      out.add(
        SpeechSegment(
          samples: _concatOpen(),
          speechSamples: _openSpeechSamples,
        ),
      );
    }
    _clearTake();
    return out;
  }

  /// Drops an open take (cancel / warm reset).
  void reset() => _clearTake();

  void _onSpeech(Float32List samples, List<SpeechSegment> out) {
    if (!_active) {
      _active = true;
      _pausedLong = false;
      _appendPiece(samples, isSpeech: true);
    } else if (_pausedLong) {
      _pausedLong = false;
      _appendPiece(samples, isSpeech: true);
    } else if (_pendingPauseSamples > 0) {
      // The pause ended before it could flush: keep at most the break and
      // continue the same segment.
      _appendPendingBreak();
      _clearPendingPause();
      _appendPiece(samples, isSpeech: true);
    } else {
      _appendPiece(samples, isSpeech: true);
    }
    _maybeEmitMaxGroup(out);
  }

  void _onSilence(Float32List samples, List<SpeechSegment> out) {
    if (!_active || _pausedLong) return;
    _addPendingPause(samples);
    final pending = _pendingPauseSamples;

    if (_openSamples == 0) {
      // A 24 s group just closed on the last speech frame: keep one break
      // before the next speech, then drop any further silence.
      if (pending >= _decisionSamples) {
        _appendPendingBreak();
        _clearPendingPause();
        _pausedLong = true;
        _maybeEmitMaxGroup(out);
      }
      return;
    }

    final belowFloor = _openSamples < _encoderFloorSamples;
    if (belowFloor) {
      // Cost guard wins over S and M: flush only when the dropped pause can
      // repay the encoder floor.
      if (pending >= _keptBreakSamples + _encoderFloorSamples) {
        _flush(out);
      }
      return;
    }

    if (_openSpeechSamples >= _minSpeechSamples) {
      if (pending >= _decisionSamples) _flush(out);
      return;
    }

    // Short segment above the floor always merges forward.
    if (pending >= _decisionSamples) {
      _appendPendingBreak();
      _clearPendingPause();
      _pausedLong = true;
      _maybeEmitMaxGroup(out);
    }
  }

  void _flush(List<SpeechSegment> out) {
    if (_openSpeechSamples <= 0) {
      _clearTake();
      return;
    }
    _appendPendingBreak();
    out.add(
      SpeechSegment(
        samples: _concatOpen(),
        speechSamples: _openSpeechSamples,
      ),
    );
    _clearTake();
  }

  void _maybeEmitMaxGroup(List<SpeechSegment> out) {
    while (_openSamples >= _maxGroupSamples) {
      final taken = Float32List(_maxGroupSamples);
      var filled = 0;
      var takenSpeech = 0;
      final remaining = <_Piece>[];
      for (final piece in _open) {
        if (filled >= _maxGroupSamples) {
          remaining.add(piece);
          continue;
        }
        final need = _maxGroupSamples - filled;
        if (piece.samples.length <= need) {
          taken.setRange(filled, filled + piece.samples.length, piece.samples);
          filled += piece.samples.length;
          if (piece.isSpeech) takenSpeech += piece.samples.length;
        } else {
          taken.setRange(filled, filled + need, piece.samples);
          filled += need;
          if (piece.isSpeech) takenSpeech += need;
          remaining.add(_Piece(piece.samples.sublist(need), piece.isSpeech));
        }
      }
      _open = remaining;
      _openSamples -= _maxGroupSamples;
      _openSpeechSamples -= takenSpeech;
      out.add(SpeechSegment(samples: taken, speechSamples: takenSpeech));
    }
  }

  void _appendPiece(Float32List samples, {required bool isSpeech}) {
    _open.add(_Piece(samples, isSpeech));
    _openSamples += samples.length;
    if (isSpeech) _openSpeechSamples += samples.length;
  }

  void _addPendingPause(Float32List samples) {
    _pendingPause.add(samples);
    _pendingPauseSamples += samples.length;
  }

  void _appendPendingBreak() {
    if (_pendingPauseSamples <= 0) return;
    final keep = math.min(_pendingPauseSamples, _keptBreakSamples);
    if (keep <= 0) return;
    final breakSamples = Float32List(keep);
    var filled = 0;
    for (final piece in _pendingPause) {
      if (filled >= keep) break;
      final take = math.min(piece.length, keep - filled);
      breakSamples.setRange(filled, filled + take, piece);
      filled += take;
    }
    _appendPiece(breakSamples, isSpeech: false);
  }

  Float32List _concatOpen() {
    final result = Float32List(_openSamples);
    var offset = 0;
    for (final piece in _open) {
      result.setRange(offset, offset + piece.samples.length, piece.samples);
      offset += piece.samples.length;
    }
    return result;
  }

  void _clearPendingPause() {
    _pendingPause.clear();
    _pendingPauseSamples = 0;
  }

  void _clearTake() {
    _open = <_Piece>[];
    _openSamples = 0;
    _openSpeechSamples = 0;
    _clearPendingPause();
    _active = false;
    _pausedLong = false;
  }

  static int _samplesOf(Duration duration, int sampleRate) =>
      duration.inMicroseconds * sampleRate ~/ 1000000;
}
