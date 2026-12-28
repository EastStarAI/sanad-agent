import '../../capabilities/registry/tools_registry.dart';
import '../../core/models/tool_call.dart';

/// Owns the per-call background-move and restart-replay safety decisions for a
/// tool-call batch, so the coordinator asks one owner instead of re-deriving
/// capability and action gating at every start event and checkpoint.
class ToolCallMoveGate {
  const ToolCallMoveGate(this.registry);

  final ToolsRegistry registry;

  /// The additive start-event flag: false only for a background-capable call
  /// whose turn or action may not move it. Absent (null) means the move is
  /// allowed.
  bool? backgroundMoveFlag(ToolCall toolCall) {
    final tool = registry.getTool(toolCall.name);
    if (tool == null || !tool.backgroundCapable) return null;
    if (!registry.backgroundToolsAllowed) return false;
    return tool.backgroundCapableFor(toolCall.arguments) ? null : false;
  }

  /// Tool-call ids whose call may not move to the background this turn.
  List<String> backgroundMoveBlockedIds(Iterable<ToolCall> toolCalls) => [
    for (final toolCall in toolCalls)
      if (backgroundMoveFlag(toolCall) == false) toolCall.id,
  ];

  /// Restart replay safety for each call in the batch, keyed by call id.
  Map<String, bool> restartReplaySafety(Iterable<ToolCall> toolCalls) => {
    for (final toolCall in toolCalls)
      toolCall.id: registry.isRestartReplaySafe(
        toolCall.name,
        toolCall.arguments,
      ),
  };
}
