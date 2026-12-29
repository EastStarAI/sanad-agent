import 'dart:convert';

/// Canonical terminal status for one tool call.
enum ToolTerminalStatus {
  running,
  done,
  error,
  cancelled,
  timedOut,
  interrupted,
}

/// Shared payload for live tool events and durable checkpoint/history records.
class ToolTerminalRecord {
  final String sessionId;
  final String toolCallId;
  final String toolName;
  final String runId;
  final String? modelStepId;
  final int generation;
  final int revision;
  final ToolTerminalStatus status;
  final String reason;
  final String message;
  final bool isError;
  final DateTime startedAt;
  final DateTime terminalAt;
  final String? cleanupOutcome;

  const ToolTerminalRecord({
    required this.sessionId,
    required this.toolCallId,
    required this.toolName,
    required this.runId,
    this.modelStepId,
    required this.generation,
    required this.revision,
    required this.status,
    required this.reason,
    required this.message,
    required this.isError,
    required this.startedAt,
    required this.terminalAt,
    this.cleanupOutcome,
  });

  static const cancelledMessage = 'Command cancelled by user.';
  static const stoppedByAssistantMessage =
      'Command stopped by the assistant.';
  static const userStopReason = 'user_stop';
  static const assistantStopReason = 'assistant_stop';

  factory ToolTerminalRecord.cancelled({
    required String sessionId,
    required String toolCallId,
    required String toolName,
    required String runId,
    String? modelStepId,
    required int generation,
    int? revision,
    String reason = userStopReason,
    String? message,
    String? cleanupOutcome,
    DateTime? startedAt,
  }) {
    final terminalAt = DateTime.now().toUtc();
    return ToolTerminalRecord(
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: toolName,
      runId: runId,
      modelStepId: modelStepId,
      generation: generation,
      revision: revision ?? DateTime.now().microsecondsSinceEpoch,
      status: ToolTerminalStatus.cancelled,
      reason: reason,
      message:
          message ??
          (reason == assistantStopReason
              ? stoppedByAssistantMessage
              : cancelledMessage),
      isError: true,
      startedAt: startedAt?.toUtc() ?? terminalAt,
      terminalAt: terminalAt,
      cleanupOutcome: cleanupOutcome,
    );
  }

  factory ToolTerminalRecord.interrupted({
    required String sessionId,
    required String toolCallId,
    required String toolName,
    required String runId,
    String? modelStepId,
    required int generation,
    required String message,
    String reason = 'daemon_interrupted',
    String? cleanupOutcome,
    DateTime? startedAt,
  }) {
    final terminalAt = DateTime.now().toUtc();
    return ToolTerminalRecord(
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: toolName,
      runId: runId,
      modelStepId: modelStepId,
      generation: generation,
      revision: terminalAt.microsecondsSinceEpoch,
      status: ToolTerminalStatus.interrupted,
      reason: reason,
      message: message,
      isError: true,
      startedAt: startedAt?.toUtc() ?? terminalAt,
      terminalAt: terminalAt,
      cleanupOutcome: cleanupOutcome,
    );
  }

  bool get _isStopClass =>
      status == ToolTerminalStatus.cancelled ||
      status == ToolTerminalStatus.interrupted;

  String get _stopClassTerminalReason {
    switch (status) {
      case ToolTerminalStatus.cancelled:
        return reason == assistantStopReason
            ? 'stopped_by_assistant'
            : 'cancelled_by_user';
      case ToolTerminalStatus.interrupted:
        return 'agent_interrupted';
      default:
        return reason;
    }
  }

  /// Canonical tool result content for this terminal record.
  ///
  /// Stop-class terminals project one uniform JSON envelope
  /// `{isError, output, duration_ms, terminal_reason}` so the model receives
  /// elapsed time and the typed reason. Every other status keeps its plain
  /// [message].
  String get resultContent {
    if (!_isStopClass) return message;
    final elapsedMs = terminalAt.difference(startedAt).inMilliseconds;
    return jsonEncode({
      'isError': isError,
      'output': message,
      'duration_ms': elapsedMs < 0 ? 0 : elapsedMs,
      'terminal_reason': _stopClassTerminalReason,
    });
  }

