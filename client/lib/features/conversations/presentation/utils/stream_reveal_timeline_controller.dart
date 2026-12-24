import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';

/// Timeline-side owner of the streamed assistant reveal lifecycle and the
/// continuous pixel follow.
///
/// It keeps the scoped flush matrix (Stop admission per run, current-run
/// errors, same-ID completion, pending navigation), the continuous follow
/// correction guards, and the reactive reduced-motion policy. The widget layer
/// keeps pacing; this owner keeps timeline ownership.
class StreamRevealTimelineController {
  StreamRevealTimelineController({
    required this.scrollController,
    required this.tailFollow,
    required bool Function() isMounted,
    required List<CanonicalEvent> Function() messages,
    required bool Function() activityEligible,
    required String? Function() sessionId,
    required String? Function() composerSessionId,
    required bool Function() readReducedMotion,
    required bool Function() autoFollowEligible,
    required bool Function() isFollowingTail,
    required bool Function() hasTimelineItems,
    required bool Function() canActivateTailFollow,
    required RenderBox? Function() viewportBox,
    required RenderBox? Function() latestEventBox,
    required double Function() visibleContentTopInset,
    required double Function() visibleContentBottomInset,
    required void Function() onActivateAtBoundary,
    required void Function() onChanged,
  }) : _isMounted = isMounted,
       _messages = messages,
       _activityEligible = activityEligible,
       _sessionId = sessionId,
       _composerSessionId = composerSessionId,
       _readReducedMotion = readReducedMotion,
       _autoFollowEligible = autoFollowEligible,
       _isFollowingTail = isFollowingTail,
       _hasTimelineItems = hasTimelineItems,
       _canActivateTailFollow = canActivateTailFollow,
       _viewportBox = viewportBox,
       _latestEventBox = latestEventBox,
       _visibleContentTopInset = visibleContentTopInset,
       _visibleContentBottomInset = visibleContentBottomInset,
       _onActivateAtBoundary = onActivateAtBoundary,
       _onChanged = onChanged;

  final ScrollController scrollController;
  final ConversationTailFollow tailFollow;
  final bool Function() _isMounted;
  final List<CanonicalEvent> Function() _messages;
  final bool Function() _activityEligible;
  final String? Function() _sessionId;
  final String? Function() _composerSessionId;
  final bool Function() _readReducedMotion;
  final bool Function() _autoFollowEligible;
  final bool Function() _isFollowingTail;
  final bool Function() _hasTimelineItems;
  final bool Function() _canActivateTailFollow;
  final RenderBox? Function() _viewportBox;
  final RenderBox? Function() _latestEventBox;
  final double Function() _visibleContentTopInset;
  final double Function() _visibleContentBottomInset;
  final void Function() _onActivateAtBoundary;
  final void Function() _onChanged;

  bool _reducedMotion = false;
  bool _followFrameScheduled = false;
  Duration? _lastCorrectionFrameStamp;
  final Set<String> _bypassedRunKeys = <String>{};

  bool get reducedMotion => _reducedMotion;

  bool isAssistantKind(CanonicalEvent event) =>
      event.kind == EventKind.thinking || event.kind == EventKind.finalAnswer;

  bool isRunningAssistant(CanonicalEvent event) =>
      isAssistantKind(event) && event.status == EventStatus.running;

  String assistantRunKey(CanonicalEvent event) =>
      event.runId ?? event.turnId ?? event.modelStepId ?? event.id;

  bool hasCurrentRunErrorAfter(CanonicalEvent event) {
    final messages = _messages();
    final index = messages.indexWhere((message) => message.id == event.id);
    if (index < 0) return false;
    final key = assistantRunKey(event);
    for (var i = index + 1; i < messages.length; i += 1) {
      final message = messages[i];
      if (message.kind != EventKind.error) continue;
      if (message.runId == null && message.turnId == null) return true;
      if (assistantRunKey(message) == key) return true;
    }
    return false;
  }

  /// Scoped row admission for one assistant row. Non-assistant, non-running,
  /// non-buffered, inactive-timeline, pending-navigation, Stop-admitted, and
  /// current-run-error rows render full canonical text. Reduced motion is a
  /// presentation motion policy handled inside the mounted reveal state, not a
  /// row-admission decision, so toggling it never unmounts paced state.
  bool isAssistantStreamBypassed(CanonicalEvent event) {
    if (!isAssistantKind(event)) return true;
    if (event.status != EventStatus.running) return true;
    final view = event.textView;
    if (view == null || !view.isBuffered) return true;
    if (!_activityEligible()) return true;
    if (_composerSessionId() != _sessionId()) return true;
    if (_bypassedRunKeys.contains(assistantRunKey(event))) return true;
    if (hasCurrentRunErrorAfter(event)) return true;
    return false;
  }

  bool get usesContinuousAssistantFollow {
    if (_reducedMotion || !_activityEligible()) return false;
    for (final message in _messages()) {
      if (!isRunningAssistant(message)) continue;
      final view = message.textView;
      if (view != null && view.isBuffered && !isAssistantStreamBypassed(message)) {
        return true;
      }
    }
    return false;
  }

