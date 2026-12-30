import '../../core/models/view_image_media_metadata.dart';
import 'dart:async';

import 'active_run.dart';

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
import 'package:sanad_agent/engine/runtime/precommitted_root_dispatch.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/runtime/session_title_refresher.dart';
import 'package:sanad_agent/interfaces/runtime/turn_event_publisher.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/engine/runtime/steer_coordinator.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_steer_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/failed_turn_pending_close_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/work_turn_notification.dart';

export 'active_run.dart';

class SessionTurnExecutor {
  static final Logger _logger = Logger('SessionTurnExecutor');
  static const _secretsRedactor = SecretsRedactor();

  /// Typed `final_answer.error_code` for a fresh turn that failed outside the
  /// engine's typed recovery and was terminalized to release the queue.
  static const turnFailedErrorCode = 'turn_failed';

  /// Typed `final_answer.error_code` for a command that failed before any turn
  /// owned it: nothing was queued, started, or persisted for the request, so a
  /// caller may safely retry it.
  static const turnNotAdmittedErrorCode = 'turn_not_admitted';

  final Map<String, ActiveRun> activeRuns = {};
  final Map<String, int> _sessionGenerations = {};
  final void Function(GatewayResponse) emitResponse;
  final PersistedRuntimeStateRepository? Function() getPersistedState;

  late final FailedTurnPendingCloseCoordinator _pendingCloseCoordinator =
      FailedTurnPendingCloseCoordinator(
        getPersistedState: getPersistedState,
        getRecovery: () => getIt.isRegistered<RuntimeRecoveryService>()
            ? getIt<RuntimeRecoveryService>()
            : null,
        emitResponse: emitResponse,
      );

