import 'package:meta/meta.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/hooks/session_start_hooks.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/rate_limited_llm_adapter.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/context.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:uuid/uuid.dart';

import 'compaction_output_reservation.dart';

/// Canonical compaction lifecycle payload for protocol/UI (Plan 53d D6).
@immutable
class CompactionLifecycleEvent {
  final String compactionId;
  final String sessionId;
  final CompactionTrigger trigger;
  final CompactionStatus status;
  final CompactionFailureReason? failureReason;
  final String? failureStage;
  final String? failureCause;
  final Map<String, dynamic>? failureDetail;
  final CompactionMetrics? metrics;
  final String? providerInstanceId;
  final String? modelId;
  final DateTime startedAt;
  final DateTime? completedAt;

  const CompactionLifecycleEvent({
    required this.compactionId,
    required this.sessionId,
    required this.trigger,
    required this.status,
    this.failureReason,
    this.failureStage,
    this.failureCause,
    this.failureDetail,
    this.metrics,
    this.providerInstanceId,
    this.modelId,
    required this.startedAt,
    this.completedAt,
  });

  String get eventId => eventIdFor(compactionId, status);

  static String eventIdFor(String compactionId, CompactionStatus status) =>
      'context_compaction:$compactionId:${status.wireValue}';
}

/// Session-scoped compaction orchestration (Plan 53d).
class CompactionCoordinator {
  static final Logger _logger = Logger('CompactionCoordinator');

  final ContextCompactionEngine _engine;
  final CompactionBoundaryRepository _boundaries;
  final CompactionActivationService _activation;
  final ModelProjectionBuilder _projectionBuilder;
  final SessionProjectionRevisionRepository? _projectionRevisions;
  final AgentRuntimeService? _runtime;
  final void Function(CompactionLifecycleEvent event)? onLifecycleEvent;

  CompactionCoordinator({
    required ContextCompactionEngine engine,
    required CompactionBoundaryRepository boundaries,
    required CompactionActivationService activation,
    required ModelProjectionBuilder projectionBuilder,
    SessionProjectionRevisionRepository? projectionRevisions,
    AgentRuntimeService? runtime,
    this.onLifecycleEvent,
  }) : _engine = engine,
       _boundaries = boundaries,
       _activation = activation,
       _projectionBuilder = projectionBuilder,
       _projectionRevisions = projectionRevisions,
       _runtime = runtime;

  ModelProjectionBuilder get projectionBuilder => _projectionBuilder;

  /// Reconciles the immutable compaction estimate with the first provider
  /// response that used its projection, then republishes the same completed
  /// logical event so live clients advance from estimated to confirmed.
  bool reconcileProviderUsage({
    required String compactionId,
    required int inputTokens,
  }) {
    final reconciliation = _boundaries.reconcileProviderUsage(
      compactionId: compactionId,
      inputTokens: inputTokens,
    );
    if (reconciliation == null) return false;
    final record = reconciliation.record;
    if (record.metrics == null || record.completedAt == null) {
      return false;
    }
    if (reconciliation.changed) {
      _emit(
        CompactionLifecycleEvent(
          compactionId: record.compactionId,
          sessionId: record.sessionId,
          trigger: record.trigger,
          status: CompactionStatus.completed,
          metrics: record.metrics,
          providerInstanceId: record.routeSignature.providerInstanceId,
          modelId: record.routeSignature.modelId,
          startedAt: record.startedAt,
          completedAt: record.completedAt,
        ),
      );
    }
    return true;
  }

