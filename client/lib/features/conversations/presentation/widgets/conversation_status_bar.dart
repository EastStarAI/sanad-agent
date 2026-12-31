import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';

/// Whether the status strip is shown for the current session state.
bool composerStatusBarVisible({
  required bool activityEligible,
  required Widget? waitingIndicator,
  required int attachmentCount,
}) => activityEligible || waitingIndicator != null || attachmentCount > 1;

/// One owner for the status bar and composer dock.
///
/// While the bar is shown the composer squares its top corners and the bar
/// spans the same frame, so both read as one continuous outline (`b4`).
class ComposerDock extends StatelessWidget {
  const ComposerDock({
    super.key,
    required this.clock,
    required this.messages,
    required this.activityEligible,
    required this.executionSnapshot,
    required this.composerBuilder,
    this.waitingIndicator,
    this.waitingCount,
    this.showComposerBlur = true,
  });

  final ValueListenable<DateTime> clock;
  final List<CanonicalEvent> messages;
  final bool activityEligible;
  final SessionExecutionSnapshot? executionSnapshot;
  final Widget Function(BuildContext context, bool joinedWithStatusBar) composerBuilder;
  final Widget? waitingIndicator;
  final int? waitingCount;
  final bool showComposerBlur;

  @override
  Widget build(BuildContext context) {
    return BlocSelector<ConversationInputCubit, ConversationInputState, int>(
      selector: (state) => state.draftAttachments.length,
      builder: (context, attachmentCount) {
        final showBar = composerStatusBarVisible(
          activityEligible: activityEligible,
          waitingIndicator: waitingIndicator,
          attachmentCount: attachmentCount,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showBar)
              ConversationStatusBar(
                clock: clock,
                messages: messages,
                activityEligible: activityEligible,
                executionSnapshot: executionSnapshot,
                waitingIndicator: waitingIndicator,
                waitingCount: waitingCount,
                showComposerBlur: showComposerBlur,
                attachmentCount: attachmentCount,
              ),
            composerBuilder(context, showBar),
          ],
        );
      },
    );
  }
}

/// The fixed status strip above the composer.
///
/// It keeps the activity bar's place and metrics and hosts the waiting
/// indicator even while the Agent is idle: with no activity the bar renders
/// the indicator alone instead of disappearing.
class ConversationStatusBar extends StatelessWidget {
  const ConversationStatusBar({
    super.key,
    required this.clock,
    required this.messages,
    required this.activityEligible,
    required this.executionSnapshot,
    this.waitingIndicator,
    this.waitingCount,
    this.attachmentCount,
    this.showComposerBlur = true,
  });

  final ValueListenable<DateTime> clock;
  final List<CanonicalEvent> messages;
  final bool activityEligible;
  final SessionExecutionSnapshot? executionSnapshot;
  final Widget? waitingIndicator;
  final int? waitingCount;

  /// Drafted attachments; the bar names the count only when more than one.
  final int? attachmentCount;

  /// Mirrors the composer's blur setting so the bar shares the composer's
  /// material, solid exactly when the composer is.
  final bool showComposerBlur;

  @override
  Widget build(BuildContext context) {
    if (!composerStatusBarVisible(
      activityEligible: activityEligible,
      waitingIndicator: waitingIndicator,
      attachmentCount: attachmentCount ?? 0,
    )) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      key: const ValueKey('conversation_status_bar'),
      child: ConversationActivityBar(
        key: const Key('fixed_conversation_activity_bar'),
        clock: clock,
        showActivity: activityEligible,
        waitingIndicator: waitingIndicator,
        waitingCount: waitingCount,
        attachmentCount: attachmentCount,
        showComposerBlur: showComposerBlur,
        activity: resolveCurrentActivity(
          messages,
          activityEligible: activityEligible,
        ),
        latestDescription: resolveLatestToolDescription(messages),
        executionSnapshot: executionSnapshot,
        isRtl: resolveConversationIsRtl(messages),
      ),
    );
  }
}
