import 'dart:convert';

enum PendingSteerState { pending, delivering, delivered, cancelled, recovered }

class PendingSteerRecord {
  final String sessionId;
  final String requestId;
  final String runId;
  final int generation;
  final String text;
  final DateTime receivedAt;
  final PendingSteerState state;
  final int revision;
  final DateTime updatedAt;
  final String? messageId;
  final String? turnId;
  final String? anchorMessageId;
  final String? anchorToolCallId;
  final int? historyRevision;
  final String? deliveryMode;
  final String? sendNowRequestId;
  final List<String> attachmentIds;

  /// Whether the admitted request carried the foreground-only marker, so a
  /// later fresh turn promoted from this row keeps its own policy.
  final bool runCommandTurn;

  /// Public, path-free staged attachment descriptors in admitted order.
  ///
  /// Present on pending lifecycle rows when the admission rows are still
  /// readable; clients render the same attachment grid as delivered rows.
  final List<Map<String, dynamic>> attachments;

  const PendingSteerRecord({
    required this.sessionId,
    required this.requestId,
    required this.runId,
    required this.generation,
    required this.text,
    required this.receivedAt,
    required this.state,
    required this.revision,
    required this.updatedAt,
    this.messageId,
    this.turnId,
    this.anchorMessageId,
    this.anchorToolCallId,
    this.historyRevision,
    this.deliveryMode,
    this.sendNowRequestId,
    this.attachmentIds = const [],
    this.runCommandTurn = false,
    this.attachments = const [],
  });

  factory PendingSteerRecord.fromRow(Map<String, Object?> row) {
    return PendingSteerRecord(
      sessionId: row['session_id'] as String,
      requestId: row['request_id'] as String,
      runId: row['run_id'] as String,
      generation: row['generation'] as int,
      text: row['text'] as String,
      receivedAt: DateTime.parse(row['received_at'] as String).toUtc(),
      state: PendingSteerState.values.byName(row['state'] as String),
      revision: row['revision'] as int,
      updatedAt: DateTime.parse(row['updated_at'] as String).toUtc(),
      messageId: row['message_id'] as String?,
      turnId: row['turn_id'] as String?,
      anchorMessageId: row['anchor_message_id'] as String?,
      anchorToolCallId: row['anchor_tool_call_id'] as String?,
      historyRevision: row['history_revision'] as int?,
      deliveryMode: row['delivery_mode'] as String?,
      sendNowRequestId: row['send_now_request_id'] as String?,
      attachmentIds: _decodeAttachmentIds(row['attachment_ids']),
      runCommandTurn: ((row['run_command'] as int?) ?? 0) != 0,
    );
  }

  PendingSteerRecord withAttachments(List<Map<String, dynamic>> descriptors) =>
      PendingSteerRecord(
        sessionId: sessionId,
        requestId: requestId,
        runId: runId,
        generation: generation,
        text: text,
        receivedAt: receivedAt,
        state: state,
        revision: revision,
        updatedAt: updatedAt,
        messageId: messageId,
        turnId: turnId,
        anchorMessageId: anchorMessageId,
        anchorToolCallId: anchorToolCallId,
        historyRevision: historyRevision,
        deliveryMode: deliveryMode,
        sendNowRequestId: sendNowRequestId,
        attachmentIds: attachmentIds,
        runCommandTurn: runCommandTurn,
        attachments: descriptors,
      );

  Map<String, dynamic> toPayload() => {
    'session_id': sessionId,
    'request_id': requestId,
    'run_id': runId,
    'generation': generation,
    'text': text,
    'received_at': receivedAt.toIso8601String(),
    'state': state.name,
    'revision': revision,
    'updated_at': updatedAt.toIso8601String(),
    if (messageId != null) 'message_id': messageId,
    if (turnId != null) 'turn_id': turnId,
    if (anchorMessageId != null) 'anchor_message_id': anchorMessageId,
    if (anchorToolCallId != null) 'anchor_tool_call_id': anchorToolCallId,
    if (historyRevision != null) 'history_revision': historyRevision,
    if (deliveryMode != null) 'delivery_mode': deliveryMode,
    if (sendNowRequestId != null) 'send_now_request_id': sendNowRequestId,
    if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
    if (attachments.isNotEmpty) 'attachments': attachments,
  };

  static List<String> _decodeAttachmentIds(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return List<String>.unmodifiable(
        decoded
            .whereType<String>()
            .where((id) => id.trim().isNotEmpty)
            .map((id) => id.trim()),
      );
    } on FormatException {
      return const [];
    }
  }
}

enum PendingSteerCancelOutcome {
  cancelled,
  deliveryInProgress,
  alreadyDelivered,
  alreadyCancelled,
  staleOwner,
  notFound,
}

enum PendingSteerReserveOutcome {
  reserved,
  alreadyReserved,
  alreadyDelivered,
  cancelled,
  staleOwner,
  notFound,
}

class PendingSteerMutation<T> {
  final T outcome;
  final PendingSteerRecord? record;

  const PendingSteerMutation(this.outcome, this.record);
}
