import 'dart:convert';

import '../../core/models/tool_execution_result.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import 'background_tool_task.dart';
import 'run_cancellation_scope.dart';

/// The terminal status of one settled background task.
///
/// The winner between a natural end and a cancellation is decided once,
/// where the execution really ends, and never re-read from the scope at
/// settlement time: a Stop pressed after the execution ended but while its
/// output still drains must not relabel the finished work (and must not
/// suppress its wake). The direct shell backend stamps that decision into
/// its result payload — `exit_code` for a command that exited on its own,
/// `terminal_reason` for a timeout or cancellation — so a shell result
/// carrying either key keeps the status its execution earned. Every other
/// result (and a shell result with neither key, like a failed spawn) keeps
/// the scope-reason reading this owner had before.
BackgroundToolTaskStatus backgroundTerminalStatus(
  BackgroundToolTask task,
  ToolExecutionResult result,
) {
  if (task.toolName == 'shell_execute') {
    final winner = _shellWinner(result);
    if (winner != null) return winner;
  }
  if (result.errorCode == ToolResultErrorCode.timedOut ||
      task.cancellationScope.reason == RunCancellationReason.timeout) {
    return BackgroundToolTaskStatus.timedOut;
  }
  if (task.cancellationScope.reason != null) {
    return BackgroundToolTaskStatus.cancelled;
  }
  return result.isError
      ? BackgroundToolTaskStatus.error
      : BackgroundToolTaskStatus.done;
}

/// The status the shell execution itself decided, from its result payload,
/// or null when the payload decides nothing.
BackgroundToolTaskStatus? _shellWinner(ToolExecutionResult result) {
  final Map<String, dynamic>? payload;
  try {
    final decoded = jsonDecode(result.displayText);
    payload = decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
  if (payload == null) return null;
  if (payload.containsKey('exit_code')) {
    return result.isError
        ? BackgroundToolTaskStatus.error
        : BackgroundToolTaskStatus.done;
  }
  return switch (payload['terminal_reason']) {
    'timed_out' => BackgroundToolTaskStatus.timedOut,
    'cancelled_by_user' ||
    'stopped_by_assistant' ||
    'agent_interrupted' ||
    'superseded' => BackgroundToolTaskStatus.cancelled,
    _ => null,
  };
}
