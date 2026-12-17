import '../../core/models/view_image_media_metadata.dart';
import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_errors.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/interfaces/runtime/turn_executor_trace.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/session_title_refresher.dart';
import 'package:sanad_agent/interfaces/runtime/stream_delta_sequencer.dart';
import 'package:sanad_agent/interfaces/runtime/turn_event_publisher.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/steer_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/turn_acceptance_stage.dart';
import 'package:sanad_agent/interfaces/runtime/terminal_turn_publication_stage.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_steer_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/turn_failure_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/durable_message_lookup.dart';

class ActiveRun {
  final String sessionId;
  final int generation;
  final String runId;
  final String? workItemId;
  final Completer<void> completer;
  String? _turnId;
  final AgentRunner agentRunner;
  final RunCancellationScope cancellationScope;

  /// Allocates this run's `stream_seq` values.
  ///
  /// One instance per run, shared by every assistant delta source (thought,
  /// reasoning, streamed content, and the suspended-resume continuation), so a
  /// stream keeps exactly one counter and a resumed run cannot restart it for
  /// an already sequenced stream key.
  final StreamDeltaSequencer streamDeltaSequencer;
  StreamSubscription<String>? _subscription;
  RunCancellationResourceHandle? _subscriptionHandle;
  bool stopRequested = false;
  bool invalidated = false;

  ActiveRun({
    required this.sessionId,
    required this.generation,
    required this.runId,
    required this.workItemId,
    required this.completer,
    required this.agentRunner,
    String? turnId,
  }) : _turnId = turnId,
       streamDeltaSequencer = StreamDeltaSequencer(runId: runId),
       cancellationScope = RunCancellationScope(
         sessionId: sessionId,
         runId: runId,
         workItemId: workItemId,
         generation: generation,
       );

  String? get turnId => _turnId;

  void bindTurnId(String turnId) {
    if (turnId.isEmpty) {
      throw ArgumentError.value(turnId, 'turnId', 'must not be empty');
    }
    final current = _turnId;
    if (current != null && current != turnId) {
      throw StateError('Active run turn identity cannot change.');
    }
    _turnId = turnId;
  }

  void attach(StreamSubscription<String> subscription) {
    _subscription = subscription;
    _subscriptionHandle?.release();
    _subscriptionHandle = cancellationScope.register(
      'turn_stream_subscription',
      () async {
        await subscription.cancel();
      },
    );
  }

  Future<void> requestStop({
    Duration cleanupDeadline = RunCancellationScope.defaultCleanupDeadline,
  }) async {
    stopRequested = true;
    invalidated = true;
    agentRunner.requestStop();
    await cancellationScope.cancel(
      reason: RunCancellationReason.userStop,
      cleanupDeadline: cleanupDeadline,
    );
    _subscription = null;
    _subscriptionHandle?.release();
    _subscriptionHandle = null;
    complete();
  }

  Future<void> cancelSubscription() async {
    final subscription = _subscription;
    if (subscription == null) {
      return;
    }
    _subscription = null;
    _subscriptionHandle?.release();
    _subscriptionHandle = null;
    await subscription.cancel();
  }

  void complete() {
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }
}

/// Marks an accepted work item whose failure answer could not be persisted.
///
/// The item stays non-terminal for startup classification; the orchestrator
/// releases it only when a live event/drain needs the session slot, preserving
/// the immutable root acceptance evidence for duplicate detection.
const String failurePersistenceRecoveryMarker =
    'failure_persistence_recovery_pending';

class SessionTurnExecutor {
  static final Logger _logger = Logger('SessionTurnExecutor');
  static const _secretsRedactor = SecretsRedactor();

  /// Typed `final_answer.error_code` for a fresh turn that failed outside the
  /// engine's typed recovery and was terminalized to release the queue.
  static const turnFailedErrorCode = 'turn_failed';

  final Map<String, ActiveRun> activeRuns = {};
  final Map<String, int> _sessionGenerations = {};
  final void Function(GatewayResponse) emitResponse;
  final PersistedRuntimeStateRepository? Function() getPersistedState;

