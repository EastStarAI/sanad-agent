import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shared tail-follow rule and direct scroll mechanics for the conversation
/// timeline.
///
/// Both the live `BrainActivityView` and the standalone Markdown benchmark host
/// use this owner so follow eligibility, boundary activation, minimal reveal
/// targets, and jump counting stay identical.
class ConversationTailFollow {
  ConversationTailFollow(this.scrollController);

  static const double bottomFollowThreshold = 1;
  static const double edgeTolerance = 0.5;
  static const double revealTolerance = 0.5;

  /// Distance-scaled new-agent follow animation rate. The 280 ms reference
  /// lands at 280 logical px; shorter rows finish sooner and taller rows get
  /// proportionally more time, bounded by the min/max durations below.
  static const double followAnimationPixelsPerSecond = 1000;
  static const Duration minNewAgentFollowScrollDuration = Duration(milliseconds: 120);
  static const Duration maxNewAgentFollowScrollDuration = Duration(milliseconds: 900);
  static const Curve newAgentFollowScrollCurve = Curves.easeOutCubic;

  /// Maximum logical pixels one continuous follow correction may move.
  ///
  /// Strictly below one text line (owner decision D2's 24 px tolerance) so a
  /// followed growth is never presented as a line jump.
  static const double maxFollowStepPx = 12;

  /// Time constant of the tail-growth velocity estimator.
  ///
  /// Ordinary streaming grows in discrete line-height steps. A longer time
  /// constant spreads each measured line step into a nearly uniform velocity
  /// instead of a velocity burst followed by a stall.
  static const Duration followGrowthSmoothingTimeConstant = Duration(milliseconds: 1500);

  /// Bounded proportional correction gain toward the remaining residual.
  /// Kept low enough that a single line wrap does not turn into a multi-pixel
  /// jump; convergence still finishes well within the follow bound after text
  /// stops.
  static const double followResidualProportionalGainPerSecond = 2.5;

  /// Nominal frame interval used only when callers do not provide timestamps,
  /// and the cap on any single elapsed correction interval.
  static const Duration nominalFollowFrameInterval = Duration(milliseconds: 16);
  static const Duration maxFollowFrameDt = Duration(milliseconds: 50);

  /// Manual-return tolerance: a genuine manual release this close to the tail
  /// still rearms follow. Opening, keyboard resize, and explicit latest keep
  /// their exact `bottomFollowThreshold` checks.
  static const double manualReturnTolerancePx = 24;

  final ScrollController scrollController;

  bool autoFollowEligible = false;
  bool isFollowingTail = false;
  int generation = 0;
  int _jumpCount = 0;
  int _followFrameCount = 0;
  double _smoothedTailGrowthPxPerSecond = 0;
  double? _lastTailExtentPx;
  Duration? _lastFollowTimestamp;
  Duration _syntheticTimestamp = Duration.zero;

  /// Number of direct scroll jumps performed through this helper.
  int get jumpCount => _jumpCount;

  /// Number of bounded per-frame continuous follow corrections.
  int get followFrameCount => _followFrameCount;

  /// Current smoothed tail growth velocity in logical pixels per second.
  double get smoothedTailGrowthPxPerSecond => _smoothedTailGrowthPxPerSecond;

  bool get isAtBottom {
    if (!scrollController.hasClients) return true;
    final position = scrollController.position;
    return position.maxScrollExtent - position.pixels <= bottomFollowThreshold;
  }

  bool reachedComposerBoundary({
    required double latestContentBottom,
    required double visibleContentBottom,
  }) {
    return latestContentBottom >= visibleContentBottom - edgeTolerance;
  }

  /// Activates active tail follow only when eligible content has reached the
  /// composer boundary.
  bool activateAtBoundary({required bool reachedBoundary}) {
    if (!autoFollowEligible || isFollowingTail || !reachedBoundary) return false;
    isFollowingTail = true;
    _resetFollowMotion(
      tailExtent: scrollController.hasClients ? scrollController.position.maxScrollExtent : null,
    );
    return true;
  }