  /// Retries any rolled-back failed-turn close against its durable owner before
  /// admission decides to run or queue the next inbound event.
  Future<bool> retryPendingFailedTurnCloseBeforeAdmission(GatewayEvent event) =>
      _pendingCloseCoordinator.retryBeforeAdmission(event);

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
      turnId: _findLatestDurableTurnId(sessionId),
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
    AgentRunner? agentRunner,
    String? workItemId,
    bool isResume = false,
    String? turnRunId,
    Message? precommittedRoot,
    required void Function(
      GatewayEvent event,
      AgentTurnRequest request,
      AgentRunner runner,
      String? workItemId,
    )
    onRecoveryRequired,
    required FutureOr<void> Function() onTurnComplete,
    FutureOr<void> Function()? onTurnClosed,
  }) async {
    final runtimeOrchestrator = getIt<LocalRuntimeOrchestrator>();
    final sessionManager = getIt<SessionManager>();
    final rootPrecommitted =
        precommittedRoot != null ||
        turnRequest.metadata['root_precommitted'] == true;
    // A machine wake continues from the entry already in history: no root.
    final machineContinuation =
        turnRequest.metadata['machine_continuation'] == true;
    final content = turnRequest.message;
    final rawAttachmentIds = turnRequest.metadata['attachment_ids'];
    final hasAttachments =
        rawAttachmentIds is List && rawAttachmentIds.isNotEmpty;
    if (content.isEmpty && !hasAttachments && !machineContinuation) return;

    final trace = TurnStageTrace.current;
    final generation = (_sessionGenerations[event.sessionId] ?? 0) + 1;
    _sessionGenerations[event.sessionId] = generation;
    final runId =
        turnRunId ??
        event.runId ??
        'run_${DateTime.now().microsecondsSinceEpoch}_$generation';
    final incomingRunner = agentRunner;
    AgentRunner? resolvedRunner;
    ActiveRun? activeRun;
    WorkNotificationOutcome? workOutcome;

    final turnAttribution = WorkNotificationAttribution.resolve(
      eventMetadata: event.metadata,
      requestMetadata: turnRequest.metadata,
      cronPlatform: event.platformId == 'cron',
      runId: event.runId,
    );
    try {
      final AgentRunner agentRunner = resolvedRunner =
          incomingRunner ?? getIt<AgentRunner>(param1: event.sessionId);
      final existingRoot =
          _findDurableMessage(
            sessionId: event.sessionId,
            role: MessageRole.user,
            requestId: turnRequest.requestId,
          ) ??
          precommittedRoot;
      final existingTurnId = existingRoot == null
          ? (isResume ? _findLatestDurableTurnId(event.sessionId) : null)
          : MessageHistoryIdentity.read(existingRoot).turnId;
      activeRun = ActiveRun(
        sessionId: event.sessionId,
        generation: generation,
        runId: runId,
        workItemId: workItemId,
        completer: Completer<void>(),
        agentRunner: agentRunner,
        turnId: existingTurnId?.isEmpty == true ? null : existingTurnId,
        // The one origin resolution for this work: it rides the run scope
        // into every background task the turn starts, wake included.
        attribution: turnAttribution,
      );
      notifyWorkTurnStarted(
        sessionId: event.sessionId,
        attribution: turnAttribution,
      );
      final owner = activeRun;
      Message? committedRoot;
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
        final committedWithAdmission =
            precommittedRoot ??
            (rootPrecommitted &&
                    existingRoot != null &&
                    existingRoot.metadata?['root_precommitted'] != true
                ? existingRoot
                : null);
        if (committedWithAdmission != null) {
          agentRunner.configurePrecommittedRoot(
            committedWithAdmission,
            freshlyAdmitted: precommittedRoot != null,
          );
        }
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
        Map<String, dynamic>? background,
        bool? backgroundMove,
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
          background: background,
          backgroundMove: backgroundMove,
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

      bool beforeModelRequest() {
        final activeWork = persistedState?.findActiveWorkItem(event.sessionId);
        final owned =
            ownsRun(owner) &&
            sessionManager.getSessionRecord(event.sessionId) != null &&
            (persistedState == null ||
                owner.workItemId == null ||
                (activeWork != null &&
                    activeWork.workItemId == owner.workItemId &&
                    (activeWork.state == SessionWorkState.running ||
                        activeWork.state == SessionWorkState.resuming)));
        if (!owned) stoppedCleanly = true;
        return owned;
      }

      final stream = isResume && !machineContinuation
          ? runtimeOrchestrator.resumeTurn(
              agentRunner: agentRunner,
              request: turnRequest,
              onToolEvent: onToolEvent,
              onSteerContinuation: onSteerContinuation,
              onThoughtDelta: onThoughtDelta,
              onReasoningDelta: onReasoningDelta,
              beforeModelRequest: beforeModelRequest,
            )
          : runtimeOrchestrator.streamTurn(
              agentRunner: agentRunner,
              request: turnRequest,
              onToolEvent: onToolEvent,
              onSteerContinuation: onSteerContinuation,
              onThoughtDelta: onThoughtDelta,
              onReasoningDelta: onReasoningDelta,
              beforeModelRequest: beforeModelRequest,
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

      agentRunner.attachMetadataToLastAssistantMessage(turnMetadata);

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
      final terminalWatch = trace?.begin();
      final repo = getPersistedState();
      final terminalOutcome = repo != null && activeRun.workItemId != null
          ? repo.commitTerminal(
              sessionId: event.sessionId,
              workItemId: activeRun.workItemId!,
              runId: activeRun.runId,
              generation: activeRun.generation,
              assistantResult: terminalMessage,
            )
          : TerminalCommitOutcome.committed;
      recordTerminalCommitTrace(trace, terminalWatch, terminalOutcome);
      if (terminalOutcome == TerminalCommitOutcome.persistenceFailed) {
        emitResponse(
          GatewayResponse(
            sessionId: event.sessionId,
            platformId: event.platformId,
            message: Message(
              role: MessageRole.assistant,
              content:
                  'Error: The final response could not be saved safely. The request remains recoverable.',
            ),
            isComplete: true,
            runId: activeRun.runId,
            turnId: activeRun.turnId,
          ),
        );
        return;
      }
      if (terminalOutcome != TerminalCommitOutcome.committed) {
        _logger.warning(
          'Terminal commit rejected for session ${event.sessionId}, '
          'work item ${activeRun.workItemId}, run ${activeRun.runId}: '
          '$terminalOutcome',
        );
        return;
      }

      agentRunner.markProviderResponseTerminalCommitted();
      sessionManager.clearInFlightSnapshot(event.sessionId);
      final durableTerminal = _findDurableMessage(
        sessionId: event.sessionId,
        role: MessageRole.assistant,
        runId: activeRun.runId,
        stage: 'post_commit_lookup',
      );
      final terminalEmitWatch = trace?.begin();
      emitResponse(
        GatewayResponse(
          sessionId: event.sessionId,
          platformId: event.platformId,
          message: durableTerminal ?? terminalMessage,
          isComplete: true,
          runId: activeRun.runId,
          turnId: activeRun.turnId,
          modelStepId: agentRunner.currentModelStepId,
          usage: agentRunner.lastUsage,
          contextUsage: contextUsage,
          runtimeMs: agentRunner.runtimeMs,
          model: agentRunner.activeModel,
          modelDisplay: agentRunner.activeModelDisplay,
          provider: agentRunner.activeProvider,
          contextTokens: contextTokens,
        ),
      );
      recordTerminalEmitTrace(
        trace,
        terminalEmitWatch,
        durable: durableTerminal != null,
        emitted: durableTerminal ?? terminalMessage,
      );

      if (!ownsRun(activeRun)) return;
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        getIt<RuntimeRecoveryService>().clearResumingOnProgress(
          event.sessionId,
          runId: activeRun.runId,
        );
      }
      workOutcome = WorkNotificationOutcome.completed;
    } on RuntimeRecoveryRequired {
      final agentRunner = resolvedRunner!;
      if (activeRun != null && ownsRun(activeRun)) {
        _persistPartialAnswer(event.sessionId, activeRun);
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
      if (activeRun != null &&
          !activeRun.stopRequested &&
          ownsRun(activeRun) &&
          getIt.isRegistered<RuntimeRecoveryService>() &&
          (getIt<RuntimeRecoveryService>()
                  .activeNotice(event.sessionId)
                  ?.awaitsIntervention ??
              false)) {
        workOutcome = WorkNotificationOutcome.failed;
      }
    } on RuntimeTurnFailed catch (failure) {
      if (activeRun == null || activeRun.stopRequested || !ownsRun(activeRun)) {
        return;
      }
      final agentRunner = resolvedRunner!;
      final target = activeRun;
      await _pendingCloseCoordinator.closeTurn(
        sessionId: event.sessionId,
        platformId: event.platformId,
        runId: target.runId,
        generation: target.generation,
        workItemId: target.workItemId,
        turnId: target.turnId,
        record: failure.record,
        history: agentRunner.history,
        requestId: turnRequest.requestId,
        model: agentRunner.activeModel,
        modelDisplay: agentRunner.activeModelDisplay,
        provider: agentRunner.activeProvider,
        modelStepId: agentRunner.currentModelStepId,
        usage: agentRunner.lastUsage,
        runtimeMs: agentRunner.runtimeMs,
        invalidateRun: () {
          target.invalidated = true;
          final snapshotRunId = sessionManager.inFlightRunId(event.sessionId);
          if (snapshotRunId == null || snapshotRunId == target.runId) {
            sessionManager.clearInFlightSnapshot(event.sessionId);
          }
        },
        onTurnClosed: () async {
          await onTurnClosed?.call();
          notifyWorkTurnEnded(
            event: event,
            turnRequest: turnRequest,
            outcome: WorkNotificationOutcome.failed,
          );
        },
      );
    } on ThinkingSelectionException catch (e) {
      if (activeRun == null || !ownsRun(activeRun)) {
        return;
      }
      final agentRunner = resolvedRunner!;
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
          // Align the in-memory projection with durable ownership so run
          // finalization treats this run as no longer owning the session. The
          // completion callback releases busy ownership and drains queued work,
          // so it must not fire for a run whose durable ownership is gone.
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
      final agentRunner = resolvedRunner;
      if (activeRun == null && agentRunner != null) return;
      if (activeRun != null &&
          (activeRun.stopRequested || !ownsRun(activeRun))) {
        return;
      }
      final repo = getPersistedState();
      final redactedError = _secretsRedactor.redact(e.toString());
      _logger.severe(
        agentRunner == null
            ? 'Turn preparation failed for session ${event.sessionId}: '
                  '$redactedError'
            : 'Error handling event: $redactedError',
        e,
        stack,
      );
      if (isResume && activeRun != null && agentRunner != null) {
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
        if (!activeRun.stopRequested) {
          workOutcome = WorkNotificationOutcome.failed;
        }
        return;
      }
      // A fresh turn that fails outside the engine's typed recovery (before
      // dispatch: workspace, execution root, attachment or catalog admission)
      // has no continuation checkpoint to resume, so a Retry would fail the
      // same way while holding FIFO. Terminalize exactly the owned durable
      // item as `cancelled` and answer once with a typed outcome; the
      // completion callback then releases the queue (Task 125). A stale loser
      // whose ownership already moved stays silent.
      final failedWorkItemId = activeRun?.workItemId ?? workItemId;
      if (repo != null && failedWorkItemId != null) {
        final terminalized = repo.transitionOwnedWorkItem(
          sessionId: event.sessionId,
          workItemId: failedWorkItemId,
          toState: SessionWorkState.cancelled,
        );
        if (!terminalized && activeRun != null) {
          activeRun.invalidated = true;
          return;
        }
      }
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        final recovery = getIt<RuntimeRecoveryService>();
        final failedRunId = activeRun?.runId ?? runId;
        if (recovery.activeNotice(event.sessionId)?.runId == failedRunId) {
          recovery.clear(event.sessionId, runId: failedRunId);
        }
      }
      Map<String, dynamic>? contextUsageOnError;
      int? contextTokensOnError;
      if (agentRunner != null) {
        contextUsageOnError = await _captureContextUsage(
          sessionId: event.sessionId,
          agentRunner: agentRunner,
        );
        contextTokensOnError = await agentRunner.getContextTokens();
        if (!ownsRun(activeRun!)) return;
        workOutcome = WorkNotificationOutcome.failed;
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
        agentRunner.attachMetadataToLastAssistantMessage(errorMetadata);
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
          runId: activeRun?.runId ?? runId,
          turnId:
              activeRun?.turnId ??
              (precommittedRoot == null
                  ? null
                  : MessageHistoryIdentity.read(precommittedRoot).turnId),
          requestId: turnRequest.requestId,
          modelStepId: agentRunner?.currentModelStepId,
          usage: agentRunner?.lastUsage,
          contextUsage: contextUsageOnError,
          runtimeMs: agentRunner?.runtimeMs,
          model: agentRunner?.activeModel,
          modelDisplay: agentRunner?.activeModelDisplay,
          provider: agentRunner?.activeProvider,
          contextTokens: contextTokensOnError,
        ),
      );
    } finally {
      if (activeRun != null) {
        final agentRunner = resolvedRunner!;
        final wasOwner = ownsRun(activeRun);
        if (identical(activeRuns[event.sessionId], activeRun)) {
          activeRuns.remove(event.sessionId);
        }
        agentRunner.detachCancellationScope(activeRun.cancellationScope);
        agentRunner.endAuthoritativeRun(activeRun.runId);
        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          getIt<RuntimeRecoveryService>().endRun(
            event.sessionId,
            activeRun.runId,
          );
        }
        // The close hook runs after this run leaves active ownership, so a
        // delivery retry sees an idle session or its successor, never the
        // retiring runner that can no longer flush its queue.
        if (wasOwner) {
          await onTurnComplete();
          if (workOutcome != null) {
            notifyWorkTurnEnded(
              event: event,
              turnRequest: turnRequest,
              outcome: workOutcome,
            );
          }
        } else if (workOutcome == null && activeRun.stopRequested) {
          // A user Stop invalidated this run, so it can never be the
          // owner here; report the stop outside the owner branch, once.
          // The notification compares run ids, so a newer turn already
          // active in this session keeps its own state untouched.
          notifyWorkTurnEnded(
            event: event,
            turnRequest: turnRequest,
            outcome: WorkNotificationOutcome.stopped,
          );
        }
      } else if (resolvedRunner == null) {
        await onTurnComplete();
      }
    }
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
    agentRunner.attachMetadataToLastAssistantMessage({
      'usage': agentRunner.lastUsage,
      'context_usage': snapshot,
      if (agentRunner.activeModel != null) 'model': agentRunner.activeModel,
      if (agentRunner.activeModelDisplay != null)
        'model_display': agentRunner.activeModelDisplay,
      if (agentRunner.activeProvider != null)
        'provider': agentRunner.activeProvider,
      if (agentRunner.activeProviderInstanceId != null)
        'provider_instance_id': agentRunner.activeProviderInstanceId,
      if (snapshot['context_window_tokens'] != null)
        'context_tokens': snapshot['context_window_tokens'],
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
      attachmentStore: getIt.isRegistered<AttachmentStore>()
          ? getIt<AttachmentStore>()
          : null,
    );
  }

  String? _findLatestDurableTurnId(String sessionId) =>
      getIt<SessionManager>().latestActiveTurnId(sessionId);

  /// Persists the streamed partial answer of a failed run as an interrupted
  /// assistant segment before the recovery notice owns the session.
  ///
  /// The in-flight projection is memory-only and is released when the turn
  /// parks, so without this the carrying turn would lose text the user already
  /// saw. Only this run's own content projection is captured.
  void _persistPartialAnswer(String sessionId, ActiveRun activeRun) {
    final snapshot = getIt<SessionManager>().getInFlightSnapshot(sessionId);
    if (snapshot == null) return;
    // The user-visible answer surface shares the thought_stream projection;
    // pure reasoning is a separate stream and is never an answer.
    if (snapshot['type'] != CanonicalEventTypes.thoughtStream) return;
    if (snapshot['run_id']?.toString() != activeRun.runId) return;
    final content = snapshot['content'];
    if (content is! String || content.trim().isEmpty) return;
    getIt<SessionManager>().saveSessionHistory(sessionId, [
      ...getIt<SessionManager>().getMessages(sessionId),
      Message(
        role: MessageRole.assistant,
        content: content,
        metadata: {
          'interrupted': true,
          'run_id': activeRun.runId,
          if (activeRun.turnId != null) 'turn_id': activeRun.turnId,
        },
      ),
    ]);
  }

  Message? _findDurableMessage({
    required String sessionId,
    required MessageRole role,
    String? requestId,
    String? runId,
    String stage = 'find_durable_message',
  }) {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final found = getIt<SessionManager>().latestActiveDurableMessage(
      sessionId: sessionId,
      role: role,
      requestId: requestId,
      runId: runId,
    );
    recordDurableMessageLookupTrace(
      trace,
      watch,
      stage,
      found == null ? 0 : 1,
      found != null,
    );
    return found;
  }
}
