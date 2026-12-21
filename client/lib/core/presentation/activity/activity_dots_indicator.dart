import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/activity/activity_pulse_clock.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

/// Three-dot activity indicator for live conversation surfaces.
///
/// A ring spinner has to rotate continuously to read as motion, which costs a
/// frame on every vsync for as long as it is mounted. Three dots that light in
/// sequence are a familiar "working" signal that reads as motion in a handful
/// of discrete steps, so they run on [ActivityPulseClock] instead of an
/// animation controller and never schedule a frame between steps.
///
/// Footprint for the standalone conversation activity indicator. Kept in one
/// constant so the size can be reviewed in one place.
const double kActivityDotsStatusSize = 20;

/// Footprint for dots that share a row whose leading icon is 14 px (running
/// tools, thinking rows, compaction). A larger box would make the row jump
/// when the indicator appears beside its neighbours.
const double kActivityDotsInlineSize = 14;

/// The widget fills whatever box its caller gives it; in that box the three
/// dots keep a visible gap between them.
class ActivityDotsIndicator extends StatelessWidget {
  const ActivityDotsIndicator({
    super.key,
    this.color,
    this.semanticsLabel,
  });

  final Color? color;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final resolvedColor = color ?? Theme.of(context).colorScheme.primary;
    final animate =
        ActivityAnimationPolicy.allowContinuousActivityAnimation && ActivityPulseClock.motionAllowed(context);
    final label = semanticsLabel ?? 'Loading';
    if (!animate) {
      return Semantics(
        label: label,
        child: CustomPaint(painter: _DotsPainter(color: resolvedColor)),
      );
    }
    return _AnimatedDots(color: resolvedColor, semanticsLabel: label);
  }
}

class _AnimatedDots extends StatefulWidget {
  const _AnimatedDots({required this.color, required this.semanticsLabel});

  final Color color;
  final String semanticsLabel;

  @override
  State<_AnimatedDots> createState() => _AnimatedDotsState();
}

class _AnimatedDotsState extends State<_AnimatedDots> {
  bool _attached = false;
  late _DotsPainter _painter;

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
  void didUpdateWidget(covariant _AnimatedDots oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color) {
      _painter = _buildPainter();
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  /// A widget on a route another route covers must not keep the shared clock
  /// alive for a surface nobody can see.
  void _syncAttachment() {
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled == _attached) return;
    if (enabled) {
      ActivityPulseClock.instance.retain();
      _attached = true;
    } else {
      _detach();
    }
  }

  void _detach() {
    if (!_attached) return;
    ActivityPulseClock.instance.release();
    _attached = false;
  }

  _DotsPainter _buildPainter() => _DotsPainter(
    color: widget.color,
    clock: ActivityPulseClock.instance.steps,
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.semanticsLabel,
      child: RepaintBoundary(
        // The painter listens to the shared clock itself, so a step repaints
        // this small layer without rebuilding or relayouting any widget.
        child: CustomPaint(painter: _painter),
      ),
    );
  }
}

class _DotsPainter extends CustomPainter {
  _DotsPainter({required this.color, this.clock}) : super(repaint: clock);

  final Color color;

  /// Null when the indicator must stay static (Reduce Motion or a test
  /// override that disables continuous motion).
  final ValueListenable<int>? clock;

  /// Gap between two dots as a fraction of the available width.
  static const double _gapFraction = 0.11;

  /// Steps in one pulse wave. Each dot takes [_stepsPerDot] steps, so a wave
  /// travels from the first dot to the last and repeats every eighteen steps
  /// (1.125 s at the shared sixteen steps per second).
  static const int _cycleSteps = 18;
  static const int _stepsPerDot = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final gap = size.width * _gapFraction;
    final diameter = (size.width - gap * 2) / 3;
    final radius = diameter / 2;
    if (radius <= 0) return;
    final centerY = size.height / 2;
    final step = clock;

    for (var i = 0; i < 3; i++) {
      final centerX = radius + i * (diameter + gap);
      final center = Offset(centerX, centerY);
      final double luminance;
      double pulse = 0;
      if (step == null) {
        luminance = 0.55;
      } else {
        // Subtracting the dot's share of the cycle makes the wave travel from
        // the first dot to the last instead of the other way round.
        final local = (((step.value - i * _stepsPerDot) % _cycleSteps) + _cycleSteps) % _cycleSteps;
        pulse = 0.5 - 0.5 * math.cos(local / _cycleSteps * 2 * math.pi);
        luminance = 0.28 + 0.72 * pulse;
      }
      canvas.drawCircle(
        center,
        radius,
        Paint()..color = color.withValues(alpha: luminance),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DotsPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.clock != clock;
  }
}
