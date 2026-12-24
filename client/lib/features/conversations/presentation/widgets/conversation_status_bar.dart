import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';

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
  });

  final ValueListenable<DateTime> clock;
  final List<CanonicalEvent> messages;
  final bool activityEligible;
  final SessionExecutionSnapshot? executionSnapshot;
  final Widget? waitingIndicator;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 38,
      child: OverflowBox(
        minHeight: 52,
        maxHeight: 52,
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: ConversationActivityBar(
            key: const Key('fixed_conversation_activity_bar'),
            clock: clock,
            showActivity: activityEligible,
            waitingIndicator: waitingIndicator,
            activity: resolveCurrentActivity(
              messages,
              activityEligible: activityEligible,
            ),
            latestDescription: resolveLatestToolDescription(messages),
            executionSnapshot: executionSnapshot,
            isRtl: resolveConversationIsRtl(messages),
          ),
        ),
      ),
    );
  }
}
