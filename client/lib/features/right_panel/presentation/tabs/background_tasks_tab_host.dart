import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';

import 'background_tasks_projection.dart';
import 'background_tasks_tab.dart';

/// Subscribes one Background tasks tab to the conversation it belongs to.
///
/// The [BlocSelector] is the rebuild gate: it selects a value-equal
/// [BackgroundTasksView], so a streamed text delta produces an equal view and
/// neither the tab nor its projection is rebuilt, while any change to a
/// background task is.
class BackgroundTasksTabHost extends StatelessWidget {
  /// Cancels one task by the tool call id its row already targets.
  final ValueChanged<String>? onCancelTask;

  /// Reveals the waiting card of one task in the conversation.
  final void Function(String sessionId, String requestId)? onOpenCard;

  /// Closes the sheet presentation before the card is revealed.
  final VoidCallback? onDismissSheet;

  const BackgroundTasksTabHost({
    super.key,
    this.onCancelTask,
    this.onOpenCard,
    this.onDismissSheet,
  });

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionMessagesCubit, SessionMessagesState, BackgroundTasksView>(
      selector: (state) => BackgroundTasksView.fromState(
        state.messages,
        pendingRequests: state.effectivePendingSuspendedRequests,
      ),
      builder: (context, view) => BackgroundTasksTab(
        view: view,
        onCancelTask: onCancelTask,
        onOpenCard: onOpenCard,
        onDismissSheet: onDismissSheet,
      ),
    );
  }
}
