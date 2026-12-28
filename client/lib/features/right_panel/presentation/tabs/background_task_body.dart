import 'dart:async';

import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/format_utils.dart';

import 'background_tasks_projection.dart';

/// The opened body of a task with the Agent's own list: the command and its
/// output in the ordinary terminal view.
///
/// A running task's output is read when opened and then every two seconds while
/// it stays open, the task runs and the app is in the foreground; the poll
/// stops when the row closes, the task ends, the panel is hidden or the app
/// leaves the foreground. The last read happens when the task ends and its row
/// settles as finished.
class BackgroundTaskOutputBody extends StatefulWidget {
  final BackgroundTaskEntry task;
  final Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput;

  const BackgroundTaskOutputBody({required this.task, required this.onReadOutput});

  @override
  State<BackgroundTaskOutputBody> createState() => BackgroundTaskOutputBodyState();
}

class BackgroundTaskOutputBodyState extends State<BackgroundTaskOutputBody> with WidgetsBindingObserver {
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
  void didUpdateWidget(covariant BackgroundTaskOutputBody oldWidget) {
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
    final theme = Theme.of(context);
    return Padding(
      key: Key('background_task_output_${task.taskId}'),
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
      child: Container(
        decoration: BoxDecoration(
          color: theme.scaffoldBackgroundColor.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
          ),
        ),
        padding: const EdgeInsets.all(12),
        child: SelectionArea(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 500),
            child: SingleChildScrollView(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: TerminalToolTile(
                  event: event,
                  emptyOutputText: _isRunning ? l10n.backgroundTaskNoOutputYet : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


/// The metadata details of a task, kept for an Agent that has no task source
/// (`background_tools_v1.task_source` absent) and for an unheld waiting row.
class BackgroundTaskDetails extends StatelessWidget {
  final BackgroundTaskEntry task;

  const BackgroundTaskDetails({required this.task});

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
