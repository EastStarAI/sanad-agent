import 'dart:async';

import '../../capabilities/models/tool_schema.dart';
import '../../core/models/agent_response.dart';
import '../../core/models/message.dart';
import '../../core/provider_runtime/provider_rate_limiter.dart';
import '../../core/utils/turn_stage_trace.dart';
import '../../interfaces/platforms/sanad_gateway/capabilities.dart';
import 'llm_adapter.dart';
import 'llm_request_options.dart';
import 'provider_request_cancelled_exception.dart';

/// Callback invoked when the rate limiter blocks a request. The runtime uses
/// it to broadcast a `session.runtime_notice` (Plan 30 §6.3, §4.1) and returns
/// whether admission is still allowed: false means the waiting turn owner was
/// refused, so the wrapper cancels before any provider call.
typedef RuntimeNoticeEmitter =
    bool Function({
      required String providerInstanceId,
      required Duration retryAfter,
      int? limit,
      DateTime? usageHoldUntil,
    });

/// A transparent [LLMAdapter] wrapper that enforces a per-instance rate limit
/// before delegating to the inner adapter (Plan 30 §6.3).
///
/// The wrapper stays provider-agnostic: it does not re-implement any adapter
/// logic, it only gates entry with [ProviderRateLimiter]. When the limiter
/// blocks, it:
/// 1. Calls [onRateLimited] so the runtime can broadcast a runtime notice.
/// 2. Awaits the cancellable [cancelToken]; if cancelled, throws
///    [RateLimitCancelled] so the runtime can abort cleanly.
/// 3. Once a slot opens, proceeds to the inner adapter.
///
/// `getAvailableModels` is also gated because some providers (e.g. NVIDIA NIM)
/// bill `/models` against the same window.
class RateLimitedLLMAdapter
    implements LLMAdapter, ToolResultMediaCapabilityProvider {
  final LLMAdapter _inner;

  /// Provider adapter wrapped by this turn-scoped rate-limit/recovery layer.
  /// Background metadata calls may reuse the provider adapter, but must not
  /// retain this turn's cancellation token or runtime-notice callbacks.
  LLMAdapter get providerAdapter => _inner;

  @override
  ToolResultMediaCapability get toolResultMediaCapability =>
      _inner.toolResultMediaCapability;

  final String providerInstanceId;
  final int requestsPerMinute;
  final ProviderRateLimiter limiter;

  /// Optional callback fired when the limiter makes the request wait.
  /// The runtime wires this to its notice broadcaster.
  final RuntimeNoticeEmitter? onRateLimited;

  /// Optional callback fired once a wait is over and the request may proceed.
  /// It returns whether the exact turn owner the wait parked was restored. A
  /// false result means that owner was lost (stop, newer generation, replaced
  /// run), so the request must not be admitted.
  final bool Function()? onWaitCompleted;

  /// Optional cancellation token source (e.g. the recovery service's token for
  /// this run). It is read at each wait, never captured once: a later wait in
  /// the same turn must race the token created for it, not a retired one.
  /// When it fires during a wait, the wrapper throws [RateLimitCancelled]
  /// without invoking the inner adapter.
  final Future<void> Function()? cancelToken;

  RateLimitedLLMAdapter(
    this._inner, {
    required this.providerInstanceId,
    required this.requestsPerMinute,
    required this.limiter,
    this.onRateLimited,
    this.onWaitCompleted,
    this.cancelToken,
  });

  @override
  Future<int> getContextLimit([String? modelOverride]) =>
      _inner.getContextLimit(modelOverride);

  @override
  Future<List<ModelOption>> getAvailableModels() async {
    await _acquire();
    return _inner.getAvailableModels();
  }

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    await _acquire(options);
    return _inner.generateResponse(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    final limiterWatch = TurnStageTrace.current?.begin();
    await _acquire(options);
    TurnStageTrace.current?.noteSummaryPart(
      'first_model_send',
      'limiter_dump',
      limiterWatch?.finish(),
    );
    yield* _inner.generateStream(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }

  Future<void> _acquire([
    LLMRequestOptions options = const LLMRequestOptions(),
  ]) async {
    final scope = options.cancellationScope;
    if (scope != null && !scope.isPublicationOpen) {
      throw ProviderRequestCancelledException(operation: 'rate_limit_wait');
    }
    // A validated usage-window hold is durable provider state and is enforced
    // even when the local RPM limit is disabled: a closed account window is
    // not local throughput.
    final hold = limiter.usageHold(providerInstanceId);
    if (hold == null &&
        !limiter.isLimited(providerInstanceId, requestsPerMinute)) {
      return;
    }
    // Fast path: if a slot is immediately available, take it without emitting.
    final probe = limiter.tryAcquire(providerInstanceId, requestsPerMinute);
    if (probe.granted) return;

    // Slow path: emit notice, then wait for a slot.
    if (onRateLimited != null && !onRateLimited!(
      providerInstanceId: providerInstanceId,
      retryAfter: probe.retryAfter,
      // A hold describes the provider's own window, so no local
      // requests-per-minute limit is claimed for it, and its typed deadline
      // is carried through so admission never shows a relative countdown.
      limit: hold == null ? requestsPerMinute : null,
      usageHoldUntil: hold == null
          ? null
          : limiter.usageHoldUntil(providerInstanceId),
    )) {
      // The waiting owner was refused before anything was published.
      throw RateLimitCancelled(providerInstanceId);
    }
    final scopeCancel = scope?.whenCancelled;
    // Read the token after the notice: reporting the wait may have retired a
    // completed token and created this wait's own live one.
    final mergedCancel = _mergeCancelTokens(cancelToken?.call(), scopeCancel);
    final permit = await limiter.waitForSlot(
      providerInstanceId,
      requestsPerMinute,
      cancelToken: mergedCancel,
      isCancelled: scope == null ? null : () => !scope.isPublicationOpen,
    );
    if (permit.cancelled) {
      if (scope != null && !scope.isPublicationOpen) {
        throw ProviderRequestCancelledException(operation: 'rate_limit_wait');
      }
      throw RateLimitCancelled(providerInstanceId);
    }
    // A granted slot still must not send once the owner cancelled (for example
    // a title request whose budget expired while the window opened).
    if (scope != null && !scope.isPublicationOpen) {
      throw ProviderRequestCancelledException(operation: 'rate_limit_wait');
    }
    // The wait is over in-process: restore the durable owner it parked in
    // `waiting`, under the same owner compare-and-set a retry wake uses. A
    // refused claim means a stop, a newer generation, or a replaced run won,
    // so this request is never admitted.
    if (!(onWaitCompleted?.call() ?? true)) {
      throw RateLimitCancelled(providerInstanceId);
    }
  }

  static Future<void>? _mergeCancelTokens(
    Future<void>? first,
    Future<void>? second,
  ) {
    if (first == null) return second;
    if (second == null) return first;
    return Future.any([first, second]);
  }
}

/// Thrown when a rate-limit wait is cancelled (stop / provider change).
class RateLimitCancelled implements Exception {
  final String providerInstanceId;
  const RateLimitCancelled(this.providerInstanceId);

  @override
  String toString() =>
      'RateLimitCancelled: wait aborted for provider instance $providerInstanceId';
}
