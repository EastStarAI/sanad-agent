import 'dart:async';

import 'package:logging/logging.dart';

import '../../capabilities/image/image_preparation.dart';
import '../../capabilities/image/image_worker.dart';
import '../../capabilities/hooks/session_start_hooks.dart';
import '../../capabilities/models/tool_schema.dart';
import '../../core/agent_runtime_service.dart';
import '../../core/config.dart';
import '../../core/di.dart';
import '../../core/models/llm_provider_state.dart';
import '../../core/models/message.dart';
import '../../core/provider_runtime/provider_error_envelope.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';
import '../../core/provider_runtime/runtime_failure_reason.dart';
import '../../core/provider_runtime/runtime_notice.dart';
import '../../core/provider_runtime/runtime_recovery_exception.dart';
import '../../core/provider_runtime/runtime_recovery_service.dart';
import '../../core/provider_runtime/terminal_failure_record.dart';
import '../../core/provider_thinking/thinking_route_session_sync.dart';
import '../../core/provider_thinking/thinking_wire_vocabulary.dart';
import '../../core/storage/storage_full_failure.dart';
import '../../evolution/compaction/model_projection_builder.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/session_route_mutation_coordinator.dart';
import '../../evolution/db/session_history_revision_repository.dart';
import '../../evolution/models/session_route_transition.dart';
import '../adapters/llm_http_exception.dart';
import '../adapters/llm_request_options.dart';
import '../adapters/provider_history_projection_exception.dart';
import '../adapters/provider_request_cancelled_exception.dart';
import '../adapters/provider_state_rejected_exception.dart';
import '../adapters/rate_limited_llm_adapter.dart';
import '../agent_context_assembler.dart';
import '../compaction/compaction.dart';
import '../context/context.dart';
import 'compaction_coordinator.dart';
import 'response_continuation_coordinator.dart';
import 'transient_retry_ladder.dart';
import 'turn_route_state.dart';

/// Host interface providing state and callbacks to [RunnerRecoveryCoordinator]
/// so the recovery coordinator does not own the runner or history directly.
abstract class RunnerRecoveryHost {
  String get sessionId;
  String? get authoritativeRunId;
  String? get authoritativeWorkItemId;
  int? get authoritativeGeneration;
  TurnRouteState get turnRoute;
  List<Message> get history;
  set history(List<Message> newHistory);

  /// `message_id` of the newest durable history row; anchors an automatic
  /// failover notice to the timeline position the user saw it at.
  String? latestPersistedMessageId();
  void saveHistory();
  Future<int?> getContextTokens();
  String assembleSystemPrompt();
  AgentContextAssembler get contextAssembler;
  List<IndexedConversationMessage> compactionTimelineForSession();
  int currentProjectionRevision();
  LLMRequestOptions compactionRequestOptions(
    String? providerInstanceId, {
    required String compactionId,
  });
  void refreshCanonicalHistoryAfterCompaction();
  bool claimOwnedAutomaticRetry();
  void updateSessionProviderId(String candidateId);

  /// Whether the admitted turn capability profile already belongs to
  /// [providerInstanceId]/[modelId].
  bool turnCapabilityProfileMatchesRoute(
    String? providerInstanceId,
    String? modelId,
  );

  /// Re-resolves the turn capability profile for a recovery route change
  /// (auto-failover candidate or a changed route on a retry wake).
  void resolveTurnCapabilityProfile({
    required String providerInstanceId,
    required String modelId,
  });

  /// Clears the turn capability profile when a retry wake has no route.
  void clearTurnCapabilityProfile();

  /// Per-run automatic-compaction breaker owned by the compaction
  /// orchestrator; overflow compaction is automatic too.
  bool get autoCompactionBlockedForRun;

  /// Opens the per-run automatic-compaction breaker.
  void markCompactionFailure();

  /// Whether the current logical model step is the first step of a promoted
  /// batch: it is dispatched un-compacted and stops honestly on hard overflow.
  bool get promotedBatchStep;

  /// Commits buffered steers as plain user rows at a settled compaction
  /// boundary; the single delivery owner shared with preflight compaction.
  int deliverPendingSteersAtCompactionBoundary();
}

/// Coordinates runtime error handling, automatic failover, retry budgets,
/// recovery notices, and provider state clearance for the agent runner.
class RunnerRecoveryCoordinator {
  final RunnerRecoveryHost host;
  final Logger _logger;
  bool overflowCompactionRetried = false;

  RunnerRecoveryCoordinator(this.host, {Logger? logger})
    : _logger = logger ?? Logger('RunnerRecoveryCoordinator');

  RuntimeRecoveryService? get _recoveryService =>
      getIt.isRegistered<RuntimeRecoveryService>()
      ? getIt<RuntimeRecoveryService>()
      : null;