  /// Publishes this turn's live events — tool lifecycle, thought and reasoning
  /// deltas, the in-flight snapshot, and the completed pre-steer segment —
  /// behind this executor's own run-ownership check, so admission stays here.
  late final TurnEventPublisher _events = TurnEventPublisher(
    emitResponse: emitResponse,
    ownsRun: ownsRun,
    captureContextUsage: _captureContextUsage,
  );

  /// Owns the model title of a session: it starts on the admitted turn's first
  /// stream signal, so the request runs concurrently with the turn and never
  /// delays it. The per-session in-flight guard and the retry ceiling live
  /// there.
  late final SessionTitleRefresher _titleRefresher = SessionTitleRefresher(
    emitResponse: emitResponse,
  );

  SessionTurnExecutor({
    required this.emitResponse,
    required this.getPersistedState,
  });

  bool isRunning(String sessionId) => activeRuns.containsKey(sessionId);

  Iterable<String> get activeSessionIds => activeRuns.keys;

  ActiveRun? getActiveRun(String sessionId) => activeRuns[sessionId];

  bool ownsRun(ActiveRun run) {
    return !run.invalidated &&
        identical(activeRuns[run.sessionId], run) &&
        _sessionGenerations[run.sessionId] == run.generation;
  }

  void removeActiveRun(String sessionId) => activeRuns.remove(sessionId);

  Future<void> stopActiveRun(String sessionId) async {
    final activeRun = activeRuns[sessionId];
    if (activeRun != null) {
      _logger.info(
        'Runtime stop: cancelling active run for session $sessionId',
      );
      await activeRun.requestStop();
    }
  }

  ActiveRun adoptPersistedRun({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required AgentRunner agentRunner,
  }) {
    final existing = activeRuns[sessionId];
    if (existing != null && ownsRun(existing)) {
      throw StateError('Session $sessionId already has an active run.');
    }
    final activeRun = ActiveRun(
      sessionId: sessionId,
      generation: generation,
      runId: runId,
      workItemId: workItemId,
      completer: Completer<void>(),
      agentRunner: agentRunner,
      turnId: findLatestDurableTurnId(sessionId),
    );
    final currentGeneration = _sessionGenerations[sessionId] ?? 0;
    if (generation > currentGeneration) {
      _sessionGenerations[sessionId] = generation;
    }
    activeRuns[sessionId] = activeRun;
    agentRunner.attachCancellationScope(activeRun.cancellationScope);
    agentRunner.beginAuthoritativeRun(
      runId,
      workItemId: workItemId,
      generation: generation,
    );
    return activeRun;
  }

  void releasePersistedRun(ActiveRun activeRun) {
    if (identical(activeRuns[activeRun.sessionId], activeRun)) {
      activeRuns.remove(activeRun.sessionId);
    }
    activeRun.cancellationScope.markCompleted();
    activeRun.complete();
    activeRun.agentRunner.detachCancellationScope(activeRun.cancellationScope);
    activeRun.agentRunner.endAuthoritativeRun(activeRun.runId);
  }

