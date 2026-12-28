import 'dart:async';

import 'package:flutter/material.dart';

import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_clock.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_permission_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/running_duration_text.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/format_utils.dart';

import '../widgets/right_panel_sheet.dart';
import 'background_tasks_projection.dart';

/// The Background tasks tab of the right panel, in three sections: Waiting for
/// you (every pending request of the conversation, rendered as the same
/// answerable card as the timeline), Running in the background and Finished.
///
/// With an Agent that advertises `background_tools_v1.task_source`, the
/// running and finished lists and the counts are the Agent's own list (Task
/// 927), so a task that began before the loaded history window is still listed
/// and counted; an older Agent keeps the history-only running list and has no
/// Finished section. The tab renders what it is given and sends only the
/// existing requests back: a card answer through its own conversation cubit, a
/// cancel through [onCancelTask], a skip-all through [onSkipRequest].
class BackgroundTasksTab extends StatefulWidget {
  /// The value-equal view it renders; a text delta produces an equal view and
  /// never rebuilds this tab.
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

  /// Reads the next page of finished tasks; present only with the Agent list.
  final Future<void> Function()? onLoadMoreFinished;

  /// Whether a finished page read is in flight.
  final bool loadingMoreFinished;

  /// Reads one task's partial output (running) or delivered result (finished).
  final Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput;

  const BackgroundTasksTab({
    super.key,
    required this.view,
    this.onCancelTask,
    this.onSkipRequest,
    this.onOpenCard,
    this.onDismissSheet,
    this.online = true,
    this.onLoadMoreFinished,
    this.loadingMoreFinished = false,
    this.onReadOutput,
  });

  @override
  State<BackgroundTasksTab> createState() => _BackgroundTasksTabState();
}

class _BackgroundTasksTabState extends State<BackgroundTasksTab> {
  String? _expandedTaskId;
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
    final finished = view.finishedTasks;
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

    Widget taskRow(BackgroundTaskEntry task, {required bool isFinished}) => _TaskRow(
      key: ValueKey('background_task_row_${task.taskId}'),
      task: task,
      finished: isFinished,
      expanded: _expandedTaskId == task.taskId,
      onTap: () => setState(
        () => _expandedTaskId = _expandedTaskId == task.taskId ? null : task.taskId,
      ),
      onCancelTask: _cancelOne,
      online: widget.online,
      agentSourced: view.agentSourced,
      onReadOutput: widget.onReadOutput,
    );

    List<Widget> rowsOf() => <Widget>[
      if (waiting.isNotEmpty || waitingTasks.isNotEmpty || running.isNotEmpty || finished.isNotEmpty)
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
        for (final task in running) taskRow(task, isFinished: false),
      ],
      if (finished.isNotEmpty) ...[
        _SectionHeader(
          key: const Key('background_tasks_finished_section'),
          title: l10n.backgroundTasksFinishedSection,
          actionLabel: '',
          actionKey: const Key('background_tasks_finished_section'),
          onAction: null,
        ),
        for (final task in finished) taskRow(task, isFinished: true),
      ],
      if (view.hasMoreFinished && widget.onLoadMoreFinished != null)
        Padding(
          key: const Key('background_tasks_load_more_row'),
          padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 12, 10),
          child: Center(
            child: OutlinedButton(
              key: const Key('background_tasks_load_more'),
              onPressed: widget.loadingMoreFinished ? null : widget.onLoadMoreFinished,
              child: Text(
                l10n.backgroundTasksLoadMore,
                style: AppTypography.text(context, fontSize: 12),
              ),
            ),
          ),
        ),
    ];

    final rows = rowsOf();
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

/// One section heading with its optional count and its bulk action. The title
/// wraps instead of ellipsizing so a long title stays whole at the panel's
/// normal width.
class _SectionHeader extends StatelessWidget {
  final String title;
  final int? count;
  final String actionLabel;
  final Key actionKey;
  final VoidCallback? onAction;
  final bool actionEnabled;
  final String? actionDisabledTooltip;

