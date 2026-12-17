/// Benchmark arm selection with fail-closed validation.
///
/// `before` is an actual pinned-base checkout arm, not a compile-time legacy
/// flag. A pinned-base probe runs only the BEFORE arm and reports owner-work
/// instrumentation as absent. The legacy compile-time flag is an AFTER-only
/// projection-fallback probe label, never a BEFORE baseline.
class TimelineBenchArmDecision {
  const TimelineBenchArmDecision({
    required this.requestedArm,
    required this.arm,
    required this.legacyPath,
    required this.baseline,
    required this.probeLabel,
    this.blockedStatus,
    this.blockedReason,
  });

  final String requestedArm;
  final String arm;
  final bool legacyPath;
  final String baseline;
  final String probeLabel;
  final String? blockedStatus;
  final String? blockedReason;

  bool get isBlocked => blockedStatus != null;

  static TimelineBenchArmDecision blocked(
    String requestedArm,
    String status,
    String reason,
  ) => TimelineBenchArmDecision(
    requestedArm: requestedArm,
    arm: 'blocked',
    legacyPath: false,
    baseline: 'blocked',
    probeLabel: 'none',
    blockedStatus: status,
    blockedReason: reason,
  );
}

/// Resolves the requested benchmark arm without ever labeling one path as the
/// other. BEFORE requires `pinnedBase` (a checkout at the recorded base commit
/// with the pinned-base probe template) and must remain an uninstrumented
/// baseline. AFTER runs on the current build; if compiled with
/// `SANAD_TIMELINE_BENCH_LEGACY=true`, that run is labeled as the
/// `projection-fallback` probe rather than as a BEFORE baseline. Unsupported or
/// mismatched requests fail closed.
TimelineBenchArmDecision decideTimelineBenchArm({
  required bool releaseMode,
  required bool legacyCompiled,
  required bool legacyDefine,
  required String requestedArm,
  bool legacyBeforeFlag = false,
  bool pinnedBase = false,
}) {
  final normalized = requestedArm.trim().toLowerCase();
  if (legacyBeforeFlag) {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-unsupported-arm',
      'SANAD_TIMELINE_BENCH_BEFORE is unsupported; the BEFORE baseline comes from the pinned base checkout',
    );
  }
  if (normalized != 'after' && normalized != 'before') {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-unsupported-arm',
      'supported arms are after and before (before requires the pinned-base probe)',
    );
  }
  if (pinnedBase) {
    if (normalized != 'before') {
      return TimelineBenchArmDecision.blocked(
        requestedArm,
        'blocked-pinned-base-requires-before-arm',
        'pinned-base builds support only SANAD_TIMELINE_BENCH_ARM=before',
      );
    }
    if (legacyDefine || legacyCompiled) {
      return TimelineBenchArmDecision.blocked(
        requestedArm,
        'blocked-unsupported-probe',
        'legacy projection-fallback probe is not a pinned-base baseline',
      );
    }
    return TimelineBenchArmDecision(
      requestedArm: requestedArm,
      arm: 'before',
      legacyPath: false,
      baseline: 'pinned-base',
      probeLabel: 'none',
    );
  }
  if (normalized == 'before') {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-before-requires-pinned-base',
      'before requires a checkout at the pinned base commit with the pinned-base probe',
    );
  }
  final legacyProbe = legacyDefine || legacyCompiled;
  if (releaseMode && legacyProbe) {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-unsupported-probe',
      'legacy projection-fallback probe is forced off in release builds',
    );
  }
  return TimelineBenchArmDecision(
    requestedArm: requestedArm,
    arm: 'after',
    legacyPath: legacyProbe,
    baseline: 'after',
    probeLabel: legacyProbe ? 'projection-fallback' : 'none',
  );
}
