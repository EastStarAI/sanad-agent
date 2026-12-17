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
  static const Duration newAgentFollowScrollDuration = Duration(milliseconds: 280);
  static const Curve newAgentFollowScrollCurve = Curves.easeOutCubic;

  /// Maximum logical pixels one continuous follow correction may move.
  ///
  /// Strictly below one text line (owner decision D2's 24 px tolerance) so a
  /// followed growth is never presented as a line jump.
  static const double maxFollowStepPx = 12;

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

  /// Number of direct scroll jumps performed through this helper.
  int get jumpCount => _jumpCount;

  /// Number of bounded per-frame continuous follow corrections.
  int get followFrameCount => _followFrameCount;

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
    return true;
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
  /// The residual is the target; the correction never overshoots and converges
  /// across successive frames while a residual remains, even when the text has
  /// stopped advancing.
  ({bool moved, bool hasResidual}) followTailStep() {
    if (!isFollowingTail || !scrollController.hasClients) {
      return (moved: false, hasResidual: false);
    }
    final position = scrollController.position;
    final residual = position.maxScrollExtent - position.pixels;
    if (residual.abs() <= revealTolerance) {
      return (moved: false, hasResidual: false);
    }
    final step = residual.clamp(-maxFollowStepPx, maxFollowStepPx).toDouble();
    final target = (position.pixels + step)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    jumpToTarget(target);
    _followFrameCount += 1;
    final remaining = (scrollController.position.maxScrollExtent - scrollController.position.pixels).abs();
    return (moved: true, hasResidual: remaining > revealTolerance);
  }

  /// Applies the follow decision after one committed layout growth.
  ///
  /// An eligible row activates at the composer boundary against the actual
  /// revealed geometry; active following then advances only by the bounded
  /// pixel step instead of a direct line reveal.
  bool followLayoutGrowth({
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
    return followTailStep().moved;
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

  Future<void> animateToBottom(double target) {
    return scrollController.animateTo(
      target,
      duration: newAgentFollowScrollDuration,
      curve: newAgentFollowScrollCurve,
    );
  }

  void resetForPass() {
    autoFollowEligible = true;
    isFollowingTail = false;
    generation = 0;
    _jumpCount = 0;
    _followFrameCount = 0;
  }
}