  const _SectionHeader({
    super.key,
    required this.title,
    this.count,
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
          if (count != null)
            Text(
              AppLocalizations.of(context)!.backgroundTasksSectionCount(count!),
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
          Icon(Icons.layers, size: 15, color: scheme.primary),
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

/// One task row: the ordinary terminal tool row (status mark, state word,
/// description or command, chevron, stop for a live task, duration). Opened,
/// with the Agent's own list it shows the command and its output; without it
/// (an older Agent) it keeps the metadata details block.
class _TaskRow extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool finished;
  final bool expanded;
  final VoidCallback onTap;
  final Future<bool> Function(String)? onCancelTask;
  final bool online;
  final bool agentSourced;
  final Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput;

  const _TaskRow({
    super.key,
    required this.task,
    required this.finished,
    required this.expanded,
    required this.onTap,
    required this.onCancelTask,
    this.online = true,
    required this.agentSourced,
    required this.onReadOutput,
  });

  String _detail() => task.toolDetail.trim().isNotEmpty
      ? task.toolDetail.trim()
      : ToolPresentationHelper.cleanToolTitle(task.toolName);

  String _word(BuildContext context, AppLocalizations l10n) {
    if (!finished) {
      return task.state == BackgroundTaskState.awaitingUser
          ? l10n.backgroundTaskStateAwaiting
          : l10n.statusRunning;
    }
    final isArabic = Directionality.of(context) == TextDirection.rtl;
    return switch (task.state) {
      BackgroundTaskState.cancelled => l10n.statusCancelled,
      BackgroundTaskState.error => l10n.backgroundTaskStateFailed,
      BackgroundTaskState.timedOut => l10n.backgroundTaskStateTimedOut,
      BackgroundTaskState.interrupted => l10n.backgroundTaskStateInterrupted,
      BackgroundTaskState.unknown => l10n.backgroundTaskStateUnknown,
      _ => ToolPresentationHelper.localizedTitle(
        ToolPresentationHelper.cleanToolTitle(task.toolName),
        isArabic: isArabic,
      ),
    };
  }

  Widget _statusMark(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!finished) {
      return task.state == BackgroundTaskState.awaitingUser
          ? Icon(Icons.front_hand_outlined, size: 16, color: scheme.primary)
          : SizedBox.square(
              dimension: 16,
              child: ActivityDotsIndicator(color: scheme.primary),
            );
    }
    return switch (task.state) {
      BackgroundTaskState.error ||
      BackgroundTaskState.timedOut ||
      BackgroundTaskState.interrupted => Icon(Icons.error_outline, size: 16, color: scheme.error),
      BackgroundTaskState.cancelled => Icon(Icons.cancel_outlined, size: 16, color: scheme.onSurfaceVariant),
      _ => Icon(Icons.terminal, size: 16, color: scheme.onSurfaceVariant.withValues(alpha: 0.75)),
    };
  }

  Widget? _duration(BuildContext context) {
    final start = task.startedAt ?? task.movedAt;
    if (!finished) {
      if (start == null) return null;
      return RunningDurationText(
        start: start,
        textKey: Key('background_task_duration_${task.taskId}'),
      );
    }
    final runtimeMs =
        task.runtimeMs ??
        (start != null && task.finishedAt != null ? task.finishedAt!.difference(start).inMilliseconds : null);
    if (runtimeMs == null) return null;
    final text = EventMetadataFormatter.formatRuntime(runtimeMs < 0 ? 0 : runtimeMs);
    if (text.isEmpty) return null;
    return Text(
      text,
      key: Key('background_task_duration_${task.taskId}'),
      maxLines: 1,
      softWrap: false,
      style: AppTypography.text(
        context,
        fontSize: 11.5,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final scheme = theme.colorScheme;
    final toolCallId = task.toolCallId;
    final canStop = !finished && task.isLive && toolCallId != null && toolCallId.isNotEmpty && onCancelTask != null;
    const actionWidth = 48.0;

    final title = Row(
      children: [
        _statusMark(context),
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
                  text: '${_word(context, l10n)}: ',
                  style: TextStyle(
                    color: scheme.onSurface.withValues(alpha: 0.55),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                TextSpan(
                  text: _detail(),
                  style: TextStyle(
                    color: finished ? scheme.onSurface : scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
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

    final stop = canStop
        ? IconButton(
            key: Key('background_task_stop_${task.taskId}'),
            tooltip: online ? l10n.backgroundTaskStopTooltip : l10n.backgroundTaskStopOfflineTooltip,
            onPressed: online ? () => onCancelTask!(toolCallId) : null,
            icon: const Icon(Icons.stop_rounded, size: 20),
            color: ConversationActionStyle.iconColor(context),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            visualDensity: VisualDensity.standard,
            constraints: BoxConstraints.tightFor(width: actionWidth),
          )
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: Key('background_task_${task.taskId}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 6, 4),
            child: ToolRowLayout(
              title: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 20),
                child: title,
              ),
              leading: stop,
              duration: _duration(context),
            ),
          ),
        ),
        if (expanded)
          agentSourced
              ? _TaskOutputBody(task: task, onReadOutput: onReadOutput)
              : _BackgroundTaskDetails(task: task),
      ],
    );
  }
}

/// The opened body of a task with the Agent's own list: the command and its
/// output in the ordinary terminal view.
///
/// A running task's output is read when opened and then every two seconds while
/// it stays open, the task runs and the app is in the foreground; the poll
/// stops when the row closes, the task ends, the panel is hidden or the app
/// leaves the foreground, with one last read when the task ends.
class _TaskOutputBody extends StatefulWidget {
  final BackgroundTaskEntry task;
  final Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput;

  const _TaskOutputBody({required this.task, required this.onReadOutput});

  @override
  State<_TaskOutputBody> createState() => _TaskOutputBodyState();
}

class _TaskOutputBodyState extends State<_TaskOutputBody> with WidgetsBindingObserver {
  static const Duration pollInterval = Duration(seconds: 2);

  String? _output;
  Timer? _timer;
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;

  bool get _isRunning => widget.task.state == BackgroundTaskState.running;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    unawaited(_read());
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _TaskOutputBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final taskEnded = oldWidget.task.state == BackgroundTaskState.running && !_isRunning;
    if (oldWidget.task.taskId != widget.task.taskId) {
      _output = null;
      unawaited(_read());
    } else if (taskEnded) {
      // One last read when the task ends, then no more polling.
      unawaited(_read());
    }
    _syncTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _syncTimer();
    if (state == AppLifecycleState.resumed && _isRunning) unawaited(_read());
  }

  void _syncTimer() {
    final poll = _isRunning && _lifecycle == AppLifecycleState.resumed && widget.onReadOutput != null;
    if (poll) {
      _timer ??= Timer.periodic(pollInterval, (_) => unawaited(_read()));
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _read() async {
    final read = widget.onReadOutput;
    if (read == null) return;
    final result = await read(widget.task.taskId);
    if (!mounted || result == null) return;
    setState(() => _output = result.output);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // The row leaving while the task still ran is the task ending: one last
    // read goes out, its answer no longer has a row to land on.
    if (_isRunning) {
      final read = widget.onReadOutput;
      if (read != null) unawaited(read(widget.task.taskId));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final task = widget.task;
    final status = switch (task.state) {
      BackgroundTaskState.cancelled => EventStatus.cancelled,
      BackgroundTaskState.error ||
      BackgroundTaskState.timedOut ||
      BackgroundTaskState.interrupted => EventStatus.error,
      _ => EventStatus.done,
    };
    final event = CanonicalEvent(
      id: 'background-task-${task.taskId}',
      kind: EventKind.toolCall,
      status: status,
      timestamp: task.startedAt ?? task.movedAt ?? DateTime.now(),
      toolCallId: task.toolCallId,
      sessionId: task.sessionId,
      tool: {
        'name': task.toolName.isEmpty ? 'shell_execute' : task.toolName,
        'input': {
          if (task.command.isNotEmpty) 'command': task.command,
          if (task.toolDetail.isNotEmpty) 'description': task.toolDetail,
        },
        'output': {'output': _output ?? ''},
      },
    );
    return Padding(
      key: Key('background_task_output_${task.taskId}'),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 8),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalToolTile(
          event: event,
          emptyOutputText: _isRunning ? l10n.backgroundTaskNoOutputYet : null,
        ),
      ),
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

/// The metadata details of a task, kept for an Agent that has no task source
/// (`background_tools_v1.task_source` absent) and for an unheld waiting row.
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
