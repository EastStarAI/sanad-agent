import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_clock.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_permission_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/format_utils.dart';

import '../widgets/right_panel_sheet.dart';
import 'background_tasks_projection.dart';

/// The Background tasks tab of the right panel, in two sections: Waiting for
/// you (every pending request of the conversation, rendered as the same
/// answerable card as the timeline) then Running in the background (every live
/// task without a waiting card, rendered as the same one-line tool row).
///
/// It renders the requests and events it is given and sends only the existing
/// requests back: a card answer through its own conversation cubit, a cancel
/// through [onCancelTask], a skip-all through [onSkipRequest]. It owns no
/// Agent data, starts no request of its own, and writes no terminal state.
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

  /// Closes the sheet presentation before the card is revealed.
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
  bool _runningGroupExpanded = true;
  TimelineClock? _ownedClock;

  @override
  void dispose() {
    _ownedClock?.dispose();
    super.dispose();
  }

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
    final scheme = Theme.of(context).colorScheme;
    final view = widget.view;
    final waiting = view.waitingRequests;
    final waitingTasks = view.unheldWaitingTasks;
    final running = view.runningTasks;
    // In the phone sheet the body shares the sheet's scroll controller, so a
    // drag scrolls the list first and only then moves the sheet; outside it
    // there is no controller to share.
    final sheetController = RightPanelSheet.isInSheet(context) ? PrimaryScrollController.maybeOf(context) : null;

    final outerClock = ConversationClockScope.maybeOf(context);
    final needsOwnClock = outerClock == null && running.isNotEmpty;
    if (needsOwnClock) {
      final clock = _ownedClock ??= TimelineClock();
      clock.sync(hasRunningWork: true);
    } else {
      _ownedClock?.sync(hasRunningWork: false);
    }

    List<Widget> rowsOf() => <Widget>[
      if (waiting.isNotEmpty || waitingTasks.isNotEmpty || running.isNotEmpty)
        _SummaryLine(view: view),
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
          Padding(
            key: ValueKey('waiting_request_item_${request.requestId}'),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 12, 6),
            child: Stack(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: widget.onOpenCard == null
                      ? null
                      : () {
                          // A sheet covers the conversation, so it closes first.
                          if (RightPanelSheet.isInSheet(context)) widget.onDismissSheet?.call();
                          widget.onOpenCard!(request.sessionId, request.requestId);
                        },
                  child: Container(
                    width: double.infinity,
                    child: ConversationPermissionCard(
                      key: ValueKey('waiting_request_card_${request.requestId}'),
                      request: request,
                      borderColor: scheme.outline.withValues(alpha: 0.20),
                      translucent: true,
                    ),
                  ),
                ),
                PositionedDirectional(
                  top: 0,
                  start: 0,
                  end: 120,
                  height: 48,
                  child: GestureDetector(
                    key: Key('waiting_request_${request.requestId}'),
                    behavior: HitTestBehavior.translucent,
                    onTap: widget.onOpenCard == null
                        ? null
                        : () {
                            if (RightPanelSheet.isInSheet(context)) widget.onDismissSheet?.call();
                            widget.onOpenCard!(request.sessionId, request.requestId);
                          },
                  ),
                ),
              ],
            ),
          ),
        // A durable waiting task whose card this Client does not hold has no
        // card to render, but it is still waiting and must stay in sight.
        for (final task in waitingTasks)
          _UnheldWaitingTile(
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
          actionEnabled: widget.online,
          actionDisabledTooltip: l10n.backgroundTaskStopOfflineTooltip,
        ),
        ToolGroupTile(
          key: const Key('background_tasks_running_group'),
          item: _runningGroupItem(running),
          isExpanded: _runningGroupExpanded,
          onToggleExpanded: (expanded) => setState(() => _runningGroupExpanded = expanded),
          expandedChildEventIds: const {},
          onChildToggleExpanded: (_, __) {},
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final task in running)
                _RunningTaskTile(
                  task: task,
                  expanded: _expandedTaskId == task.taskId,
                  onTap: () => setState(
                    () => _expandedTaskId = _expandedTaskId == task.taskId ? null : task.taskId,
                  ),
                  onCancelTask: _cancelOne,
                  online: widget.online,
                ),
            ],
          ),
        ),
      ],
    ];

    final rows = rowsOf();
    // A finished task stays in the conversation but leaves this list: when
    // nothing waits and nothing runs, the tab is empty even though the task
    // projection still holds the finished entry.
    Widget body;
    if (rows.isEmpty) {
      body = RightPanelSheet.wrapNonScrollable(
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
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    } else {
      body = ListView.separated(
        // The sheet reuses one controller across tabs; this key lets each tab
        // restore its own offset when it is switched back in.
        key: const PageStorageKey('background_tasks_list'),
        controller: sheetController,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: rows.length,
        findItemIndexCallback: (key) {
          for (var i = 0; i < rows.length; i++) {
            if (rows[i].key == key) return i;
          }
          return null;
        },
        separatorBuilder: (context, index) => index == 0
            ? const SizedBox.shrink()
            : Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
        itemBuilder: (context, index) => rows[index],
      );
    }
    if (!needsOwnClock) return body;
    return ConversationClockScope(clock: _ownedClock!.notifier, child: body);
  }
}