  void clearResumingOnProviderProgress() {
    _restoredRetry = null;
    _recoveryService?.clearResumingOnProgress(
      host.sessionId,
      runId: host.authoritativeRunId,
    );
  }

  /// Per-reason automatic retry budget (Plan 30 Phase H §5).
  ///
  /// Temporary provider failures and an unavailable model are owned by
  /// [TransientRetryLadder]; the remaining classes keep their own budgets.
  int automaticRetryBudget(RuntimeFailureReason reason) {
    final ladderBudget = TransientRetryLadder.budgetFor(reason);
    if (ladderBudget != null) return ladderBudget;
    switch (reason) {
      case RuntimeFailureReason.rateLimit:
      case RuntimeFailureReason.upstreamRateLimit:
        return 3;
      case RuntimeFailureReason.toolRuntimeError:
      case RuntimeFailureReason.localRuntimeError:
        return 1;
      default:
        return 0;
    }
  }

  Duration fallbackRetryDelay(RuntimeFailureReason reason, int attempt) {
    final ladderDelay = TransientRetryLadder.delayFor(reason, attempt);
    if (ladderDelay != null) return ladderDelay;
    final baseSeconds = switch (reason) {
      RuntimeFailureReason.rateLimit => 60,
      RuntimeFailureReason.upstreamRateLimit => 60,
      _ => 2,
    };
    final multiplier = attempt < 1 ? 1 : (1 << attempt);
    final seconds = (baseSeconds * multiplier).clamp(1, 60);
    return Duration(seconds: seconds);
  }

  /// One sentence describing what the agent already did automatically.
  ///
  /// A blocked notice that says nothing about the automatic retry reads like a
  /// first failure that is still being retried. That is how a headless worker
  /// stayed blocked for ten minutes: its per-reason budget (one attempt for a
  /// provider timeout) was already spent, so no further attempt was scheduled,
  /// and nothing in the notice said so. The note is empty when the failure was
  /// never eligible for an automatic retry.
  String automaticRetryNote({
    required int attempt,
    required int budget,
    required bool streamStarted,
  }) {
    if (budget <= 0) return '';
    if (streamStarted) {
      return '\n\nNo automatic retry: the response had already started '
          'streaming.';
    }
    if (attempt < budget) return '';
    return '\n\nAutomatic retry gave up after $budget '
        '${budget == 1 ? 'attempt' : 'attempts'}; retry manually or choose '
        'another provider.';
  }

  /// One sentence stating that the request will run again automatically, and
  /// which attempt this is.
  ///
  /// This is what makes a retry notice self-describing: without it the banner
  /// reads like a first failure waiting for a human, which is exactly how a
  /// headless worker was reported `failed` while the daemon was retrying it.
  String automaticRetryScheduleNote({
    required int attempt,
    required int budget,
    required Duration delay,
  }) {
    final seconds = (delay.inMilliseconds / 1000).round();
    final wait = seconds <= 0 ? 'now' : 'in ${seconds}s';
    return '\n\nRetrying automatically $wait (attempt $attempt of $budget).';
  }

  /// Provider-primary notice body: the sanitized provider message is the
  /// body. The generic app sentence is used only when the provider sent no
  /// readable message, and no `Provider response:` suffix duplicates it.
  String buildNoticeMessage(
    RuntimeFailureReason reason,
    String? providerBody,
    String? providerDisplayName, {
    bool usageWindowEnvelope = false,
  }) {
    // A closed usage window with no trusted reset: the honest reset copy is
    // the message, and the provider text cannot improve it.
    if (reason == RuntimeFailureReason.billing && usageWindowEnvelope) {
      return unavailableUsageResetMessage(providerDisplayName);
    }
    final providerMessage = ProviderErrorEnvelope.parse(providerBody).message;
    if (providerMessage != null) return providerMessage;
    return defaultAppMessage(reason, providerDisplayName);
  }

  /// Honest copy for a closed usage window whose reset could not be trusted:
  /// no deadline is promised because none was proven.
  String unavailableUsageResetMessage(String? providerDisplayName) {
    final p = providerDisplayName == null ? '' : '$providerDisplayName ';
    return 'The ${p}usage limit is reached and its reset time is '
        'unavailable. Switch provider or retry later.';
  }