  void _resetFollowMotion({double? tailExtent}) {
    _smoothedTailGrowthPxPerSecond = 0;
    _lastTailExtentPx = tailExtent;
    _lastFollowTimestamp = null;
  }

  /// Computes the minimum direct reveal target for a followed row, or null when
  /// no scroll change is needed.
  double? revealTarget({
    required double eventBottom,
    required double visibleBottom,
  }) {
    if (!scrollController.hasClients) return null;
    final position = scrollController.position;
    final target = (position.pixels + eventBottom - visibleBottom).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final resolved = target.toDouble();
    if ((resolved - position.pixels).abs() <= revealTolerance) return null;
    return resolved;
  }

  /// Applies the view's minimal reveal rule to a laid-out row.
  bool revealEvent({
    required double eventTop,
    required double eventBottom,
    required double visibleTop,
    required double visibleBottom,
    bool probedForLayout = false,
  }) {
    final fullyVisible =
        eventTop >= visibleTop - edgeTolerance && eventBottom <= visibleBottom + edgeTolerance;
    if (fullyVisible && !probedForLayout) return false;
    if (eventBottom <= visibleBottom + edgeTolerance && !probedForLayout) return false;

    final target = revealTarget(
      eventBottom: eventBottom,
      visibleBottom: visibleBottom,
    );
    if (target == null) return false;
    jumpToTarget(target);
    return true;
  }

  /// Reproduces the in-place streamed-growth follow decision: an eligible row
  /// activates at the composer boundary, then only the minimum reveal jump is
  /// applied when its bottom crosses behind the composer.
  bool followStreamedUpdate({
    required double eventTop,
    required double eventBottom,
    required double visibleTop,
    required double visibleBottom,
  }) {
    if (!isFollowingTail) {
      final reachedBoundary = reachedComposerBoundary(
        latestContentBottom: eventBottom,
        visibleContentBottom: visibleBottom,
      );
      if (!activateAtBoundary(reachedBoundary: reachedBoundary)) return false;
    }
    return revealEvent(
      eventTop: eventTop,
      eventBottom: eventBottom,
      visibleTop: visibleTop,
      visibleBottom: visibleBottom,
    );
  }

  /// Distance from the viewport's bottom edge to the tail extent.
  double tailDistance() {
    if (!scrollController.hasClients) return 0;
    final position = scrollController.position;
    return (position.maxScrollExtent - position.pixels).abs();
  }

  /// Whether a genuine manual release counts as returned to the tail.
  bool isWithinManualReturnTolerance() => tailDistance() <= manualReturnTolerancePx;

