import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/format_utils.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Supplies the two background tool controls to every tool row in the
/// conversation timeline.
///
/// The controls are shown only when the presented Agent advertised the
/// capability for that tool ([backgroundCapableTools]), so an older Agent gets
/// no control and no request. It is an inherited scope, like the conversation
/// clock, because a row is rebuilt deep inside groups and lists.
class BackgroundToolControlsScope extends InheritedWidget {
  const BackgroundToolControlsScope({
    super.key,
    required this.backgroundCapableTools,
    required this.onSendToBackground,
    required this.onCancelToolCall,
    required super.child,
  });

  /// Tool names the Agent accepts `tool_background_request` for.
  final Set<String> backgroundCapableTools;

  /// Sends one move request for the named tool call.
  final Future<void> Function(String toolCallId) onSendToBackground;

  /// Sends one cancel request for the named tool call.
  final Future<void> Function(String toolCallId) onCancelToolCall;

  bool supportsTool(String toolName) =>
      backgroundCapableTools.contains(toolName);

  static BackgroundToolControlsScope? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BackgroundToolControlsScope>();

  @override
  bool updateShouldNotify(BackgroundToolControlsScope oldWidget) =>
      oldWidget.backgroundCapableTools != backgroundCapableTools ||
      oldWidget.onSendToBackground != onSendToBackground ||
      oldWidget.onCancelToolCall != onCancelToolCall;
}

/// Binds the presented Agent's advertised tools and the conversation commands
/// to [BackgroundToolControlsScope].
///
/// It is mounted once at the conversation surface, not inside the timeline:
/// the device capability is keyed by the presented device, and reading it here
/// keeps the tool rows free of device plumbing. A device that advertised no
/// tools (an older Agent) yields an empty scope and therefore no control.
class BackgroundToolControlsHost extends StatelessWidget {
  const BackgroundToolControlsHost({
    super.key,
    required this.deviceId,
    required this.child,
  });

  final String? deviceId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tools = context.select<DeviceCapabilitiesCubit, Set<String>>(
      (cubit) =>
          cubit.state.getForAgent(deviceId ?? '').backgroundCapableTools,
    );
    final input = context.read<ConversationInputCubit>();
    return BackgroundToolControlsScope(
      backgroundCapableTools: tools,
      onSendToBackground: (toolCallId) =>
          input.requestToolBackground(toolCallId: toolCallId),
      onCancelToolCall: (toolCallId) =>
          input.cancelToolCall(toolCallId: toolCallId),
      child: child,
    );
  }
}

/// The "Send to background" text button and the small x of one tool row.
///
/// The row follows the Agent's events: this widget never writes a terminal
/// state. "Send to background" appears on a still-running call; the x appears
/// while the call runs and while its background task is still running.
class BackgroundToolControls extends StatelessWidget {
  const BackgroundToolControls({super.key, required this.event});

  static const double _phoneTouchTarget = 44.0;

  final CanonicalEvent event;

