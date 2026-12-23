/// Wire and durable models for Plan 566 atomic pending-steer send-now.
library;

/// Daemon-owned marker on the promoted work item's durable event metadata when
/// Send now cancelled a compaction. The runner continues that batch without
/// bouncing back into compaction for its first logical step.
const String compactionCancelPromotedKey = 'compaction_cancel_promoted';

/// Result outcomes of `session.pending_steer_send_now`.
enum PendingSteerSendNowOutcome {
  promoted,
  alreadyDelivered,
  alreadyCancelled,
  notFound,
  error;

  String get wireName => switch (this) {
    promoted => 'promoted',
    alreadyDelivered => 'already_delivered',
    alreadyCancelled => 'already_cancelled',
    notFound => 'not_found',
    error => 'error',
  };
}

/// Stable error codes for the result `error` object.
class PendingSteerSendNowErrorCodes {
  static const String pendingSteerNotFound = 'pending_steer_not_found';
  static const String pendingSteerUnsupported = 'pending_steer_unsupported';
  static const String sessionNotFound = 'session_not_found';
  static const String invalidRequest = 'invalid_request';
  static const String storageUnavailable = 'storage_unavailable';
  static const String requestConflict = 'request_conflict';
}

/// One promoted root user message entry carried by the result and receipt.
class PromotedSteerEntry {
  final String messageId;
  final String turnId;
  final String requestId;
  final String role;
  final String inputKind;
  final bool replayEligible;

  const PromotedSteerEntry({
    required this.messageId,
    required this.turnId,
    required this.requestId,
    this.role = 'user',
    this.inputKind = 'root_turn',
    this.replayEligible = true,
  });

  Map<String, dynamic> toJson() => {
    'message_id': messageId,
    'turn_id': turnId,
    'request_id': requestId,
    'role': role,
    'input_kind': inputKind,
    'replay_eligible': replayEligible,
  };

  factory PromotedSteerEntry.fromJson(Map<String, dynamic> json) {
    return PromotedSteerEntry(
      messageId: json['message_id']?.toString() ?? '',
      turnId: json['turn_id']?.toString() ?? '',
      requestId: json['request_id']?.toString() ?? '',
      role: json['role']?.toString() ?? 'user',
      inputKind: json['input_kind']?.toString() ?? 'root_turn',
      replayEligible: json['replay_eligible'] == true,
    );
  }
}

/// Wire result payload (and stored receipt projection) of send-now.
class PendingSteerSendNowResult {
  final String requestId;
  final String sessionId;
  final String targetMessageId;
  final PendingSteerSendNowOutcome outcome;
  final String? interruptedTurnId;
  final List<String> stoppedToolCallIds;
  final List<PromotedSteerEntry> promoted;
  final String? errorCode;
  final String? errorMessage;

  const PendingSteerSendNowResult({
    required this.requestId,
    required this.sessionId,
    required this.targetMessageId,
    required this.outcome,
    this.interruptedTurnId,
    this.stoppedToolCallIds = const [],
    this.promoted = const [],
    this.errorCode,
    this.errorMessage,
  });

  Map<String, dynamic> toPayload() => {
    'request_id': requestId,
    'session_id': sessionId,
    'target_message_id': targetMessageId,
    'outcome': outcome.wireName,
    if (interruptedTurnId != null) 'interrupted_turn_id': interruptedTurnId,
    'stopped_tool_call_ids': stoppedToolCallIds,
    'promoted': promoted.map((entry) => entry.toJson()).toList(),
    if (errorCode != null || errorMessage != null)
      'error': {
        if (errorCode != null) 'code': errorCode,
        if (errorMessage != null) 'message': errorMessage,
      },
  };
}

/// Durable send-now receipt keyed `(session_id, request_id)`.
///
/// Written only for `promoted` outcomes in the promotion transaction; no-op
/// and error outcomes persist no receipt.
class PendingSteerSendNowReceipt {
  final String sessionId;
  final String requestId;
  final String targetMessageId;
  final String outcome;
  final String? interruptedTurnId;
  final List<String> stoppedToolCallIds;
  final List<PromotedSteerEntry> promoted;
  final String? errorCode;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;

  const PendingSteerSendNowReceipt({
    required this.sessionId,
    required this.requestId,
    required this.targetMessageId,
    required this.outcome,
    this.interruptedTurnId,
    this.stoppedToolCallIds = const [],
    this.promoted = const [],
    this.errorCode,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
  });

  PendingSteerSendNowResult toResult() {
    return PendingSteerSendNowResult(
      requestId: requestId,
      sessionId: sessionId,
      targetMessageId: targetMessageId,
      outcome: PendingSteerSendNowOutcome.values.firstWhere(
        (value) => value.wireName == outcome,
        orElse: () => PendingSteerSendNowOutcome.error,
      ),
      interruptedTurnId: interruptedTurnId,
      stoppedToolCallIds: stoppedToolCallIds,
      promoted: promoted,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}
