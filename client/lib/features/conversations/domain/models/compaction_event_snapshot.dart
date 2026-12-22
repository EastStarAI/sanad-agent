import 'package:equatable/equatable.dart';

import 'canonical_event.dart';

enum CompactionTriggerKind {
  manual,
  auto,
  overflow;

  static CompactionTriggerKind fromWire(Object? value) => switch (value?.toString()) {
    'manual' => CompactionTriggerKind.manual,
    'auto' => CompactionTriggerKind.auto,
    'overflow' => CompactionTriggerKind.overflow,
    final other => throw FormatException('Unknown compaction trigger: $other'),
  };

  bool get isAutoLike => this == auto || this == overflow;
}

class CompactionEventSnapshot extends Equatable {
  final String sessionId;
  final String compactionId;
  final EventStatus status;
  final CompactionTriggerKind trigger;
  final String? failureReason;
  final String? failureStage;
  final String? failureCause;
  final int? contextWindowTokens;
  final int? effectiveInputBudgetTokens;
  final int? autoThresholdTokens;
  final int? estimatedRequestTokensBefore;
  final int? estimatedRequestTokensAfter;
  final String? beforeMeasurementKind;
  final int? providerConfirmedRequestTokensAfter;
  final int? retainedTailTokens;
  final int? durationMs;
  final DateTime? startedAt;
  final DateTime? completedAt;

  const CompactionEventSnapshot({
    required this.sessionId,
    required this.compactionId,
    required this.status,
    required this.trigger,
    this.failureReason,
    this.failureStage,
    this.failureCause,
    this.contextWindowTokens,
    this.effectiveInputBudgetTokens,
    this.autoThresholdTokens,
    this.estimatedRequestTokensBefore,
    this.estimatedRequestTokensAfter,
    this.beforeMeasurementKind,
    this.providerConfirmedRequestTokensAfter,
    this.retainedTailTokens,
    this.durationMs,
    this.startedAt,
    this.completedAt,
  });

  factory CompactionEventSnapshot.fromJson(
    Map<String, dynamic> json, {
    String? expectedSessionId,
  }) {
    final sessionId = _requiredString(json['session_id'], 'session_id');
    if (expectedSessionId != null && sessionId != expectedSessionId) {
      throw FormatException(
        'Compaction snapshot session_id $sessionId does not match $expectedSessionId.',
      );
    }
    final compactionId = _requiredString(json['compaction_id'], 'compaction_id');
    final status = _normalizeStatus(json);
    return CompactionEventSnapshot(
      sessionId: sessionId,
      compactionId: compactionId,
      status: status,
      trigger: CompactionTriggerKind.fromWire(json['trigger'] ?? 'manual'),
      failureReason: _nullableString(json['failure_reason'] ?? json['failureReason']),
      failureStage: _nullableString(json['failure_stage'] ?? json['failureStage']),
      failureCause: _nullableString(json['failure_cause'] ?? json['failureCause']),
      contextWindowTokens: _nullableInt(json['context_window_tokens']),
      effectiveInputBudgetTokens: _nullableInt(
        json['effective_input_budget_tokens'],
      ),
      autoThresholdTokens: _nullableInt(json['auto_threshold_tokens']),
      estimatedRequestTokensBefore: _nullableInt(
        json['estimated_request_tokens_before'],
      ),
      estimatedRequestTokensAfter: _nullableInt(
        json['estimated_request_tokens_after'],
      ),
      beforeMeasurementKind: _nullableString(json['before_measurement_kind']),
      providerConfirmedRequestTokensAfter: _nullableInt(
        json['provider_confirmed_request_tokens_after'],
      ),
      retainedTailTokens: _nullableInt(json['retained_tail_tokens']),
      durationMs: _nullableInt(json['duration_ms']),
      startedAt: _nullableDate(json['started_at']),
      completedAt: _nullableDate(json['completed_at']),
    );
  }

  String get logicalEventId => 'compaction_$compactionId';

  /// Normalizes the legacy lifecycle fields to the shared [EventStatus].
  ///
  /// The Agent keeps the legacy `status` (`started|completed|failed`) so an old
  /// Client stays correct, and adds `operation_status: cancelled` when a
  /// failure is really a cancellation. Unknown additive values are ignored.
  static EventStatus _normalizeStatus(Map<String, dynamic> json) {
    if (json['operation_status']?.toString() == 'cancelled') {
      return EventStatus.cancelled;
    }
    return switch (json['status']?.toString()) {
      'started' => EventStatus.running,
      'completed' => EventStatus.done,
      'failed' => EventStatus.error,
      final other => throw FormatException('Unknown compaction status: $other'),
    };
  }

