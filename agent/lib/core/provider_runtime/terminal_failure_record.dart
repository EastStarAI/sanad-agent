import '../../core/models/message.dart';
import '../../core/provider_runtime/provider_error_envelope.dart';
import '../../core/provider_runtime/runtime_failure_reason.dart';

/// Sanitized, bounded descriptor of a turn that closed on a terminal failure.
///
/// The descriptor is display-only history data: it is persisted as an assistant
/// row with `metadata.display_kind = failed_turn`, stripped from every provider
/// projection, and carried by the additive `failed_turn` wire type.
class TerminalFailureRecord {
  static const String displayKindKey = 'display_kind';
  static const String failedTurnDisplayKind = 'failed_turn';

  final String sessionId;
  final String requestId;
  final String runId;
  final String? workItemId;

  /// Durable `message_id` of the failed turn's root user row.
  final String? rootMessageId;

  /// Turn id shared with the failed turn's root user row.
  final String? turnId;

  final String? providerInstanceId;
  final String? providerDisplayName;
  final String? model;
  final RuntimeFailureReason reason;
  final String title;
  final String message;
  final String? providerMessage;
  final bool retryable;
  final List<String> actions;
  final DateTime createdAt;

  const TerminalFailureRecord({
    required this.sessionId,
    required this.requestId,
    required this.runId,
    this.workItemId,
    this.rootMessageId,
    this.turnId,
    this.providerInstanceId,
    this.providerDisplayName,
    this.model,
    required this.reason,
    required this.title,
    required this.message,
    this.providerMessage,
    required this.retryable,
    required this.actions,
    required this.createdAt,
  });

  factory TerminalFailureRecord.fromFailure({
    required String sessionId,
    required String requestId,
    required String runId,
    String? workItemId,
    String? providerInstanceId,
    String? providerDisplayName,
    String? model,
    required RuntimeFailureReason reason,
    required String title,
    required String message,
    String? providerMessage,
    FailureDecision? decision,
    DateTime? createdAt,
  }) {
    final effectiveDecision = decision ?? reason.decision();
    final retryable = effectiveDecision.allowManualRetry;
    final actions = <String>[];
    for (final action in effectiveDecision.uiActions) {
      final wireName = snakeCase(action.name);
      if (wireName == 'stop' || wireName == 'continue_with_provider') {
        continue;
      }
      if (!actions.contains(wireName)) actions.add(wireName);
    }
    // Manual Retry is always available for a closed failed turn, regardless of
    // the failure class's automatic-retry or per-class action decision.
    if (!actions.contains('retry')) actions.add('retry');
    return TerminalFailureRecord(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      workItemId: workItemId,
      providerInstanceId: providerInstanceId,
      providerDisplayName: providerDisplayName,
      model: model,
      reason: reason,
      title: title.trim(),
      message: message.trim(),
      providerMessage: sanitizeProviderMessage(providerMessage),
      retryable: retryable,
      actions: List.unmodifiable(actions),
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
    );
  }

  /// The durable card for a restored turn with nothing to send: empty text,
  /// no attachments, and no machine-continuation marker. It closes through
  /// the same failed-turn path as a deterministic local runner failure.
  factory TerminalFailureRecord.nothingToSend({
    required String sessionId,
    required String requestId,
    required String runId,
    String? workItemId,
    String? providerInstanceId,
    String? model,
  }) => TerminalFailureRecord.fromFailure(
    sessionId: sessionId,
    requestId: requestId,
    runId: runId,
    workItemId: workItemId,
    providerInstanceId: providerInstanceId,
    model: model,
    reason: RuntimeFailureReason.localRuntimeError,
    title: 'Nothing to send',
    message:
        'This restored turn had no message, attachments, or wake marker, '
        'so it could not run. Send a new message or retry.',
  );

  TerminalFailureRecord copyWith({
    String? rootMessageId,
    String? turnId,
    String? workItemId,
  }) {
    return TerminalFailureRecord(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      workItemId: workItemId ?? this.workItemId,
      rootMessageId: rootMessageId ?? this.rootMessageId,
      turnId: turnId ?? this.turnId,
      providerInstanceId: providerInstanceId,
      providerDisplayName: providerDisplayName,
      model: model,
      reason: reason,
      title: title,
      message: message,
      providerMessage: providerMessage,
      retryable: retryable,
      actions: actions,
      createdAt: createdAt,
    );
  }

  static String? sanitizeProviderMessage(String? raw) =>
      ProviderErrorEnvelope.sanitizeMessage(raw);

  static String snakeCase(String camel) {
    final out = StringBuffer();
    for (var i = 0; i < camel.length; i++) {
      final ch = camel[i];
      if (ch.toUpperCase() == ch && ch.toLowerCase() != ch && i > 0) {
        out.write('_');
      }
      out.write(ch.toLowerCase());
    }
    return out.toString();
  }

  Map<String, dynamic> toMessageMetadata() => {
    displayKindKey: failedTurnDisplayKind,
    'request_id': requestId,
    if (turnId != null && turnId!.isNotEmpty) 'turn_id': turnId,
    if (rootMessageId != null && rootMessageId!.isNotEmpty)
      'replies_to_message_id': rootMessageId,
    if (providerInstanceId != null && providerInstanceId!.isNotEmpty)
      'provider_instance_id': providerInstanceId,
    if (providerDisplayName != null && providerDisplayName!.isNotEmpty)
      'provider_display_name': providerDisplayName,
    if (model != null && model!.isNotEmpty) 'model': model,
    'reason': snakeCase(reason.name),
    'retryable': retryable,
    'title': title,
    'message': message,
    if (providerMessage != null) 'provider_message': providerMessage,
    'actions': actions,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  Message toHistoryMessage() => Message(
    role: MessageRole.assistant,
    content: message,
    metadata: toMessageMetadata(),
  );
}
