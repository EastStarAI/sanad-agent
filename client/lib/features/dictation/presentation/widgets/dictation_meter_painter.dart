import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Design values of the travelling meter (composer design `gen.py` bars()): a 30 px strip
/// a 30 px strip of 6.2 px slots travelling at 13.5 slots per second, bars born
/// as 3 px ticks, growing to the strip height through a short 5% birth
/// envelope so the voice shows within about 0.15 s, and shrinking again
/// through the 16% leaving envelope.
const double kMeterSlot = 6.2;
const double kMeterSlotsPerSecond = 13.5;
const double kMeterBaseHeight = 3;
const double kMeterBirthEnvelope = 0.05;
const double kMeterEndEnvelope = 0.16;

double _smooth(double value) {
  final t = value.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// Time-stamped levels for the last few seconds, so a bar carries the voice
/// level from the moment it was born while the ticker moves it across the row.
class DictationMeterHistory {
  static const double maxAgeSeconds = 12;

  final List<double> _times = <double>[];
  final List<double> _levels = <double>[];
  int _start = 0;

  void add(double time, double level) {
    if (_times.isNotEmpty && time < _times.last) clear();
    _times.add(time);
    _levels.add(level.clamp(0.0, 1.0));
    final cutoff = time - maxAgeSeconds;
    while (_start < _times.length && _times[_start] < cutoff) {
      _start++;
    }
    // Compact in batches instead of shifting both lists on every tick.
    if (_start > 64 && _start * 2 >= _times.length) {
      _times.removeRange(0, _start);
      _levels.removeRange(0, _start);
      _start = 0;
    }
  }

  void clear() {
    _times.clear();
    _levels.clear();
    _start = 0;
  }

  /// Level recorded at [time], interpolated between samples; zero before the
  /// history starts so bars are born as resting ticks.
  double levelAt(double time) {
    if (_start >= _times.length || time < _times[_start]) return 0;
    if (time >= _times.last) return _levels.last;
    var low = _start;
    var high = _times.length - 1;
    while (high - low > 1) {
      final mid = (low + high) >> 1;
      if (_times[mid] <= time) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final span = _times[high] - _times[low];
    if (span <= 0) return _levels[low];
    final fraction = (time - _times[low]) / span;
    return _levels[low] + (_levels[high] - _levels[low]) * fraction;
  }
}

/// Shared state the ticker mutates and the painter reads without rebuilding
/// widgets: time drives travel, level only supplies bar heights.
class DictationMeterModel extends ChangeNotifier {
  DictationMeterHistory history = DictationMeterHistory();
  double time = 0;
  double level = 0;
  bool reducedMotion = false;

  void reset() {
    time = 0;
    history.clear();
  }

  void setLevel(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if (clamped == level) return;
    level = clamped;
  }

  void tick(double seconds) {
    time = seconds;
    history.add(seconds, level);
    notifyListeners();
  }

  void repaint() => notifyListeners();
}

/// One drawn bar. [x] is the horizontal centre, matching `gen.py` bars().
/// Fields are mutable so the painter reuses its bar storage every frame.
class DictationMeterBar {
  DictationMeterBar({
    required this.x,
    required this.width,
    required this.height,
    required this.opacity,
  });

  double x;
  double width;
  double height;
  double opacity;
}

/// Fills [out] with the bars of the current frame, reusing existing entries.
void fillMeterBars(
  List<DictationMeterBar> out, {
  required double width,
  required double height,
  required double time,
  required double progress,
  required double level,
  required DictationMeterHistory history,
  bool reducedMotion = false,
}) {
  var count = 0;
  void addBar(double x, double w, double h, double opacity) {
    if (count < out.length) {
      out[count]
        ..x = x
        ..width = w
        ..height = h
        ..opacity = opacity;
      count++;
    } else {
      out.add(DictationMeterBar(x: x, width: w, height: h, opacity: opacity));
      count++;
    }
  }

  if (width > 0 && height > 0) {
    final clampedProgress = progress.clamp(0.0, 1.0);
    final on = reducedMotion
        ? (clampedProgress >= 0.5 ? 1.0 : 0.0)
        : clampedProgress;
    if (on > 0) {
      // The birth side grows fast so a loud bar shows sooner; the leaving
      // side keeps the long envelope. Reduced motion keeps both long.
      final birthSpan =
          width * (reducedMotion ? kMeterEndEnvelope : kMeterBirthEnvelope);
      final endSpan = width * kMeterEndEnvelope;
      double envelope(double x) {
        if (birthSpan <= 0 || endSpan <= 0) return 1;
        return _smooth(x / birthSpan) * _smooth((width - x) / endSpan);
      }

      double barHeight(double amplitude, double env) =>
          kMeterBaseHeight + (height - kMeterBaseHeight) * amplitude * env * on;
      double barWidth(double env) => 1.4 + 1.8 * math.min(1.0, env * 1.6);

      if (reducedMotion) {
        final bars = (width / kMeterSlot).ceil();
        for (var j = 0; j < bars; j++) {
          final x = (j + 0.5) * kMeterSlot;
          if (x > width) break;
          final env = envelope(x);
          addBar(x, barWidth(env), barHeight(level, env), on * (0.25 + 0.75 * env));
        }
      } else {
        final position = time * kMeterSlotsPerSecond;
        final whole = position.floorToDouble();
        final fraction = position - whole;
        final bars = (width / kMeterSlot).ceil() + 2;
        for (var j = 0; j < bars; j++) {
          final x = (j + fraction) * kMeterSlot;
          if (x > width) continue;
          final slot = whole.toInt() - j;
          final env = envelope(x);
          final amplitude =
              slot >= 0 ? history.levelAt(slot / kMeterSlotsPerSecond) : 0.0;
          addBar(x, barWidth(env), barHeight(amplitude, env), on * (0.25 + 0.75 * env));
        }
      }
    }
  }
  if (out.length > count) out.removeRange(count, out.length);
}

/// Convenience allocation of the frame's bars (tests and callers outside paint).
List<DictationMeterBar> computeMeterBars({
  required double width,
  required double height,
  required double time,
  required double progress,
  required double level,
  required DictationMeterHistory history,
  bool reducedMotion = false,
}) {
  final bars = <DictationMeterBar>[];
  fillMeterBars(
    bars,
    width: width,
    height: height,
    time: time,
    progress: progress,
    level: level,
    history: history,
    reducedMotion: reducedMotion,
  );
  return bars;
}

/// Paints the current frame from [model]; repaints are driven by [model]'s
/// [Listenable] notification, never by `setState` or state equality.
class DictationMeterPainter extends CustomPainter {
  DictationMeterPainter({
    required this.model,
    required this.color,
    this.progress = 1.0,
  }) : super(repaint: model);

  final DictationMeterModel model;
  final Color color;

  /// 0..1 progress of the composer's mode change; scales heights and opacity.
  final double progress;

  final List<DictationMeterBar> _bars = <DictationMeterBar>[];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    fillMeterBars(
      _bars,
      width: size.width,
      height: size.height,
      time: model.time,
      progress: progress,
      level: model.level,
      history: model.history,
      reducedMotion: model.reducedMotion,
    );
    final paint = Paint()..style = PaintingStyle.fill;
    final centerY = size.height / 2;
    for (final bar in _bars) {
      if (bar.opacity <= 0) continue;
      paint.color = color.withValues(alpha: bar.opacity);
      final rect = Rect.fromLTWH(
        bar.x - bar.width / 2,
        centerY - bar.height / 2,
        bar.width,
        bar.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(bar.width / 2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(DictationMeterPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.progress != progress ||
      !identical(oldDelegate.model, model);
}
