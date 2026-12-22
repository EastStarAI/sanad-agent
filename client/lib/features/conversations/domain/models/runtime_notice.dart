import 'package:equatable/equatable.dart';

class RuntimeNotice extends Equatable {
  final String sessionId;
  final String? requestId;
  final String status;
  final String reason;
  final String title;
  final String? message;

  /// [message] without the Agent's English retry sentence: the body the card
  /// renders while it writes that sentence in the interface language. Null on
  /// an older payload, where [message] is all there is.
  final String? providerMessage;
  final String? providerInstanceId;
  final String? providerDisplayName;
  final DateTime? resumeAt;
  final int? retryAfterMs;
  final int? requestsPerMinuteLimit;

  /// Automatic attempt counters for the current failure, published by the
  /// Agent as `retry_attempt` / `retry_budget`. Absent on an older row.
  final int? retryAttempt;
  final int? retryBudget;
  final List<String> actions;
  final int? executionRevision;

  /// How the deadline is meant to be read. `usage_reset` is a validated
  /// provider usage-window reset: the card shows the absolute reset time
  /// instead of a seconds countdown.
  final String? waitKind;

  /// Whether this notice describes a closed provider usage window.
  bool get isUsageWindowReset => waitKind == usageResetWaitKind;

  static const String usageResetWaitKind = 'usage_reset';

  const RuntimeNotice({
    required this.sessionId,
    this.requestId,
    required this.status,
    required this.reason,
    required this.title,
    this.message,
    this.providerMessage,
    this.providerInstanceId,
    this.providerDisplayName,
    this.resumeAt,
    this.retryAfterMs,
    this.requestsPerMinuteLimit,
    this.retryAttempt,
    this.retryBudget,
    this.actions = const <String>[],
    this.executionRevision,
    this.waitKind,
  });

  bool get isWaiting => status == 'waiting';
  bool get isBlocked => status == 'blocked';
  bool get isFatal => status == 'fatal';
  bool get isResuming => status == 'resuming';

  factory RuntimeNotice.fromJson(Map<String, dynamic> json) {
    final limit = json['limit'];
    final limitMap = limit is Map ? Map<String, dynamic>.from(limit) : const <String, dynamic>{};
    return RuntimeNotice(
      sessionId: (json['session_id'] ?? '').toString(),
      requestId: json['request_id']?.toString(),
      status: (json['status'] ?? '').toString(),
      reason: (json['reason'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      message: json['message']?.toString(),
      providerMessage: json['provider_message']?.toString(),
      providerInstanceId: json['provider_instance_id']?.toString(),
      providerDisplayName: json['provider_display_name']?.toString(),
      resumeAt: _parseDateTime(json['resume_at']),
      retryAfterMs: (json['retry_after_ms'] as num?)?.toInt(),
      requestsPerMinuteLimit: (limitMap['requests_per_minute'] as num?)?.toInt(),
      retryAttempt: (json['retry_attempt'] as num?)?.toInt(),
      retryBudget: (json['retry_budget'] as num?)?.toInt(),
      actions: (json['actions'] as List?)?.map((value) => value.toString()).toList() ?? const <String>[],
      executionRevision: (json['execution_revision'] as num?)?.toInt(),
      waitKind: json['wait_kind']?.toString(),
    );
  }

  static DateTime? _parseDateTime(Object? value) {
    final raw = value?.toString();
    if (raw == null || raw.isEmpty) {
      return null;
    }
    return DateTime.tryParse(raw)?.toLocal();
  }

  @override
  List<Object?> get props => [
    sessionId,
    requestId,
    status,
    reason,
    title,
    message,
    providerMessage,
    providerInstanceId,
    providerDisplayName,
    resumeAt,
    retryAfterMs,
    requestsPerMinuteLimit,
    retryAttempt,
    retryBudget,
    actions,
    executionRevision,
    waitKind,
  ];
}