/// One section heading with its count and its bulk action. The title wraps
/// instead of ellipsizing so "Running in the background" stays whole at the
/// panel's normal width.
class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final String actionLabel;
  final Key actionKey;
  final VoidCallback? onAction;
  final bool actionEnabled;
  final String? actionDisabledTooltip;

  const _SectionHeader({
    super.key,
    required this.title,
    required this.count,
    required this.actionLabel,
    required this.actionKey,
    required this.onAction,
    this.actionEnabled = true,
    this.actionDisabledTooltip,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 2),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 2,
        children: [
          Text(
            title,
            key: ValueKey('background_tasks_section_title_$actionKey'),
            style: AppTypography.text(
              context,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: theme.colorScheme.onSurface,
            ),
          ),
          Text(
            AppLocalizations.of(context)!.backgroundTasksSectionCount(count),
            key: ValueKey('background_tasks_section_count_$actionKey'),
            style: AppTypography.text(
              context,
              fontSize: 11,
              fontWeight: FontWeight.w500,
              height: 1.2,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (onAction != null)
            Tooltip(
              message: actionEnabled ? actionLabel : (actionDisabledTooltip ?? actionLabel),
              child: TextButton(
                key: actionKey,
                onPressed: actionEnabled ? onAction : null,
                style: TextButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 24),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(
                  actionLabel,
                  maxLines: 1,
                  softWrap: false,
                  style: AppTypography.text(context, fontSize: 11),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The one-line summary under the sheet title: how many tasks run and how
/// many requests wait.
class _SummaryLine extends StatelessWidget {
  final BackgroundTasksView view;

  const _SummaryLine({required this.view});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final parts = <String>[
      if (view.runningCount > 0) l10n.backgroundTasksRunningInBackground(view.runningCount),
      if (view.waitingCount > 0) l10n.backgroundTasksWaitingForYou(view.waitingCount),
    ];
    return Padding(
      key: const Key('background_tasks_summary'),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 2),
      child: Row(
        children: [
          Icon(Icons.sync_rounded, size: 15, color: scheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              parts.join(l10n.backgroundTasksIndicatorSeparator),
              key: const Key('background_tasks_summary_text'),
              style: AppTypography.text(
                context,
                fontSize: 12,
                fontWeight: FontWeight.w500,
                height: 1.3,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

ConversationTimelineItem _runningGroupItem(List<BackgroundTaskEntry> running) =>
    ConversationTimelineItem.toolGroup([
      for (final task in running)
        CanonicalEvent(
          id: 'background-group-${task.taskId}',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          timestamp: task.startedAt ?? task.movedAt ?? DateTime.utc(2026, 1, 1),
          tool: {
            'name': task.toolName.isEmpty ? 'tool' : task.toolName,
            'input': {'command': task.toolDetail},
          },
        ),
    ]);

/// One running background task: the same one-line tool row as the timeline,
/// naming the command instead of the raw tool, with a ticking duration, the
/// background mark and a stop control at the end.
class _RunningTaskTile extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool expanded;
  final VoidCallback onTap;
  final Future<bool> Function(String)? onCancelTask;
  final bool online;

  const _RunningTaskTile({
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
    final scheme = theme.colorScheme;
    final toolCallId = task.toolCallId;
    final canStop = task.isLive && toolCallId != null && toolCallId.isNotEmpty && onCancelTask != null;
    final detail = task.toolDetail.trim().isNotEmpty
        ? task.toolDetail.trim()
        : ToolPresentationHelper.cleanToolTitle(task.toolName);
    const actionSize = 48.0;

    final title = Row(
      children: [
        SizedBox.square(
          dimension: 16,
          child: ActivityDotsIndicator(color: scheme.primary),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: RichText(
            key: Key('background_task_title_${task.taskId}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textDirection: Directionality.of(context),
            text: TextSpan(
              style: AppTypography.text(context, fontSize: 13, letterSpacing: 0.5),
              children: [
                TextSpan(
                  text: '${l10n.statusRunning}: ',
                  style: TextStyle(
                    color: scheme.onSurface.withValues(alpha: 0.55),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                TextSpan(
                  text: detail,
                  style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        Icon(
          expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          size: 18,
          color: scheme.onSurfaceVariant,
        ),
      ],
    );

    final startControls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ToolBackgroundMark(key: Key('background_task_mark_${task.taskId}')),
        if (canStop)
          IconButton(
            key: Key('background_task_stop_${task.taskId}'),
            tooltip: online ? l10n.backgroundTaskStopTooltip : l10n.backgroundTaskStopOfflineTooltip,
            onPressed: online ? () => onCancelTask!(toolCallId) : null,
            icon: const Icon(Icons.stop_rounded, size: 20),
            color: ConversationActionStyle.iconColor(context),
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: actionSize, height: actionSize),
          ),
      ],
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: Key('background_task_${task.taskId}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 11, 6, 11),
            child: ToolRowLayout(
              title: title,
              leading: startControls,
              duration: _RunningTaskDuration(task: task),
            ),
          ),
        ),
        if (expanded) _BackgroundTaskDetails(task: task),
      ],
    );
  }
}

class _RunningTaskDuration extends StatelessWidget {
  const _RunningTaskDuration({required this.task});

  final BackgroundTaskEntry task;

  @override
  Widget build(BuildContext context) {
    final start = task.startedAt ?? task.movedAt;
    if (start == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final style = AppTypography.text(
      context,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      height: 1.15,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
    );

    Widget text(DateTime now) {
      final diff = now.difference(start);
      final formatted = EventMetadataFormatter.formatRuntime(diff.inMilliseconds < 0 ? 0 : diff.inMilliseconds);
      return Text(
        formatted.isEmpty ? AppLocalizations.of(context)!.zeroSeconds : formatted,
        key: Key('background_task_duration_${task.taskId}'),
        maxLines: 1,
        softWrap: false,
        style: style,
      );
    }

    final clock = ConversationClockScope.maybeOf(context);
    if (clock == null) return text(DateTime.now());
    return ValueListenableBuilder<DateTime>(
      valueListenable: clock,
      builder: (context, now, _) => text(now),
    );
  }
}

/// A durable waiting task whose card this Client does not hold: the rare
/// fallback row, kept compact with its state, id, stop and details.
class _UnheldWaitingTile extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool expanded;
  final VoidCallback onTap;
  final Future<bool> Function(String)? onCancelTask;
  final bool online;

  const _UnheldWaitingTile({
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
    final canStop = task.isLive && toolCallId != null && toolCallId.isNotEmpty && onCancelTask != null;
    const side = 48.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: Key('background_task_${task.taskId}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 6, 6),
            child: Row(
              children: [
                Icon(Icons.front_hand_outlined, size: 16, color: theme.colorScheme.primary),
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
                            l10n.backgroundTaskStateAwaiting,
                            key: Key('background_task_state_${task.taskId}'),
                            style: AppTypography.text(
                              context,
                              fontSize: 11,
                              color: theme.colorScheme.primary,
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
                    tooltip: online ? l10n.backgroundTaskStopTooltip : l10n.backgroundTaskStopOfflineTooltip,
                    onPressed: online ? () => onCancelTask!(toolCallId) : null,
                    icon: const Icon(Icons.stop_rounded, size: 20),
                    color: ConversationActionStyle.iconColor(context),
                    padding: EdgeInsets.zero,
                    constraints: BoxConstraints.tightFor(width: side, height: side),
                  ),
                Icon(
                  expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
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
