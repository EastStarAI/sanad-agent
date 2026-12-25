import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/permission_request_presentation.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/format_utils.dart';

import '../widgets/right_panel_sheet.dart';
import 'background_tasks_projection.dart';

/// The Background tasks tab of the right panel, in two sections: Waiting for
/// you (every pending request of the conversation) then Running in the
/// background (every live task without a waiting card).
///
/// It renders the requests and events it is given and sends only the existing
/// requests back: a cancel through [onCancelTask], a skip through
/// [onSkipRequest], a card reveal through [onOpenCard]. It owns no Agent data,
/// starts no request of its own, and writes no terminal state.
class BackgroundTasksTab extends StatefulWidget {
  /// The value-equal projection it renders; a text delta produces an equal
  /// view and never rebuilds this tab.
  final BackgroundTasksView view;

  /// Cancels one task by the tool call id its row already targets; reports
  /// whether the request was sent.
  final Future<bool> Function(String)? onCancelTask;

  /// Skips one waiting request without answering it; reports whether the
  /// answer was sent.
  final Future<bool> Function(DeviceSuspendedRequest)? onSkipRequest;

  /// Reveals the waiting card in the conversation, by the session it belongs
  /// to and the card's request id.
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
    this.onSkipRequest,
    this.onOpenCard,
    this.onDismissSheet,
    this.online = true,
  });

  @override
  State<BackgroundTasksTab> createState() => _BackgroundTasksTabState();
}

class _BackgroundTasksTabState extends State<BackgroundTasksTab> {
  String? _expandedTaskId;

  Future<bool> _confirm({
    required Key dialogKey,
    required Key confirmKey,
    required String title,
    required String body,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: dialogKey,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: confirmKey,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _skipAll(List<DeviceSuspendedRequest> requests) async {
    final skip = widget.onSkipRequest;
    if (requests.isEmpty || skip == null) return;
    if (requests.length > 1) {
      final l10n = AppLocalizations.of(context)!;
      final confirmed = await _confirm(
        dialogKey: const Key('background_tasks_skip_all_dialog'),
        confirmKey: const Key('background_tasks_skip_all_confirm'),
        title: l10n.backgroundTasksSkipAllConfirmTitle,
        body: l10n.backgroundTasksSkipAllConfirmBody,
      );
      if (!confirmed || !mounted) return;
    }
    var sent = true;
    for (final request in requests) {
      sent = await skip(request) && sent;
    }
    if (!sent) _showNotSent();
  }

  Future<void> _stopAll(List<BackgroundTaskEntry> tasks) async {
    final stop = widget.onCancelTask;
    if (tasks.isEmpty || stop == null) return;
    if (tasks.length > 1) {
      final l10n = AppLocalizations.of(context)!;
      final confirmed = await _confirm(
        dialogKey: const Key('background_tasks_stop_all_dialog'),
        confirmKey: const Key('background_tasks_stop_all_confirm'),
        title: l10n.backgroundTasksStopAllConfirmTitle,
        body: l10n.backgroundTasksStopAllConfirmBody,
      );
      if (!confirmed || !mounted) return;
    }
    var sent = true;
    for (final task in tasks) {
      final callId = task.toolCallId;
      if (callId == null || callId.isEmpty) continue;
      sent = await stop(callId) && sent;
    }
    if (!sent) _showNotSent();
  }

  /// Stops one row and says so when its request was not sent.
  Future<bool> _cancelOne(String toolCallId) async {
    final stop = widget.onCancelTask;
    if (stop == null) return false;
    final sent = await stop(toolCallId);
    if (!sent) _showNotSent();
    return sent;
  }

  /// The one message for an answer or cancel that never left the Client.
  void _showNotSent() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        key: const Key('background_tasks_action_not_sent'),
        content: Text(AppLocalizations.of(context)!.backgroundTasksActionNotSent),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final view = widget.view;
    final waiting = view.waitingRequests;
    final waitingTasks = view.unheldWaitingTasks;
    final running = view.runningTasks;
    // In the phone sheet the body shares the sheet's scroll controller, so a
    // drag scrolls the list first and only then moves the sheet; outside it
    // there is no controller to share.
    final sheetController = RightPanelSheet.isInSheet(context) ? PrimaryScrollController.maybeOf(context) : null;

    List<Widget> rowsOf() => <Widget>[
      if (waiting.isNotEmpty || waitingTasks.isNotEmpty) ...[
        _SectionHeader(
          key: const Key('background_tasks_waiting_section'),
          title: l10n.backgroundTasksWaitingSection,
          count: waiting.length + waitingTasks.length,
          actionLabel: l10n.backgroundTasksSkipAll,
          actionKey: const Key('background_tasks_skip_all'),
          onAction: widget.onSkipRequest == null || waiting.isEmpty ? null : () => _skipAll(waiting),
        ),
        for (final request in waiting)
          _WaitingRequestTile(
            request: request,
            onOpen: () {
              // A sheet covers the conversation, so it closes first.
              if (RightPanelSheet.isInSheet(context)) widget.onDismissSheet?.call();
              widget.onOpenCard?.call(request.sessionId, request.requestId);
            },
          ),
        // A durable waiting task whose card this Client does not hold has no
        // link to offer, but it is still waiting and must stay in sight.
        for (final task in waitingTasks)
          _BackgroundTaskTile(
            task: task,
            expanded: _expandedTaskId == task.taskId,
            onTap: () => setState(
              () => _expandedTaskId = _expandedTaskId == task.taskId ? null : task.taskId,
            ),
            onCancelTask: _cancelOne,
            online: widget.online,
          ),
      ],
      if (running.isNotEmpty) ...[
        _SectionHeader(
          key: const Key('background_tasks_running_section'),
          title: l10n.backgroundTasksRunningSection,
          count: running.length,
          actionLabel: l10n.backgroundTasksStopAll,
          actionKey: const Key('background_tasks_stop_all'),
          onAction: widget.onCancelTask == null || !running.any((task) => task.toolCallId?.isNotEmpty == true)
              ? null
              : () => _stopAll(running),
        ),
        for (final task in running)
          _BackgroundTaskTile(
            task: task,
            expanded: _expandedTaskId == task.taskId,
            onTap: () => setState(
              () => _expandedTaskId = _expandedTaskId == task.taskId ? null : task.taskId,
            ),
            onCancelTask: _cancelOne,
            online: widget.online,
          ),
      ],
    ];

    final rows = rowsOf();
    // A finished task stays in the conversation but leaves this list: when
    // nothing waits and nothing runs, the tab is empty even though the task
    // projection still holds the finished entry.
    if (rows.isEmpty) {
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
      itemCount: rows.length,
      separatorBuilder: (context, index) => Divider(
        height: 1,
        color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.4),
      ),
      itemBuilder: (context, index) => rows[index],
    );
  }
}

