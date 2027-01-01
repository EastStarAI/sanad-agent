import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_meter_painter.dart';

/// Geometry contracts of the ticker-driven meter: bars are born small at the
/// leading edge, grow with the voice, and shrink before they vanish; motion
/// comes from elapsed time, so constant loud input still moves every frame.
Future<ByteData> _paint(DictationMeterModel model, {Size size = const Size(250, 30)}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  DictationMeterPainter(
    model: model,
    color: const Color(0xFF60A5FA),
  ).paint(canvas, size);
  final image = await recorder.endRecording().toImage(
        size.width.toInt(),
        size.height.toInt(),
      );
  return (await image.toByteData())!;
}

int _alphaAt(ByteData pixels, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return pixels.getUint8(offset + 3);
}

int _maxAlpha(ByteData pixels) {
  var max = 0;
  for (var i = 3; i < pixels.lengthInBytes; i += 4) {
    final value = pixels.getUint8(i);
    if (value > max) max = value;
  }
  return max;
}

/// Constant history over the last [seconds] seconds, ending at [endTime].
DictationMeterHistory _history(double level, {double start = 0, double end = 5}) {
  final history = DictationMeterHistory();
  for (var t = start; t <= end + 0.001; t += 0.05) {
    history.add(t, level);
  }
  return history;
}

