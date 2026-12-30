import 'runtime_failure_reason.dart';
import 'runtime_notice.dart';

/// Default user-facing copy and action policy for a runtime recovery notice.
///
/// Pure presentation policy derived from the classified failure reason: the
/// recovery service keeps ownership of recovery state, deadlines and emission,
/// and reads its default title, message and actions from here.
class RecoveryNoticeCopy {
  const RecoveryNoticeCopy._();

  static String title(RuntimeFailureReason reason, String? provider) {
    final p = provider == null ? '' : '$provider ';
    switch (reason) {
      case RuntimeFailureReason.auth:
        return '${p}Authentication failed';
      case RuntimeFailureReason.billing:
        return '${p}Insufficient credits';
      case RuntimeFailureReason.rateLimit:
      case RuntimeFailureReason.upstreamRateLimit:
        return '${p}Rate limit reached';
      case RuntimeFailureReason.overloaded:
        return '${p}Provider overloaded';
      case RuntimeFailureReason.providerUnavailable:
        return '${p}Provider unavailable';
      case RuntimeFailureReason.timeout:
        return 'Request timed out';
      case RuntimeFailureReason.networkError:
        return 'Connection failed';
      case RuntimeFailureReason.tlsCertificate:
        return 'SSL certificate error';
      case RuntimeFailureReason.contextOverflow:
        return 'Context too long';
      case RuntimeFailureReason.payloadTooLarge:
        return 'Request too large';
      case RuntimeFailureReason.invalidRequest:
        return 'Invalid request';
      case RuntimeFailureReason.modelNotFound:
        return '${p}Model not found';
      case RuntimeFailureReason.modelUnavailable:
        return '${p}Model unavailable';
      case RuntimeFailureReason.contentPolicyBlocked:
        return 'Blocked by content policy';
      case RuntimeFailureReason.toolRuntimeError:
        return 'Tool execution failed';
      case RuntimeFailureReason.localRuntimeError:
        return 'Runtime error';
      case RuntimeFailureReason.storageFull:
        return 'Storage full';
      case RuntimeFailureReason.emptyReply:
        return 'Empty reply';
      case RuntimeFailureReason.unknown:
        return '${p}Error';
    }
  }

  static String message(RuntimeFailureReason reason, String? provider) {
    switch (reason) {
      case RuntimeFailureReason.auth:
        return 'The API key or token is invalid or expired.';
      case RuntimeFailureReason.billing:
        return 'This account has insufficient credits or quota.';
      case RuntimeFailureReason.rateLimit:
      case RuntimeFailureReason.upstreamRateLimit:
        return 'Too many requests. Wait or switch provider.';
      case RuntimeFailureReason.overloaded:
        return 'The provider is currently overloaded. Retry shortly.';
      case RuntimeFailureReason.providerUnavailable:
        return 'The provider is temporarily unavailable. Retry shortly.';
      case RuntimeFailureReason.timeout:
        return 'The request took too long to complete.';
      case RuntimeFailureReason.networkError:
        return 'The agent could not reach the runtime service.';
      case RuntimeFailureReason.tlsCertificate:
        return 'The TLS/SSL certificate could not be verified.';
      case RuntimeFailureReason.contextOverflow:
        return 'The conversation exceeds the model context window.';
      case RuntimeFailureReason.payloadTooLarge:
        return 'The request payload is too large.';
      case RuntimeFailureReason.invalidRequest:
        return 'The provider rejected the request format or parameters.';
      case RuntimeFailureReason.modelNotFound:
        return 'The selected model is not available on this provider.';
      case RuntimeFailureReason.modelUnavailable:
        return 'The selected model is temporarily unavailable. '
            'Retry or choose another model or provider.';
      case RuntimeFailureReason.contentPolicyBlocked:
        return 'The request was blocked by the provider content policy.';
      case RuntimeFailureReason.toolRuntimeError:
        return 'A tool execution error occurred. Retry when ready.';
      case RuntimeFailureReason.localRuntimeError:
        return 'A local runtime error occurred. Retry when ready.';
      case RuntimeFailureReason.storageFull:
        return 'The local disk is full, so this turn could not be saved. '
            'Free disk space, then retry.';
      case RuntimeFailureReason.emptyReply:
        return 'The model returned an empty reply. Retry to continue.';
      case RuntimeFailureReason.unknown:
        return 'An unexpected error occurred.';
    }
  }

  /// Waiting, blocked and fatal notices always offer Stop; other statuses keep
  /// the caller's actions as given.
  ///
  /// Retry follows the one rule in [retryAvailableFor]: it is kept for a parked
  /// failure and removed while an automatic attempt is scheduled, so a notice
  /// never offers a manual Retry for a request that is about to run again on
  /// its own (O3).
  static List<RuntimeNoticeAction> normalizeActions(
    List<RuntimeNoticeAction> actions, {
    required RuntimeNoticeStatus status,
  }) {
    if (status != RuntimeNoticeStatus.waiting &&
        status != RuntimeNoticeStatus.blocked &&
        status != RuntimeNoticeStatus.fatal) {
      return actions;
    }
    return withRetryRule(
      [
        if (!actions.contains(RuntimeNoticeAction.stop))
          RuntimeNoticeAction.stop,
        ...actions,
      ],
      status: status,
    );
  }

  /// The one Retry rule shared by live notices, hydration and the persisted
  /// fallback: Retry belongs to a parked failure only.
  ///
  /// A blocked or fatal notice owns no automatic attempt, so the user is the
  /// only one who can resume it. A waiting notice already has an attempt
  /// scheduled, so a manual Retry would target a request that is about to run.
  static bool retryAvailableFor(RuntimeNoticeStatus status) =>
      status == RuntimeNoticeStatus.blocked ||
      status == RuntimeNoticeStatus.fatal;

  /// Applies [retryAvailableFor] to an already-shaped action list without
  /// adding any other action.
  static List<RuntimeNoticeAction> withRetryRule(
    Iterable<RuntimeNoticeAction> actions, {
    required RuntimeNoticeStatus status,
  }) => [
    ...actions.where((action) => action != RuntimeNoticeAction.retry),
    if (retryAvailableFor(status)) RuntimeNoticeAction.retry,
  ];
}
