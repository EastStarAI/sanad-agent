/// Compile-time benchmark arm selection with fail-closed validation.
class TimelineBenchArmDecision {
  const TimelineBenchArmDecision({
    required this.requestedArm,
    required this.arm,
    required this.legacyPath,
    this.blockedStatus,
    this.blockedReason,
  });

  final String requestedArm;
  final String arm;
  final bool legacyPath;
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
    blockedStatus: status,
    blockedReason: reason,
  );
}

/// Resolves the requested benchmark arm without ever labeling one path as the
/// other. BEFORE is available only from a non-release build compiled with
/// `SANAD_TIMELINE_BENCH_LEGACY=true`; unsupported or mismatched requests fail
/// closed.
TimelineBenchArmDecision decideTimelineBenchArm({
  required bool releaseMode,
  required bool legacyCompiled,
  required bool legacyDefine,
  required String requestedArm,
  bool legacyBeforeFlag = false,
}) {
  final normalized = requestedArm.trim().toLowerCase();
  if (legacyBeforeFlag) {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-unsupported-arm',
      'SANAD_TIMELINE_BENCH_BEFORE is unsupported; use SANAD_TIMELINE_BENCH_ARM=before with a legacy build',
    );
  }
  if (normalized != 'after' && normalized != 'before') {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-unsupported-arm',
      'supported arms are after and before (before requires the compile-time legacy path)',
    );
  }
  if (normalized == 'before') {
    if (releaseMode) {
      return TimelineBenchArmDecision.blocked(
        requestedArm,
        'blocked-unsupported-arm',
        'before legacy path is forced off in release builds',
      );
    }
    if (!legacyDefine || !legacyCompiled) {
      return TimelineBenchArmDecision.blocked(
        requestedArm,
        'blocked-unsupported-arm',
        'before requires a non-release build compiled with SANAD_TIMELINE_BENCH_LEGACY=true',
      );
    }
    return TimelineBenchArmDecision(
      requestedArm: requestedArm,
      arm: 'before',
      legacyPath: true,
    );
  }
  if (legacyDefine || legacyCompiled) {
    return TimelineBenchArmDecision.blocked(
      requestedArm,
      'blocked-arm-mismatch',
      'legacy path is compiled; request SANAD_TIMELINE_BENCH_ARM=before or omit SANAD_TIMELINE_BENCH_LEGACY',
    );
  }
  return TimelineBenchArmDecision(
    requestedArm: requestedArm,
    arm: 'after',
    legacyPath: false,
  );
}
