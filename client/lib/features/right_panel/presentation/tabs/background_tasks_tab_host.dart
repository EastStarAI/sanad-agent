import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';

import 'background_tasks_projection.dart';
import 'background_tasks_tab.dart';

/// Subscribes one Background tasks tab to the conversation it belongs to.
///
/// With [source] (an Agent advertising `background_tools_v1.task_source`) the
/// running list, the finished pages and the counts come from the Agent's own
/// list; opening the panel reads that list once. Without it the tab keeps the
/// history-only projection: [BackgroundTasksProjection] is the projection gate
/// that skips the per-task work when no background event and no pending card
/// changed, so a streamed text delta costs a metadata scan and nothing more.
/// The [BlocSelector] on top selects the value-equal [BackgroundTasksView], so
/// an equal view rebuilds neither the tab nor its rows.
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

  /// The Agent's own task list of the shown conversation; `null` on an Agent
  /// without `background_tools_v1.task_source`.
  final BackgroundTaskSourceCubit? source;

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
    this.source,
    this.projection,
  });

  @override
  State<BackgroundTasksTabHost> createState() => _BackgroundTasksTabHostState();
}

class _BackgroundTasksTabHostState extends State<BackgroundTasksTabHost> {
  late final BackgroundTasksProjection _projection = widget.projection ?? BackgroundTasksProjection();

  @override
  void initState() {
    super.initState();
    // The panel just opened: the list owner may read the Agent's list now.
    widget.source?.setVisible(true);
  }

  @override
  void didUpdateWidget(covariant BackgroundTasksTabHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source) {
      oldWidget.source?.setVisible(false);
      widget.source?.setVisible(true);
    }
  }

  @override
  void dispose() {
    widget.source?.setVisible(false);
    super.dispose();
  }

  BackgroundTasksTab _tab(BackgroundTasksView view, BackgroundTaskSourceState? sourceState) => BackgroundTasksTab(
    view: view,
    onCancelTask: widget.onCancelTask,
    onSkipRequest: widget.onSkipRequest,
    onOpenCard: widget.onOpenCard,
    onDismissSheet: widget.onDismissSheet,
    online: widget.online,
    onLoadMoreFinished: widget.source?.loadMore,
    loadingMoreFinished: sourceState?.loadingMore ?? false,
    onReadOutput: widget.source?.readOutput,
    );

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    if (source == null) {
      return BlocSelector<SessionMessagesCubit, SessionMessagesState, BackgroundTasksView>(
        selector: (state) => _projection.viewFor(
          state.messages,
          pendingRequests: state.effectivePendingSuspendedRequests,
          sessionId: state.activeSessionId,
        ),
        builder: (context, view) => _tab(view, null),
      );
    }
    return BlocBuilder<BackgroundTaskSourceCubit, BackgroundTaskSourceState>(
      bloc: source,
      builder: (context, sourceState) => BlocSelector<SessionMessagesCubit, SessionMessagesState, BackgroundTasksView>(
        selector: (state) {
          final sessionId = state.activeSessionId;
          if (sessionId != null && sourceState.sessionId == sessionId) {
            return BackgroundTasksView.fromAgentTasks(
              live: sourceState.live,
              finished: sourceState.finished,
              hasMoreFinished: sourceState.hasMore,
              pendingRequests: state.effectivePendingSuspendedRequests,
              sessionId: sessionId,
            );
          }
          return _projection.viewFor(
            state.messages,
            pendingRequests: state.effectivePendingSuspendedRequests,
            sessionId: sessionId,
          );
        },
        builder: (context, view) => _tab(view, sourceState),
      ),
    );
  }
}
