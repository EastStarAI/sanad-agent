import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/format_utils.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Supplies the background tool controls to every tool row in the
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
    this.online = true,
    required super.child,
  });

  /// Tool names the Agent accepts `tool_background_request` for.
  final Set<String> backgroundCapableTools;

  /// Sends one move request for the named tool call.
  final Future<void> Function(String toolCallId) onSendToBackground;

  /// Sends one cancel request for the named tool call.
  final Future<void> Function(String toolCallId) onCancelToolCall;

  /// Whether the presented Agent is reachable; background controls stay
  /// visible but disabled while it is offline.
  final bool online;

  bool supportsTool(String toolName) => backgroundCapableTools.contains(toolName);

  static BackgroundToolControlsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BackgroundToolControlsScope>();

  @override
  bool updateShouldNotify(BackgroundToolControlsScope oldWidget) =>
      oldWidget.backgroundCapableTools != backgroundCapableTools ||
      oldWidget.onSendToBackground != onSendToBackground ||
      oldWidget.onCancelToolCall != onCancelToolCall ||
      oldWidget.online != online;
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
      (cubit) => cubit.state.getForAgent(deviceId ?? '').backgroundCapableTools,
    );
    final online = context.select<DeviceCubit?, bool>((deviceCubit) {
      if (deviceCubit == null) return true;
      final agents = switch (deviceCubit.state) {
        DeviceActive(:final activeAgent, :final agents) => [activeAgent, ...agents],
        DeviceNoActive(:final agents) => agents,
        _ => const <DeviceConfig>[],
      };
      final matching = agents.where(
        (agent) => agent.id == deviceId || (deviceId != null && agent.representsDeviceId(deviceId!)),
      );
      return matching.any((agent) => agent.isOnline);
    });
    final input = context.read<ConversationInputCubit>();
    return BackgroundToolControlsScope(
      backgroundCapableTools: tools,
      onSendToBackground: (toolCallId) => input.requestToolBackground(toolCallId: toolCallId),
      onCancelToolCall: (toolCallId) => input.cancelToolCall(toolCallId: toolCallId),
      online: online,
      child: child,
    );
  }
}

/// Which start-side control a [BackgroundToolControls] renders.
///
/// The row places them in one fixed order - Send to background, the background
/// mark, Stop - and only one of Send and Stop applies at a time.
enum BackgroundToolControlSlot { send, stop }

/// The one icon-only start control of a running tool row.
///
/// The row follows the Agent's events: this widget never writes a terminal
/// state. A foreground call that still runs gets Send to background; a task
/// that already runs in the background gets Stop. A settled row gets nothing.
class BackgroundToolControls extends StatelessWidget {
  const BackgroundToolControls({
    super.key,
    required this.event,
    required this.slot,
  });

  static const double _phoneActionWidth = 48.0;

  final CanonicalEvent event;
  final BackgroundToolControlSlot slot;

  Widget _actionButton(
    BuildContext context, {
    required Key key,
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback? onPressed,
  }) {
    final isMobile = AppPlatform.isMobile;
    // Width only: the row's content height is the control's height, so a
    // control never makes its row taller than a plain one or reaches into the
    // neighbouring rows.
    final BoxConstraints constraints = BoxConstraints.tightFor(
      width: isMobile ? _phoneActionWidth : ConversationActionStyle.buttonSize,
    );
    return Semantics(
      button: true,
      label: label,
      child: IconButton(
        key: key,
        tooltip: label,
        style: isMobile
            ? IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
              )
            : ConversationActionStyle.buttonStyle,
        visualDensity: VisualDensity.standard,
        constraints: constraints,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: Icon(
          icon,
          size: ConversationActionStyle.iconSize,
          color: color,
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
    final localizations = AppLocalizations.of(context)!;
    final disabledLabel = localizations.backgroundTaskStopOfflineTooltip;

    if (slot == BackgroundToolControlSlot.stop) {
      if (!taskRunning) return const SizedBox.shrink();
      return _actionButton(
        context,
        key: Key('tool_cancel_call_$toolCallId'),
        label: scope.online ? localizations.stopToolCall : disabledLabel,
        icon: Icons.stop_rounded,
        color: ConversationActionStyle.iconColor(context),
        onPressed: scope.online ? () => scope.onCancelToolCall(toolCallId) : null,
      );
    }
    if (!isRunning || event.background != null) return const SizedBox.shrink();
    if (!event.backgroundMoveAllowed) return const SizedBox.shrink();
    return _actionButton(
      context,
      key: Key('tool_send_to_background_$toolCallId'),
      label: scope.online ? localizations.sendToBackground : disabledLabel,
      icon: Icons.layers_outlined,
      color: ConversationActionStyle.iconColor(context),
      onPressed: scope.online
          ? () async {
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
            }
          : null,
    );
  }
}

String _shortBackgroundTaskId(String taskId) => taskId.length > 8 ? taskId.substring(0, 8) : taskId;

/// System notification row for the machine-origin second entry of a background
/// tool call. Styled like the compaction and fork markers, never a user bubble.
class BackgroundResultEventTile extends StatefulWidget {
  const BackgroundResultEventTile({super.key, required this.event});

  final CanonicalEvent event;

  @override
  State<BackgroundResultEventTile> createState() => _BackgroundResultEventTileState();
}

class _BackgroundResultEventTileState extends State<BackgroundResultEventTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isHook = widget.event.isHookOutput;
    final taskId = widget.event.backgroundTaskId;
    final keyId = isHook ? (widget.event.messageId ?? widget.event.id) : (taskId ?? widget.event.id);
    final statusLabel = isHook ? l10n.hookOutputLabel(widget.event.hookEvent) : _statusLabel(l10n);
    final hookSource = isHook ? widget.event.hookSource : null;
    final (icon, iconColor) = isHook
        ? (Icons.terminal_rounded, colorScheme.onSurfaceVariant)
        : switch (widget.event.status) {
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
                      key: Key(isHook ? 'hook-output-event-$keyId' : 'background-result-event-$keyId'),
                      onTap: body.isEmpty ? null : () => setState(() => _expanded = !_expanded),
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
                            if (hookSource != null && hookSource.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Text(
                                hookSource,
                                key: Key('hook-output-source-$keyId'),
                                style: AppTypography.mono(
                                  fontSize: 10.5,
                                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                                ),
                              ),
                            ],
                            if (!isHook && taskId != null && taskId.isNotEmpty) ...[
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
                                      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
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
                                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                            if (body.isNotEmpty) ...[
                              const SizedBox(width: 2),
                              Icon(
                                _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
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

  String _statusLabel(AppLocalizations l10n) => switch (widget.event.backgroundTaskStatus) {
    'error' || 'failed' => l10n.backgroundResultFailed,
    'timedOut' || 'timed_out' => l10n.backgroundResultTimedOut,
    'cancelled' => l10n.backgroundResultCancelled,
    'interrupted' => l10n.backgroundResultInterrupted,
    _ => l10n.backgroundResultFinished,
  };
}