  Future<void> runTurn({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required AgentRunner agentRunner,
    String? workItemId,
    bool isResume = false,
    required void Function(
      GatewayEvent event,
      AgentTurnRequest request,
      AgentRunner runner,
      String? workItemId,
    )
    onRecoveryRequired,
    required FutureOr<void> Function() onTurnComplete,
  }) async {
    final runtimeOrchestrator = getIt<LocalRuntimeOrchestrator>();
    final sessionManager = getIt<SessionManager>();
    final rootPrecommitted = turnRequest.metadata['root_precommitted'] == true;
    final content = turnRequest.message;
    final rawAttachmentIds = turnRequest.metadata['attachment_ids'];
    final hasAttachments =
        rawAttachmentIds is List && rawAttachmentIds.isNotEmpty;
    if (content.isEmpty && !hasAttachments) return;

    final trace = TurnStageTrace.current;
    final generation = (_sessionGenerations[event.sessionId] ?? 0) + 1;
    _sessionGenerations[event.sessionId] = generation;
    final runId =
        event.runId ??
        'run_${DateTime.now().microsecondsSinceEpoch}_$generation';
    final existingRoot = findDurableMessage(
      sessionId: event.sessionId,
      role: MessageRole.user,
      requestId: turnRequest.requestId,
    );
    final existingTurnId = existingRoot == null
        ? (isResume ? findLatestDurableTurnId(event.sessionId) : null)
        : MessageHistoryIdentity.read(existingRoot).turnId;
    ActiveRun? activeRun;
    Message? committedRoot;

    try {
      activeRun = ActiveRun(
        sessionId: event.sessionId,
        generation: generation,
        runId: runId,
        workItemId: workItemId,
        completer: Completer<void>(),
        agentRunner: agentRunner,
        turnId: existingTurnId?.isEmpty == true ? null : existingTurnId,
      );
      final owner = activeRun;
      var titleStarted = false;
      // Starts the title once, on the turn's first stream signal: the turn's
      // own provider request is already in flight (so it queues first) and the
      // committed root message is final. Deferred to a microtask so no
      // title-path work sits on stream delivery, and never awaited — title work
      // cannot delay the turn, terminal delivery, cleanup, or queue drain. A
      // resumed turn is not a new user opener.
      void startTitleOnce() {
        if (isResume || titleStarted || !ownsRun(owner)) return;
        titleStarted = true;
        scheduleMicrotask(() {
          unawaited(
            _titleRefresher.startForAdmittedTurn(
              sessionId: event.sessionId,
              platformId: event.platformId,
              opener: committedRoot ?? event.message,
              runId: runId,
            ),
          );
        });
      }

      activeRuns[event.sessionId] = activeRun;
      agentRunner.attachCancellationScope(owner.cancellationScope);
      agentRunner.beginAuthoritativeRun(
        runId,
        workItemId: workItemId,
        generation: generation,
      );
      if (!isResume) {
        agentRunner.configureRootMessageCommitted((message) {
          final echoWatch = trace?.begin();
          committedRoot = message;
          final identity = MessageHistoryIdentity.read(message);
          owner.bindTurnId(identity.turnId);
          if (rootPrecommitted) return;
          emitResponse(
            GatewayResponse(
              sessionId: event.sessionId,
              platformId: event.platformId,
              message: message,
              isComplete: true,
              runId: owner.runId,
              turnId: owner.turnId,
            ),
          );
          recordTurnEchoTrace(trace, echoWatch, message);
        });
      }
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        getIt<RuntimeRecoveryService>().beginRun(
          event.sessionId,
          runId,
          adoptExistingNotice: isResume,
        );
      }
      final persistedState = getPersistedState();
      final ownershipWatch = trace?.begin();
      if (persistedState != null && activeRun.workItemId != null) {
        final bound = persistedState.bindRunOwnership(
          sessionId: event.sessionId,
          workItemId: activeRun.workItemId!,
          runId: runId,
          generation: generation,
        );
        recordTurnOwnershipTrace(trace, ownershipWatch, bound);
        if (!bound) {
          return;
        }
        if (isResume) {
          final persistedWork = persistedState.findWorkItem(
            activeRun.workItemId!,
          );
          if (persistedWork != null) {
            agentRunner.runStartTime = persistedWork.createdAt;
          }
        }
      }

      final fullContent = StringBuffer();
      bool stoppedCleanly = false;
      final metadataWatch = trace?.begin();
      final sessionMetadata = isResume
          ? (sessionManager.getSessionMetadata(event.sessionId) ??
                const <String, dynamic>{})
          : await runtimeOrchestrator.buildSessionMetadata(turnRequest);
      recordTurnMetadataTrace(trace, metadataWatch, sessionMetadata);
      if (!ownsRun(activeRun)) return;
      if (sessionMetadata.isNotEmpty) {
        sessionManager.saveSessionMetadata(event.sessionId, {
          ...?sessionManager.getSessionMetadata(event.sessionId),
          ...sessionMetadata,
        });
      }

      if (!isResume && !rootPrecommitted) {
        final proceed = await const TurnAcceptanceStage().admit(
          event: event, turnRequest: turnRequest, agentRunner: agentRunner,
          sessionManager: sessionManager, runtimeOrchestrator: runtimeOrchestrator,
          persistedState: persistedState, runId: runId, generation: generation,
          workItemId: activeRun.workItemId, isResume: isResume,
          rootPrecommitted: rootPrecommitted,
          isOwnerCurrent: () => ownsRun(owner), emitResponse: emitResponse,
        );
        if (!proceed) return;
      }
      Future<void> onToolEvent({
        required String toolName,
        String? input,
        String? output,
        ViewImageMediaMetadata? media,
        required bool isError,
        required bool isStart,
        String? toolRunId,
        DateTime? startedAt,
        DateTime? terminalAt,
        int? runtimeMs,
        String? errorCode,
      }) async {
        await _events.emitToolEvent(
          owner: owner,
          event: event,
          runId: runId,
          toolName: toolName,
          input: input,
          output: output,
          media: media,
          isError: isError,
          isStart: isStart,
          toolRunId: toolRunId,
          startedAt: startedAt,
          terminalAt: terminalAt,
          runtimeMs: runtimeMs,
          errorCode: errorCode,
          onResetFullContent: fullContent.clear,
        );
        startTitleOnce();
      }

      void onSteerContinuation() {
        if (!ownsRun(owner)) return;
        _events.emitCompletedSteerSegment(
          owner: owner,
          event: event,
          content: fullContent.toString(),
        );
        fullContent.clear();
        sessionManager.clearInFlightSnapshot(event.sessionId);
      }

      void onThoughtDelta(String thought) {
        _events.emitThoughtDelta(
          owner: owner,
          event: event,
          agentRunner: agentRunner,
          thought: thought,
        );
        startTitleOnce();
      }

      void onReasoningDelta(String reasoning) {
        _events.emitReasoningDelta(
          owner: owner,
          event: event,
          agentRunner: agentRunner,
          fallbackRunId: runId,
          reasoning: reasoning,
        );
        startTitleOnce();
      }

      final stream = isResume
          ? runtimeOrchestrator.resumeTurn(
              agentRunner: agentRunner,
              request: turnRequest,
              onToolEvent: onToolEvent,
              onSteerContinuation: onSteerContinuation,
              onThoughtDelta: onThoughtDelta,
              onReasoningDelta: onReasoningDelta,
            )
          : runtimeOrchestrator.streamTurn(
              agentRunner: agentRunner,
              request: turnRequest,
              onToolEvent: onToolEvent,
              onSteerContinuation: onSteerContinuation,
              onThoughtDelta: onThoughtDelta,
              onReasoningDelta: onReasoningDelta,
            );

      late StreamSubscription<String> runSubscription;

      runSubscription = stream.listen(
        (chunk) async {
          if (!ownsRun(owner) || !owner.cancellationScope.isPublicationOpen) {
            _logger.info(
              'Stream listener detected stop flag for session: ${event.sessionId}',
            );
            stoppedCleanly = true;
            await owner.cancelSubscription();
            owner.complete();
            return;
          }
          fullContent.write(chunk);
          if (getIt.isRegistered<RuntimeRecoveryService>()) {
            getIt<RuntimeRecoveryService>().clearResumingOnProgress(
              event.sessionId,
              runId: owner.runId,
            );
          }
          _events.emitContentDelta(
            owner: owner,
            event: event,
            agentRunner: agentRunner,
            content: chunk,
          );
          startTitleOnce();
        },
        onDone: () {
          owner.cancellationScope.markCompleted();
          owner.complete();
        },
        onError: (e, stack) {
          if (e is RuntimeRecoveryRequired || e is RuntimeRecoveryCancelled) {
            _logger.info('Runtime recovery transition in streamTurn: $e');
          } else if (e is ThinkingSelectionException) {
            // An expected user-selection rejection before dispatch: one line
            // with its code, no stack trace (clean logging).
            _logger.info(
              'Thinking selection rejected before dispatch for session '
              '${event.sessionId}: ${e.code}',
            );
          } else {
            _logger.severe('Error in streamTurn: $e', e, stack);
          }
          owner.completeError(e, stack);
        },
        cancelOnError: true,
      );
      activeRun.attach(runSubscription);
      if (activeRun.stopRequested) {
        await activeRun.requestStop();
      }

      await activeRun.completer.future;

      _logger.fine('Streaming complete for session: ${event.sessionId}');

      if (stoppedCleanly || !ownsRun(activeRun)) {
        return;
      }

      final contextUsageWatch = trace?.begin();
      final contextUsage = await _captureContextUsage(
        sessionId: event.sessionId,
        agentRunner: agentRunner,
      );
      recordContextUsageTrace(trace, contextUsageWatch, contextUsage != null);
      final contextTokens = await agentRunner.getContextTokens();
      if (!ownsRun(activeRun)) return;
      final turnMetadata = <String, dynamic>{
        ...sessionMetadata,
        if (agentRunner.activeModel != null) 'model': agentRunner.activeModel,
        if (agentRunner.activeModelDisplay != null)
          'model_display': agentRunner.activeModelDisplay,
        if (agentRunner.activeProvider != null)
          'provider': agentRunner.activeProvider,
        if (agentRunner.runtimeMs != null) 'runtime_ms': agentRunner.runtimeMs,
        'context_tokens': contextTokens,
        'usage': agentRunner.lastUsage,
        'context_usage': ?contextUsage,
      };

      final terminalMessage = Message(
        role: MessageRole.assistant,
        content: fullContent.toString(),
        metadata: {
          ...turnMetadata,
          'run_id': activeRun.runId,
          if (activeRun.turnId != null) 'turn_id': activeRun.turnId,
          if (agentRunner.currentModelStepId != null)
            'model_step_id': agentRunner.currentModelStepId,
        },
      );
      final published = await const TerminalTurnPublicationStage().commitAndPublish(
        sessionId: event.sessionId,
        platformId: event.platformId,
        runId: activeRun.runId,
        generation: activeRun.generation,
        workItemId: activeRun.workItemId,
        turnId: activeRun.turnId,
        terminalMessage: terminalMessage,
        contextUsage: contextUsage,
        contextTokens: contextTokens,
        repo: getPersistedState(),
        sessionManager: sessionManager,
        agentRunner: agentRunner,
        emitResponse: emitResponse,
      );
      if (!published) return;
      if (!ownsRun(activeRun)) return;
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        getIt<RuntimeRecoveryService>().clearResumingOnProgress(
          event.sessionId,
          runId: activeRun.runId,
        );
      }
    } on RuntimeRecoveryRequired {
      if (activeRun != null && ownsRun(activeRun)) {
        onRecoveryRequired(
          event,
          turnRequest,
          agentRunner,
          activeRun.workItemId,
        );
      }
      // A blocked or waiting recovery ends this run's publication. Keeping the
      // partial-stream snapshot would make `get_session_history` / `session
      // show` report a blocked session as `running` with a frozen timestamp
      // (Task 134). Only this run's own projection is released.
      if (activeRun != null) {
        final snapshotRunId = sessionManager.inFlightRunId(event.sessionId);
        if (snapshotRunId == null || snapshotRunId == activeRun.runId) {
          sessionManager.clearInFlightSnapshot(event.sessionId);
        }
      }
    } on ThinkingSelectionException catch (e) {
      _logger.info(
        'Thinking selection rejected before dispatch for session '
        '${event.sessionId}: ${e.code}',
      );
      if (activeRun == null || !ownsRun(activeRun)) {
        return;
      }
      // Terminal delivery requires the exact owner's durable terminal commit.
      // The rejection terminalizes only the durable work item this run owns, and
      // durable ownership (not the in-memory projection) decides whether this
      // run may still deliver a terminal response: a stale loser whose work item
      // was already released, replaced, or cancelled stays silent so it cannot
      // clear or overwrite the newer owner's in-flight state or deliver a stale
      // terminal answer. A turn with no durable work item (no persisted state)
      // keeps its in-memory rejection.
      final repo = getPersistedState();
      final rejectedWorkItemId = activeRun.workItemId;
      final failureMetadata = <String, dynamic>{
        'thinking_selection_error': true,
        if (agentRunner.activeModel != null) 'model': agentRunner.activeModel,
        if (agentRunner.activeModelDisplay != null)
          'model_display': agentRunner.activeModelDisplay,
        if (agentRunner.activeProvider != null)
          'provider': agentRunner.activeProvider,
      };
      final delivery = deliverTurnFailureAnswer(
        repo: repo,
        sessionManager: sessionManager,
        sessionId: event.sessionId,
        runId: activeRun.runId,
        generation: activeRun.generation,
        workItemId: rejectedWorkItemId,
        committedRoot: committedRoot,
        errorCode: e.code,
        content: e.message,
        requestId: turnRequest.requestId,
        metadata: failureMetadata,
      );
      if (delivery.outcome == TurnFailureDeliveryOutcome.committed) {
        emitResponse(
          GatewayResponse(
            sessionId: event.sessionId,
            platformId: event.platformId,
            message: delivery.committedMessage!,
            isComplete: true,
            runId: activeRun.runId,
            turnId: activeRun.turnId,
            requestId: turnRequest.requestId,
            modelStepId: agentRunner.currentModelStepId,
            model: agentRunner.activeModel,
            modelDisplay: agentRunner.activeModelDisplay,
            provider: agentRunner.activeProvider,
          ),
        );
        return;
      }
      if (delivery.outcome == TurnFailureDeliveryOutcome.staleOwner) {
        activeRun.invalidated = true;
        return;
      }
      if (delivery.outcome == TurnFailureDeliveryOutcome.persistenceFailed) {
        _handleFailurePersistenceFailure(
          event: event,
          turnRequest: turnRequest,
          activeRun: activeRun,
          agentRunner: agentRunner,
          sessionManager: sessionManager,
          repo: repo,
          errorCode: e.code,
          thinkingSelection: true,
        );
        return;
      }
      if (repo != null && rejectedWorkItemId != null) {
        final terminalized = repo.transitionOwnedWorkItem(
          sessionId: event.sessionId,
          workItemId: rejectedWorkItemId,
          toState: SessionWorkState.cancelled,
        );
        if (!terminalized) {
          _logger.warning(
            'Ignoring thinking-selection rejection for session '
            '${event.sessionId}, work item $rejectedWorkItemId, run '
            '${activeRun.runId}: durable ownership has moved on.',
          );
          activeRun.invalidated = true;
          return;
        }
      }
      sessionManager.clearInFlightSnapshot(event.sessionId);
      emitResponse(
        GatewayResponse(
          sessionId: event.sessionId,
          platformId: event.platformId,
          message: Message(
            role: MessageRole.assistant,
            content: e.message,
            metadata: {'error_code': e.code, 'thinking_selection_error': true},
          ),
          isComplete: true,
          runId: activeRun.runId,
          turnId: activeRun.turnId,
          requestId: turnRequest.requestId,
          modelStepId: agentRunner.currentModelStepId,
        ),
      );
    } catch (e, stack) {
      if (activeRun == null || activeRun.stopRequested || !ownsRun(activeRun)) {
        return;
      }
      final repo = getPersistedState();
      final redactedError = _secretsRedactor.redact(e.toString());
      _logger.severe('Error handling event: $redactedError', e, stack);
      if (isResume) {
        // A failed resume keeps its durable checkpoint: it stays blocked and
        // controllable, and the orchestrator records the suspended state so
        // Retry, Change Provider and a new message can claim it (Task 125).
        // The durable recovery notice is its terminal projection; an
        // assistant response here would become a misleading `final_answer`.
        if (repo != null && activeRun.workItemId != null) {
          final blocked = repo.transitionOwnedWorkItem(
            sessionId: event.sessionId,
            workItemId: activeRun.workItemId!,
            toState: SessionWorkState.blocked,
          );
          if (!blocked) {
            activeRun.invalidated = true;
            return;
          }
        }
        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          getIt<RuntimeRecoveryService>().reportFailure(
            sessionId: event.sessionId,
            reason: RuntimeFailureReason.unknown,
            requestId: turnRequest.requestId,
            providerInstanceId: turnRequest.effectiveProviderInstanceId,
            title: 'Resume checkpoint is not safe to continue',
            message:
                'The daemon could not validate the saved resume checkpoint. Execution was blocked to avoid replaying an unsafe partial turn.',
            forceBlocked: true,
            runId: activeRun.runId,
          );
        }
        onRecoveryRequired(
          event,
          turnRequest,
          agentRunner,
          activeRun.workItemId,
        );
        return;
      }
      // A fresh turn that fails outside the engine's typed recovery has no
      // continuation checkpoint to resume. When a root was already accepted,
      // commit one durable typed failure answer in the same owner-CAS
      // transaction as work-item cancellation; only a pre-accept refusal
      // (no committed root) keeps the ephemeral typed response.
      final contextUsageOnError = await _captureContextUsage(
        sessionId: event.sessionId,
        agentRunner: agentRunner,
      );
      final contextTokensOnError = await agentRunner.getContextTokens();
      if (!ownsRun(activeRun)) return;
      final errorMetadata = <String, dynamic>{
        ...?sessionManager.getSessionMetadata(event.sessionId),
        if (agentRunner.activeModel != null) 'model': agentRunner.activeModel,
        if (agentRunner.activeModelDisplay != null)
          'model_display': agentRunner.activeModelDisplay,
        if (agentRunner.activeProvider != null)
          'provider': agentRunner.activeProvider,
        'context_tokens': contextTokensOnError,
        'usage': agentRunner.lastUsage,
        'context_usage': ?contextUsageOnError,
      };
      final failureDelivery = deliverTurnFailureAnswer(
        repo: repo,
        sessionManager: sessionManager,
        sessionId: event.sessionId,
        runId: activeRun.runId,
        generation: activeRun.generation,
        workItemId: activeRun.workItemId,
        committedRoot: committedRoot,
        errorCode: turnFailedErrorCode,
        content: 'Error: $redactedError',
        requestId: turnRequest.requestId,
        metadata: errorMetadata,
      );
      if (failureDelivery.outcome == TurnFailureDeliveryOutcome.committed) {
        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          final recovery = getIt<RuntimeRecoveryService>();
          if (recovery.activeNotice(event.sessionId)?.runId == activeRun.runId) {
            recovery.clear(event.sessionId, runId: activeRun.runId);
          }
        }
        emitResponse(
          GatewayResponse(
            sessionId: event.sessionId,
            platformId: event.platformId,
            message: failureDelivery.committedMessage!,
            isComplete: true,
            runId: activeRun.runId,
            turnId: activeRun.turnId,
            requestId: turnRequest.requestId,
            modelStepId: agentRunner.currentModelStepId,
            usage: agentRunner.lastUsage,
            contextUsage: contextUsageOnError,
            runtimeMs: agentRunner.runtimeMs,
            model: agentRunner.activeModel,
            modelDisplay: agentRunner.activeModelDisplay,
            provider: agentRunner.activeProvider,
            contextTokens: contextTokensOnError,
          ),
        );
        return;
      }
      if (failureDelivery.outcome == TurnFailureDeliveryOutcome.staleOwner) {
        // Stop won; stay silent.
        activeRun.invalidated = true;
        return;
      }
      if (failureDelivery.outcome ==
          TurnFailureDeliveryOutcome.persistenceFailed) {
        // The transaction rolled back leaving accepted work evidence
        // recoverable for startup classification. Report the recoverable
        // persistence failure without invalidating this owner, so finally can
        // release the orchestrator busy mark and drain the queue.
        _handleFailurePersistenceFailure(
          event: event,
          turnRequest: turnRequest,
          activeRun: activeRun,
          agentRunner: agentRunner,
          sessionManager: sessionManager,
          repo: repo,
          errorCode: turnFailedErrorCode,
          contextUsage: contextUsageOnError,
          contextTokens: contextTokensOnError,
          runtimeMs: agentRunner.runtimeMs,
        );
        return;
      }
      if (repo != null && activeRun.workItemId != null) {
        final terminalized = repo.transitionOwnedWorkItem(
          sessionId: event.sessionId,
          workItemId: activeRun.workItemId!,
          toState: SessionWorkState.cancelled,
        );
        if (!terminalized) {
          activeRun.invalidated = true;
          return;
        }
      }
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        final recovery = getIt<RuntimeRecoveryService>();
        if (recovery.activeNotice(event.sessionId)?.runId == activeRun.runId) {
          recovery.clear(event.sessionId, runId: activeRun.runId);
        }
      }
      sessionManager.clearInFlightSnapshot(event.sessionId);
      emitResponse(
        GatewayResponse(
          sessionId: event.sessionId,
          platformId: event.platformId,
          message: Message(
            role: MessageRole.assistant,
            content: 'Error: $redactedError',
            metadata: const {'error_code': turnFailedErrorCode},
          ),
          isComplete: true,
          runId: activeRun.runId,
          turnId: activeRun.turnId,
          requestId: turnRequest.requestId,
          modelStepId: agentRunner.currentModelStepId,
          usage: agentRunner.lastUsage,
          contextUsage: contextUsageOnError,
          runtimeMs: agentRunner.runtimeMs,
          model: agentRunner.activeModel,
          modelDisplay: agentRunner.activeModelDisplay,
          provider: agentRunner.activeProvider,
          contextTokens: contextTokensOnError,
        ),
      );
    } finally {
      if (activeRun != null) {
        final wasOwner = ownsRun(activeRun);
        if (wasOwner) {
          await onTurnComplete();
        }
        agentRunner.detachCancellationScope(activeRun.cancellationScope);
        agentRunner.endAuthoritativeRun(activeRun.runId);
        if (identical(activeRuns[event.sessionId], activeRun)) {
          activeRuns.remove(event.sessionId);
        }
        if (!activeRuns.containsKey(event.sessionId)) {
          agentRunner.clearClosedTurnMarkers();
        }
        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          getIt<RuntimeRecoveryService>().endRun(
            event.sessionId,
            activeRun.runId,
          );
        }
      }
    }
  }

  void _handleFailurePersistenceFailure({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required ActiveRun activeRun,
    required AgentRunner agentRunner,
    required SessionManager sessionManager,
    required PersistedRuntimeStateRepository? repo,
    required String errorCode,
    bool thinkingSelection = false,
    Map<String, dynamic>? contextUsage,
    int? contextTokens,
    int? runtimeMs,
  }) {
    sessionManager.clearInFlightSnapshot(event.sessionId);
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.assistant,
          content:
              'Error: The final response could not be saved safely. The request remains recoverable.',
          metadata: {
            'error_code': errorCode,
            if (thinkingSelection) 'thinking_selection_error': true,
          },
        ),
        isComplete: true,
        runId: activeRun.runId,
        turnId: activeRun.turnId,
        requestId: turnRequest.requestId,
        modelStepId: agentRunner.currentModelStepId,
        usage: agentRunner.lastUsage,
        contextUsage: contextUsage,
        runtimeMs: runtimeMs,
        model: agentRunner.activeModel,
        modelDisplay: agentRunner.activeModelDisplay,
        provider: agentRunner.activeProvider,
        contextTokens: contextTokens,
      ),
    );
    final workItemId = activeRun.workItemId;
    if (repo == null || workItemId == null) return;
    final active = repo.findActiveWorkItem(event.sessionId);
    if (active == null || active.workItemId != workItemId) return;
    repo.workItems.updateWorkItem(
      active.copyWith(
        continuationMetadata: {
          ...active.continuationMetadata,
          failurePersistenceRecoveryMarker: true,
        },
      ),
    );
  }

  Future<Map<String, dynamic>?> _captureContextUsage({
    required String sessionId,
    required AgentRunner agentRunner,
  }) async {
    final snapshot = await agentRunner.getContextUsageSnapshot();
    if (snapshot == null) return null;
    final sessionManager = getIt<SessionManager>();
    sessionManager.saveSessionMetadata(sessionId, {
      ...?sessionManager.getSessionMetadata(sessionId),
      'context_usage': snapshot,
    });
    return snapshot;
  }

  PendingSteerDeliveryCommit commitPendingSteerDelivery({
    required ActiveRun owner,
    required List<Message> history,
    required List<PendingSteerPlacement> placements,
  }) {
    return commitPendingSteerDeliveryInTransaction(
      state: getIt<AgentStateDatabase>(),
      persistedState: getIt<PersistedRuntimeStateRepository>(),
      sessionManager: getIt<SessionManager>(),
      sessionId: owner.sessionId,
      runId: owner.runId,
      generation: owner.generation,
      history: history,
      placements: placements,
    );
  }

}
