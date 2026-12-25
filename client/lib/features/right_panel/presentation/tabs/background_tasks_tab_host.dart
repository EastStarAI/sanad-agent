import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';

import 'background_tasks_projection.dart';
import 'background_tasks_tab.dart';

/// Subscribes one Background tasks tab to the conversation it belongs to.
///
/// [BackgroundTasksProjection] is the projection gate: it skips the per-task
/// work when no background event and no pending card changed, so a streamed
/// text delta costs a metadata scan and nothing more. The [BlocSelector] on
/// top of it selects the value-equal [BackgroundTasksView], so an equal view
/// rebuilds neither the tab nor its rows.
class BackgroundTasksTabHost extends StatefulWidget {
  /// Cancels one task by the tool call id its row already targets; reports
  /// whether the request was sent.
  final Future<bool> Function(String)? onCancelTask;

  /// Skips one waiting request without answering it; reports whether the
  /// answer was sent.
  final Future<bool> Function(DeviceSuspendedRequest)? onSkipRequest;

  /// Reveals the waiting card of one task in the conversation.
  final void Function(String sessionId, String requestId)? onOpenCard;

  /// Closes the sheet presentation before the card is revealed.
  final VoidCallback? onDismissSheet;

  /// Whether the Agent that owns the conversation is reachable.
  final bool online;

  /// The projection owner of this tab; a test supplies its own to count
  /// projections. Production leaves it null and the host owns a fresh one.
  @visibleForTesting
  final BackgroundTasksProjection? projection;

  const BackgroundTasksTabHost({
    super.key,
    this.onCancelTask,
    this.onSkipRequest,
    this.onOpenCard,
    this.onDismissSheet,
    this.online = true,
    this.projection,
  });

  @override
  State<BackgroundTasksTabHost> createState() => _BackgroundTasksTabHostState();
}

class _BackgroundTasksTabHostState extends State<BackgroundTasksTabHost> {
  late final BackgroundTasksProjection _projection =
      widget.projection ?? BackgroundTasksProjection();

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionMessagesCubit, SessionMessagesState, BackgroundTasksView>(
      selector: (state) => _projection.viewFor(
        state.messages,
        pendingRequests: state.effectivePendingSuspendedRequests,
        sessionId: state.activeSessionId,
      ),
      builder: (context, view) => BackgroundTasksTab(
        view: view,
        onCancelTask: widget.onCancelTask,
        onSkipRequest: widget.onSkipRequest,
        onOpenCard: widget.onOpenCard,
        onDismissSheet: widget.onDismissSheet,
        online: widget.online,
      ),
    );
  }
}