  /// Binds the confirmed post-boundary usage to the exact compaction boundary
  /// and turn request that used it, enforcing route matching and first-call immutability.
  bool reconcilePostBoundaryUsage({
    required String compactionId,
    required String requestId,
    required DateTime observedAt,
    required int inputTokens,
    int? cachedTokens,
    required RouteSignature routeSignature,
  }) {
    final reconciliation = _boundaries.reconcilePostBoundaryUsage(
      compactionId: compactionId,
      requestId: requestId,
      observedAt: observedAt,
      inputTokens: inputTokens,
      cachedTokens: cachedTokens,
      routeSignature: routeSignature,
    );
    if (reconciliation == null) return false;
    final record = reconciliation.record;
    if (record.metrics == null || record.completedAt == null) {
      return false;
    }
    if (reconciliation.changed) {
      _emit(
        CompactionLifecycleEvent(
          compactionId: record.compactionId,
          sessionId: record.sessionId,
          trigger: record.trigger,
          status: CompactionStatus.completed,
          metrics: record.metrics,
          providerInstanceId: record.routeSignature.providerInstanceId,
          modelId: record.routeSignature.modelId,
          startedAt: record.startedAt,
          completedAt: record.completedAt,
        ),
      );
    }
    return true;
  }

  /// Explicitly records that provider usage was missing on the post-boundary call.
  /// Immutably reserves the exact first dispatched request/step for post-boundary reconciliation.
  bool reservePostBoundaryDispatch({
    required String compactionId,
    required String requestId,
    required RouteSignature routeSignature,
    required DateTime dispatchedAt,
  }) {
    final record = _boundaries.reservePostBoundaryDispatch(
      compactionId: compactionId,
      requestId: requestId,
      routeSignature: routeSignature,
      dispatchedAt: dispatchedAt,
    );
    return record != null;
  }

  bool recordPostBoundaryMissingUsage({
    required String compactionId,
    required String requestId,
    required DateTime observedAt,
    required String missingReason,
    required RouteSignature routeSignature,
  }) {
    final record = _boundaries.recordPostBoundaryMissingUsage(
      compactionId: compactionId,
      requestId: requestId,
      observedAt: observedAt,
      missingReason: missingReason,
      routeSignature: routeSignature,
    );
    return record != null;
  }

  bool reconcileLatestProviderUsage({
    required String sessionId,
    required RouteSignature routeSignature,
    required int inputTokens,
  }) {
    for (final record in _boundaries.listCompletedForSession(sessionId)) {
      final metrics = record.metrics;
      if (record.routeSignature == routeSignature &&
          metrics != null &&
          metrics.providerConfirmedRequestTokensAfter == null) {
        final now = DateTime.now().toUtc();
        _boundaries.reservePostBoundaryDispatch(
          compactionId: record.compactionId,
          requestId: 'reconcile_latest',
          routeSignature: routeSignature,
          dispatchedAt: now,
        );
        return reconcilePostBoundaryUsage(
          compactionId: record.compactionId,
          requestId: 'reconcile_latest',
          observedAt: now,
          inputTokens: inputTokens,
          routeSignature: routeSignature,
        );
      }
    }
    return false;
  }