/// One section heading with its count and its bulk action.
class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final String actionLabel;
  final Key actionKey;
  final VoidCallback? onAction;

  const _SectionHeader({
    super.key,
    required this.title,
    required this.count,
    required this.actionLabel,
    required this.actionKey,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 6, 2),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.text(
                context,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              AppLocalizations.of(context)!.backgroundTasksSectionCount(count),
              style: AppTypography.text(
                context,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const Spacer(),
          if (onAction != null)
            TextButton(
              key: actionKey,
              onPressed: onAction,
              style: TextButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                actionLabel,
                style: AppTypography.text(context, fontSize: 11.5),
              ),
            ),
        ],
      ),
    );
  }
}

/// The one row of a waiting request or a background task: kind icon, title,
/// state line with the id, and an optional trailing area and details.
///
/// Both sections render through it, so the row metrics and text styles have a
/// single definition.
class _TaskRow extends StatelessWidget {
  final Key rowKey;
  final IconData icon;
  final Color iconColor;
  final VoidCallback? onTap;
  final String title;
  final Key? titleKey;
  final String stateLabel;
  final Key stateKey;
  final Color stateColor;
  final String id;
  final Key idKey;
  final Widget? trailing;
  final Widget? details;

  const _TaskRow({
    required this.rowKey,
    required this.icon,
    required this.iconColor,
    required this.onTap,
    required this.title,
    required this.stateLabel,
    required this.stateKey,
    required this.stateColor,
    required this.id,
    required this.idKey,
    this.titleKey,
    this.trailing,
    this.details,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: rowKey,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 6, 6),
            child: Row(
              children: [
                Icon(icon, size: 16, color: iconColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        key: titleKey,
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
                            stateLabel,
                            key: stateKey,
                            style: AppTypography.text(
                              context,
                              fontSize: 11,
                              color: stateColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                id,
                                key: idKey,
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
                if (trailing != null) trailing!,
              ],
            ),
          ),
        ),
        if (details != null) details!,
      ],
    );
  }
}

/// One waiting request as a compact link: the kind's existing title, the
/// waiting state and the request id. It renders no card of its own, so the
/// conversation's card keeps its draft, keys and selection.
class _WaitingRequestTile extends StatelessWidget {
  final DeviceSuspendedRequest request;
  final VoidCallback onOpen;

  const _WaitingRequestTile({required this.request, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return _TaskRow(
      rowKey: Key('waiting_request_${request.requestId}'),
      icon: _waitingIcon(request),
      iconColor: theme.colorScheme.primary,
      onTap: onOpen,
      title: suspendedRequestTitle(request, l10n),
      titleKey: Key('waiting_request_title_${request.requestId}'),
      stateLabel: l10n.backgroundTaskStateAwaiting,
      stateKey: Key('waiting_request_state_${request.requestId}'),
      stateColor: theme.colorScheme.primary,
      id: request.requestId,
      idKey: Key('waiting_request_id_${request.requestId}'),
      trailing: Icon(Icons.front_hand_outlined, size: 18, color: theme.colorScheme.primary),
    );
  }
}

IconData _waitingIcon(DeviceSuspendedRequest request) {
  if (request.toolName == 'system_ask_user') return Icons.help_outline_rounded;
  if (request.isSecretRequest) return Icons.key_rounded;
  if (request.isElicitationRequest) return Icons.contact_support_outlined;
  return Icons.shield_outlined;
}

/// One live background task with its state, a stop icon and its details.
class _BackgroundTaskTile extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool expanded;
  final VoidCallback onTap;
  final Future<bool> Function(String)? onCancelTask;
  final bool online;

  const _BackgroundTaskTile({
    required this.task,
    required this.expanded,
    required this.onTap,
    required this.onCancelTask,
    this.online = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final toolCallId = task.toolCallId;
    final canStop = task.isLive && toolCallId != null && onCancelTask != null;

    return _TaskRow(
      rowKey: Key('background_task_${task.taskId}'),
      icon: _stateIcon(task.state),
      iconColor: _stateColor(theme, task.state),
      onTap: onTap,
      title: task.title,
      stateLabel: _stateLabel(l10n, task.state),
      stateKey: Key('background_task_state_${task.taskId}'),
      stateColor: _stateColor(theme, task.state),
      id: task.taskId,
      idKey: Key('background_task_id_${task.taskId}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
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
            expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
      details: expanded ? _BackgroundTaskDetails(task: task) : null,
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
          _detailRow(
            context,
            l10n.backgroundTaskStatusLabel,
            Text(
              _stateLabel(l10n, task.state),
              key: Key('background_task_status_${task.taskId}'),
            ),
          ),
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