  String defaultAppMessage(
    RuntimeFailureReason reason,
    String? providerDisplayName,
  ) {
    final p = providerDisplayName == null ? '' : '$providerDisplayName ';
    switch (reason) {
      case RuntimeFailureReason.auth:
        return 'The API key or token for $p is invalid or expired.';
      case RuntimeFailureReason.billing:
        return 'This ${p}account has insufficient credits or quota.';
      case RuntimeFailureReason.rateLimit:
      case RuntimeFailureReason.upstreamRateLimit:
        return 'Too many requests to $p. Wait or switch provider.';
      case RuntimeFailureReason.overloaded:
        return '${p}is currently overloaded. Retry shortly.';
      case RuntimeFailureReason.providerUnavailable:
        return '${p}is temporarily unavailable. Retry shortly.';
      case RuntimeFailureReason.timeout:
        return 'The request to ${p}took too long to complete.';
      case RuntimeFailureReason.networkError:
        return 'The agent could not reach $p.';
      case RuntimeFailureReason.tlsCertificate:
        return 'The TLS/SSL certificate for ${p}could not be verified.';
      case RuntimeFailureReason.contextOverflow:
        return 'The conversation exceeds the model context window.';
      case RuntimeFailureReason.payloadTooLarge:
        return 'The request payload is too large.';
      case RuntimeFailureReason.invalidRequest:
        return 'The request format was rejected by $p.';
      case RuntimeFailureReason.modelNotFound:
        return 'The selected model is not available on $p.';
      case RuntimeFailureReason.modelUnavailable:
        return 'The selected model is temporarily unavailable on $p.';
      case RuntimeFailureReason.contentPolicyBlocked:
        return 'The request was blocked by the provider content policy.';
      case RuntimeFailureReason.toolRuntimeError:
        return 'A tool execution error occurred. Retry when ready.';
      case RuntimeFailureReason.localRuntimeError:
        return 'A local runtime error occurred. Retry when ready.';
      case RuntimeFailureReason.storageFull:
        return 'The local disk is full, so this request could not be saved. '
            'Free disk space, then retry.';
      case RuntimeFailureReason.unknown:
        return 'An unexpected error occurred while contacting $p.';
    }
  }

  LlmHttpException? asHttpFailure(Object error) => switch (error) {
    LlmHttpException failure => failure,
    ProviderStateRejectedException rejected => rejected.httpFailure,
    _ => null,
  };

  List<Message>? recoverRejectedProviderState(
    Object error,
    ResponseContinuationCoordinator continuation,
    List<Message> effectiveHistory,
  ) {
    if (error is! ProviderStateRejectedException ||
        !continuation.claimProviderStateFallback()) {
      return null;
    }

    final updatedHistory = clearRejectedProviderState(host.history, error);
    final updatedEffectiveHistory = clearRejectedProviderState(
      effectiveHistory,
      error,
    );
    final historyChanged = !sameMessageIdentities(host.history, updatedHistory);
    host.history = updatedHistory;
    if (historyChanged) host.saveHistory();
    return updatedEffectiveHistory;
  }

  List<Message> clearRejectedProviderState(
    List<Message> messages,
    ProviderStateRejectedException rejection,
  ) {
    return messages
        .map((message) {
          final state = message.providerState;
          if (state?.namespace != rejection.namespace ||
              state?.issuer != rejection.issuer) {
            return message;
          }
          final data = Map<String, dynamic>.from(state!.data);
          var changed = false;
          for (final key in rejection.dataKeysToClear) {
            changed = data.remove(key) != null || changed;
          }
          if (!changed) return message;
          if (data.isEmpty) return message.copyWith(clearProviderState: true);
          return message.copyWith(
            providerState: LLMProviderState(
              namespace: state.namespace,
              issuer: state.issuer,
              data: data,
            ),
          );
        })
        .toList(growable: true);
  }