  Future<CompactionOutcome?> runCompaction({
    required CompactionEngineRequest request,
    bool force = false,
    void Function()? onClaimed,
  }) async {
    final compactionId = request.compactionId.isNotEmpty
        ? request.compactionId
        : const Uuid().v4();
    final reservation = request.outputReservationTokens == null
        ? _outputReservationFor(request.routeSignature)
        : null;
    final engineRequest = CompactionEngineRequest(
      compactionId: compactionId,
      sessionId: request.sessionId,
      trigger: request.trigger,
      sourceRevision: request.sourceRevision,
      routeSignature: request.routeSignature,
      contextWindowTokens: request.contextWindowTokens,
      inputLimitTokens: request.inputLimitTokens,
      confirmedInputUsage: request.confirmedInputUsage,
      preflightPressure: request.preflightPressure,
      timeline: request.timeline,
      systemPrompt: request.systemPrompt,
      runtimeContext: request.runtimeContext,
      toolSchemas: request.toolSchemas,
      providerProjection: request.providerProjection,
      providerTools: request.providerTools,
      providerRequestOptions: request.providerRequestOptions,
      projectionRevision: request.projectionRevision,
      previousSummary: request.previousSummary,
      previousSourceRange: request.previousSourceRange,
      preCompactInstructions: request.preCompactInstructions,
      targetRequestTokens: request.targetRequestTokens,
      thresholdRatio: request.thresholdRatio,
      targetRatio: request.targetRatio,
      wireMeter: request.wireMeter ?? _wireMeterFor(request),
      normalizeProjection: request.normalizeProjection,
      outputReservationTokens:
          request.outputReservationTokens ?? reservation?.$1,
      outputReservationSource:
          request.outputReservationSource ?? reservation?.$2,
    );

    // Measuring precedes selection; selection and the claim stay synchronous.
    final measurement = await _engine.measureRequest(engineRequest);
    final selection = _engine.prepareSelection(
      engineRequest,
      force: force,
      measurement: measurement,
    );
    if (selection == null) return null;

    // Plan 619a: a stopped scope before the durable claim writes no row and
    // emits no terminal; the caller settles the cancellation.
    if (!_scopeOpen(engineRequest)) {
      return CompactionOutcome.cancelled(
        compactionId: compactionId,
        trigger: request.trigger,
      );
    }

    final startedAt = DateTime.now().toUtc();
    final claim = _boundaries.tryClaim(
      compactionId: compactionId,
      sessionId: request.sessionId,
      trigger: request.trigger,
      sourceRange: selection.sourceRange,
      retainedTailRange: selection.retainedTailRange,
      routeSignature: request.routeSignature,
      startedAt: startedAt,
    );
    if (claim.outcome != CompactionClaimOutcome.claimed) {
      return CompactionOutcome.failed(
        compactionId: compactionId,
        trigger: request.trigger,
        failureReason:
            claim.outcome == CompactionClaimOutcome.compactionInProgress
            ? CompactionFailureReason.compactionInProgress
            : CompactionFailureReason.claimLost,
      );
    }

    _emit(
      CompactionLifecycleEvent(
        compactionId: compactionId,
        sessionId: request.sessionId,
        trigger: request.trigger,
        status: CompactionStatus.started,
        providerInstanceId: request.routeSignature.providerInstanceId,
        modelId: request.routeSignature.modelId,
        startedAt: startedAt,
      ),
    );
    // The row is durable: the reply can name it before any summary I/O.
    CompactionCandidate candidate;
    try {
      // Inside the protected region: a throwing projection must still settle
      // the claimed row instead of stranding it as `started`.
      onClaimed?.call();
      // PreCompact hooks run once for this claimed compaction, before the
      // summary pass. Their output only augments that pass as additional
      // instructions; it can never block the compaction (the hook service
      // turns failures, timeouts, empty output, and Stop into no output),
      // and a Stop that closed the scope here cancels the compaction.
      var hookedRequest = engineRequest;
      if (getIt.isRegistered<SessionStartHookService>()) {
        final instructions = await getIt<SessionStartHookService>()
            .runForPreCompact(
              sessionId: engineRequest.sessionId,
              trigger: PreCompactTrigger.fromCompaction(engineRequest.trigger),
              compactionId: compactionId,
              cancellationScope:
                  engineRequest.providerRequestOptions.cancellationScope,
            );
        if (!_scopeOpen(engineRequest)) {
          return _finalizeCancelled(
            compactionId: compactionId,
            trigger: request.trigger,
          );
        }
        if (instructions != null && instructions.isNotEmpty) {
          // Bound hook text to a small share of this summary request's
          // token budget (and a character cap): oversized instructions are
          // dropped with one warning and the fixed prompt alone carries the
          // compaction, so hook output can never make recovery fail.
          if (CompactionSummaryPrompt.additionalInstructionsFit(
            instructions,
            _engine.measurePressure(engineRequest).effectiveInputBudget,
          )) {
            hookedRequest = engineRequest.withPreCompactInstructions(
              instructions,
            );
          } else {
            _logger.warning(
              'PreCompact instructions exceeded the summary budget for '
              'this window and were dropped; compaction continues with '
              'the fixed prompt alone.',
            );
          }
        }
      }
      final built = await _engine.buildCandidate(
        hookedRequest,
        force: force,
        preparedSelection: selection,
      );
      if (built == null) {
        return _failClaimed(
          request: request,
          compactionId: compactionId,
          startedAt: startedAt,
          failureReason: CompactionFailureReason.summarizationFailed,
          failureStage: CompactionFailureStage.provider,
          failureCause: CompactionFailureCause.summarizationFailed,
        );
      }
      candidate = built;
    } on CompactionCancelled {
      return _finalizeCancelled(
        compactionId: compactionId,
        trigger: request.trigger,
      );
    } on CompactionEngineFailure catch (error) {
      final diagnostics = CompactionDiagnostics.classify(error);
      return _failClaimed(
        request: request,
        compactionId: compactionId,
        failureReason: error.reason,
        failureStage: error.stage ?? diagnostics.stage,
        failureCause: error.cause ?? diagnostics.cause,
        startedAt: startedAt,
        diagnostics: error.diagnostics,
      );
    } catch (error) {
      if (error is CompactionCancelled || !_scopeOpen(engineRequest)) {
        return _finalizeCancelled(
          compactionId: compactionId,
          trigger: request.trigger,
        );
      }
      final diagnostics = CompactionDiagnostics.classify(error);
      return _failClaimed(
        request: request,
        compactionId: compactionId,
        failureReason: diagnostics.failureReason,
        failureStage: diagnostics.stage,
        failureCause: diagnostics.cause,
        startedAt: startedAt,
      );
    }

    // A late summary never activates once the owning scope is closed.
    if (!_scopeOpen(engineRequest)) {
      return _finalizeCancelled(
        compactionId: compactionId,
        trigger: request.trigger,
      );
    }
    if (!_activationFenceMatches(request)) {
      return _failClaimed(
        request: request,
        compactionId: compactionId,
        startedAt: startedAt,
        failureReason: CompactionFailureReason.sourceRevisionStale,
        failureStage: CompactionFailureStage.persistence,
        failureCause: CompactionFailureCause.sourceRevisionStale,
      );
    }
    final activation = _activation.activateCandidate(
      candidate: candidate.copyWithCompactionId(compactionId),
      startedAt: startedAt,
      completedAt: DateTime.now().toUtc(),
    );
    if (activation.outcome != CompactionTerminalOutcome.completed) {
      final cause = switch (activation.outcome) {
        CompactionTerminalOutcome.sourceRevisionStale =>
          CompactionFailureCause.sourceRevisionStale,
        CompactionTerminalOutcome.staleOperation =>
          CompactionFailureCause.staleOperation,
        CompactionTerminalOutcome.supersededByNewerBoundary =>
          CompactionFailureCause.superseded,
        CompactionTerminalOutcome.missingMessageRows =>
          CompactionFailureCause.missingMessageRows,
        _ => CompactionFailureCause.persistenceFailed,
      };
      final detail = {
        'stage': CompactionFailureStage.persistence,
        'cause': cause,
        'activation_outcome': activation.outcome.name,
      };
      final terminal = _activation.failOperation(
        compactionId: compactionId,
        failureReason: CompactionFailureReason.persistenceFailed,
        completedAt: DateTime.now().toUtc(),
        failureDetail: detail,
      );
      if (terminal.outcome != CompactionTerminalOutcome.failed) {
        return _lostTerminal(
          compactionId: compactionId,
          trigger: request.trigger,
          failureReason: CompactionFailureReason.persistenceFailed,
          failureStage: CompactionFailureStage.persistence,
          failureCause: cause,
        );
      }
      _emit(
        CompactionLifecycleEvent(
          compactionId: compactionId,
          sessionId: request.sessionId,
          trigger: request.trigger,
          status: CompactionStatus.failed,
          failureReason: CompactionFailureReason.persistenceFailed,
          failureStage: CompactionFailureStage.persistence,
          failureCause: cause,
          failureDetail: detail,
          providerInstanceId: request.routeSignature.providerInstanceId,
          modelId: request.routeSignature.modelId,
          startedAt: startedAt,
          completedAt: DateTime.now().toUtc(),
        ),
      );
      return CompactionOutcome.failed(
        compactionId: compactionId,
        trigger: request.trigger,
        failureReason: CompactionFailureReason.persistenceFailed,
        failureStage: CompactionFailureStage.persistence,
        failureCause: cause,
        failureDetail: detail,
      );
    }

    _emit(
      CompactionLifecycleEvent(
        compactionId: compactionId,
        sessionId: request.sessionId,
        trigger: request.trigger,
        status: CompactionStatus.completed,
        metrics: candidate.metrics,
        providerInstanceId: request.routeSignature.providerInstanceId,
        modelId: request.routeSignature.modelId,
        startedAt: startedAt,
        completedAt: DateTime.now().toUtc(),
      ),
    );
    return CompactionOutcome.completed(candidate: candidate);
  }

