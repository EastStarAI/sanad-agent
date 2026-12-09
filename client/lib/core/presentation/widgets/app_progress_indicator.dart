import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/activity/shared_clock.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

/// A project-wide unified progress indicator.
///
/// A determinate [value] keeps the standard [CircularProgressIndicator], which
/// runs no controller. An indeterminate indicator would otherwise loop an
/// `AnimationController` for as long as it is mounted, and on iOS Material
/// hands that job to [CupertinoActivityIndicator], which repeats its own
/// controller; either way the engine produces a frame on every vsync for as
/// long as a conversation runs. So an indeterminate indicator instead rotates
/// on [SharedClock.spinner]: same visual language, about thirty steps per
/// second, and no controller at all.
///
/// Where continuous motion is not permitted (Windows, which spikes the raster
/// threads), the indicator renders a static ring with identical geometry and
/// instantiates no timer.
class AppProgressIndicator extends StatelessWidget {
  final double? value;
  final Color? backgroundColor;
  final Color? color;
  final Animation<Color?>? valueColor;
  final double strokeWidth;
  final double strokeAlign;
  final StrokeCap? strokeCap;
  final String? semanticsLabel;
  final String? semanticsValue;

  /// Keeps the platform's own spinner for a short, blocking wait the user is
  /// staring at (sending a message, stopping a reply). Everything else uses the
  /// capped ring: a conversation-level indicator must never hold the engine at
  /// the display refresh rate for minutes.
  final bool continuous;

  const AppProgressIndicator({
    super.key,
    this.value,
    this.backgroundColor,
    this.color,
    this.valueColor,
    this.strokeWidth = 4.0,
    this.strokeAlign = 0.0,
    this.strokeCap,
    this.semanticsLabel,
    this.semanticsValue,
    this.continuous = false,
  });

  /// Steps per full rotation of the capped spinner.
  static const int rotationSteps = 40;

  @override
  Widget build(BuildContext context) {
    if (value != null) {
      return CircularProgressIndicator(
        value: value,
        backgroundColor: backgroundColor,
        color: color,
        valueColor: valueColor,
        strokeWidth: strokeWidth,
        strokeAlign: strokeAlign,
        strokeCap: strokeCap,
        semanticsLabel: semanticsLabel,
        semanticsValue: semanticsValue,
      );
    }

    final theme = Theme.of(context);
    final indicatorTheme = ProgressIndicatorTheme.of(context);
    final resolvedColor = color ?? valueColor?.value ?? indicatorTheme.color ?? theme.colorScheme.primary;
    final resolvedBg = backgroundColor ?? indicatorTheme.circularTrackColor;
    final resolvedCap = strokeCap ?? StrokeCap.round;
    if (continuous && ActivityAnimationPolicy.allowContinuousActivityAnimation) {
      return CircularProgressIndicator(
        backgroundColor: backgroundColor,
        color: color,
        valueColor: valueColor,
        strokeWidth: strokeWidth,
        strokeAlign: strokeAlign,
        strokeCap: strokeCap,
        semanticsLabel: semanticsLabel,
        semanticsValue: semanticsValue,
      );
    }

    if (!ActivityAnimationPolicy.allowContinuousActivityAnimation || !SharedClock.motionAllowed(context)) {
      return Semantics(
        label: semanticsLabel ?? 'Loading',
        value: semanticsValue,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 36.0, minHeight: 36.0),
          child: CustomPaint(
            painter: _StaticCircularProgressPainter(
              color: resolvedColor,
              backgroundColor: resolvedBg,
              strokeWidth: strokeWidth,
              strokeCap: resolvedCap,
            ),
          ),
        ),
      );
    }

    return _CappedSpinnerRing(
      color: resolvedColor,
      backgroundColor: resolvedBg,
      strokeWidth: strokeWidth,
      strokeCap: resolvedCap,
      semanticsLabel: semanticsLabel,
      semanticsValue: semanticsValue,
    );
  }
}

/// An indeterminate ring that rotates on a shared thirty-step-per-second clock
/// instead of an animation controller, so a running conversation never pins the
/// engine at the display refresh rate.
class _CappedSpinnerRing extends StatefulWidget {
  const _CappedSpinnerRing({
    required this.color,
    required this.backgroundColor,
    required this.strokeWidth,
    required this.strokeCap,
    this.semanticsLabel,
    this.semanticsValue,
  });

