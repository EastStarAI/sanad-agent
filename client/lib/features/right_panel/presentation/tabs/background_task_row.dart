import 'package:flutter/material.dart';

import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/running_duration_text.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';
import 'package:sanad_client/utils/format_utils.dart';

import 'background_task_body.dart';

/// One task row in the Background tasks list.
///
/// A terminal command row is drawn with the same row parts as the
/// conversation's ordinary tool row: the same status mark, title and state
/// word styles, side chevron that turns down when opened, the same Stop
/// action, duration typography and side inset. Other running kinds (question,
/// secret, waiting rows) keep the compact row they had before.
class BackgroundTaskRow extends StatelessWidget {
  final BackgroundTaskEntry task;
  final bool finished;
  final bool expanded;
  final VoidCallback onTap;
  final Future<bool> Function(String)? onCancelTask;
  final bool online;
  final bool agentSourced;
  final Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput;

  const BackgroundTaskRow({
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

  /// The ordinary conversation terminal row applies to shell commands only;
  /// question and secret running rows keep their previous drawing.
  bool get _usesOrdinaryTerminalLook =>
      ToolPresentationHelper.cleanToolTitle(task.toolName) == 'Ran' &&
      (finished || task.state == BackgroundTaskState.running);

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

  Color _titleColor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!finished) return scheme.primary;
    return switch (task.state) {
      BackgroundTaskState.cancelled => scheme.onSurface.withValues(alpha: 0.6),
      BackgroundTaskState.error ||
      BackgroundTaskState.timedOut ||
      BackgroundTaskState.interrupted => scheme.error,
      _ => scheme.onSurface.withValues(alpha: 0.7),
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

  Widget _ordinaryStatusMark(BuildContext context) {
    if (!finished) {
      return Padding(
        padding: const EdgeInsets.all(2),
        child: SizedBox(
          width: kActivityDotsInlineSize,
          height: kActivityDotsInlineSize,
          child: ActivityDotsIndicator(color: Theme.of(context).colorScheme.primary),
        ),
      );
    }
    return const FileExtensionIcon(fileName: 'terminal', size: 18);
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
    final l10n = AppLocalizations.of(context)!;
    final toolCallId = task.toolCallId;
    final canStop = !finished && task.isLive && toolCallId != null && toolCallId.isNotEmpty && onCancelTask != null;
    final stop = canStop
        ? ToolRowActionButton(
            buttonKey: Key('background_task_stop_${task.taskId}'),
            label: online ? l10n.backgroundTaskStopTooltip : l10n.backgroundTaskStopOfflineTooltip,
            icon: Icons.stop_rounded,
            color: ConversationActionStyle.iconColor(context),
            onPressed: online ? () => onCancelTask!(toolCallId) : null,
          )
        : null;

    if (_usesOrdinaryTerminalLook) {
      final scheme = Theme.of(context).colorScheme;
      final isError =
          finished &&
          (task.state == BackgroundTaskState.error ||
              task.state == BackgroundTaskState.timedOut ||
              task.state == BackgroundTaskState.interrupted);
      final title = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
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
                      color: scheme.onSurface.withValues(alpha: 0.4),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  TextSpan(
                    text: _detail(),
                    style: TextStyle(
                      color: _titleColor(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: expanded ? 0.25 : 0.0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOut,
            child: Icon(
              Icons.chevron_right,
              color: scheme.onSurfaceVariant,
              size: 20,
            ),
          ),
          if (isError) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.error_outline_rounded,
              size: 14,
              color: scheme.error,
            ),
          ],
        ],
      );

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: Key('background_task_${task.taskId}'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
              child: Directionality(
                textDirection: Directionality.of(context),
                child: Row(
                  children: [
                    _ordinaryStatusMark(context),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ToolRowLayout(
                        title: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 20),
                          child: title,
                        ),
                        leading: stop,
                        duration: _duration(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded)
            agentSourced
                ? BackgroundTaskOutputBody(task: task, onReadOutput: onReadOutput)
                : BackgroundTaskDetails(task: task),
        ],
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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

    final legacyStop = canStop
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
              leading: legacyStop,
              duration: _duration(context),
            ),
          ),
        ),
        if (expanded)
          agentSourced
              ? BackgroundTaskOutputBody(task: task, onReadOutput: onReadOutput)
              : BackgroundTaskDetails(task: task),
      ],
    );
  }
}
