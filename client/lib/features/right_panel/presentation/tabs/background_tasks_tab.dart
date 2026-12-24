import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/format_utils.dart';

import '../widgets/right_panel_sheet.dart';
import 'background_tasks_projection.dart';

/// The Background tasks tab of the right panel: every background task of the
/// conversation once, with its state, a stop icon on a live one, and details
/// on tap.
///
/// It renders the events it is given and sends one cancel request through
/// [onCancelTask] - the same request the tool row's x uses. It owns no Agent
/// data, starts no request of its own, and writes no terminal state: the list
/// follows the entries the Client receives.
class BackgroundTasksTab extends StatefulWidget {
  /// The value-equal projection it renders; a text delta produces an equal
  /// view and never rebuilds this tab.
  final BackgroundTasksView view;

  /// Cancels one task by the tool call id its row already targets.
  final ValueChanged<String>? onCancelTask;

  /// Reveals the waiting card of one task in the conversation, by the session
  /// it belongs to and the card's request id.
  final void Function(String sessionId, String requestId)? onOpenCard;

  /// Closes the sheet presentation before the card is revealed; null when the
  /// tab is docked and the panel stays open.
  final VoidCallback? onDismissSheet;

  /// Whether the Agent is reachable; a stop while offline is disabled with a
  /// tooltip instead of sending a request that would be dropped.
  final bool online;

  const BackgroundTasksTab({
    super.key,
    required this.view,
    this.onCancelTask,
    this.onOpenCard,
    this.onDismissSheet,
    this.online = true,
  });

  @override
  State<BackgroundTasksTab> createState() => _BackgroundTasksTabState();
}

class _BackgroundTasksTabState extends State<BackgroundTasksTab> {
  String? _expandedTaskId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final tasks = widget.view.tasks;
    // In the phone sheet the body shares the sheet's scroll controller, so a
    // drag scrolls the list first and only then moves the sheet; outside it
    // there is no controller to share.
    final sheetController = RightPanelSheet.isInSheet(context) ? PrimaryScrollController.maybeOf(context) : null;
    if (tasks.isEmpty) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              l10n.backgroundTasksEmpty,
              key: const Key('background_tasks_empty'),
              textAlign: TextAlign.center,
              style: AppTypography.text(
                context,
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      // The sheet reuses one controller across tabs; this key lets each tab
      // restore its own offset when it is switched back in.
      key: const PageStorageKey('background_tasks_list'),
      controller: sheetController,
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: tasks.length,
      separatorBuilder: (context, index) => Divider(
        height: 1,
        color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.4),
      ),
      itemBuilder: (context, index) {
        final task = tasks[index];
        return _BackgroundTaskTile(
          task: task,
          expanded: _expandedTaskId == task.taskId,
          onTap: () => setState(
            () => _expandedTaskId = _expandedTaskId == task.taskId ? null : task.taskId,
          ),
          onCancelTask: widget.onCancelTask,
          onOpenCard: widget.onOpenCard,
          onDismissSheet: widget.onDismissSheet,
          online: widget.online,
        );
      },
    );
  }
}