  final Color color;
  final Color? backgroundColor;
  final double strokeWidth;
  final StrokeCap strokeCap;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  State<_CappedSpinnerRing> createState() => _CappedSpinnerRingState();
}

class _CappedSpinnerRingState extends State<_CappedSpinnerRing> {
  late _SpinnerArcPainter _painter;
  bool _attached = false;

  @override
  void initState() {
    super.initState();
    _painter = _buildPainter();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAttachment();
  }

  @override
  void didUpdateWidget(covariant _CappedSpinnerRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color ||
        oldWidget.backgroundColor != widget.backgroundColor ||
        oldWidget.strokeWidth != widget.strokeWidth ||
        oldWidget.strokeCap != widget.strokeCap) {
      _painter = _buildPainter();
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  /// Keeps the ring on the shared clock only while it can actually be seen:
  /// `TickerMode` turns off for a route that another route obscures, and Reduce
  /// Motion asks for no motion at all.
  void _syncAttachment() {
    final enabled = TickerMode.valuesOf(context).enabled && SharedClock.motionAllowed(context);
    if (enabled == _attached) return;
    if (enabled) {
      SharedClock.spinner.retain();
      _attached = true;
    } else {
      _detach();
    }
  }

  void _detach() {
    if (!_attached) return;
    SharedClock.spinner.release();
    _attached = false;
  }

  _SpinnerArcPainter _buildPainter() => _SpinnerArcPainter(
    color: widget.color,
    backgroundColor: widget.backgroundColor,
    strokeWidth: widget.strokeWidth,
    strokeCap: widget.strokeCap,
    clock: SharedClock.spinner.steps,
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.semanticsLabel ?? 'Loading',
      value: widget.semanticsValue,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 36.0, minHeight: 36.0),
        child: RepaintBoundary(
          // The painter listens to the shared clock itself, so a tick repaints
          // this layer without rebuilding or relayouting the widget tree.
          child: CustomPaint(painter: _painter),
        ),
      ),
    );
  }
}

class _SpinnerArcPainter extends CustomPainter {
  final Color color;
  final Color? backgroundColor;
  final double strokeWidth;
  final StrokeCap strokeCap;

  /// Current rotation step. The painter repaints when the clock advances, and
  /// reads the step during `paint` instead of rebuilding the widget above it.
  final ValueListenable<int> clock;

  _SpinnerArcPainter({
    required this.color,
    required this.backgroundColor,
    required this.strokeWidth,
    required this.strokeCap,
    required this.clock,
  }) : super(repaint: clock);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;

    if (backgroundColor != null && backgroundColor != Colors.transparent) {
      final trackPaint = Paint()
        ..color = backgroundColor!
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
      canvas.drawCircle(center, radius, trackPaint);
    }

    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = strokeCap;
    final turns = (clock.value % AppProgressIndicator.rotationSteps) / AppProgressIndicator.rotationSteps;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(turns * 2 * math.pi);
    canvas.translate(-center.dx, -center.dy);
    // Three quarters of the ring, like an indeterminate Material spinner.
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 1.5,
      false,
      arcPaint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SpinnerArcPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.strokeCap != strokeCap ||
        oldDelegate.clock != clock;
  }
}

class _StaticCircularProgressPainter extends CustomPainter {
  final Color color;
  final Color? backgroundColor;
  final double strokeWidth;
  final StrokeCap strokeCap;

  const _StaticCircularProgressPainter({
    required this.color,
    this.backgroundColor,
    required this.strokeWidth,
    required this.strokeCap,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;

    if (backgroundColor != null && backgroundColor != Colors.transparent) {
      final bgPaint = Paint()
        ..color = backgroundColor!
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
      canvas.drawCircle(center, radius, bgPaint);
    }

    final fgPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = strokeCap;

    // Draw a static complete 360-degree ring representing the progress indicator without motion
    canvas.drawCircle(center, radius, fgPaint);
  }

  @override
  bool shouldRepaint(covariant _StaticCircularProgressPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.strokeCap != strokeCap;
  }
}
