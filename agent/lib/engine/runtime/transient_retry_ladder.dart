import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';

/// The bounded automatic-retry policy for temporary provider failures
/// (card 237).
class TransientRetryLadder {
  const TransientRetryLadder._();

  /// Retry delays in order; the last rung repeats at the cap.
  static const List<Duration> delays = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 60),
    Duration(seconds: 60),
  ];

  /// Retries allowed for an unavailable model.
  static const int modelUnavailableRetries = 1;

  /// Whether [reason] is a temporary provider failure this ladder owns.
  static bool isTemporary(RuntimeFailureReason reason) => switch (reason) {
    RuntimeFailureReason.overloaded ||
    RuntimeFailureReason.providerUnavailable ||
    RuntimeFailureReason.timeout ||
    RuntimeFailureReason.networkError => true,
    _ => false,
  };

  /// Whether an automatic wake after restart counts toward this bound.
  static bool carriesRestoredAttempt(RuntimeFailureReason reason) =>
      isTemporary(reason) || reason == RuntimeFailureReason.modelUnavailable;

  /// The automatic-retry budget for [reason], or null when another owner
  /// decides it.
  static int? budgetFor(RuntimeFailureReason reason) => isTemporary(reason)
      ? delays.length
      : reason == RuntimeFailureReason.modelNotFound ||
            reason == RuntimeFailureReason.modelUnavailable
      ? modelUnavailableRetries
      : null;

  /// The ladder delay before retry number `attempt + 1`, or null when
  /// [reason] is not on the ladder.
  static Duration? delayFor(RuntimeFailureReason reason, int attempt) =>
      isTemporary(reason)
      ? delays[attempt.clamp(0, delays.length - 1)]
      : null;
}
