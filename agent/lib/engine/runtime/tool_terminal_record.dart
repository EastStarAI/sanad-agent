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

  /// Wire keys of the Stop-class result envelope. They are the same keys the
  /// direct execution backend and `ShellExecuteTool._refusal` already emit, so
  /// one cancelled command has exactly one shape on every path.
  static const resultIsErrorKey = 'isError';
  static const resultOutputKey = 'output';
  static const resultDurationKey = 'duration_ms';
  static const resultTerminalReasonKey = 'terminal_reason';

  static const cancelledTerminalReason = 'cancelled_by_user';
  static const interruptedTerminalReason = 'daemon_interrupted';

  factory ToolTerminalRecord.cancelled({
    required String sessionId,
    required String toolCallId,
    required String toolName,
    required String runId,
    String? modelStepId,
    required int generation,
    int? revision,
    String reason = 'user_stop',
    String message = cancelledMessage,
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
      message: message,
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

  /// True for the two Stop-class terminals whose model-visible result must
  /// carry the elapsed duration: an explicit user Stop and an unexpected daemon
  /// interruption recovered from durable state.
  bool get carriesResultEnvelope =>
      status == ToolTerminalStatus.cancelled ||
      status == ToolTerminalStatus.interrupted;

  /// Elapsed wall time of the call in whole milliseconds, derived from the
  /// durable timestamps so it survives a daemon restart.
  int get durationMs {
    final elapsed = terminalAt.difference(startedAt).inMilliseconds;
    return elapsed < 0 ? 0 : elapsed;
  }

  /// Terminal reason reported inside the envelope.
  String get terminalReason => status == ToolTerminalStatus.interrupted
      ? interruptedTerminalReason
      : cancelledTerminalReason;

  /// The single serializer for a Stop-class result: `{isError, output,
  /// duration_ms, terminal_reason}` with integer milliseconds. [message] stays
  /// the canonical phrase and becomes `output`, so consumers that match on the
  /// text keep working.
  Map<String, dynamic> toResultEnvelope() => {
    resultIsErrorKey: isError,
    resultOutputKey: message,
    resultDurationKey: durationMs,
    resultTerminalReasonKey: terminalReason,
  };

  /// Model-visible projection of this record: the serialized envelope for a
  /// Stop-class terminal, and the plain message for every other terminal, whose
  /// result shape must stay unchanged.
  String get resultContent =>
      carriesResultEnvelope ? jsonEncode(toResultEnvelope()) : message;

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
      message: _restoredMessage(raw['result'], status: status),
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

  /// Inverse of [resultContent] for the durable `result` field: a Stop-class
  /// envelope restores its `output` as the record message, while any other
  /// result is already the message and is returned untouched.
  static String _restoredMessage(
    Object? raw, {
    required ToolTerminalStatus status,
  }) {
    final stored = raw?.toString() ?? '';
    final isStopClass =
        status == ToolTerminalStatus.cancelled ||
        status == ToolTerminalStatus.interrupted;
    if (!isStopClass || !stored.startsWith('{')) return stored;
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! Map) return stored;
      final output = decoded[resultOutputKey];
      final hasEnvelope =
          decoded.containsKey(resultDurationKey) &&
          decoded.containsKey(resultTerminalReasonKey);
      return hasEnvelope && output is String ? output : stored;
    } on FormatException {
      return stored;
    }
  }

  bool get isTerminalCancelled => status == ToolTerminalStatus.cancelled;
}
