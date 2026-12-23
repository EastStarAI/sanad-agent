import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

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

  final CanonicalEvent event;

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
          Semantics(
            button: true,
            label: localizations.openBackgroundTasksTooltip,
            child: IconButton(
              key: Key('tool_open_background_tasks_$toolCallId'),
              tooltip: localizations.openBackgroundTasksTooltip,
              style: ConversationActionStyle.buttonStyle,
              visualDensity: VisualDensity.compact,
              constraints: ConversationActionStyle.constraints,
              padding: EdgeInsets.zero,
              onPressed: openBackgroundTasks,
              icon: Icon(
                Icons.list_alt_rounded,
                size: ConversationActionStyle.iconSize,
                color: ConversationActionStyle.iconColor(context),
              ),
            ),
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
            onPressed: () => scope.onSendToBackground(toolCallId),
            child: Text(
              localizations.sendToBackground,
              style: TextStyle(
                fontSize: 11.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        Semantics(
          button: true,
          label: localizations.cancelToolCall,
          child: IconButton(
            key: Key('tool_cancel_call_$toolCallId'),
            tooltip: localizations.cancelToolCall,
            style: ConversationActionStyle.buttonStyle,
            visualDensity: VisualDensity.compact,
            constraints: ConversationActionStyle.constraints,
            padding: EdgeInsets.zero,
            onPressed: () => scope.onCancelToolCall(toolCallId),
            icon: Icon(
              Icons.close_rounded,
              size: ConversationActionStyle.iconSize,
              color: ConversationActionStyle.iconColor(context),
            ),
          ),
        ),
      ],
    );
  }
}