  static bool sameMessageIdentities(List<Message> left, List<Message> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!identical(left[index], right[index])) return false;
    }
    return true;
  }

  Never _throwTurnFailed({
    required RuntimeRecoveryService? recovery,
    required String? providerInstanceId,
    required String? modelId,
    required RuntimeFailureReason reason,
    required String title,
    required String message,
    String? providerMessage,
  }) {
    final displayName = recovery?.providerDisplayName(providerInstanceId);
    throw RuntimeTurnFailed(
      host.sessionId,
      TerminalFailureRecord.fromFailure(
        sessionId: host.sessionId,
        requestId: host.turnRoute.turnRequestId ?? '',
        runId: host.authoritativeRunId ?? '',
        workItemId: host.authoritativeWorkItemId,
        providerInstanceId: providerInstanceId,
        providerDisplayName: displayName,
        model: modelId,
        reason: reason,
        title: title,
        message: message,
        providerMessage: providerMessage,
      ),
    );
  }

  /// Closes the turn when repeated malformed rounds exhausted the budget.
  Never throwMalformedToolCallsExhausted() => _throwTurnFailed(
    recovery: _recoveryService,
    providerInstanceId: host.turnRoute.activeProviderInstanceId,
    modelId: host.turnRoute.effectiveModel,
    reason: RuntimeFailureReason.toolRuntimeError,
    title: 'Unreadable tool calls',
    message:
        'The model kept sending unreadable tool calls, so this turn was '
        'stopped. Retry to continue.',
  );

  Never handleLocalAttachmentFailure(
    LocalAttachmentFailure error, {
    required String? providerInstanceId,
    required String? modelId,
  }) {
    final recovery = _recoveryService;
    if (recovery == null ||
        providerInstanceId == null ||
        providerInstanceId.isEmpty) {
      throw error;
    }
    const reason = RuntimeFailureReason.invalidRequest;
    final displayName = recovery.providerDisplayName(providerInstanceId);
    recovery.reportFailure(
      sessionId: host.sessionId,
      reason: reason,
      title: 'Image attachment could not be prepared',
      message: error.safeMessage,
      providerInstanceId: providerInstanceId,
      providerDisplayName: displayName,
      requestId: host.turnRoute.turnRequestId,
      retryAfter: null,
      forceBlocked: true,
      runId: host.authoritativeRunId,
    );
    throw RuntimeRecoveryRequired(host.sessionId, reason);
  }

  /// The retry ordinal the last handled failure scheduled, if any (card 237).
  int? lastRetryAttempt;

  int? _restoredRetry;

  /// Seeds the first handled failure from a restored automatic retry: only an
  /// automatic resume of a bounded ladder wait for the same route continues
  /// the bound, read before the resume notice replaces the saved counters.
  void seedRestoredRetry(
    RuntimeRecoveryService recovery,
    String sessionId,
    String? resumeReason,
    String? requestId,
  ) {
    _restoredRetry = null;
    if (resumeReason != 'auto_resume') return;
    final saved = recovery.activeNotice(sessionId);
    if (saved == null ||
        saved.status != RuntimeNoticeStatus.waiting ||
        saved.waitKind != null ||
        saved.retryAttempt == null ||
        !TransientRetryLadder.carriesRestoredAttempt(saved.reason)) {
      return;
    }
    final provider = host.turnRoute.resolveTurnRouting().providerId;
    if (saved.providerInstanceId != null &&
        saved.providerInstanceId != provider) {
      return;
    }
    if (saved.requestId != null && saved.requestId != requestId) return;
    _restoredRetry = saved.retryAttempt;
  }

  void recordProviderAttempt(
    Map<String, int> attempts,
    String? provider,
    int attempt,
  ) {
    if (provider != null) attempts[provider] = lastRetryAttempt ?? attempt + 1;
  }

  Future<bool> handleRuntimeFailure(
    Object error, {
    required String? providerInstanceId,
    required String? modelId,
    required int attempt,
    required bool streamStarted,
    required Set<String> failedProviderInstanceIds,
    List<Message>? failedProviderProjection,
    List<ToolSchema>? failedProviderTools,
  }) async {
    lastRetryAttempt = null;
    // The restored seed is one-shot: consume it on this failure whatever its
    // class, so an early exit cannot leak it into a later one.
    final restoredAttempt = _restoredRetry;
    _restoredRetry = null;
    if (error is RateLimitCancelled ||
        error is ProviderRequestCancelledException ||
        error is ImageProcessingCancelled) {
      throw RuntimeRecoveryCancelled(host.sessionId);
    }
    final recovery = _recoveryService;
    if (recovery == null ||
        providerInstanceId == null ||
        providerInstanceId.isEmpty) {
      return false;
    }
    if (error is LocalAttachmentFailure) {
      handleLocalAttachmentFailure(
        error,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
      );
    }
    if (error is LocalImageCapabilityException) {
      _throwTurnFailed(
        recovery: recovery,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        reason: RuntimeFailureReason.invalidRequest,
        title: 'Image input not supported',
        message: error.userMessage,
      );
    }
    // History with no truthful wire representation for this route is rejected
    // before dispatch: no failover, retry, thinking change or history change.
    if (error is ProviderHistoryProjectionException) {
      final displayName = recovery.providerDisplayName(providerInstanceId);
      _throwTurnFailed(
        recovery: recovery,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        reason: RuntimeFailureReason.invalidRequest,
        title: 'Conversation history not supported by this model',
        message: error.userMessage(
          providerDisplayName: displayName ?? 'this provider',
          modelId: modelId,
        ),
      );
    }
    // A local thinking-wire rejection (an explicitly selected budget the request
    // cannot honour) is decided before dispatch, so it must be presented as the
    // actionable configuration problem it is rather than as a provider failure.
    if (error is ThinkingWireSerializationException) {
      _throwTurnFailed(
        recovery: recovery,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        reason: RuntimeFailureReason.invalidRequest,
        title: 'Thinking option not supported',
        message: error.message,
      );
    }
    // A local full disk is the operator's machine, not the provider. It is
    // presented with its own title and never carries a provider response body,
    // so a failed write cannot be read as "the provider errored".
    if (StorageFullFailure.matches(error)) {
      _throwTurnFailed(
        recovery: recovery,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        reason: RuntimeFailureReason.storageFull,
        title: 'Storage full',
        message:
            'The local disk is full, so this turn could not be saved. '
            'Free disk space, then retry.',
      );
    }
    final httpFailure = asHttpFailure(error);
    // A local failure the provider never sent is not described in the
    // provider's words and is never classified as a provider reason. A real
    // transport failure (socket, timeout, connection closed) has no HTTP
    // failure either, so it keeps its text classification and retry.
    final isLocalRuntimeFailure =
        httpFailure == null && error is FormatException;
    final providerBody = isLocalRuntimeFailure
        ? null
        : httpFailure?.body ?? error.toString();
    // Every deadline of this failure comes from one UTC observation and one
    // hint resolution against it, never from wall-clock getters called twice.
    final failureNowUtc = recovery.nowUtc();
    final hint = httpFailure?.resolveRetryHint(failureNowUtc);
    // Structured envelope recognition is owned by the HTTP exception and
    // scoped to HTTP 429; it never depends on whether a hint resolved, so a
    // closed window with no parseable reset still takes the billing wall.
    final usageWindowEnvelope =
        httpFailure?.statusCode == 429 &&
        (httpFailure?.isUsageWindowEnvelope ?? false);
    final usageWindowReset = (hint?.isUsageWindowReset ?? false)
        ? hint!.retryAfter
        : null;
    // A zero or short generic throttle header never makes a closed usage
    // window temporary: only a validated usage-window reset is trusted there.
    final hasTrustedReset =
        hint != null && (!usageWindowEnvelope || usageWindowReset != null);
    final trustedRetryAfter = hasTrustedReset ? hint.retryAfter : null;
    final reason = isLocalRuntimeFailure
        ? RuntimeFailureReason.localRuntimeError
        : RuntimeFailureReason.classify(
            statusCode: httpFailure?.statusCode,
            body: providerBody,
            hasTrustedTemporaryReset: hasTrustedReset,
            usageWindowEnvelope: usageWindowEnvelope,
          );
    // A restored automatic retry continues the saved bound: the seed applies
    // only to a failure whose ladder carries the bound across restarts.
    final retryBase =
        restoredAttempt != null &&
            TransientRetryLadder.carriesRestoredAttempt(reason)
        ? (restoredAttempt > attempt ? restoredAttempt : attempt)
        : attempt;
    // Overflow compaction is automatic too: the per-run breaker opened by a
    // failed automatic or overflow compaction blocks it for the rest of the
    // run (Task 118), and the overflow falls through to the recovery notice.
    if (reason == RuntimeFailureReason.contextOverflow &&
        !streamStarted &&
        // A promoted batch dispatches its un-compacted projection once: a
        // provider rejection is hard overflow, never another summary attempt.
        !host.promotedBatchStep &&
        !overflowCompactionRetried &&
        !host.autoCompactionBlockedForRun &&
        getIt.isRegistered<CompactionCoordinator>() &&
        getIt.isRegistered<SessionHistoryRevisionRepository>() &&
        getIt.isRegistered<AgentRuntimeService>()) {
      overflowCompactionRetried = true;
      final coordinator = getIt<CompactionCoordinator>();
      final revisionRepo = getIt<SessionHistoryRevisionRepository>();
      final revision = revisionRepo.read(host.sessionId);
      final projectionRevision = host.currentProjectionRevision();
      if (revision != null) {
        final timeline = host.compactionTimelineForSession();
        if (timeline.isNotEmpty) {
          final activeBoundary = getIt<ModelProjectionBuilder>()
              .buildForSession(host.sessionId)
              .activeBoundary;
          final contextWindow =
              await host.getContextTokens() ??
              (getIt.isRegistered<AgentRuntimeService>()
                  ? getIt<AgentRuntimeService>()
                        .resolveUnresolvedContextWindow(
                          providerId: providerInstanceId,
                          modelId: modelId,
                          unknownCloudFallback: 128_000,
                        )
                        .tokens
                  : 128_000);
          final policy = getIt.isRegistered<Config>()
              ? getIt<Config>().compactionPolicyForModel(modelId ?? '')
              : const CompactionPolicy(threshold: 0.90, targetRatio: 0.10);
          final targetRequestTokens =
              CompactionTargetPolicy.targetRequestTokens(
                windowTokens: contextWindow,
                ratio: policy.targetRatio,
              );
          final routeSignature = getIt<AgentRuntimeService>().resolveSignature(
            providerId: providerInstanceId,
            modelId: modelId,
          );
          try {
            final request = CompactionEngineRequest(
              compactionId: '',
              sessionId: host.sessionId,
              trigger: CompactionTrigger.overflow,
              sourceRevision: revision.toCompactionRevision(),
              routeSignature: routeSignature,
              contextWindowTokens: contextWindow,
              timeline: timeline,
              systemPrompt: host.assembleSystemPrompt(),
              runtimeContext: '',
              toolSchemas: const [],
              providerProjection: failedProviderProjection,
              providerTools: failedProviderTools ?? const [],
              providerRequestOptions: host.compactionRequestOptions(
                providerInstanceId,
                compactionId: 'overflow',
              ),
              projectionRevision: projectionRevision,
              previousSummary: activeBoundary?.internalSummary,
              previousSourceRange: activeBoundary?.sourceRange,
              targetRequestTokens: targetRequestTokens,
              thresholdRatio: policy.threshold,
              targetRatio: policy.targetRatio,
              normalizeProjection: host.contextAssembler.withoutVolatileTail,
            );
            final outcome = await coordinator.runCompaction(
              request: request,
              force: true,
            );
            if (outcome?.status == CompactionStatus.completed) {
              switch (host) {
                case final SessionStartHookHost hookHost:
                  await hookHost.runSessionStartCompactionHooks();
              }
              host.refreshCanonicalHistoryAfterCompaction();
              host.deliverPendingSteersAtCompactionBoundary();
              return true;
            }
            if (outcome?.status == CompactionStatus.cancelled) {
              // Stop owns the turn: leave through the typed cancellation exit
              // before any retry, notice or failure branch.
              throw RuntimeRecoveryCancelled(host.sessionId);
            }
            if (outcome?.status == CompactionStatus.failed) {
              host.markCompactionFailure();
            }
          } on CompactionCancelled {
            throw RuntimeRecoveryCancelled(host.sessionId);
          } on RuntimeRecoveryCancelled {
            // The cancelled terminal above leaves through the typed exit; the
            // surrounding containment must not turn it into a failure.
            rethrow;
          } catch (_) {
            host.markCompactionFailure();
          }
        }
      }
    }

    // The ladder owns a temporary failure's delay: a provider hint is used
    // only when it is longer than the ladder step.
    final ladderDelay = TransientRetryLadder.delayFor(reason, retryBase);
    final retryAfter = ladderDelay != null
        ? (trustedRetryAfter != null && trustedRetryAfter > ladderDelay
              ? trustedRetryAfter
              : ladderDelay)
        : (trustedRetryAfter ??
            (usageWindowEnvelope
                ? Duration.zero
                : fallbackRetryDelay(reason, retryBase)));
    // One canonical UTC due time for a trusted provider reset: the notice, the
    // provider-instance hold, and the scheduled retry all name this instant.
    final trustedReset = usageWindowReset != null ? trustedRetryAfter : null;
    final dueAt = trustedReset == null ? null : failureNowUtc.add(trustedReset);
    // A validated hold that is already longer wins: the notice, the persisted
    // wait and the actual admission all use the effective stored instant.
    var canonicalDueAt = dueAt;
    final decision = reason.decision();
    final hasDurableOwner =
        host.authoritativeWorkItemId != null &&
        host.authoritativeRunId != null &&
        host.authoritativeGeneration != null;
    // A delegated tool run has no durable owner to claim a retry on: it parks
    // at once instead of waiting a ladder it cannot use.
    final budget =
        !hasDurableOwner && TransientRetryLadder.budgetFor(reason) != null
        ? 0
        : automaticRetryBudget(reason);
    final exhaustedAutomaticRetries = retryBase >= budget;
    if (reason == RuntimeFailureReason.rateLimit ||
        reason == RuntimeFailureReason.upstreamRateLimit) {
      if (dueAt != null) {
        canonicalDueAt = recovery.recordUsageHoldUntil(
          providerInstanceId,
          dueAt,
        );
      } else {
        recovery.recordProviderCooldown(providerInstanceId, retryAfter);
      }
    }
    final waitKind = canonicalDueAt == null
        ? null
        : RuntimeNotice.waitKindUsageWindowReset;

    if (!streamStarted && decision.allowAutoFailover) {
      failedProviderInstanceIds.add(providerInstanceId);
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: providerInstanceId,
        requestedModelId: modelId ?? '',
        excludedInstanceIds: failedProviderInstanceIds,
      );
      if (candidate != null) {
        recovery.reportFailure(
          sessionId: host.sessionId,
          reason: reason,
          providerInstanceId: providerInstanceId,
          requestId: host.turnRoute.turnRequestId,
          retryAfter: retryAfter,
          runId: host.authoritativeRunId,
        );
        if (getIt.isRegistered<SessionRouteMutationCoordinator>()) {
          final routeCoordinator = getIt<SessionRouteMutationCoordinator>();
          final anchorMessageId = host.latestPersistedMessageId();
          final persisted = getIt
              .isRegistered<PersistedRuntimeStateRepository>();
          final claimed = persisted
              ? routeCoordinator.claimAutoFailover(
                  sessionId: host.sessionId,
                  workItemId: host.authoritativeWorkItemId,
                  runId: host.authoritativeRunId,
                  generation: host.authoritativeGeneration,
                  expectedProviderInstanceId: providerInstanceId,
                  providerInstanceId: candidate.id,
                  model: modelId!,
                  reason: reason.name.replaceAllMapped(
                    RegExp(r'([A-Z])'),
                    (match) => '_${match.group(1)!.toLowerCase()}',
                  ),
                  requestId: host.turnRoute.turnRequestId,
                  anchorMessageId: anchorMessageId,
                  publish: true,
                )
              : routeCoordinator.mutate(
                  sessionId: host.sessionId,
                  providerInstanceId: candidate.id,
                  model: modelId!,
                  source: SessionRouteSource.autoFailover,
                  reason: reason.name.replaceAllMapped(
                    RegExp(r'([A-Z])'),
                    (match) => '_${match.group(1)!.toLowerCase()}',
                  ),
                  requestId: host.turnRoute.turnRequestId,
                  anchorMessageId: anchorMessageId,
                  publish: true,
                );
          if (persisted && claimed == null) {
            throw RuntimeRecoveryRequired(host.sessionId, reason);
          }
        } else {
          host.updateSessionProviderId(candidate.id);
        }
        if (getIt.isRegistered<ThinkingRouteSessionSync>()) {
          final revalidated = getIt<ThinkingRouteSessionSync>()
              .revalidateAndApplySession(
                sessionId: host.sessionId,
                providerInstanceId: candidate.id,
                modelId: modelId!,
              );
          host.turnRoute.updateTurnThinkingMode(revalidated.selectionId);
        }
        host.turnRoute.rewriteQueuedProvider(candidate.id);
        host.resolveTurnCapabilityProfile(
          providerInstanceId: candidate.id,
          modelId: modelId!,
        );
        recovery.emitResuming(
          sessionId: host.sessionId,
          reason: 'auto_failover',
          requestId: host.turnRoute.turnRequestId,
          providerInstanceId: candidate.id,
          providerDisplayName: candidate.displayName,
          message: 'Continuing automatically with ${candidate.displayName}.',
          runId: host.authoritativeRunId,
        );
        return true;
      }
    }

    if (!streamStarted && budget > 0 && !exhaustedAutomaticRetries) {
      // A validated usage reset is announced by its absolute instant: relative
      // seconds copy is never embedded for that wait kind.
      final scheduleNote = canonicalDueAt != null
          ? ''
          : automaticRetryScheduleNote(
              attempt: retryBase + 1,
              budget: budget,
              delay: retryAfter,
            );
      lastRetryAttempt = retryBase + 1;
      // The Client writes this sentence itself from the numbers below; the body
      // it may render as-is is sent beside the unchanged English message.
      final noticeBody = buildNoticeMessage(
        reason,
        providerBody,
        recovery.providerDisplayName(providerInstanceId),
        usageWindowEnvelope: usageWindowEnvelope,
      );
      recovery.reportFailure(
        sessionId: host.sessionId,
        reason: reason,
        providerInstanceId: providerInstanceId,
        requestId: host.turnRoute.turnRequestId,
        retryAfter: retryAfter,
        resumeAt: canonicalDueAt,
        waitKind: waitKind,
        runId: host.authoritativeRunId,
        // The attempt is scheduled, so the canonical state is `waiting` with
        // the attempt counters a reader needs to tell it apart from a stop.
        automaticRetryScheduled: true,
        retryAttempt: retryBase + 1,
        retryBudget: budget,
        providerMessage: noticeBody,
        message: '$noticeBody$scheduleNote',
      );
      // A provider reset deadline is waited for exactly: no jitter shifts it,
      // the wake rechecks the UTC due instant, and a later hold extension
      // learned by another session postpones this wake again.
      var waitDelay = canonicalDueAt == null
          ? retryAfter
          : canonicalDueAt.difference(recovery.nowUtc());
      var waitUntil = canonicalDueAt;
      bool resumed;
      while (true) {
        resumed = await recovery.waitForRetry(
          host.sessionId,
          waitDelay.isNegative ? Duration.zero : waitDelay,
          addJitter:
              waitUntil == null && !TransientRetryLadder.isTemporary(reason),
          runId: host.authoritativeRunId,
          dueAt: waitUntil,
        );
        if (!resumed || waitUntil == null) break;
        final extendedUntil = recovery.usageHoldUntil(providerInstanceId);
        if (extendedUntil == null || !extendedUntil.isAfter(waitUntil)) break;
        // Publish and persist the extended canonical deadline for this wait
        // before waiting again, so the visible notice never shows the old time.
        final published = recovery.publishWaitingDeadline(
          host.sessionId,
          extendedUntil,
          runId: host.authoritativeRunId,
          requestId: host.turnRoute.turnRequestId,
        );
        waitUntil = published?.resumeAt?.toUtc() ?? extendedUntil;
        final remaining = waitUntil.difference(recovery.nowUtc());
        waitDelay = remaining.isNegative ? Duration.zero : remaining;
      }
      if (!resumed) {
        if (recovery.isStopped(
          host.sessionId,
          runId: host.authoritativeRunId,
        )) {
          throw RuntimeRecoveryCancelled(host.sessionId);
        }
        if (!host.claimOwnedAutomaticRetry()) {
          _logger.info(
            'Interrupted retry lost durable ownership for session ${host.sessionId}; '
            'leaving recovery state authoritative.',
          );
          throw RuntimeRecoveryRequired(host.sessionId, reason);
        }
        host.turnRoute.refreshFromSession();
        final routing = host.turnRoute.resolveTurnRouting();
        final pId = routing.providerId;
        final mId = routing.model ?? host.turnRoute.effectiveModel;
        if (host.turnCapabilityProfileMatchesRoute(pId, mId)) {
          // Same-route wake (manual retry, queued handoff, or a timer abort
          // without a provider change): the admitted snapshot stays frozen.
        } else if (pId != null && mId != null) {
          if (getIt.isRegistered<ThinkingRouteSessionSync>()) {
            final revalidated = getIt<ThinkingRouteSessionSync>()
                .revalidateAndApplySession(
                  sessionId: host.sessionId,
                  providerInstanceId: pId,
                  modelId: mId,
                );
            host.turnRoute.updateTurnThinkingMode(revalidated.selectionId);
          }
          host.resolveTurnCapabilityProfile(
            providerInstanceId: pId,
            modelId: mId,
          );
        } else {
          host.clearTurnCapabilityProfile();
        }
        return true;
      }
      if (!host.claimOwnedAutomaticRetry()) {
        _logger.info(
          'Automatic retry lost durable ownership for session ${host.sessionId}; '
          'leaving recovery state authoritative.',
        );
        throw RuntimeRecoveryRequired(host.sessionId, reason);
      }
      recovery.emitResuming(
        sessionId: host.sessionId,
        reason: 'retrying',
        requestId: host.turnRoute.turnRequestId,
        providerInstanceId: providerInstanceId,
        message: 'Retrying the last request.',
        runId: host.authoritativeRunId,
      );
      return true;
    }

    final displayName = recovery.providerDisplayName(providerInstanceId);
    final noticeBody = buildNoticeMessage(
      reason,
      providerBody,
      displayName,
      usageWindowEnvelope: usageWindowEnvelope,
    );
    final retryNote = automaticRetryNote(
      attempt: retryBase,
      budget: budget,
      streamStarted: streamStarted,
    );
    // A terminal provider failure owns no automatic attempt, so it is always
    // parked: waiting would promise a retry that does not exist, and a deadline
    // would make a reader (or a restart) treat it as scheduled. A fatal reason
    // keeps its fatal status; every waiting-class reason becomes blocked.
    recovery.reportFailure(
      sessionId: host.sessionId,
      reason: reason,
      providerInstanceId: providerInstanceId,
      requestId: host.turnRoute.turnRequestId,
      message: '$noticeBody$retryNote',
      // The streaming note is not rebuildable from a number, so it stays in the
      // body the Client renders; otherwise the Client writes the retry
      // sentence itself. A local failure has no provider words to show.
      providerMessage: isLocalRuntimeFailure
          ? null
          : (streamStarted ? '$noticeBody$retryNote' : noticeBody),
      forceBlocked: true,
      runId: host.authoritativeRunId,
      // The terminal notice names the budget the run already spent, so a
      // reader sees an exhausted retry instead of guessing from prose. Counters
      // are published only when the loop actually ran and gave up: a failure
      // that was never eligible must not look like one with budget left.
      retryAttempt: budget > 0 && !streamStarted ? retryBase : null,
      retryBudget: budget > 0 && !streamStarted ? budget : null,
    );
    throw RuntimeRecoveryRequired(host.sessionId, reason);
  }

  Future<bool> debugTryOverflowCompactionRecovery({
    required Object error,
    required String? providerInstanceId,
    required String? modelId,
    bool streamStarted = false,
    int attempt = 0,
    List<Message>? failedProviderProjection,
    List<ToolSchema>? failedProviderTools,
  }) async {
    try {
      return await handleRuntimeFailure(
        error,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        attempt: attempt,
        streamStarted: streamStarted,
        failedProviderInstanceIds: <String>{},
        failedProviderProjection: failedProviderProjection,
        failedProviderTools: failedProviderTools,
      );
    } on RuntimeRecoveryRequired {
      return false;
    } on RuntimeTurnFailed {
      return false;
    }
  }
}