  Map<String, dynamic> toCheckpointOutput({
    required Map<String, dynamic> arguments,
  }) {
    return {
      'session_id': sessionId,
      'tool_call_id': toolCallId,
      'tool_name': toolName,
      'arguments': arguments,
      'result': resultContent,
      'is_error': isError,
      'sent_to_provider': false,
      'status': status.name,
      'reason': reason,
      'run_id': runId,
      if (modelStepId != null) 'model_step_id': modelStepId,
      'generation': generation,
      'revision': revision,
      'started_at': startedAt.toIso8601String(),
      'terminal_at': terminalAt.toIso8601String(),
      if (cleanupOutcome != null) 'cleanup_outcome': cleanupOutcome,
    };
  }

  Map<String, dynamic> toHistoryMetadata({String? modelStepId}) {
    return {
      'session_id': sessionId,
      'tool_call_id': toolCallId,
      'run_id': runId,
      'generation': generation,
      'revision': revision,
      'status': status.name,
      'reason': reason,
      'is_error': isError,
      'started_at': startedAt.toIso8601String(),
      'terminal_at': terminalAt.toIso8601String(),
      'runtime_ms': terminalAt.difference(startedAt).inMilliseconds,
      'model_step_id': ?(modelStepId ?? this.modelStepId),
      'cleanup_outcome': ?cleanupOutcome,
    };
  }

  static ToolTerminalRecord? fromCheckpointOutput(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final toolCallId = raw['tool_call_id']?.toString();
    if (toolCallId == null || toolCallId.isEmpty) return null;
    final statusName = raw['status']?.toString();
    final status = ToolTerminalStatus.values.firstWhere(
      (value) => value.name == statusName,
      orElse: () => (raw['is_error'] == true)
          ? ToolTerminalStatus.error
          : ToolTerminalStatus.done,
    );
    return ToolTerminalRecord(
      sessionId: raw['session_id']?.toString() ?? '',
      toolCallId: toolCallId,
      toolName: raw['tool_name']?.toString() ?? 'unknown_tool',
      runId: raw['run_id']?.toString() ?? '',
      modelStepId: raw['model_step_id']?.toString(),
      generation: raw['generation'] is int
          ? raw['generation'] as int
          : int.tryParse(raw['generation']?.toString() ?? '') ?? 0,
      revision: raw['revision'] is int
          ? raw['revision'] as int
          : int.tryParse(raw['revision']?.toString() ?? '') ?? 0,
      status: status,
      reason: raw['reason']?.toString() ?? '',
      message: _restoreMessage(status, raw['result']),
      isError: raw['is_error'] == true,
      startedAt:
          DateTime.tryParse(raw['started_at']?.toString() ?? '') ??
          DateTime.tryParse(raw['terminal_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      terminalAt:
          DateTime.tryParse(raw['terminal_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      cleanupOutcome: raw['cleanup_outcome']?.toString(),
    );
  }

  /// Restores the durable phrase from a Stop-class result envelope.
  ///
  /// Legacy plain-string records and non-Stop statuses keep their result
  /// untouched, so ordinary JSON tool payloads are never re-read as an
  /// envelope.
  static String _restoreMessage(ToolTerminalStatus status, dynamic result) {
    final text = result?.toString() ?? '';
    if (status != ToolTerminalStatus.cancelled &&
        status != ToolTerminalStatus.interrupted) {
      return text;
    }
    if (result is! String) return text;
    try {
      final decoded = jsonDecode(result);
      if (decoded is Map &&
          decoded['output'] is String &&
          decoded.containsKey('duration_ms') &&
          decoded.containsKey('terminal_reason')) {
        return decoded['output'] as String;
      }
    } catch (_) {
      return text;
    }
    return text;
  }

  bool get isTerminalCancelled => status == ToolTerminalStatus.cancelled;
}