  /// Admits an immediate flush for every running assistant row on the existing
  /// UI Stop invocation, before transport persistence/RPC is awaited. Admission
  /// is per run; a new run resets it.
  void admitStop() {
    final running = _messages().where(isRunningAssistant).toList(growable: false);
    if (running.isEmpty) return;
    var changed = false;
    for (final event in running) {
      if (_bypassedRunKeys.add(assistantRunKey(event))) changed = true;
    }
    if (changed) _onChanged();
  }

  void clearBypassedRuns() => _bypassedRunKeys.clear();

  void updateReducedMotion({required bool notify}) {
    final next = _readReducedMotion();
    if (next == _reducedMotion) {
      if (notify) _onChanged();
      return;
    }
    _reducedMotion = next;
    if (next) {
      tailFollow.generation++;
      if (_isFollowingTail()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_isMounted() || !_isFollowingTail() || !scrollController.hasClients) return;
          tailFollow.jumpIfDifferent(scrollController.position.maxScrollExtent);
        });
      }
    }
    if (notify) _onChanged();
  }

  /// Schedules the post-frame follow decision after a committed layout change.
  void scheduleFollowAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) => handleStreamedRevealLayout());
  }

  void handleStreamedRevealLayout() {
    if (!_isMounted()) return;
    if (_isFollowingTail()) {
      advanceFollowFrame();
      return;
    }
    if (!_autoFollowEligible()) return;
    if (!_canActivateTailFollow() || !_hasTimelineItems()) return;
    final reachedBoundary = latestContentReachedComposerBoundary();
    if (reachedBoundary == null) {
      activateTailFollowAtBoundary();
      return;
    }
    if (!reachedBoundary) return;
    if (!tailFollow.activateAtBoundary(reachedBoundary: true)) return;
    if (usesContinuousAssistantFollow) {
      advanceFollowFrame();
    } else {
      _onActivateAtBoundary();
    }
  }

  void advanceFollowFrame() {
    if (!_isMounted() || !_isFollowingTail() || !scrollController.hasClients) return;
    // One bounded correction per rendered frame across all triggers (committed
    // layout, activity displayed, and residual rescheduling).
    final stamp = SchedulerBinding.instance.currentFrameTimeStamp;
    if (_lastCorrectionFrameStamp == stamp) return;
    _lastCorrectionFrameStamp = stamp;
    if (_reducedMotion) {
      tailFollow.jumpIfDifferent(scrollController.position.maxScrollExtent);
      return;
    }
    final result = tailFollow.followTailStep(timestamp: stamp);
    if (result.hasResidual && !_followFrameScheduled) {
      _followFrameScheduled = true;
      final generation = tailFollow.generation;
      final session = _sessionId();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _followFrameScheduled = false;
        if (!_isMounted() || generation != tailFollow.generation || _sessionId() != session) {
          return;
        }
        if (!_isFollowingTail()) return;
        advanceFollowFrame();
      });
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  void scrollToBottom({int remainingFrames = 3}) {
    if (!_isMounted() || !_hasTimelineItems()) return;
    final generation = ++tailFollow.generation;
    scheduleBottomSettle(generation, remainingFrames);
  }

  void scheduleBottomSettle(int generation, int remainingFrames) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != tailFollow.generation) return;
      if (!_isMounted() || !scrollController.hasClients) return;
      jumpToBottomNow();
      if (remainingFrames > 1) {
        scheduleBottomSettle(generation, remainingFrames - 1);
      }
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void jumpToBottomNow() => tailFollow.jumpToBottom();

  /// Mounts the row at [targetIndex] by seeking the scroll offset, then lets
  /// its own card listener reveal it.
  ///
  /// The timeline is center-anchored and lazy, so a row far from the viewport
  /// is not built and no jump to one end can reach it. The seek bisects the
  /// scroll extent by index instead: each jump lays the viewport out, and the
  /// built index range says which half still holds the target. It is bounded,
  /// monotonic, and takes the scroll exactly like a user scroll away from the
  /// tail.
  void seekToItemIndex({
    required int targetIndex,
    required int itemCount,
    required bool Function(int index) isItemMounted,
    required ({int min, int max})? Function() builtIndexRange,
    required VoidCallback onMounted,
    int remainingFrames = 12,
  }) {
    if (!_isMounted() || !scrollController.hasClients || itemCount < 2) return;
    if (isItemMounted(targetIndex)) {
      onMounted();
      return;
    }
    tailFollow.releaseFollowForScroll();
    var low = scrollController.position.minScrollExtent;
    var high = scrollController.position.maxScrollExtent;
    if (high - low < 1) return;
    var estimate = (low + (high - low) * targetIndex / (itemCount - 1))
        .clamp(low, high)
        .toDouble();

    void step(int remaining) {
      if (!_isMounted() || !scrollController.hasClients || remaining <= 0) {
        return;
      }
      final position = scrollController.position;
      tailFollow.jumpToTarget(
        estimate.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isMounted() || !scrollController.hasClients) return;
        if (isItemMounted(targetIndex)) {
          onMounted();
          return;
        }
        final range = builtIndexRange();
        if (range == null) return;
        if (targetIndex < range.min) {
          high = estimate;
        } else if (targetIndex > range.max) {
          low = estimate;
        } else {
          // Inside the built range but not at the exact row: nudge forward.
          estimate = (estimate + 40).clamp(low, high).toDouble();
          step(remaining - 1);
          return;
        }
        final next = (low + high) / 2;
        if ((next - estimate).abs() < 0.5) return;
        estimate = next;
        step(remaining - 1);
      });
      SchedulerBinding.instance.scheduleFrame();
    }

    step(remainingFrames);
  }

  /// Scrolls [cardContext] into the visible band above the composer using its
  /// laid-out position and the composer inset the timeline already knows: a
  /// card that fits shows in full; a card taller than the band aligns to its
  /// top. A jump can extend a lazy list or lay a kept-alive card out for the
  /// first time, so the target is recomputed after each committed layout
  /// (bounded frames) until the card is where it belongs.
  void revealCardInView(BuildContext cardContext, {int remainingFrames = 6}) {
    if (!_isMounted() || !cardContext.mounted || !scrollController.hasClients) return;
    // An explicit reveal takes the scroll exactly like a user scroll away:
    // tail follow, its eligibility, and queued frames end, so the next
    // streamed layout cannot pull the card back to the tail.
    tailFollow.releaseFollowForScroll();
    void retry() {
      if (remainingFrames <= 1) return;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => revealCardInView(cardContext, remainingFrames: remainingFrames - 1),
      );
      SchedulerBinding.instance.scheduleFrame();
    }

    final cardBox = cardContext.findRenderObject() as RenderBox?;
    final viewportBox = _viewportBox();
    if (cardBox == null ||
        !cardBox.attached ||
        !cardBox.hasSize ||
        viewportBox == null ||
        !viewportBox.attached ||
        !viewportBox.hasSize) {
      if (remainingFrames > 1) {
        jumpToBottomNow();
        retry();
      }
      return;
    }
    final cardOrigin = cardBox.localToGlobal(Offset.zero);
    if (!cardOrigin.isFinite) {
      // A kept-alive child that has not been laid out for the current scroll
      // offset reports no paint transform; let the list's own jump bring it
      // back into the built range before measuring it.
      jumpToBottomNow();
      retry();
      return;
    }
    final position = scrollController.position;
    final minScrollExtent = position.minScrollExtent;
    final maxScrollExtent = position.maxScrollExtent;
    final pixels = position.pixels;
    final viewportOrigin = viewportBox.localToGlobal(Offset.zero);
    final visibleTop = viewportOrigin.dy + _visibleContentTopInset();
    final visibleBottom =
        viewportOrigin.dy + viewportBox.size.height - _visibleContentBottomInset();
    final cardTop = cardOrigin.dy;
    final cardBottom = cardTop + cardBox.size.height;
    final double rawTarget;
    if (cardBox.size.height > visibleBottom - visibleTop) {
      // A card taller than the room shows its beginning.
      rawTarget = pixels + cardTop - visibleTop;
    } else if (cardBottom > visibleBottom) {
      rawTarget = pixels + cardBottom - visibleBottom;
    } else if (cardTop < visibleTop) {
      rawTarget = pixels + cardTop - visibleTop;
    } else {
      rawTarget = pixels;
    }
    final target = rawTarget.clamp(minScrollExtent, maxScrollExtent).toDouble();
    final moved = tailFollow.jumpIfDifferent(target);
    if (moved || rawTarget > maxScrollExtent + ConversationTailFollow.revealTolerance) retry();
  }

  void activateTailFollowAtBoundary({int remainingFrames = 2}) {
    if (!_isMounted() ||
        !_autoFollowEligible() ||
        _isFollowingTail() ||
        !_canActivateTailFollow() ||
        !_hasTimelineItems()) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isMounted() || !_autoFollowEligible() || _isFollowingTail()) return;
      final reachedBoundary = latestContentReachedComposerBoundary();
      if (reachedBoundary == null && remainingFrames > 1) {
        activateTailFollowAtBoundary(remainingFrames: remainingFrames - 1);
        return;
      }
      if (!tailFollow.activateAtBoundary(reachedBoundary: reachedBoundary == true)) return;
      if (usesContinuousAssistantFollow) {
        advanceFollowFrame();
      } else {
        _onActivateAtBoundary();
      }
    });
  }

  bool? latestContentReachedComposerBoundary() {
    if (!_hasTimelineItems()) return false;
    final viewport = _viewportBox();
    if (viewport == null || !viewport.attached) return null;
    final latestBox = _latestEventBox();
    if (latestBox != null && latestBox.attached) {
      final viewportBottom =
          viewport.localToGlobal(Offset.zero).dy +
          viewport.size.height -
          _visibleContentBottomInset();
      final latestBottom = latestBox.localToGlobal(Offset.zero).dy + latestBox.size.height;
      return tailFollow.reachedComposerBoundary(
        latestContentBottom: latestBottom,
        visibleContentBottom: viewportBottom,
      );
    }
    if (!scrollController.hasClients) return null;
    final position = scrollController.position;
    return position.maxScrollExtent - position.pixels > 0.5;
  }
}