  /// Cancels the claimed manual operation from its committed row; the one
  /// cancelled terminal is emitted only when this call committed the write.
  void cancelClaimed(String compactionId) {
    _finalizeCancelled(
      compactionId: compactionId,
      trigger: CompactionTrigger.manual,
    );
  }

  /// The model's declared output reservation from cached provider metadata,
  /// then models.dev (Task 118b). Lookup failures leave the engine fallback.
  static (int, String)? _outputReservationFor(RouteSignature route) {
    Map<String, Object?>? metadata;
    Map<String, dynamic>? modelsDev;
    try {
      if (getIt.isRegistered<ProviderModelCacheService>()) {
        for (final option
            in getIt<ProviderModelCacheService>().snapshot(
                  route.providerInstanceId,
                ) ??
                const []) {
          if (option.value == route.modelId) {
            metadata = option.modelMetadata;
            break;
          }
        }
      }
      if (getIt.isRegistered<ModelsDevService>()) {
        modelsDev = getIt<ModelsDevService>().modelEntrySync(
          route.templateId,
          route.modelId,
        );
      }
    } catch (_) {
      return null;
    }
    return CompactionOutputReservation.resolve(
      providerModelMetadata: metadata,
      modelsDevEntry: modelsDev,
    );
  }

  /// The active route's own wire measurement of a provider projection, with
  /// the request's exact tools and options (Task 118 Stage3A), or `null` when
  /// the route's adapter cannot measure its wire projection.
  CompactionWireMeter? _wireMeterFor(CompactionEngineRequest request) {
    final runtime = _runtime;
    if (runtime == null) return null;
    final LLMAdapter adapter;
    try {
      adapter = runtime.adapterFor(request.routeSignature);
    } catch (_) {
      return null;
    }
    final provider = adapter is RateLimitedLLMAdapter
        ? adapter.providerAdapter
        : adapter;
    if (provider is! WireInputUsageMeasurer) return null;
    final measurer = provider as WireInputUsageMeasurer;
    return (projection) => measurer.measureInput(
      projection,
      tools: request.providerTools,
      modelOverride: request.routeSignature.modelId,
      options: request.providerRequestOptions,
    );
  }