  Widget _actionButton(
    BuildContext context, {
    required Key key,
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    final isMobile = AppPlatform.isMobile;
    return Semantics(
      button: true,
      label: label,
      child: IconButton(
        key: key,
        tooltip: label,
        style: isMobile
            ? IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(_phoneTouchTarget, _phoneTouchTarget),
                maximumSize: const Size(_phoneTouchTarget, _phoneTouchTarget),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
              )
            : ConversationActionStyle.buttonStyle,
        visualDensity: isMobile ? VisualDensity.standard : VisualDensity.compact,
        constraints: isMobile
            ? const BoxConstraints.tightFor(
                width: _phoneTouchTarget,
                height: _phoneTouchTarget,
              )
            : ConversationActionStyle.constraints,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: Icon(
          icon,
          size: ConversationActionStyle.iconSize,
          color: ConversationActionStyle.iconColor(context),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scope = BackgroundToolControlsScope.maybeOf(context);
    final toolCallId = event.toolCallId;
    final toolName = event.toolName;
    if (scope == null ||
        toolCallId == null ||
        toolCallId.isEmpty ||
        toolName == null ||
        !scope.supportsTool(toolName)) {
      return const SizedBox.shrink();
    }
    final isRunning = event.status == EventStatus.running;
    final taskRunning = event.background?.isRunning ?? false;
    // The row's way into the Background tasks tab. It exists only for a call
    // that already carries a background record and only while the panel is
    // reachable; the x below stays the row's own cancel control.
    final openBackgroundTasks = event.background == null
        ? null
        : RightPanelOpenIntent.maybeOpenBackgroundTasks(context);
    if (!isRunning && !taskRunning && openBackgroundTasks == null) {
      return const SizedBox.shrink();
    }

    final localizations = AppLocalizations.of(context)!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (openBackgroundTasks != null)
          _actionButton(
            context,
            key: Key('tool_open_background_tasks_$toolCallId'),
            label: localizations.openBackgroundTasksTooltip,
            icon: Icons.list_alt_rounded,
            onPressed: openBackgroundTasks,
          ),
        if (isRunning && !taskRunning)
          TextButton(
            key: Key('tool_send_to_background_$toolCallId'),
            style: TextButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () async {
              try {
                await scope.onSendToBackground(toolCallId);
              } catch (_) {
                if (!context.mounted) return;
                ToastUtils.showError(
                  context,
                  localizations.backgroundTasksActionNotSent,
                  key: const ValueKey('background-tasks-action-not-sent'),
                );
              }
            },
            child: Text(
              localizations.sendToBackground,
              style: TextStyle(
                fontSize: 11.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (isRunning || taskRunning)
          _actionButton(
            context,
            key: Key('tool_cancel_call_$toolCallId'),
            label: localizations.cancelToolCall,
            icon: Icons.close_rounded,
            onPressed: () => scope.onCancelToolCall(toolCallId),
          ),
      ],
    );
  }
}

String _shortBackgroundTaskId(String taskId) =>
    taskId.length > 8 ? taskId.substring(0, 8) : taskId;

/// Frozen first-entry badge of a tool call that moved to the background.
///
/// Shows the localized chip, short task id (LTR-isolated in RTL), and moved
/// timestamp so the row stays visually distinct from a foreground call and
/// matches after reloading from history.
class BackgroundToolBadge extends StatelessWidget {
  const BackgroundToolBadge({super.key, required this.event});

  final CanonicalEvent event;

  @override
  Widget build(BuildContext context) {
    final background = event.background;
    if (background == null) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final chipKeyId = event.toolCallId ?? event.id;
    final movedAt = background.movedAt;
    final movedAtText = movedAt == null
        ? ''
        : EventMetadataFormatter.timestampText(movedAt, context);

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            key: Key('tool_background_chip_$chipKeyId'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: colorScheme.primary.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.schedule_rounded,
                  size: 11,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    l10n.backgroundChipLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.text(
                      context,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: background.taskId,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                _shortBackgroundTaskId(background.taskId),
                key: Key('tool_background_task_id_${background.taskId}'),
                style: AppTypography.mono(
                  fontSize: 10.5,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          if (movedAt != null && movedAtText.isNotEmpty)
            Tooltip(
              message: EventMetadataFormatter.dateTooltip(movedAt, context),
              child: Text(
                movedAtText,
                key: Key('tool_background_moved_at_${background.taskId}'),
                style: AppTypography.text(
                  context,
                  fontSize: 10.5,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// System notification row for the machine-origin second entry of a background
/// tool call. Styled like the compaction and fork markers, never a user bubble.
class BackgroundResultEventTile extends StatefulWidget {
  const BackgroundResultEventTile({super.key, required this.event});

  final CanonicalEvent event;

  @override
  State<BackgroundResultEventTile> createState() =>
      _BackgroundResultEventTileState();
}

class _BackgroundResultEventTileState extends State<BackgroundResultEventTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final taskId = widget.event.backgroundTaskId;
    final keyId = taskId ?? widget.event.id;
    final statusLabel = _statusLabel(l10n);
    final (icon, iconColor) = switch (widget.event.status) {
      EventStatus.error => (Icons.error_outline, colorScheme.error),
      EventStatus.cancelled => (
        Icons.cancel_outlined,
        colorScheme.onSurfaceVariant,
      ),
      _ => (Icons.check_circle_outline, colorScheme.primary),
    };
    final timestampText = EventMetadataFormatter.timestampText(
      widget.event.timestamp,
      context,
    );
    final body = widget.event.text.trim();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Expanded(child: Divider(color: colorScheme.outlineVariant)),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.85,
                  ),
                  child: Semantics(
                    label: statusLabel,
                    button: body.isNotEmpty,
                    child: InkWell(
                      key: Key('background-result-event-$keyId'),
                      onTap: body.isEmpty
                          ? null
                          : () => setState(() => _expanded = !_expanded),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon, size: 15, color: iconColor),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                statusLabel,
                                key: Key('background-result-status-$keyId'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.text(
                                  context,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (taskId != null && taskId.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: taskId,
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    _shortBackgroundTaskId(taskId),
                                    key: Key('background-result-task-id-$keyId'),
                                    style: AppTypography.mono(
                                      fontSize: 10.5,
                                      color: colorScheme.onSurfaceVariant
                                          .withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (timestampText.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Text(
                                timestampText,
                                style: AppTypography.text(
                                  context,
                                  fontSize: 10.5,
                                  color: colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                            if (body.isNotEmpty) ...[
                              const SizedBox(width: 2),
                              Icon(
                                _expanded
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                size: 16,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: Divider(color: colorScheme.outlineVariant)),
              ],
            ),
          ),
          if (_expanded && body.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor.withValues(
                  alpha: 0.5,
                ),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colorScheme.onSurface.withValues(alpha: 0.08),
                ),
              ),
              child: Directionality(
                textDirection: TextUtils.getTextDirection(body),
                child: SelectableText(
                  body,
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _statusLabel(AppLocalizations l10n) =>
      switch (widget.event.backgroundTaskStatus) {
        'error' || 'failed' => l10n.backgroundResultFailed,
        'timedOut' || 'timed_out' => l10n.backgroundResultTimedOut,
        'cancelled' => l10n.backgroundResultCancelled,
        'interrupted' => l10n.backgroundResultInterrupted,
        _ => l10n.backgroundResultFinished,
      };
}