  String get timelineLabel => switch ((trigger.isAutoLike, status)) {
    (false, EventStatus.running) => 'Context compacting',
    (true, EventStatus.running) => 'Auto context compacting',
    (false, EventStatus.done) => 'Context compacted',
    (true, EventStatus.done) => 'Auto context compacted',
    (false, EventStatus.error) => 'Context compaction failed',
    (true, EventStatus.error) => 'Auto context compaction failed',
    (false, EventStatus.cancelled) => 'Context compaction cancelled',
    (true, EventStatus.cancelled) => 'Auto context compaction cancelled',
  };

  String get detailTriggerLabel => switch (trigger) {
    CompactionTriggerKind.manual => 'Manual',
    CompactionTriggerKind.auto => 'Auto',
    CompactionTriggerKind.overflow => 'Context overflow',
  };

  int? get reclaimedTokens {
    final before = estimatedRequestTokensBefore;
    final after = estimatedRequestTokensAfter;
    if (before == null || after == null || before <= after) {
      return null;
    }
    return before - after;
  }

  static String _requiredString(Object? value, String field) {
    final normalized = _nullableString(value);
    if (normalized == null) {
      throw FormatException('$field is required for compaction snapshot.');
    }
    return normalized;
  }

  static String? _nullableString(Object? value) {
    final normalized = value?.toString().trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  static int? _nullableInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  static DateTime? _nullableDate(Object? value) {
    if (value == null) return null;
    return DateTime.tryParse(value.toString());
  }

  @override
  List<Object?> get props => [
    sessionId,
    compactionId,
    status,
    trigger,
    failureReason,
    failureStage,
    failureCause,
    contextWindowTokens,
    effectiveInputBudgetTokens,
    autoThresholdTokens,
    estimatedRequestTokensBefore,
    estimatedRequestTokensAfter,
    beforeMeasurementKind,
    providerConfirmedRequestTokensAfter,
    retainedTailTokens,
    durationMs,
    startedAt,
    completedAt,
  ];
}

class SessionCompactResult extends Equatable {
  /// Client-only outcome: the command was dispatched once but its
  /// acknowledgement did not arrive within the request window. The daemon may
  /// still be compacting; this is never a failure.
  static const pendingOutcome = 'pending';

  /// Client-only outcome: a pending command produced no correlated result
  /// within the settlement window. The real outcome is unknown, not failed.
  static const unconfirmedOutcome = 'unconfirmed';

  final String outcome;
  final String? failureReason;
  final String? compactionId;
  final String? failureStage;
  final String? failureCause;
  final String? requestId;

  /// Completes once with the daemon's late correlated result for a [pending]
  /// command, or with [unconfirmedOutcome]. Not part of value equality.
  final Future<SessionCompactResult>? settlement;

  const SessionCompactResult({
    required this.outcome,
    this.failureReason,
    this.compactionId,
    this.failureStage,
    this.failureCause,
    this.requestId,
    this.settlement,
  });

  factory SessionCompactResult.fromJson(Map<String, dynamic> json) {
    final outcome = json['outcome']?.toString() ?? 'failed';
    final failureReason = json['failure_reason']?.toString() ??
        json['failureReason']?.toString() ??
        (outcome != 'accepted' ? outcome : null);
    final failureStage = json['failure_stage']?.toString() ??
        json['failureStage']?.toString();
    final failureCause = json['failure_cause']?.toString() ??
        json['failureCause']?.toString();
    return SessionCompactResult(
      outcome: outcome,
      failureReason: failureReason,
      compactionId: json['compaction_id']?.toString() ??
          json['compactionId']?.toString(),
      failureStage: failureStage,
      failureCause: failureCause,
      requestId: json['request_id']?.toString(),
    );
  }

  bool get accepted => outcome == 'accepted';

  /// The daemon found nothing to compact, for example a conversation already
  /// within the compaction target. A neutral outcome, never a failure.
  bool get noOp => outcome == 'no_op';

  bool get pending => outcome == pendingOutcome;

  bool get unconfirmed => outcome == unconfirmedOutcome;

  bool get sessionBusy =>
      outcome == 'session_busy' ||
      outcome == 'sessionBusy' ||
      failureReason == 'session_busy' ||
      failureReason == 'sessionBusy' ||
      failureCause == 'session_busy' ||
      failureCause == 'sessionBusy';

  bool get compactionInProgress =>
      outcome == 'compaction_in_progress' ||
      outcome == 'compactionInProgress' ||
      failureReason == 'compaction_in_progress' ||
      failureReason == 'compactionInProgress' ||
      failureCause == 'compaction_in_progress' ||
      failureCause == 'compactionInProgress';

  @override
  List<Object?> get props => [
    outcome,
    failureReason,
    compactionId,
    failureStage,
    failureCause,
    requestId,
  ];
}
