import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'tool_execution_callbacks.dart';

/// Appends one tool result to history and hands it to the live event owner.
///
/// The row itself carries the additive `background` block of a moved call, so a
/// reopened conversation keeps the task's terminal state after the durable
/// record is gone.
Future<void> appendToolResultMessage(
  ToolExecutionCallbacks callbacks,
  ContinuationCheckpointCoordinator checkpointCoordinator,
  ToolCall toolCall,
  ToolExecutionResult result, {
  DateTime? startedAt,
  DateTime? terminalAt,
  int? runtimeMs,
  Map<String, dynamic>? background,
}) {
  checkpointCoordinator.promoteCompletedToolResult(
    Message(
      role: MessageRole.tool,
      toolResult: result,
      toolCallId: toolCall.id,
      metadata: {
        'tool_call_id': toolCall.id,
        'is_error': result.isError,
        'started_at': ?startedAt?.toIso8601String(),
        'terminal_at': ?terminalAt?.toIso8601String(),
        'runtime_ms': ?runtimeMs,
        'background': ?background,
      },
    ),
  );
  if (callbacks is TypedToolExecutionCallbacks) {
    return (callbacks as TypedToolExecutionCallbacks).addTypedToolMessage(
      toolCall,
      result,
      startedAt: startedAt,
      terminalAt: terminalAt,
      runtimeMs: runtimeMs,
      background: background,
    );
  }
  // Only the runner's typed callbacks persist a background block.
  return callbacks.addToolMessage(
    toolCall,
    result.displayText,
    isError: result.isError,
    startedAt: startedAt,
    terminalAt: terminalAt,
    runtimeMs: runtimeMs,
  );
}
