import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';
import '../agent_runner.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'runner_steer_callbacks.dart';
import 'tool_execution_coordinator.dart';
import 'tool_result_message.dart';

/// Bridges [ToolExecutionCoordinator] history mutations back to the runner
/// so the coordinator never owns a history list.
class RunnerToolCallbacks
    implements
        ToolExecutionCallbacks,
        TypedToolExecutionCallbacks,
        PaidToolHistory {
  final AgentRunner _runner;

  RunnerToolCallbacks(this._runner);

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) => addTypedToolMessage(
    toolCall,
    ToolExecutionResult.text(
      result,
      isError: isError,
      errorCode: isError ? ToolResultErrorCode.executionFailed : null,
    ),
    startedAt: startedAt,
    terminalAt: terminalAt,
    runtimeMs: runtimeMs,
  );

  @override
  Future<void> addTypedToolMessage(
    ToolCall toolCall,
    ToolExecutionResult result, {
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
    Map<String, dynamic>? background,
  }) async {
    final toolMessage = buildToolResultMessage(
      sessionManager: _runner.sessionManager,
      sessionId: _runner.sessionId,
      toolCall: toolCall,
      result: result,
      runId: _runner.authoritativeRunId,
      modelStepId: _runner.currentModelStepId,
      startedAt: startedAt,
      terminalAt: terminalAt,
      runtimeMs: runtimeMs,
      background: background,
    );
    _runner.history.add(toolMessage);
    await _runner.pluginManager.notifyMessage(
      toolMessage.copyWith(clearToolResult: true),
    );
    _runner.saveHistoryAfterToolResult(toolCall.id);
  }

  @override
  bool isToolMessagePresent(String toolCallId) {
    return _runner.history.any(
      (m) => m.role == MessageRole.tool && m.toolCallId == toolCallId,
    );
  }

  @override
  ToolExecutionResult? paidResultInTurn(ToolCall toolCall, int turnStartIndex) {
    final history = _runner.history;
    for (var i = turnStartIndex; i < history.length; i++) {
      final asked =
          history[i].toolCalls?.any(
            (call) =>
                call.id == toolCall.id &&
                call.name == toolCall.name &&
                ContinuationCheckpointCoordinator.jsonLikeEquals(
                  call.arguments,
                  toolCall.arguments,
                ),
          ) ??
          false;
      if (!asked) continue;
      for (final message in history.skip(i + 1)) {
        if (message.role != MessageRole.tool) break;
        if (message.toolCallId == toolCall.id) return message.toolResult;
      }
    }
    return null;
  }

  @override
  bool isLatestCallAnswered(String toolCallId) {
    final history = _runner.history;
    final asked = history.lastIndexWhere(
      (m) => m.toolCalls?.any((call) => call.id == toolCallId) ?? false,
    );
    return history
        .skip(asked + 1)
        .any((m) => m.role == MessageRole.tool && m.toolCallId == toolCallId);
  }

  @override
  void saveHistory() => _runner.saveHistory();

  @override
  int currentHistoryLength() => _runner.history.length;

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {
    _runner.steerCoordinator.applyPendingSteerToToolResults(
      numToolCalls,
      RunnerSteerCallbacks(_runner),
    );
  }

  @override
  RouteImageSupport currentImageSupport() => _runner.turnImageSupport;
}
