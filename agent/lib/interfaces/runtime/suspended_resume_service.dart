import '../../core/models/view_image_media_metadata.dart';
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';

import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'local_workspace_runtime_service.dart';
import 'session_run_orchestrator.dart';
import 'session_turn_executor.dart';
import 'stream_delta_sequencer.dart';
import 'suspended_checkpoint_store.dart';
import 'package:sanad_agent/capabilities/runtime/folder_missing_reason.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/core/provider_runtime/terminal_failure_record.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/interfaces/runtime/failed_turn_closer.dart';

typedef SuspendedResponseEmitter =
    Future<void> Function(GatewayResponse response);
typedef SuspendedDecisionClaimed = Future<void> Function();
typedef SuspendedTerminalCommitted = void Function(String sessionId);

class SuspendedResumeService {
  SuspendedResumeService({
    SuspendedCheckpointStore? checkpointStore,
    SessionManager? sessionManager,
    LocalRuntimeCatalog? runtimeCatalog,
    RuntimeContextBuilder? runtimeContextBuilder,
    LocalWorkspaceRuntimeService? workspaceRuntimeService,
    PermissionManager? permissionManager,
    PersistedRuntimeStateRepository? persistedState,
    RuntimeRecoveryService? runtimeRecovery,
    ToolBackgroundRegistry? backgroundTasks,
    SuspendedTerminalCommitted? onTerminalCommitted,
  }) : _checkpointStore = checkpointStore ?? SuspendedCheckpointStore(),
       _sessionManagerProvided = sessionManager,
       _persistedStateProvided = persistedState,
       _runtimeRecoveryProvided = runtimeRecovery,
       _backgroundTasksProvided = backgroundTasks,
       _onTerminalCommitted = onTerminalCommitted,
       _runtimeCatalog = runtimeCatalog ?? getIt<LocalRuntimeCatalog>(),
       _runtimeContextBuilder =
           runtimeContextBuilder ?? getIt<RuntimeContextBuilder>(),
       _workspaceRuntimeService =
           workspaceRuntimeService ?? getIt<LocalWorkspaceRuntimeService>(),
       _permissionManager = permissionManager ?? getIt<PermissionManager>();

  final SuspendedCheckpointStore _checkpointStore;
  SessionManager? _sessionManagerProvided;
  final PersistedRuntimeStateRepository? _persistedStateProvided;
  final RuntimeRecoveryService? _runtimeRecoveryProvided;
  final ToolBackgroundRegistry? _backgroundTasksProvided;
  final SuspendedTerminalCommitted? _onTerminalCommitted;
  final Set<String> _activeBackgroundReclaims = {};
  final Map<String, FolderMissingReason> _folderMissingReasons = {};

  /// Takes the typed folder refusal recorded by the latest unclaimed resume
  /// attempt for [requestId], so the transport can answer with the refusal
  /// instead of `already_resolved`.
  FolderMissingReason? takeFolderMissingReason(String requestId) =>
      _folderMissingReasons.remove(requestId);
  SessionManager get _sessionManager =>
      _sessionManagerProvided ??= SessionManager();
  PersistedRuntimeStateRepository? get _persistedState =>
      _persistedStateProvided ??
      (getIt.isRegistered<PersistedRuntimeStateRepository>()
          ? getIt<PersistedRuntimeStateRepository>()
          : null);
  RuntimeRecoveryService? get _runtimeRecovery =>
      _runtimeRecoveryProvided ??
      (getIt.isRegistered<RuntimeRecoveryService>()
          ? getIt<RuntimeRecoveryService>()
          : null);
  ToolBackgroundRegistry? get _backgroundTasks =>
      _backgroundTasksProvided ??
      (getIt.isRegistered<ToolBackgroundRegistry>()
          ? getIt<ToolBackgroundRegistry>()
          : null);
  final LocalRuntimeCatalog _runtimeCatalog;
  final RuntimeContextBuilder _runtimeContextBuilder;
  final LocalWorkspaceRuntimeService _workspaceRuntimeService;
  final PermissionManager _permissionManager;

