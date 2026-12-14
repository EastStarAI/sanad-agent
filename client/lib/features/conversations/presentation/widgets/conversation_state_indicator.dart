import 'dart:async';

import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';

/// One conversation's state, as the single visual vocabulary the product uses.
///
/// The sidebar conversation rows established it; the cross-device window shows
/// the same thing at a glance instead of a static chat glyph. Every surface
/// must read this enum — never its own copy of [SessionAttentionVisualState] —
/// so a running conversation pulses, a question asks, and a permission request
/// waits for a decision identically in both places.
enum ConversationVisualState {
  question,
  permission,
  blocked,
  waiting,
  stopping,
  running,
  queued,
  normal,
}

/// Resolves the one visual state for [attention], or [ConversationVisualState.normal]
/// when the session reports none.
///
/// A suspended request is a question only when the Agent is literally asking
/// the user (`system_ask_user`); every other suspended request is a permission
/// decision, which is a different action with a different colour.
ConversationVisualState conversationVisualStateOf(SessionAttentionState? attention) {
  return switch (attention?.visualState) {
    SessionAttentionVisualState.userQuestionOrPermission =>
      attention?.pendingSuspendedRequest?.toolName == 'system_ask_user'
          ? ConversationVisualState.question
          : ConversationVisualState.permission,
    SessionAttentionVisualState.blockedOrFatal => ConversationVisualState.blocked,
    SessionAttentionVisualState.waiting => ConversationVisualState.waiting,
    SessionAttentionVisualState.stopping => ConversationVisualState.stopping,
    SessionAttentionVisualState.runningOrResuming => ConversationVisualState.running,
    SessionAttentionVisualState.queued => ConversationVisualState.queued,
    SessionAttentionVisualState.normal || null => ConversationVisualState.normal,
  };
}

/// The conversation-state visual: one 16px slot holding a 14px icon, or the
/// 8px activity dot while the session runs, or nothing at all when normal.
///
/// The slot is fixed so a row's title does not shift as states change, and the
/// icon size is fixed so the sidebar and the window cannot render the same
/// state at different weights.
class ConversationStateIndicator extends StatelessWidget {
  /// The slot every current surface uses; exposed so a row can size its own
  /// leading gutter to the same box instead of repeating the number.
  static const double defaultSlotSize = 16;

  /// The session's attention snapshot; null when the caller has none. The
  /// indicator renders nothing for a missing snapshot, exactly as it does for a
  /// normal session.
  final SessionAttentionState? attention;

  /// Outer slot. 16 everywhere today; it is a parameter so a denser surface can
  /// shrink the slot without re-implementing the vocabulary.
  final double slotSize;

  /// Icon size inside the slot. 14 matches the sidebar rows.
  final double iconSize;

  /// Keys for the running state. The sidebar already owns
  /// `sidebar_session_busy_indicator`, `sidebar_busy_dot_static` and
  /// `sidebar_busy_dot_animated`; the window keeps its own so a test can tell
  /// which surface it matched.
  final Key? runningKey;
  final Key? staticDotKey;
  final Key? animatedDotKey;

  const ConversationStateIndicator({
    super.key,
    required this.attention,
    this.slotSize = defaultSlotSize,
    this.iconSize = 14,
    this.runningKey = const Key('conversation_state_busy_indicator'),
    this.staticDotKey = const Key('conversation_state_busy_dot_static'),
    this.animatedDotKey = const Key('conversation_state_busy_dot_animated'),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visual = switch (conversationVisualStateOf(attention)) {
      ConversationVisualState.running => SizedBox(
        key: runningKey,
        width: 8,
        height: 8,
        child: _BusyDot(staticDotKey: staticDotKey, animatedDotKey: animatedDotKey),
      ),
      ConversationVisualState.question => Icon(
        Icons.help_outline,
        color: theme.colorScheme.primary,
        size: iconSize,
      ),
      ConversationVisualState.permission => Icon(
        Icons.pending_actions_outlined,
        color: theme.colorScheme.tertiary,
        size: iconSize,
      ),
      ConversationVisualState.blocked => Icon(
        Icons.error_outline,
        color: theme.colorScheme.error,
        size: iconSize,
      ),
      ConversationVisualState.waiting => Icon(
        Icons.schedule_outlined,
        color: theme.colorScheme.tertiary,
        size: iconSize,
      ),
      ConversationVisualState.stopping => Icon(
        Icons.stop_circle_outlined,
        color: theme.colorScheme.error,
        size: iconSize,
      ),
      ConversationVisualState.queued => Icon(
        Icons.queue_outlined,
        color: theme.colorScheme.secondary,
        size: iconSize,
      ),
      ConversationVisualState.normal => const SizedBox.shrink(),
    };

    return SizedBox(
      width: slotSize,
      height: slotSize,
      child: Center(child: visual),
    );
  }
}

/// The activity dot: a pulsing accent dot where continuous motion is allowed,
/// and a static green dot (the platform-safe fallback) where it is not.
class _BusyDot extends StatefulWidget {
  final Key? staticDotKey;
  final Key? animatedDotKey;

  const _BusyDot({this.staticDotKey, this.animatedDotKey});

  @override
  State<_BusyDot> createState() => _BusyDotState();
}

class _BusyDotState extends State<_BusyDot> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (ActivityAnimationPolicy.allowContinuousActivityAnimation) {
      _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1000));
      unawaited(_controller!.repeat(reverse: true));
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ActivityAnimationPolicy.allowContinuousActivityAnimation || _controller == null) {
      return Container(
        key: widget.staticDotKey,
        width: 8,
        height: 8,
        decoration: const BoxDecoration(
          color: Color(0xFF22C55E),
          shape: BoxShape.circle,
        ),
      );
    }

    return FadeTransition(
      key: widget.animatedDotKey,
      opacity: _controller!,
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primary,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5),
              blurRadius: 4,
              spreadRadius: 1,
            ),
          ],
        ),
      ),
    );
  }
}