void main() {
  group('dictation meter geometry', () {
    test('silence draws small ticks, never a flat line', () {
      final history = _history(0);
      final bars = computeMeterBars(
        width: 250,
        height: 30,
        time: 5,
        progress: 1,
        level: 0,
        history: history,
      );
      expect(bars, isNotEmpty);
      for (final bar in bars) {
        expect(bar.height, closeTo(kMeterBaseHeight, 0.001));
        expect(bar.opacity, greaterThan(0));
        expect(bar.width, inInclusiveRange(1.4, 3.2));
      }
    });

    test('bars are born small, grow with the voice, and shrink before vanishing', () {
      final history = _history(1);
      // A slot boundary (fraction 0), so the first bar sits exactly at x = 0.
      final bars = computeMeterBars(
        width: 250,
        height: 30,
        time: 54 / kMeterSlotsPerSecond,
        progress: 1,
        level: 1,
        history: history,
      );
      expect(bars.length, greaterThan(35));
      // Sorted left to right; the first bar sits on the leading edge.
      for (var i = 1; i < bars.length; i++) {
        expect(bars[i].x, greaterThan(bars[i - 1].x));
      }
      expect(bars.first.x, closeTo(0, 0.01));
      expect(bars.first.height, closeTo(kMeterBaseHeight, 0.05));
      expect(bars.first.width, closeTo(1.4, 0.05));
      // The voice holds full height across the middle.
      final middle = bars.where((b) => b.x > 60 && b.x < 190).toList();
      expect(middle, isNotEmpty);
      expect(middle.every((b) => b.height > 29.5), isTrue);
      expect(middle.every((b) => b.width > 3.0), isTrue);
      // The trailing edge shrinks the bar before it disappears.
      expect(bars.last.height, lessThan(bars[bars.length ~/ 2].height * 0.5));
      expect(bars.last.x, lessThanOrEqualTo(250));
    });

    test('a newborn loud bar reaches full height within 0.15 s', () {
      final history = _history(1);
      // Born exactly on the leading edge at a slot boundary, loud from birth.
      const birthTime = 54 / kMeterSlotsPerSecond;
      final born = computeMeterBars(
        width: 250, height: 30, time: birthTime, progress: 1, level: 1, history: history,
      );
      expect(born.first.x, closeTo(0, 0.01));
      expect(born.first.height, closeTo(kMeterBaseHeight, 0.05));
      // 0.15 s later that same bar has travelled one birth-envelope span
      // (5% of 250 px at 6.2 px * 13.5 slots/s) and stands at full height.
      final grown = computeMeterBars(
        width: 250, height: 30, time: birthTime + 0.15, progress: 1, level: 1, history: history,
      );
      final travelled = 0.15 * kMeterSlot * kMeterSlotsPerSecond;
      // The bar born at x = 0 travelled [travelled] px in 0.15 s.
      final bar = grown.singleWhere((b) => (b.x - travelled).abs() < 0.01);
      expect(bar.height, closeTo(30, 0.01));
    });

    test('the leaving side keeps its long envelope at the new speed', () {
      final history = _history(1);
      final bars = computeMeterBars(
        width: 250, height: 30, time: 54 / kMeterSlotsPerSecond, progress: 1, level: 1, history: history,
      );
      // About 20 px (~half the 16% leaving span) from the trailing edge the
      // loud bar is near half height, not full: the short birth envelope
      // must not leak into the leaving side.
      final leaving = bars.singleWhere((b) => b.x > 228 && b.x < 232);
      expect(leaving.height, inInclusiveRange(15, 19));
      final middle = bars.singleWhere((b) => b.x > 120 && b.x < 130);
      expect(middle.height, greaterThan(29.5));
    });

    test('bars travel from the leading edge at 13.5 slots per second', () {
      expect(kMeterSlotsPerSecond, 13.5);
      final history = _history(0.8);
      const dt = 1 / 60;
      final first = computeMeterBars(
        width: 250, height: 30, time: 5.0, progress: 1, level: 0.8, history: history,
      );
      final second = computeMeterBars(
        width: 250, height: 30, time: 5.0 + dt, progress: 1, level: 0.8, history: history,
      );
      // Every bar present in both frames shifted right by speed * dt.
      // Tolerance, not rounded equality: at 13.5 slots/s the shifted
      // positions land exactly on a two-decimal rounding boundary.
      final shift = kMeterSlot * kMeterSlotsPerSecond * dt;
      var matched = 0;
      for (final bar in first) {
        final moved = bar.x + shift;
        if (second.any((b) => (b.x - moved).abs() < 0.01)) matched++;
      }
      expect(matched, greaterThan(first.length - 3));
    });

    test('ten seconds of constant loud input moves every frame', () {
      final history = DictationMeterHistory();
      const dt = 1 / 60;
      String signature(List<DictationMeterBar> bars) => bars
          .map((b) => '${b.x.toStringAsFixed(2)}/${b.height.toStringAsFixed(2)}')
          .join(',');
      String? previous;
      for (var frame = 0; frame < 600; frame++) {
        final time = frame * dt;
        history.add(time, 0.9);
        final bars = computeMeterBars(
          width: 250,
          height: 30,
          time: time,
          progress: 1,
          level: 0.9,
          history: history,
        );
        final current = signature(bars);
        if (previous != null) {
          expect(current, isNot(equals(previous)), reason: 'frame $frame moved');
        }
        previous = current;
      }
    });

    test('reduced motion draws the present level without travel', () {
      final history = _history(0.5);
      final first = computeMeterBars(
        width: 250, height: 30, time: 0, progress: 1, level: 0.5,
        history: history, reducedMotion: true,
      );
      final later = computeMeterBars(
        width: 250, height: 30, time: 7, progress: 1, level: 0.5,
        history: history, reducedMotion: true,
      );
      expect(first.length, later.length);
      for (var i = 0; i < first.length; i++) {
        expect(first[i].x, later[i].x);
        expect(first[i].height, later[i].height);
      }
      final louder = computeMeterBars(
        width: 250, height: 30, time: 0, progress: 1, level: 1,
        history: history, reducedMotion: true,
      );
      for (var i = 0; i < first.length; i++) {
        expect(first[i].x, louder[i].x);
      }
      expect(
        louder.map((b) => b.height).reduce((a, b) => a > b ? a : b),
        greaterThan(first.map((b) => b.height).reduce((a, b) => a > b ? a : b)),
      );
      // Reduced motion keeps the long envelope on both ends: the leading bar
      // stays a near tick instead of taking the short birth envelope.
      expect(louder.first.height, lessThan(4));
    });

    test('mode progress scales heights and opacity and snaps under reduced motion', () {
      final history = _history(1);
      List<DictationMeterBar> barsAt(double progress, {bool reduced = false}) =>
          computeMeterBars(
            width: 250, height: 30, time: 5, progress: progress, level: 1,
            history: history, reducedMotion: reduced,
          );
      final full = barsAt(1);
      final half = barsAt(0.5);
      final middle = full.indexWhere((b) => b.x > 100 && b.x < 140);
      expect(middle, isNonNegative);
      expect(half[middle].height, closeTo(3 + (full[middle].height - 3) * 0.5, 0.01));
      expect(half[middle].opacity, closeTo(full[middle].opacity * 0.5, 0.01));
      expect(barsAt(0).every((b) => b.opacity == 0), isTrue);
      // Reduced motion snaps the end envelope instead of animating it.
      expect(barsAt(0.4, reduced: true).every((b) => b.opacity == 0), isTrue);
      expect(barsAt(0.6, reduced: true), isNotEmpty);
      expect(barsAt(0.6, reduced: true).every((b) => b.opacity > 0), isTrue);
    });
  });

  group('dictation meter painter', () {
    test('paints the strip into an offscreen canvas', () async {
      final model = DictationMeterModel()
        ..time = 5
        ..history = _history(1);
      final pixels = await _paint(model);
      expect(_maxAlpha(pixels), greaterThan(200));
      // Silence stays a row of small ticks, not a painted block.
      final quiet = DictationMeterModel()
        ..time = 5
        ..history = _history(0);
      final quietPixels = await _paint(quiet);
      expect(_maxAlpha(quietPixels), greaterThan(0));
      expect(_alphaAt(quietPixels, 250, 125, 4), 0);
    });
  });
}