  /// Advances at most one bounded logical-pixel step toward the tail extent.
  ///
  /// The step combines a time-based smoothed tail-growth velocity with a
  /// bounded proportional residual correction, never overshoots, and keeps
  /// converging while a residual remains after the text stops advancing.
  /// Callers pass the frame [timestamp]; omitting it uses one nominal 60 Hz
  /// frame for direct test calls.
  ({bool moved, bool hasResidual}) followTailStep({Duration? timestamp}) {
    if (!isFollowingTail || !scrollController.hasClients) {
      return (moved: false, hasResidual: false);
    }
    final position = scrollController.position;
    final now = timestamp ?? (_syntheticTimestamp += nominalFollowFrameInterval);
    final previousTimestamp = _lastFollowTimestamp;
    var dt = previousTimestamp == null ? nominalFollowFrameInterval : now - previousTimestamp;
    if (dt.isNegative) dt = Duration.zero;
    if (dt > maxFollowFrameDt) dt = maxFollowFrameDt;
    final residual = position.maxScrollExtent - position.pixels;
    if (dt == Duration.zero) {
      return (moved: false, hasResidual: residual.abs() > revealTolerance);
    }
    _lastFollowTimestamp = now;

    final tailExtent = position.maxScrollExtent;
    final previousExtent = _lastTailExtentPx;
    _lastTailExtentPx = tailExtent;
    final growthPx = previousExtent == null ? 0.0 : math.max(0.0, tailExtent - previousExtent);
    final dtSeconds = dt.inMicroseconds / Duration.microsecondsPerSecond;
    if (dtSeconds > 0) {
      final instantaneousGrowthPxPerSecond = growthPx / dtSeconds;
      final tauSeconds =
          followGrowthSmoothingTimeConstant.inMicroseconds / Duration.microsecondsPerSecond;
      final alpha = tauSeconds <= 0 ? 1.0 : 1 - math.exp(-dtSeconds / tauSeconds);
      _smoothedTailGrowthPxPerSecond +=
          (instantaneousGrowthPxPerSecond - _smoothedTailGrowthPxPerSecond) * alpha;
    }
    if (residual.abs() <= revealTolerance) {
      return (moved: false, hasResidual: false);
    }

    final desiredVelocityPxPerSecond =
        _smoothedTailGrowthPxPerSecond + followResidualProportionalGainPerSecond * residual;
    final desiredStep = desiredVelocityPxPerSecond * dtSeconds;
    final step = residual >= 0
        ? desiredStep.clamp(0.0, math.min(residual, maxFollowStepPx)).toDouble()
        : desiredStep.clamp(math.max(residual, -maxFollowStepPx), 0.0).toDouble();
    if (step.abs() <= 0.0001) {
      return (moved: false, hasResidual: true);
    }
    final target = (position.pixels + step)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    jumpToTarget(target);
    _followFrameCount += 1;
    final remaining =
        (scrollController.position.maxScrollExtent - scrollController.position.pixels).abs();
    return (moved: true, hasResidual: remaining > revealTolerance);
  }

  /// Applies the follow decision after one committed layout growth.
  ///
  /// An eligible row activates at the composer boundary against the actual
  /// revealed geometry; active following then advances only by the bounded
  /// velocity-tracking pixel step instead of a direct line reveal.
  bool followLayoutGrowth({
    required double eventTop,
    required double eventBottom,
    required double visibleTop,
    required double visibleBottom,
    Duration? timestamp,
  }) {
    if (!isFollowingTail) {
      final reachedBoundary = reachedComposerBoundary(
        latestContentBottom: eventBottom,
        visibleContentBottom: visibleBottom,
      );
      if (!activateAtBoundary(reachedBoundary: reachedBoundary)) return false;
    }
    return followTailStep(timestamp: timestamp).moved;
  }

  void jumpToTarget(double target) {
    if (!scrollController.hasClients) return;
    scrollController.jumpTo(target);
    _jumpCount++;
  }

  bool jumpIfDifferent(double target, {double tolerance = revealTolerance}) {
    if (!scrollController.hasClients) return false;
    if ((target - scrollController.offset).abs() <= tolerance) return false;
    jumpToTarget(target);
    return true;
  }

  void jumpToBottom() {
    if (!scrollController.hasClients) return;
    jumpToTarget(scrollController.position.maxScrollExtent);
  }

  /// Distance-scaled duration for the structurally new-agent follow animation.
  Duration newAgentFollowScrollDurationFor(double distancePx) {
    final micros = (distancePx.abs() /
            followAnimationPixelsPerSecond *
            Duration.microsecondsPerSecond)
        .round();
    final scaled = Duration(microseconds: micros);
    if (scaled < minNewAgentFollowScrollDuration) return minNewAgentFollowScrollDuration;
    if (scaled > maxNewAgentFollowScrollDuration) return maxNewAgentFollowScrollDuration;
    return scaled;
  }

  Future<void> animateToBottom(double target) {
    final distancePx =
        scrollController.hasClients ? (target - scrollController.offset).abs() : 0.0;
    return scrollController.animateTo(
      target,
      duration: newAgentFollowScrollDurationFor(distancePx),
      curve: newAgentFollowScrollCurve,
    );
  }

  void resetForPass() {
    autoFollowEligible = true;
    isFollowingTail = false;
    generation = 0;
    _jumpCount = 0;
    _followFrameCount = 0;
    _syntheticTimestamp = Duration.zero;
    _resetFollowMotion();
  }
}
