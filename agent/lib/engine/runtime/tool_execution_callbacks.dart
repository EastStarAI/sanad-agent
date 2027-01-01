import '../../core/models/tool_call.dart';
import '../../core/models/view_image_media_metadata.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';

typedef ToolEventCallback =
    Future<void> Function({
      required String toolName,
      String? input,
      String? output,
      ViewImageMediaMetadata? media,
      required bool isError,
      required bool isStart,
      String? toolRunId,
      DateTime? startedAt,
      DateTime? terminalAt,
      int? runtimeMs,
      // Typed outcome wire value (for example `permission_denied`).
      String? errorCode,
      // User-facing failure text when the result also carries model-directed
      // instructions; additive, older consumers keep the result text.
      String? displayError,
      // Additive background state of a call that moved out of the turn. An
      // older consumer ignores the unknown key.
      Map<String, dynamic>? background,
      // Additive start-event permission: false when this turn may not move a
      // background-capable call; absent means allowed.
      bool? backgroundMove,
      // Additive execution evidence: true when the call really began running
      // (its permission gate passed or it needed none).
      bool? executionStarted,
    });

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

/// The history view behind "one paid request per call id and arguments in a
/// user turn".
abstract interface class PaidToolHistory {
  /// The stored result of this exact call since [turnStartIndex], if any.
  ToolExecutionResult? paidResultInTurn(ToolCall toolCall, int turnStartIndex);

  /// Whether the latest assistant call with [toolCallId] already has a result.
  bool isLatestCallAnswered(String toolCallId);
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