  Future<bool> resumeFromDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
    SuspendedDecisionClaimed? onClaimed,
  }) => _resumeFromDecision(
    requestId: requestId,
    decision: decision,
    emitResponse: emitResponse,
    onClaimed: onClaimed,
    reclaimPersistedDecision: false,
  );

  Future<bool> resumePersistedDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
  }) => _resumeFromDecision(
    requestId: requestId,
    decision: decision,
    emitResponse: emitResponse,
    reclaimPersistedDecision: true,
  );

  /// Answers a card whose call is owned by a durable background task.
  ///
  /// This is the entry point restart recovery uses for a moved call: the
  /// background record, not a work item, authorizes the resume, and no
  /// terminal work-item commit is attempted.
  Future<bool> resumeBackgroundDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
    SuspendedDecisionClaimed? onClaimed,
    bool reclaimPersistedDecision = false,
  }) async {
    if (reclaimPersistedDecision && !_activeBackgroundReclaims.add(requestId)) {
      return false;
    }
    try {
      return await _resumeFromDecision(
        requestId: requestId,
        decision: decision,
        emitResponse: emitResponse,
        onClaimed: onClaimed,
        reclaimPersistedDecision: reclaimPersistedDecision,
        background: true,
      );
    } finally {
      if (reclaimPersistedDecision) {
        _activeBackgroundReclaims.remove(requestId);
      }
    }
  }

  Future<bool> _resumeFromDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
    SuspendedDecisionClaimed? onClaimed,
    required bool reclaimPersistedDecision,
    bool background = false,
  }) async {
    _folderMissingReasons.remove(requestId);
    final foundCheckpoint = await _checkpointStore.getByRequestId(requestId);
    if (foundCheckpoint == null) return false;
    var checkpoint = foundCheckpoint;

    final decisionSessionId = decision['session_id']?.toString();
    if (decisionSessionId != null &&
        decisionSessionId.isNotEmpty &&
        decisionSessionId != checkpoint.sessionId) {
      return false;
    }

    final expectedStatus = reclaimPersistedDecision
        ? 'decision_ready'
        : 'awaiting_permission';
    if (checkpoint.status != expectedStatus) {
      return false;
    }

    final isAskUser = checkpoint.toolName == 'system_ask_user';
    // A secret request resumes from the bridge-sanitized decision only: the
    // values were stored before this point and are never part of it.
    final isSecretRequest = checkpoint.toolName == SecretToolNames.request;
    // A skip that also claims the allow bit is contradictory, and the allow
    // bit is what authorizes execution on the restored path.
    if (InteractiveRequestAnswer.hasContradictoryPermissionDecision(
      decision,
    )) {
      return false;
    }
    if (isSecretRequest) {
      if (!decision.containsKey(SecretAcquisition.outcomeKey) &&
          !InteractiveRequestAnswer.decisionTimedOut(decision)) {
        return false;
      }
    } else if (isAskUser) {
      final answer = decision['answer']?.toString().trim();
      // A stored timeout settlement carries no answer text; it is delivered
      // like a skip, as the typed timed-out result.
      if ((answer == null || answer.isEmpty) &&
          !InteractiveRequestAnswer.isSkipDecision(decision) &&
          !InteractiveRequestAnswer.decisionTimedOut(decision)) {
        return false;
      }
    } else {
      final hasAllowed =
          decision.containsKey('allowed') || decision.containsKey('decision');
      if (!hasAllowed) {
        return false;
      }
    }

    final missingFolder = await folderMissingReasonForSession(
      checkpoint.sessionId,
    );
    if (missingFolder != null) {
      _folderMissingReasons[requestId] = missingFolder;
      return false;
    }

    final persistedState = _persistedState;
    SuspendedDecisionClaim? durableClaim;
    if (persistedState != null) {
      durableClaim = background
          ? persistedState.claimBackgroundSuspendedDecision(
              checkpoint: checkpoint,
              decision: decision,
              reclaimPersistedDecision: reclaimPersistedDecision,
            )
          : persistedState.claimSuspendedDecision(
              checkpoint: checkpoint,
              decision: decision,
              reclaimPersistedDecision: reclaimPersistedDecision,
            );
      if (durableClaim == null) return false;
      checkpoint = durableClaim.checkpoint;
    } else {
      if (reclaimPersistedDecision) return false;
      final claimed = await _checkpointStore.claimDecision(
        requestId: requestId,
        status: 'decision_ready',
        resolvedDecision: decision,
      );
      if (!claimed) return false;
    }
    final resumeOwner = durableClaim == null
        ? null
        : (
            workItemId: durableClaim.workItem?.workItemId,
            backgroundTaskId: durableClaim.backgroundTaskId,
            runId: durableClaim.runId,
            generation: durableClaim.generation,
          );
    AgentRunner? activeAgentRunner;
    SessionRunOrchestrator? activeOrchestrator;
    ActiveRun? activeRun;
    BackgroundToolTask? claimedBackgroundTask;
    var terminalCommitted = false;
    var setupCompleted = false;
    var failedTurnClosed = false;
    try {
      if (!isAskUser && !isSecretRequest) {
        await _permissionManager.applyResolvedDecision(
          permissionPayload: checkpoint.permissionPayload,
          decision: decision,
        );
      }

      final sessionMetadata =
          _sessionManager.getSessionMetadata(checkpoint.sessionId) ?? const {};
      // The marker belongs to the turn, not the conversation, so an answered
      // card of a delegated turn reads it from the turn's durable work item.
      final durableWorkItem = resumeOwner?.workItemId == null
          ? null
          : _persistedState?.findWorkItem(resumeOwner!.workItemId!);
      final runtimeRequest = LocalRuntimeOrchestrator.idleRequestFor(
        checkpoint.sessionId,
        sessionMetadata,
        runCommandTurn: runCommandMarkerInEventMetadata(
          durableWorkItem?.payload['eventMetadata'] is Map
              ? durableWorkItem!.payload['eventMetadata'] as Map
              : null,
        ),
      );
      final agentRunner = getIt<AgentRunner>(param1: checkpoint.sessionId);
      activeAgentRunner = agentRunner;
      if (resumeOwner != null) {
        final workItemId = resumeOwner.workItemId;
        if (workItemId != null &&
            getIt.isRegistered<SessionRunOrchestrator>()) {
          activeOrchestrator = getIt<SessionRunOrchestrator>();
          activeRun = activeOrchestrator.adoptPersistedSuspendedRun(
            sessionId: checkpoint.sessionId,
            workItemId: workItemId,
            runId: resumeOwner.runId,
            generation: resumeOwner.generation,
            agentRunner: agentRunner,
          );
        } else if (workItemId != null) {
          agentRunner.beginAuthoritativeRun(
            resumeOwner.runId,
            workItemId: workItemId,
            generation: resumeOwner.generation,
          );
        } else {
          // A background-owned call has no work item; its run identity comes
          // from the durable background record.
          agentRunner.beginAuthoritativeRun(
            resumeOwner.runId,
            generation: resumeOwner.generation,
          );
        }
        if (workItemId != null) {
          final persistedWork = _persistedState?.findWorkItem(workItemId);
          if (persistedWork != null) {
            agentRunner.runStartTime = persistedWork.createdAt;
          }
        }
      }
      bool canPublish() =>
          activeRun == null ||
          activeOrchestrator!.ownsPersistedSuspendedRun(activeRun);
      final tools = await _runtimeCatalog.buildTools(
        registry: agentRunner.registry,
        request: runtimeRequest,
      );
      agentRunner.registry.registerTools(tools);
      final runtimeSystemPrompt = await _buildRuntimeContext(
        runtimeRequest,
        agentRunner,
      );
      if (resumeOwner != null) _clearStaleRecoveryNotice(checkpoint.sessionId);
      await onClaimed?.call();
      setupCompleted = true;

      final answer = InteractiveRequestAnswer.forDecision(
        toolName: checkpoint.toolName,
        // An older checkpoint may keep the normalized request only in its
        // permission payload; the recorded tool arguments win when both exist.
        arguments: {
          ...checkpoint.permissionPayload,
          if (checkpoint.permissionPayload['tool_input'] case final Map input)
            ...Map<String, dynamic>.from(input),
          ...checkpoint.toolArguments,
        },
        decision: decision,
      );
      final forcedOutput = answer.reachesModel ? answer.resultText : null;
      final forcedIsError = answer.reachesModel && answer.isError;
      final ownerRunId =
          resumeOwner?.runId ?? sessionMetadata['run_id']?.toString();

      // One sequencer for this resume scope. The adopted run owns it when the
      // orchestrator is registered; a resume that runs without an owned run is
      // the only publisher of that run's stream, so it allocates locally instead
      // of inventing a second shared authority.
      final streamSequencer =
          activeRun?.streamDeltaSequencer ??
          StreamDeltaSequencer(runId: ownerRunId ?? checkpoint.sessionId);
      final runsTool =
          !isAskUser && !isSecretRequest && decision['allowed'] == true;
      final backgroundTaskId = resumeOwner?.backgroundTaskId;
      final backgroundTasks = _backgroundTasks;
      if (backgroundTaskId != null && backgroundTasks != null) {
        final record = _persistedState?.backgroundTasks.findTask(
          backgroundTaskId,
        );
        // An answer cannot resume under a task that already ended.
        if (record == null || record.status.isTerminal) return false;
        // Every background-owned answer claims its task, not only one that
        // executes: the terminal block is then derived from the same task for
        // question, secret, deny and command endings alike.
        claimedBackgroundTask = backgroundTasks.attachClaimed(
          record: record,
          arguments: checkpoint.toolArguments,
        );
      }
      if (runsTool) {
        // Crossing this marker means startup must never replay the approved
        // side effect. If the process exits afterward, normal interrupted-tool
        // recovery records an unknown outcome instead.
        await _checkpointStore.updateStatus(
          requestId: requestId,
          status: 'executing_tool',
        );
        if (claimedBackgroundTask != null) {
          backgroundTasks?.markCallRunning(claimedBackgroundTask.taskId);
        }
      }
      String fullContent = '';
      await for (final chunk in agentRunner.resumeAfterToolCall(
        toolCallId: checkpoint.toolCallId,
        toolName: checkpoint.toolName,
        arguments: checkpoint.toolArguments,
        runtimeSystemPrompt: runtimeSystemPrompt,
        forcedOutput: forcedOutput,
        forcedIsError: forcedIsError,
        // A user denial never ran the tool: record the typed refusal. A
        // stored timeout records timedOut, like the live timeout.
        forcedErrorCode: answer.outcome == InteractiveRequestOutcome.timedOut
            ? ToolResultErrorCode.timedOut
            : !isAskUser && !isSecretRequest && decision['allowed'] != true
            ? ToolResultErrorCode.permissionDenied
            : null,
        onToolEvent:
            ({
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
              String? displayError,
              Map<String, dynamic>? background,
              bool? backgroundMove,
              bool? executionStarted,
            }) async {
              if (!canPublish()) return;
              if (executionStarted == true) {
                await emitResponse(
                  GatewayResponse(
                    sessionId: checkpoint.sessionId,
                    message: Message(
                      role: MessageRole.tool,
                      metadata: {
                        'canonical_event_type':
                            CanonicalEventTypes.toolExecutionStarted,
                        'canonical_payload': {
                          'session_id': checkpoint.sessionId,
                          'tool': toolName,
                          'tool_call_id': toolRunId ?? checkpoint.toolCallId,
                          'run_id': ownerRunId,
                        },
                      },
                    ),
                    isComplete: false,
                    runId: ownerRunId,
                    modelStepId: agentRunner.currentModelStepId,
                    toolCallId: toolRunId ?? checkpoint.toolCallId,
                    toolName: toolName,
                  ),
                );
                return;
              }
              await emitResponse(
                GatewayResponse(
                  sessionId: checkpoint.sessionId,
                  message: Message(
                    role: MessageRole.tool,
                    content: isStart ? input : output,
                    metadata: {
                      if (!isStart && media != null)
                        'media': media.toPublicJson(),
                      'started_at': ?startedAt?.toIso8601String(),
                      'terminal_at': ?terminalAt?.toIso8601String(),
                      'runtime_ms': ?runtimeMs,
                      if (!isStart) 'error_code': ?errorCode,
                      if (!isStart) 'display_error': ?displayError,
                      if (isStart) 'background_move': ?backgroundMove,
                      if (!isStart)
                        'background':
                            ?(background ??
                            _terminalBackgroundBlock(
                              eventToolCallId:
                                  toolRunId ?? checkpoint.toolCallId,
                              toolCallId: checkpoint.toolCallId,
                              isStart: isStart,
                              isError: isError,
                              errorCode: errorCode,
                              claimedTask: claimedBackgroundTask,
                              backgroundTaskId: resumeOwner?.backgroundTaskId,
                            )),
                    },
                  ),
                  isComplete: false,
                  runId: ownerRunId,
                  modelStepId: agentRunner.currentModelStepId,
                  toolCallId: toolRunId ?? checkpoint.toolCallId,
                  toolName: toolName,
                  isToolUse: isStart,
                  isToolResult: !isStart,
                  isToolError: !isStart && isError,
                ),
              );
            },
        onReasoningDelta: (reasoning) async {
          if (!canPublish()) return;
          final modelStepId = agentRunner.currentModelStepId;
          final streamSeq = streamSequencer.next(
            kind: StreamDeltaSequencer.reasoningKind,
            modelStepId: modelStepId,
          );
          await emitResponse(
            GatewayResponse(
              sessionId: checkpoint.sessionId,
              // Visible provider reasoning keeps its own surface here exactly
              // as it does on the live path: ordinary text is the only thing
              // that travels as `content`.
              message: Message(
                role: MessageRole.assistant,
                reasoning: reasoning,
              ),
              isComplete: false,
              runId: ownerRunId,
              turnId: activeRun?.turnId,
              modelStepId: modelStepId,
              streamSeq: streamSeq,
            ),
          );
        },
      )) {
        if (!canPublish()) continue;
        fullContent += chunk;
        final modelStepId = agentRunner.currentModelStepId;
        final streamSeq = streamSequencer.next(
          kind: StreamDeltaSequencer.thoughtKind,
          modelStepId: modelStepId,
        );
        await emitResponse(
          GatewayResponse(
            sessionId: checkpoint.sessionId,
            message: Message(role: MessageRole.assistant, content: chunk),
            isComplete: false,
            runId: ownerRunId,
            turnId: activeRun?.turnId,
            modelStepId: modelStepId,
            streamSeq: streamSeq,
          ),
        );
      }

      if (!canPublish()) return true;
      final contextUsage = await agentRunner.getContextUsageSnapshot();
      final contextTokens = await agentRunner.getContextTokens();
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
      if (contextUsage != null) {
        _sessionManager.saveSessionMetadata(checkpoint.sessionId, {
          ...?_sessionManager.getSessionMetadata(checkpoint.sessionId),
          'context_usage': contextUsage,
        });
      }
      agentRunner.attachMetadataToLastAssistantMessage(turnMetadata);
      final terminalMessage = Message(
        role: MessageRole.assistant,
        content: fullContent,
        metadata: {
          ...turnMetadata,
          if (resumeOwner != null) 'run_id': resumeOwner.runId,
          if (activeRun?.turnId != null) 'turn_id': activeRun!.turnId,
          if (agentRunner.currentModelStepId != null)
            'model_step_id': agentRunner.currentModelStepId,
        },
      );
      if (resumeOwner != null && resumeOwner.workItemId != null) {
        final workItemId = resumeOwner.workItemId!;
        final outcome = _persistedState!.commitTerminal(
          sessionId: checkpoint.sessionId,
          workItemId: workItemId,
          runId: resumeOwner.runId,
          generation: resumeOwner.generation,
          assistantResult: terminalMessage,
        );
        if (outcome != TerminalCommitOutcome.committed) {
          throw StateError(
            'Persisted suspended resume terminal commit failed: $outcome',
          );
        }
        terminalCommitted = true;
      }
      if (!canPublish()) return true;
      // Publish the committed durable row (like the turn executor), so the
      // live event carries its stored completed_at exactly instead of a
      // pre-commit copy sampled separately (card 773).
      final durableTerminal = terminalCommitted
          ? _sessionManager.latestActiveDurableMessage(
              sessionId: checkpoint.sessionId,
              role: MessageRole.assistant,
              runId: resumeOwner?.runId,
            )
          : null;
      await emitResponse(
        GatewayResponse(
          sessionId: checkpoint.sessionId,
          message: durableTerminal ?? terminalMessage,
          isComplete: true,
          runId: resumeOwner?.runId ?? ownerRunId,
          turnId: activeRun?.turnId,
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
      await _checkpointStore.deleteByRequestId(requestId);
      return true;
    } catch (error) {
      final folderReason = folderMissingReasonOf(error);
      if (folderReason != null) {
        _folderMissingReasons[requestId] = folderReason;
      }
      final workItemId = resumeOwner?.workItemId;
      if (!setupCompleted && workItemId != null && resumeOwner != null) {
        final redactedError = const SecretsRedactor().redact(error.toString());
        final runId = resumeOwner.runId;
        final turnId =
            activeRun?.turnId ??
            _sessionManager.latestActiveTurnId(checkpoint.sessionId);
        final runner = activeAgentRunner;
        final store = _persistedState;
        final emitted = <Future<void>>[];
        final record = TerminalFailureRecord.fromFailure(
          sessionId: checkpoint.sessionId,
          requestId: requestId,
          runId: runId,
          workItemId: workItemId,
          model: runner?.activeModel,
          reason: RuntimeFailureReason.localRuntimeError,
          title: folderReason != null
              ? 'Workspace folder unavailable'
              : 'Resume setup failed',
          message: folderReason?.message ??
              'The suspended request could not be resumed: $redactedError',
          createdAt: DateTime.now().toUtc(),
        ).copyWith(turnId: turnId);
        try {
          final result = await FailedTurnCloser(
            getPersistedState: () => store,
            getRecovery: () => _runtimeRecovery,
            emitResponse: (response) => emitted.add(emitResponse(response)),
          ).close(
            sessionId: checkpoint.sessionId,
            platformId: '',
            runId: runId,
            generation: resumeOwner.generation,
            workItemId: workItemId,
            turnId: turnId,
            record: record,
            history: runner?.history ??
                _sessionManager.getMessages(checkpoint.sessionId),
            requestId: requestId,
            model: runner?.activeModel,
            modelDisplay: runner?.activeModelDisplay,
            provider: runner?.activeProvider,
            modelStepId: runner?.currentModelStepId,
            usage: runner?.lastUsage,
            runtimeMs: runner?.runtimeMs,
            onClosed: () async {
              await Future.wait(emitted);
            },
          );
          failedTurnClosed = result.committed;
        } catch (_) {
          // Cleanup still runs; the refusal and bridge error path preserve the
          // original setup failure instead of masking it.
        }
      }
      if (folderReason != null) return false;
      rethrow;
    } finally {
      if (claimedBackgroundTask != null) {
        _backgroundTasks?.detachClaimed(claimedBackgroundTask.taskId);
      }
      if (activeRun != null) {
        activeOrchestrator!.releasePersistedSuspendedRun(activeRun);
      } else if (resumeOwner != null) {
        activeAgentRunner?.endAuthoritativeRun(resumeOwner.runId);
      }
      if (terminalCommitted || failedTurnClosed) {
        _onTerminalCommitted?.call(checkpoint.sessionId);
      }
    }
  }

  /// The terminal `background` block of a card answered after a restart.
  ///
  /// The resumed call's real result is already its one history row, so no
  /// second entry is delivered and no second message reaches the model: the
  /// block rides that same tool event and only ends the Client's task row.
  /// Only the resumed call's result event carries it, never a start event and
  /// never a later call of the continuation. The state is derived after the
  /// call ends, never at the answer, so an allowed command reports the state
  /// of its own end.
  Map<String, dynamic>? _terminalBackgroundBlock({
    required String eventToolCallId,
    required String toolCallId,
    required bool isStart,
    required bool isError,
    required String? errorCode,
    required BackgroundToolTask? claimedTask,
    required String? backgroundTaskId,
  }) {
    if (isStart || eventToolCallId != toolCallId) return null;
    final taskId = claimedTask?.taskId ?? backgroundTaskId;
    if (taskId == null) return null;
    final reason = claimedTask?.cancellationScope.reason;
    final status =
        reason == RunCancellationReason.timeout ||
            errorCode == ToolResultErrorCode.timedOut.wireValue
        ? BackgroundToolTaskStatus.timedOut
        : reason != null
        ? BackgroundToolTaskStatus.cancelled
        : isError
        ? BackgroundToolTaskStatus.error
        : BackgroundToolTaskStatus.done;
    return {'state': status.storageName, 'task_id': taskId};
  }

  /// The existing folder-missing message for a conversation whose answered
  /// request must stay waiting, or null when the answer may proceed.
  Future<String?> folderMissingMessageForSession(String sessionId) async =>
      (await folderMissingReasonForSession(sessionId))?.message;

  /// The typed folder-missing reason for [sessionId], or null when the answer
  /// may proceed. Only the throw-site typed reasons refuse every other error
  /// leaves today's resume path unchanged.
  Future<FolderMissingReason?> folderMissingReasonForSession(
    String sessionId,
  ) async {
    try {
      final sessionMetadata = _sessionManager.getSessionMetadata(sessionId);
      if (sessionMetadata == null) return null;
      return await _folderMissingReasonForRequest(
        LocalRuntimeOrchestrator.idleRequestFor(sessionId, sessionMetadata),
      );
    } catch (_) {
      return null;
    }
  }

  /// Refuses only the known missing-folder results from the existing target
  /// owners. Every other error leaves today's resume path unchanged.
  Future<FolderMissingReason?> _folderMissingReasonForRequest(
    AgentTurnRequest request,
  ) async {
    try {
      await LocalRuntimeOrchestrator(
        _workspaceRuntimeService,
        _runtimeCatalog,
        runtimeContextBuilder: _runtimeContextBuilder,
      ).buildSessionMetadata(request);
      return null;
    } on FileSystemException catch (error) {
      return folderMissingReasonOf(error);
    } on StateError catch (error) {
      return folderMissingReasonOf(error);
    } catch (_) {
      return null;
    }
  }

  void _clearStaleRecoveryNotice(String sessionId) {
    final recovery = _runtimeRecovery;
    if (recovery != null) {
      final notice = recovery.activeNotice(sessionId);
      recovery.clear(
        sessionId,
        runId: notice?.runId,
        reasonOverride: 'suspended_input_resumed',
      );
      return;
    }
    _persistedState?.deleteNotice(sessionId);
  }

  Future<String?> _buildRuntimeContext(
    AgentTurnRequest request,
    AgentRunner agentRunner,
  ) async {
    final execRoot = request.executionRoot;
    String? workspacePath;
    String? workspaceName;

    if (execRoot != null && execRoot.isNotEmpty) {
      workspacePath = _runtimeContextBuilder.pathResolver
          .validateAndNormalizeExecutionRoot(execRoot);
      workspaceName = p.basename(workspacePath!);
    } else {
      final workspaceId = request.effectiveWorkspaceId;
      if (workspaceId == null || workspaceId.isEmpty) {
        return _runtimeContextBuilder.buildWithoutWorkspace(
          hasAttachmentTools: _runtimeContextBuilder.hasAttachmentTools(
            agentRunner.registry,
          ),
        );
      }

      final workspace = await _workspaceRuntimeService.describeWorkspace(
        workspaceId,
      );
      workspacePath = workspace?['path'] as String?;
      workspaceName = workspace?['name'] as String?;
    }

    if (workspacePath == null || workspacePath.isEmpty) {
      return _runtimeContextBuilder.buildWithoutWorkspace(
        hasAttachmentTools: _runtimeContextBuilder.hasAttachmentTools(
          agentRunner.registry,
        ),
      );
    }

    return _runtimeContextBuilder.build(
      workspacePath: workspacePath,
      workspaceName: workspaceName,
      registry: agentRunner.registry,
    );
  }
}