class _BackgroundTaskTile extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool expanded;
  final VoidCallback onTap;
  final ValueChanged<String>? onCancelTask;
  final void Function(String sessionId, String requestId)? onOpenCard;
  final VoidCallback? onDismissSheet;
  final bool online;

  const _BackgroundTaskTile({
    required this.task,
    required this.expanded,
    required this.onTap,
    required this.onCancelTask,
    required this.onOpenCard,
    required this.onDismissSheet,
    required this.online,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final toolCallId = task.toolCallId;
    final canStop = task.isLive && toolCallId != null && onCancelTask != null;
    // The waiting row's job is to lead to its card; a row with no card in this
    // Client keeps the ordinary details toggle.
    final pendingRequestId = task.pendingRequestId;
    final canOpenCard =
        task.hasPendingCard && pendingRequestId != null && onOpenCard != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: Key('background_task_${task.taskId}'),
          onTap: canOpenCard
              ? () {
                  // A sheet covers the conversation, so it closes first.
                  if (RightPanelSheet.isInSheet(context)) onDismissSheet?.call();
                  onOpenCard!(task.sessionId ?? '', pendingRequestId);
                }
              : onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 6, 6),
            child: Row(
              children: [
                Icon(_stateIcon(task.state), size: 16, color: _stateColor(theme, task.state)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.text(
                          context,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Text(
                            _stateLabel(l10n, task.state),
                            key: Key('background_task_state_${task.taskId}'),
                            style: AppTypography.text(
                              context,
                              fontSize: 11,
                              color: _stateColor(theme, task.state),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                task.taskId,
                                key: Key('background_task_id_${task.taskId}'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.mono(
                                  fontSize: 10.5,
                                  color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (canStop)
                  IconButton(
                    key: Key('background_task_stop_${task.taskId}'),
                    tooltip: online
                        ? l10n.backgroundTaskStopTooltip
                        : l10n.backgroundTaskStopOfflineTooltip,
                    onPressed: online ? () => onCancelTask!(toolCallId) : null,
                    icon: const Icon(Icons.stop_rounded, size: 20),
                    color: theme.colorScheme.error,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  ),
                Icon(
                  canOpenCard
                      ? Icons.front_hand_outlined
                      : expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                  color: canOpenCard ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (expanded) _BackgroundTaskDetails(task: task),
      ],
    );
  }
}

class _BackgroundTaskDetails extends StatelessWidget {
  final BackgroundTaskEntry task;

  const _BackgroundTaskDetails({required this.task});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final result = task.resultText;

    return Container(
      key: Key('background_task_details_${task.taskId}'),
      width: double.infinity,
      padding: const EdgeInsetsDirectional.fromSTEB(36, 0, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _detailRow(
            context,
            l10n.backgroundTaskToolLabel,
            Text(
              task.toolName,
              key: Key('background_task_tool_${task.taskId}'),
              style: AppTypography.mono(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          if (task.movedAt != null)
            _detailRow(
              context,
              l10n.backgroundTaskMovedLabel,
              Text(
                EventMetadataFormatter.timestampText(task.movedAt!, context),
                key: Key('background_task_moved_${task.taskId}'),
              ),
            ),
          if (task.deadlineAt != null)
            _detailRow(
              context,
              l10n.backgroundTaskDeadlineLabel,
              Text(
                EventMetadataFormatter.timestampText(task.deadlineAt!, context),
                key: Key('background_task_deadline_${task.taskId}'),
              ),
            ),
          if (task.finishedAt != null)
            _detailRow(
              context,
              l10n.backgroundTaskFinishedLabel,
              Text(
                EventMetadataFormatter.timestampText(task.finishedAt!, context),
                key: Key('background_task_finished_${task.taskId}'),
              ),
            ),
          _detailRow(
            context,
            l10n.backgroundTaskStatusLabel,
            Text(
              _stateLabel(l10n, task.state),
              key: Key('background_task_status_${task.taskId}'),
            ),
          ),
          if (result != null && result.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              l10n.backgroundTaskResultLabel,
              style: AppTypography.text(
                context,
                fontSize: 10.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Directionality(
                textDirection: TextUtils.getTextDirection(result),
                child: SelectableText(
                  result,
                  key: Key('background_task_result_${task.taskId}'),
                  style: AppTypography.mono(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _detailRow(BuildContext context, String label, Widget value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: AppTypography.text(
                context,
                fontSize: 10.5,
                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ),
          Expanded(
            child: DefaultTextStyle(
              style: AppTypography.text(
                context,
                fontSize: 11,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              child: value,
            ),
          ),
        ],
      ),
    );
  }
}

String _stateLabel(AppLocalizations l10n, BackgroundTaskState state) => switch (state) {
  BackgroundTaskState.running => l10n.backgroundTaskStateRunning,
  BackgroundTaskState.awaitingUser => l10n.backgroundTaskStateAwaiting,
  BackgroundTaskState.done => l10n.backgroundTaskStateFinished,
  BackgroundTaskState.error => l10n.backgroundTaskStateFailed,
  BackgroundTaskState.timedOut => l10n.backgroundTaskStateTimedOut,
  BackgroundTaskState.cancelled => l10n.backgroundTaskStateCancelled,
  BackgroundTaskState.interrupted => l10n.backgroundTaskStateInterrupted,
  BackgroundTaskState.unknown => l10n.backgroundTaskStateUnknown,
};

IconData _stateIcon(BackgroundTaskState state) => switch (state) {
  BackgroundTaskState.running => Icons.sync_rounded,
  BackgroundTaskState.awaitingUser => Icons.front_hand_outlined,
  BackgroundTaskState.done => Icons.check_circle_outline_rounded,
  BackgroundTaskState.error => Icons.error_outline_rounded,
  BackgroundTaskState.timedOut => Icons.timer_off_outlined,
  BackgroundTaskState.cancelled => Icons.cancel_outlined,
  BackgroundTaskState.interrupted => Icons.restart_alt_rounded,
  BackgroundTaskState.unknown => Icons.help_outline_rounded,
};

Color _stateColor(ThemeData theme, BackgroundTaskState state) => switch (state) {
  BackgroundTaskState.error => theme.colorScheme.error,
  BackgroundTaskState.running || BackgroundTaskState.awaitingUser => theme.colorScheme.primary,
  _ => theme.colorScheme.onSurfaceVariant,
};
