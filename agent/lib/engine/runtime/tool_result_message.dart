import '../../capabilities/runtime/workspace_tool_path_identity.dart';
import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../evolution/session_manager.dart';

/// Builds the durable tool-result [Message], including the workspace-bound
/// provenance that history later replays without consulting current links.
Message buildToolResultMessage({
  required SessionManager sessionManager,
  required String sessionId,
  required ToolCall toolCall,
  required ToolExecutionResult result,
  required String? runId,
  required String? modelStepId,
  DateTime? startedAt,
  DateTime? terminalAt,
  int? runtimeMs,
  Map<String, dynamic>? background,
}) {
  // Only a file tool needs workspace metadata, and only once per result.
  final workspaceMetadata =
      WorkspaceToolPathIdentity.filePathTools.contains(toolCall.name)
      ? sessionManager.getSessionMetadata(sessionId)
      : null;
  return Message(
    role: MessageRole.tool,
    toolResult: result,
    toolCallId: toolCall.id,
    metadata: {
      'run_id': ?runId,
      'tool_call_id': toolCall.id,
      'model_step_id': ?modelStepId,
      'is_error': result.isError,
      'display_error': ?result.displayError,
      'started_at': ?startedAt?.toIso8601String(),
      'terminal_at': ?terminalAt?.toIso8601String(),
      'runtime_ms': ?runtimeMs,
      // The additive background block of a moved call. It rides the result
      // row itself so a reopened history keeps the task's terminal state even
      // after the durable task record is gone.
      'background': ?background,
      ...WorkspaceToolPathIdentity.provenance(
        workspaceId: workspaceMetadata?['workspace_id']?.toString(),
        workspaceRoot: workspaceMetadata?['workspace_path']?.toString(),
        toolName: toolCall.name,
        arguments: toolCall.arguments,
      ),
    },
  );
}
