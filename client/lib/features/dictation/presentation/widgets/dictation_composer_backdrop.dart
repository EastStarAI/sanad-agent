/// The dictation meter, drawn inside the composer's bottom action row.
///
/// While the user speaks, the level scrolls across the row: the newest sample
/// enters on the leading edge and older samples slide away, and each bar grows
/// from the center like an equalizer. That is the shape people read as
/// "I am being recorded".
///
/// It used to be painted across the whole composer card as a backdrop; the row
/// now hosts it, so the only adaptations are a bounded height, the direction of
/// travel, and an opacity that survives being drawn beside buttons instead of
/// under text. The samples, smoothing, grow-in, floor, painter, and bar geometry
/// are unchanged.
///
/// Bars are drawn, not laid out: one [CustomPaint] keeps the cost flat whatever
/// the row width is, and the ticker only runs while a session is listening —
/// an always-on ticker would repaint at 60 fps when idle and make
/// `pumpAndSettle` in widget tests spin forever.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';

class DictationComposerBackdrop extends StatefulWidget {
  const DictationComposerBackdrop({super.key});

  /// Bars across the row. Enough to read as a waveform at desktop width without
  /// becoming noise on a narrow mobile composer.
  static const int barCount = 64;

  /// Height of the strip inside the row.
  ///
  /// The row's controls are 32 px tall; the strip stays shorter so it reads as a
  /// meter between two buttons rather than a third control.
  static const double height = 24;

  @override
  State<DictationComposerBackdrop> createState() =>
      _DictationComposerBackdropState();
}

class _DictationComposerBackdropState extends State<DictationComposerBackdrop> {
  /// Diagnostics, summary only: per-frame logging would flood the log during a
  /// normal sentence, so the session reports its totals when it stops and a
  /// single line when visibility flips.
  static final _logger = Logger('DictationMeter');
  int _shiftCount = 0;
  double _maxSample = 0;

  /// Newest sample last; the painter reads it left-to-right.
  ///
  /// Held in a notifier instead of State fields because the cubit emits while
  /// the composer is building, and a `setState` from that listener throws
  /// "setState() called during build" and is dropped — which is exactly how the
  /// meter stayed empty. A notifier can be written at any phase.
  final ValueNotifier<List<double>> _samples = ValueNotifier<List<double>>(
    List<double>.filled(DictationComposerBackdrop.barCount, 0),
  );

  /// The daemon streams the level many times per second, and every event moves
  /// the meter by one bar. A Ticker used to drive this, but it never fired a
  /// single tick in the desktop runtime even while reported active and unmuted,
  /// which left the meter frozen at zero; the level events are the real clock.
  static const Duration _minShift = Duration(milliseconds: 40);
  DateTime? _lastShiftAt;
  bool _lastVisible = false;

  /// Level below which a frame is drawn as a resting tick.
  ///
  /// The bar curve is generous (`sqrt`) and the microphone picks up room noise,
  /// so without a floor a breath reads as a loud word. The transcribed audio is
  /// untouched: this only decides how much of it is drawn.
  static const double _displayFloor = 0.12;

  /// How many shifts the strip takes to reach full height after a session
  /// starts, so it rises instead of appearing at full size.
  static const int _growShifts = 8;

  @override
  void dispose() {
    _samples.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Proves the log pipeline is live before anyone speaks: a missing mount line
    // means the widget is not built at all, not that the bars are invisible.
    _logger.info('meter mounted');
  }

  /// Shifts one bar per level event, dropping bursts that arrive closer than
  /// [_minShift] so a chatty stream cannot scroll the history away instantly.
  void _pushLevel(double level) {
    final now = DateTime.now();
    final last = _lastShiftAt;
    if (last != null && now.difference(last) < _minShift) return;
    _lastShiftAt = now;
    // Grow in: the first shifts of a session scale up, so the strip rises into
    // place instead of popping at full height.
    final growIn = (_shiftCount / _growShifts).clamp(0.0, 1.0);
    final gated = level < _displayFloor ? 0.0 : level;
    final next = List<double>.of(_samples.value)..removeAt(0);
    next.add(gated * growIn);
    _deliver(next);
    _shiftCount++;
    if (gated > _maxSample) _maxSample = gated;
  }

