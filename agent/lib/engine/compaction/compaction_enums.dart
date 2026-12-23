/// Compaction trigger source (Plan 53).
enum CompactionTrigger {
  manual,
  auto,
  overflow;

  String get wireValue => name;
}

/// Compaction lifecycle state. Only [started] is non-terminal.
enum CompactionStatus {
  started,
  completed,
  failed,
  cancelled;

  String get wireValue => name;

  bool get isTerminal => this != started;

  /// The legacy wire status of this state (Plan 619 B4).
  ///
  /// A cancelled operation projects as `failed` so an old Client renders a
  /// terminal failed tile instead of an endless spinner; new Clients read the
  /// additive [operationStatusWireValue] and normalize it back to cancelled.
  String get legacyWireValue => this == cancelled ? failed.wireValue : wireValue;

  /// The additive operation status an old Client ignores, or null when the
  /// legacy projection is already the whole story.
  String? get operationStatusWireValue =>
      this == cancelled ? wireValue : null;
}

/// Typed, redactable compaction failures for persistence and protocol.
enum CompactionFailureReason {
  sessionBusy,
  compactionInProgress,
  claimLost,
  sourceRevisionStale,
  summarizationFailed,
  continuityValidationFailed,
  projectionStillOverBudget,
  persistenceFailed,
  interrupted;

  String get wireValue {
    switch (this) {
      case CompactionFailureReason.sessionBusy:
        return 'session_busy';
      case CompactionFailureReason.compactionInProgress:
        return 'compaction_in_progress';
      case CompactionFailureReason.claimLost:
        return 'claim_lost';
      case CompactionFailureReason.sourceRevisionStale:
        return 'source_revision_stale';
      case CompactionFailureReason.summarizationFailed:
        return 'summarization_failed';
      case CompactionFailureReason.continuityValidationFailed:
        return 'continuity_validation_failed';
      case CompactionFailureReason.projectionStillOverBudget:
        return 'projection_still_over_budget';
      case CompactionFailureReason.persistenceFailed:
        return 'persistence_failed';
      case CompactionFailureReason.interrupted:
        return 'interrupted';
    }
  }

  static CompactionFailureReason? fromWire(String? value) {
    if (value == null) return null;
    for (final reason in values) {
      if (reason.wireValue == value || reason.name == value) {
        return reason;
      }
    }
    return null;
  }
}

/// How request pressure was measured relative to provider-confirmed usage.
enum CompactionMeasurementKind {
  estimated,
  confirmed,
  mixed;

  String get wireValue => name;
}

/// Target outcome for complete-request compaction budget (Task 106).
enum TargetOutcome {
  met,
  notMet,
  unknown;

  String get wireValue {
    switch (this) {
      case TargetOutcome.met:
        return 'met';
      case TargetOutcome.notMet:
        return 'not_met';
      case TargetOutcome.unknown:
        return 'unknown';
    }
  }

  static TargetOutcome fromWire(String? value) {
    if (value == null) return TargetOutcome.unknown;
    for (final v in values) {
      if (v.wireValue == value || v.name == value) return v;
    }
    return TargetOutcome.unknown;
  }
}
