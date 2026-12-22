/// Shared constants for the CLI provider-usage projection (Task 662 O1/O2/O5).
///
/// The daemon owns the live read, its bounded deadline, the in-memory
/// last-good cache, and the allowlisted projection. `session show`,
/// `providers usage`, and their gateway handlers only consume this contract.
library;

/// Monotonic deadline for one complete CLI usage attempt, covering credential
/// resolution, adapter execution, any sequential detail request, and body
/// reads. Expiry aborts the attempt-owned transport.
const Duration providerUsageCliDeadline = Duration(seconds: 3);

/// Age threshold after which a last-good reading is reported as `stale`.
/// Stale readings remain usable; the age is always reported unchanged.
const Duration providerUsageCliFreshness = Duration(seconds: 60);

/// Maximum concurrent live CLI usage attempts across all instances.
const int providerUsageCliMaxConcurrentReads = 4;

/// Maximum number of instances whose last-good reading stays in memory.
const int providerUsageCliMaxCachedInstances = 64;

/// Closed vocabulary of the allowlisted CLI usage projection.
class ProviderUsageCliProjection {
  static const String statusAvailable = 'available';
  static const String statusUnsupported = 'unsupported';
  static const String statusNotFetched = 'not_fetched';

  static const String failureTimeout = 'timeout';
  static const String failureAuthRequired = 'auth_required';
  static const String failureUnavailable = 'unavailable';
  static const String failureFailed = 'failed';

  static const String reasonNoAdapterForTemplate =
      'no_usage_adapter_for_template';
  static const String reasonInstanceNotFound = 'provider_instance_not_found';

  /// Stable display-safe message for a typed live failure code.
  static String messageForFailure(String code) {
    switch (code) {
      case failureTimeout:
        return 'Usage read timed out.';
      case failureAuthRequired:
        return 'Account sign-in is required to view usage limits.';
      case failureUnavailable:
        return 'Usage information is temporarily unavailable.';
      default:
        return 'Usage information could not be loaded.';
    }
  }

  ProviderUsageCliProjection._();
}