  void _resetSamples() {
    if (_shiftCount > 0) {
      _logger.info(
        'meter session: shifts=$_shiftCount max=${_maxSample.toStringAsFixed(3)}',
      );
    }
    _lastShiftAt = null;
    _shiftCount = 0;
    _maxSample = 0;
    _deliver(List<double>.filled(DictationComposerBackdrop.barCount, 0));
  }

  /// Delivers a new frame of samples.
  ///
  /// The cubit emits from inside the composer's build, and notifying a
  /// [ValueListenableBuilder] there calls `setState` during build — the exact
  /// throw that kept this meter blank. During build/layout the frame is
  /// deferred to the end of the frame instead.
  void _deliver(List<double> next) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _samples.value = next;
      });
      return;
    }
    _samples.value = next;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return BlocConsumer<DictationCubit, DictationState>(
      listenWhen: (previous, current) =>
          previous.status != current.status ||
          previous.isActive != current.isActive ||
          previous.level != current.level,
      listener: (context, state) {
        if (state.isRecording) {
          _pushLevel(state.level);
        } else if (_lastShiftAt != null) {
          _resetSamples();
        }
      },
      buildWhen: (previous, current) =>
          previous.status != current.status || previous.isActive != current.isActive,
      builder: (context, state) {
        final visible = state.isRecording;
        if (visible != _lastVisible) {
          _lastVisible = visible;
          // A disabled TickerMode silences the ticker without any error, so it
          // is logged next to visibility: muted ticks look exactly like a broken
          // meter.
          _logger.info(
            'meter visible=$visible tickerMode=${TickerMode.valuesOf(context).enabled}',
          );
        }
        if (!visible) return const SizedBox.shrink();
        final loading = state.status == DictationStatus.preparing;
        // The newest sample enters on the leading edge: left in LTR, right in
        // RTL. Mirroring the strip keeps the direction of travel correct without
        // a second painter. The loading mark sits in the recording surface
        // until the recognizer reports ready.
        return IgnorePointer(
          child: SizedBox(
            height: DictationComposerBackdrop.height,
            child: Row(
              children: [
                if (loading) ...[
                  SizedBox(
                    key: const Key('dictation_loading_mark'),
                    width: 12,
                    height: 12,
                    child: AppProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Transform.flip(
                    flipX: Directionality.of(context) == TextDirection.rtl,
                    child: ValueListenableBuilder<List<double>>(
                      valueListenable: _samples,
                      builder: (context, samples, _) => CustomPaint(
                        key: const Key('dictation_row_meter'),
                        painter: DictationMeterPainter(
                          samples: samples,
                          color: colors.primary,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Paints the rolling meter. Public so a unit test can draw it into an offscreen
/// canvas and assert pixels without booting a whole composer.
class DictationMeterPainter extends CustomPainter {
  DictationMeterPainter({required this.samples, required this.color});

  final List<double> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.width <= 0) return;
    final count = samples.length;
    final slot = size.width / count;
    // Rounded 4 px ticks with a real gap — the shape audio apps already use
    // (audio_play_or_record draws its bars the same way: strokeWidth = barWidth,
    // StrokeCap.round).
    final barWidth = math.min(4.0, slot * 0.55);
    final centerY = size.height / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = barWidth;

    // No flat baseline: silence is drawn as the same row of small ticks, so the
    // meter reads as one continuous strip instead of a line that turns into
    // dots when someone speaks.
    for (var i = 0; i < count; i++) {
      // sqrt gives quiet speech visible movement without a loud word clipping.
      final amplitude = math.sqrt(samples[i].clamp(0.0, 1.0));
      final halfHeight = math.max(1.6, amplitude * size.height * 0.45);
      final x = i * slot + slot / 2;
      final freshness = 0.35 + 0.65 * (i / (count - 1));
      // The strip used to sit under the composer text as a backdrop, where 5–15%
      // opacity was the point. In the row it sits beside 32 px buttons, so the
      // same ramp starts higher to stay visible; the shape and the fade toward
      // older samples are unchanged.
      paint.color = color.withValues(alpha: 0.35 + 0.45 * freshness);
      canvas.drawLine(
        Offset(x, centerY - halfHeight),
        Offset(x, centerY + halfHeight),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(DictationMeterPainter oldDelegate) =>
      oldDelegate.color != color || !_sameSamples(oldDelegate.samples, samples);

  bool _sameSamples(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
