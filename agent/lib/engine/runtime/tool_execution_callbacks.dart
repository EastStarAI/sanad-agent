import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';

abstract interface class TypedToolExecutionCallbacks {
  Future<void> addTypedToolMessage(
    ToolCall toolCall,
    ToolExecutionResult result, {
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
    Map<String, dynamic>? background,
  });
}

/// Bridges history mutations from the coordinator back to the runner so the
/// coordinator never owns a history list.
abstract class ToolExecutionCallbacks {
  /// Appends a tool-result [Message] for [toolCall] with [result], notifies
  /// plugins, saves history, and deletes the suspended checkpoint for the
  /// tool call id.
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  });

  /// Returns true if a tool message with [toolCallId] already exists in
  /// history (used to avoid duplicate appends after sequential execution).
  bool isToolMessagePresent(String toolCallId);

  /// Persists the current history to the session manager.
  void saveHistory();

  /// Returns the current history length.
  int currentHistoryLength();

  /// Delivers pending steer messages into the last tool-result messages after
  /// a tool batch completes.
  void applyPendingSteerToToolResults(int numToolCalls);

  /// Returns the frozen image input support capability of the active turn.
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;
}