  bool _activationFenceMatches(CompactionEngineRequest request) {
    final projections = _projectionRevisions;
    if (projections != null) {
      final current = projections.read(request.sessionId);
      if (current == null || current.value != request.projectionRevision) {
        return false;
      }
    }
    final runtime = _runtime;
    if (runtime != null) {
      try {
        final current = runtime.resolveHeld(
          request.routeSignature,
          providerId: request.routeSignature.providerInstanceId,
          modelId: request.routeSignature.modelId,
        );
        if (current != request.routeSignature) return false;
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  void _emit(CompactionLifecycleEvent event) {
    onLifecycleEvent?.call(event);
  }

  static bool _scopeOpen(CompactionEngineRequest request) {
    final scope = request.providerRequestOptions.cancellationScope;
    return scope == null || scope.isPublicationOpen;
  }

  /// Finalizes a claimed operation as cancelled from its committed row.
  ///
  /// Emits the one cancelled terminal only when this call committed the write;
  /// a lost race returns null because the winner already emitted.
  CompactionOutcome? _finalizeCancelled({
    required String compactionId,
    required CompactionTrigger trigger,
  }) {
    final result = _activation.cancelOperation(
      compactionId: compactionId,
      cancelledAt: DateTime.now().toUtc(),
    );
    if (result.outcome != CompactionTerminalOutcome.cancelled ||
        result.record == null) {
      return null;
    }
    final record = result.record!;
    _emit(
      CompactionLifecycleEvent(
        compactionId: record.compactionId,
        sessionId: record.sessionId,
        trigger: record.trigger,
        status: CompactionStatus.cancelled,
        providerInstanceId: record.routeSignature.providerInstanceId,
        modelId: record.routeSignature.modelId,
        startedAt: record.startedAt,
        completedAt: record.completedAt,
      ),
    );
    return CompactionOutcome.cancelled(
      compactionId: compactionId,
      trigger: trigger,
    );
  }

  /// The outcome of a terminal write another owner already committed: the
  /// stored row decides between cancellation and failure, and nothing is
  /// emitted twice.
  CompactionOutcome _lostTerminal({
    required String compactionId,
    required CompactionTrigger trigger,
    required CompactionFailureReason failureReason,
    String? failureStage,
    String? failureCause,
  }) {
    if (_boundaries.findById(compactionId)?.status ==
        CompactionStatus.cancelled) {
      return CompactionOutcome.cancelled(
        compactionId: compactionId,
        trigger: trigger,
      );
    }
    return CompactionOutcome.failed(
      compactionId: compactionId,
      trigger: trigger,
      failureReason: failureReason,
      failureStage: failureStage,
      failureCause: failureCause,
    );
  }

  CompactionOutcome _failClaimed({
    required CompactionEngineRequest request,
    required String compactionId,
    required DateTime startedAt,
    required CompactionFailureReason failureReason,
    String? failureStage,
    String? failureCause,
    Map<String, dynamic>? failureDetail,
    CompactionDurableDiagnostics? diagnostics,
  }) {
    final completedAt = DateTime.now().toUtc();
    final detail = <String, dynamic>{
      'stage': ?failureStage,
      'cause': ?failureCause,
      ...?failureDetail,
    };
    final terminal = _activation.failOperation(
      compactionId: compactionId,
      failureReason: failureReason,
      completedAt: completedAt,
      failureDetail: detail.isNotEmpty ? detail : null,
      diagnostics: diagnostics,
    );
    if (terminal.outcome != CompactionTerminalOutcome.failed) {
      return _lostTerminal(
        compactionId: compactionId,
        trigger: request.trigger,
        failureReason: failureReason,
        failureStage: failureStage,
        failureCause: failureCause,
      );
    }
    _emit(
      CompactionLifecycleEvent(
        compactionId: compactionId,
        sessionId: request.sessionId,
        trigger: request.trigger,
        status: CompactionStatus.failed,
        failureReason: failureReason,
        failureStage: failureStage,
        failureCause: failureCause,
        failureDetail: detail.isNotEmpty ? detail : null,
        providerInstanceId: request.routeSignature.providerInstanceId,
        modelId: request.routeSignature.modelId,
        startedAt: startedAt,
        completedAt: completedAt,
      ),
    );
    return CompactionOutcome.failed(
      compactionId: compactionId,
      trigger: request.trigger,
      failureReason: failureReason,
      failureStage: failureStage,
      failureCause: failureCause,
      failureDetail: detail.isNotEmpty ? detail : null,
    );
  }
}

extension on CompactionCandidate {
  CompactionCandidate copyWithCompactionId(String compactionId) {
    return CompactionCandidate(
      compactionId: compactionId,
      sessionId: sessionId,
      trigger: trigger,
      sourceRevision: sourceRevision,
      sourceRange: sourceRange,
      retainedTailRange: retainedTailRange,
      internalSummary: internalSummary,
      continuityResult: continuityResult,
      metrics: metrics,
      routeSignature: routeSignature,
      diagnostics: diagnostics,
    );
  }
}
