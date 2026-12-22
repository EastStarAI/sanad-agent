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
      case RuntimeFailureReason.contentPolicyBlocked:
        return 'Blocked by content policy';
      case RuntimeFailureReason.toolRuntimeError:
        return 'Tool execution failed';
      case RuntimeFailureReason.localRuntimeError:
        return 'Runtime error';
      case RuntimeFailureReason.storageFull:
        return 'Storage full';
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
      case RuntimeFailureReason.contentPolicyBlocked:
        return 'The request was blocked by the provider content policy.';
      case RuntimeFailureReason.toolRuntimeError:
        return 'A tool execution error occurred. Retry when ready.';
      case RuntimeFailureReason.localRuntimeError:
        return 'A local runtime error occurred. Retry when ready.';
      case RuntimeFailureReason.storageFull:
        return 'The local disk is full, so this turn could not be saved. '
            'Free disk space, then retry.';
      case RuntimeFailureReason.unknown:
        return 'An unexpected error occurred.';
    }
  }

  /// Waiting, blocked and fatal notices always offer Stop; other statuses keep
  /// the caller's actions as given.
  ///
  /// [retryAvailable] states the turn can be resumed by the user, so Retry is
  /// offered for every failure class instead of being a side effect of the
  /// reason's default actions (O3). A failure that already has an automatic
  /// attempt scheduled passes `false`: a manual Retry would target a request
  /// that is about to run again on its own.
  static List<RuntimeNoticeAction> normalizeActions(
    List<RuntimeNoticeAction> actions, {
    required RuntimeNoticeStatus status,
    bool retryAvailable = false,
  }) {
    if (status != RuntimeNoticeStatus.waiting &&
        status != RuntimeNoticeStatus.blocked &&
        status != RuntimeNoticeStatus.fatal) {
      return actions;
    }
    return [
      if (!actions.contains(RuntimeNoticeAction.stop)) RuntimeNoticeAction.stop,
      ...actions,
      if (retryAvailable && !actions.contains(RuntimeNoticeAction.retry))
        RuntimeNoticeAction.retry,
    ];
  }
}
