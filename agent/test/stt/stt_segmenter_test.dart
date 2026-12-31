import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/stt_segmenter.dart';
import 'package:test/test.dart';

/// 10 ms-aligned 32 ms Silero window at 16 kHz: one VAD probability per frame.
const int _hop = 512;
const int _rate = 16000;

Float32List _samples(int count, {double value = 1}) =>
    Float32List(count)..fillRange(0, count, value);

SpeechFrame _frame(double probability, {double value = 1}) => SpeechFrame(
  samples: _samples(_hop, value: value),
  speechProbability: probability,
);

List<SpeechSegment> _feed(
  SilenceSegmenter segmenter,
  int frames,
  double probability, {
  double value = 1,
}) {
  final emitted = <SpeechSegment>[];
  for (var i = 0; i < frames; i++) {
    emitted.addAll(
      segmenter.addFrame(_frame(probability, value: value)),
    );
  }
  return emitted;
}

void main() {
  group('SilenceSegmenter', () {
    test('continuous speech is never split by the VAD', () {
      final segmenter = SilenceSegmenter();
      // 10 s of continuous speech, well under the 24 s group ceiling.
      expect(_feed(segmenter, 313, 0.95), isEmpty);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.length, 313 * _hop);
      expect(finished.single.speechSamples, 313 * _hop);
    });

    test('silence alone is dropped', () {
      final segmenter = SilenceSegmenter();
      expect(_feed(segmenter, 100, 0.02, value: 0), isEmpty);
      expect(segmenter.finish(), isEmpty);
    });

    test('leading and trailing silence are dropped while a short pause stays', () {
      final segmenter = SilenceSegmenter();
      _feed(segmenter, 10, 0.01, value: 0);
      _feed(segmenter, 20, 0.9, value: 2);
      _feed(segmenter, 20, 0.01, value: 0);
      _feed(segmenter, 20, 0.9, value: 3);
      _feed(segmenter, 10, 0.01, value: 0);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      final samples = finished.single.samples;
      expect(samples.length, 60 * _hop);
      // The short pause sits between the two speech frames unchanged.
      expect(samples[20 * _hop - 1], 2);
      expect(samples[20 * _hop], 0);
      expect(samples[40 * _hop - 1], 0);
      expect(samples[40 * _hop], 3);
      expect(finished.single.speechSamples, 40 * _hop);
    });

    test('a long pause after enough speech flushes and trims the pause', () {
      final segmenter = SilenceSegmenter();
      // 313 frames = 10.02 s of speech, above M (4 s) and the floor (8.96 s).
      expect(_feed(segmenter, 313, 0.9, value: 2), isEmpty);
      List<SpeechSegment> emitted = const [];
      var flushFrame = -1;
      for (var i = 0; i < 80; i++) {
        final frameEmitted = segmenter.addFrame(
          _frame(0.01, value: 0),
        );
        if (frameEmitted.isNotEmpty) {
          expect(emitted, isEmpty, reason: 'only one segment flushes');
          emitted = frameEmitted;
          flushFrame = i;
        }
      }
      // S = 1 s = 16000 samples; 32 frames = 16384 samples crosses it.
      expect(flushFrame, 31);
      expect(emitted, hasLength(1));
      final segment = emitted.single;
      // 10.02 s of speech plus the kept ~1 s break, not the full pause.
      expect(segment.samples.length, 313 * _hop + 16000);
      expect(segment.speechSamples, 313 * _hop);
      expect(segment.samples[313 * _hop - 1], 2);
      expect(segment.samples[313 * _hop], 0);
      // Speech after the dropped pause starts a fresh segment with no old
      // silence attached.
      expect(_feed(segmenter, 5, 0.9, value: 5), isEmpty);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.length, 5 * _hop);
      expect(finished.single.samples.first, 5);
    });

    test('a short segment merges forward across a long pause', () {
      final segmenter = SilenceSegmenter();
      // 64 frames = 2.05 s of speech (< M and < floor).
      _feed(segmenter, 64, 0.9, value: 2);
      // 2 s pause: long enough for S, too short to repay the encoder floor.
      expect(_feed(segmenter, 63, 0.01, value: 0), isEmpty);
      // Speech resumes: the segment continues with only the 1 s break kept.
      _feed(segmenter, 64, 0.9, value: 5);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      final samples = finished.single.samples;
      // 2.05 s speech + 1 s break + 2.05 s speech; the extra second is dropped.
      expect(samples.length, 64 * _hop + 16000 + 64 * _hop);
      expect(samples[64 * _hop - 1], 2);
      expect(samples[64 * _hop + 16000 - 1], 0);
      expect(samples[64 * _hop + 16000], 5);
      expect(finished.single.speechSamples, 128 * _hop);
    });

    test('the cost guard wins over M and S below the encoder floor', () {
      final segmenter = SilenceSegmenter();
      // 5 s speech: above M (4 s) but below F (8.96 s).
      _feed(segmenter, 160, 0.9, value: 2);
      // 2 s pause: above S, dropped pause (1 s) below F, so no flush.
      expect(_feed(segmenter, 63, 0.01, value: 0), isEmpty);
      expect(_feed(segmenter, 160, 0.9, value: 5), isEmpty);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.length, 160 * _hop + 16000 + 160 * _hop);
      expect(finished.single.speechSamples, 320 * _hop);
    });

    test('below the floor flushes when the dropped pause repays the floor', () {
      final segmenter = SilenceSegmenter();
      _feed(segmenter, 160, 0.9, value: 2);
      // Kept break (16000) + floor (143360) = 159360 samples = 312 frames.
      var emitted = <SpeechSegment>[];
      var flushFrame = -1;
      for (var i = 0; i < 340; i++) {
        final frameEmitted = segmenter.addFrame(
          _frame(0.01, value: 0),
        );
        if (frameEmitted.isNotEmpty && emitted.isEmpty) {
          emitted = frameEmitted;
          flushFrame = i;
        }
      }
      expect(flushFrame, 311);
      expect(emitted, hasLength(1));
      expect(emitted.single.samples.length, 160 * _hop + 16000);
      expect(emitted.single.speechSamples, 160 * _hop);
      expect(_feed(segmenter, 5, 0.9, value: 5), isEmpty);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.length, 5 * _hop);
    });

    test('a long segment with speech below M still merges forward', () {
      final segmenter = SilenceSegmenter();
      // 3 s speech then eight 0.8 s short pauses keeps speech under M while
      // the open audio grows past the encoder floor.
      _feed(segmenter, 94, 0.9, value: 2);
      for (var i = 0; i < 8; i++) {
        _feed(segmenter, 25, 0.01, value: 0);
        _feed(segmenter, 1, 0.9, value: 2);
      }
      // A 2 s pause is long, and speech is still below M: merge forward.
      expect(_feed(segmenter, 63, 0.01, value: 0), isEmpty);
      _feed(segmenter, 5, 0.9, value: 5);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.speechSamples, lessThan(4 * _rate));
      expect(
        finished.single.samples.length,
        94 * _hop + 8 * 26 * _hop + 16000 + 5 * _hop,
      );
    });

    test('continuous 24 s groups are emitted live with every frame kept once', () {
      final segmenter = SilenceSegmenter();
      // 1600 frames = 51.2 s: two 24 s groups while speaking, remainder at stop.
      final emitted = <SpeechSegment>[];
      for (var i = 0; i < 1600; i++) {
        final frameSamples = _samples(_hop, value: i.toDouble());
        for (final segment in segmenter.addFrame(
          SpeechFrame(samples: frameSamples, speechProbability: 0.9),
        )) {
          emitted.add(segment);
        }
      }
      expect(emitted, hasLength(2));
      expect(emitted[0].samples.length, 24 * _rate);
      expect(emitted[1].samples.length, 24 * _rate);
      final tail = segmenter.finish();
      expect(tail, hasLength(1));
      expect(tail.single.samples.length, 1600 * _hop - 48 * _rate);
      // Every input sample appears exactly once, in order: no frame at a cut
      // was dropped or repeated.
      final all = <SpeechSegment>[...emitted, ...tail];
      expect(all.fold<int>(0, (sum, s) => sum + s.samples.length), 1600 * _hop);
      var nextFrame = 0;
      for (final segment in all) {
        for (var offset = 0; offset < segment.samples.length; offset += _hop) {
          expect(segment.samples[offset], nextFrame.toDouble());
          nextFrame++;
        }
      }
      expect(nextFrame, 1600);
    });

    test('five minutes of continuous speech emits only 24 s groups', () {
      final segmenter = SilenceSegmenter();
      final block = _samples(_hop, value: 1);
      final emitted = <SpeechSegment>[];
      const totalFrames = 5 * 60 * _rate ~/ _hop; // 9375 frames
      for (var i = 0; i < totalFrames; i++) {
        final before = emitted.length;
        emitted.addAll(
          segmenter.addFrame(
            SpeechFrame(samples: block, speechProbability: 0.9),
          ),
        );
        final expectedGroups = (i + 1) ~/ 750;
        expect(
          emitted.length,
          expectedGroups,
          reason: 'only the 24 s ceiling may close a group while speaking',
        );
        expect(emitted.length - before, lessThanOrEqualTo(1));
      }
      expect(emitted, hasLength(12));
      for (final segment in emitted) {
        expect(segment.samples.length, 24 * _rate);
      }
      final tail = segmenter.finish();
      expect(tail, hasLength(1));
      expect(tail.single.samples.length, totalFrames * _hop - 12 * 24 * _rate);
      // The tails of two consecutive groups are contiguous in the input.
      final total = emitted.fold<int>(0, (sum, s) => sum + s.samples.length) +
          tail.single.samples.length;
      expect(total, totalFrames * _hop);
    });

    test('finish during silence after speech emits only the speech', () {
      final segmenter = SilenceSegmenter();
      _feed(segmenter, 10, 0.9, value: 2);
      _feed(segmenter, 10, 0.01, value: 0);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.length, 10 * _hop);
    });

    test('the 24 s cut lands on the quietest VAD frame of the last 3 s', () {
      final segmenter = SilenceSegmenter();
      final emitted = <SpeechSegment>[];
      // 760 frames of distinct sample markers (stand-ins for distinct words).
      // Frame 700 (22.4 s) is a quiet VAD frame in the last 3 s of the group.
      for (var i = 0; i < 760; i++) {
        final probability = i == 700 ? 0.05 : 0.9;
        final value = i == 700 ? 0.0 : i.toDouble();
        emitted.addAll(
          segmenter.addFrame(
            SpeechFrame(
              samples: _samples(_hop, value: value),
              speechProbability: probability,
            ),
          ),
        );
      }
      expect(emitted, hasLength(1));
      // The cut moved back from the exact 24 s sample to the end of frame 700,
      // so frames are not split and both sides keep distinct words once.
      expect(emitted.single.samples.length, 701 * _hop);
      expect(emitted.single.speechSamples, 700 * _hop);
      final tail = segmenter.finish();
      expect(tail, hasLength(1));
      expect(tail.single.samples.length, 59 * _hop);
      final all = <SpeechSegment>[...emitted, ...tail];
      expect(all.fold<int>(0, (sum, s) => sum + s.samples.length), 760 * _hop);
      var nextFrame = 0;
      for (final segment in all) {
        for (var offset = 0; offset < segment.samples.length; offset += _hop) {
          expect(
            segment.samples[offset],
            nextFrame == 700 ? 0.0 : nextFrame.toDouble(),
          );
          nextFrame++;
        }
      }
      expect(nextFrame, 760);
    });

    test('cancel reset drops the open segment and VAD-like state', () {
      final segmenter = SilenceSegmenter();
      _feed(segmenter, 10, 0.9, value: 2);
      segmenter.reset();
      expect(segmenter.finish(), isEmpty);
      _feed(segmenter, 5, 0.9, value: 7);
      final finished = segmenter.finish();
      expect(finished, hasLength(1));
      expect(finished.single.samples.first, 7);
    });
  });
}
