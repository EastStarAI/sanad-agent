import '../../core/models/view_image_media_metadata.dart';
import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'local_workspace_runtime_service.dart';
import 'session_run_orchestrator.dart';
import 'session_turn_executor.dart';
import 'stream_delta_sequencer.dart';
import 'suspended_checkpoint_store.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';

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
    if (reclaimPersistedDecision &&
        !_activeBackgroundReclaims.add(requestId)) {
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
    if (isSecretRequest) {
      if (!decision.containsKey(SecretAcquisition.outcomeKey)) return false;
    } else if (isAskUser) {
      final answer = decision['answer']?.toString().trim();
      if (answer == null || answer.isEmpty) {
        return false;
      }
    } else {
      final hasAllowed =
          decision.containsKey('allowed') || decision.containsKey('decision');
      if (!hasAllowed) {
        return false;
      }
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
    await onClaimed?.call();

    if (!isAskUser && !isSecretRequest) {
      await _permissionManager.applyResolvedDecision(
        permissionPayload: checkpoint.permissionPayload,
        decision: decision,
      );
    }

    final sessionMetadata =
        _sessionManager.getSessionMetadata(checkpoint.sessionId) ?? const {};
    final runtimeRequest = LocalRuntimeOrchestrator.idleRequestFor(
      checkpoint.sessionId,
      sessionMetadata,
    );
    final agentRunner = getIt<AgentRunner>(param1: checkpoint.sessionId);
    SessionRunOrchestrator? orchestrator;
    ActiveRun? activeRun;
    if (resumeOwner != null) {
      final workItemId = resumeOwner.workItemId;
      if (workItemId != null && getIt.isRegistered<SessionRunOrchestrator>()) {
        orchestrator = getIt<SessionRunOrchestrator>();
        activeRun = orchestrator.adoptPersistedSuspendedRun(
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
      _clearStaleRecoveryNotice(checkpoint.sessionId);
    }
    bool canPublish() =>
        activeRun == null || orchestrator!.ownsPersistedSuspendedRun(activeRun);
    final tools = await _runtimeCatalog.buildTools(
      registry: agentRunner.registry,
      request: runtimeRequest,
    );
    agentRunner.registry.registerTools(tools);
    final runtimeSystemPrompt = await _buildRuntimeContext(
      runtimeRequest,
      agentRunner,
    );

    final denyComment = decision['comment']?.toString().trim();
    final secretResult = isSecretRequest
        ? SecretAcquisition.resultFor(decision)
        : null;
    final forcedOutput = secretResult != null
        ? secretResult.text
        : isAskUser
        ? decision['answer']!.toString()
        : (decision['allowed'] == true
              ? null
              : [
                  'Error executing tool: Exception: User denied permission for tool ${checkpoint.toolName}.',
                  if (denyComment != null && denyComment.isNotEmpty)
                    'User comment: $denyComment',
                ].join('\n'));
    final forcedIsError =
        secretResult?.isError ??
        (isAskUser ? false : (decision['allowed'] != true));
    final ownerRunId =
        resumeOwner?.runId ?? sessionMetadata['run_id']?.toString();

    // One sequencer for this resume scope. The adopted run owns it when the
    // orchestrator is registered; a resume that runs without an owned run is
    // the only publisher of that run's stream, so it allocates locally instead
    // of inventing a second shared authority.
    final streamSequencer =
        activeRun?.streamDeltaSequencer ??
        StreamDeltaSequencer(runId: ownerRunId ?? checkpoint.sessionId);
    var terminalCommitted = false;

    BackgroundToolTask? claimedBackgroundTask;
    try {
      if (!isAskUser && !isSecretRequest && decision['allowed'] == true) {
        final backgroundTaskId = resumeOwner?.backgroundTaskId;
        final backgroundTasks = _backgroundTasks;
        if (backgroundTaskId != null && backgroundTasks != null) {
          final record = _persistedState?.backgroundTasks.findTask(
            backgroundTaskId,
          );
          if (record == null || record.status.isTerminal) return false;
          claimedBackgroundTask = backgroundTasks.attachClaimed(
            record: record,
            arguments: checkpoint.toolArguments,
          );
        }
        // Crossing this marker means startup must never replay the approved
        // side effect. If the process exits afterward, normal interrupted-tool
        // recovery records an unknown outcome instead.
        await _checkpointStore.updateStatus(
          requestId: requestId,
          status: 'executing_tool',
        );
      }
      String fullContent = '';
      await for (final chunk in agentRunner.resumeAfterToolCall(
        toolCallId: checkpoint.toolCallId,
        toolName: checkpoint.toolName,
        arguments: checkpoint.toolArguments,
        runtimeSystemPrompt: runtimeSystemPrompt,
        forcedOutput: forcedOutput,
        forcedIsError: forcedIsError,
        // A user denial never ran the tool: record the typed refusal.
        forcedErrorCode: !isAskUser && !isSecretRequest && decision['allowed'] != true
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
              Map<String, dynamic>? background,
            }) async {
              if (!canPublish()) return;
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
                      if (!isStart) 'background': ?background,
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
      await emitResponse(
        GatewayResponse(
          sessionId: checkpoint.sessionId,
          message: terminalMessage,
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
    } finally {
      if (claimedBackgroundTask != null) {
        _backgroundTasks?.detachClaimed(claimedBackgroundTask.taskId);
      }
      if (activeRun != null) {
        orchestrator!.releasePersistedSuspendedRun(activeRun);
      } else if (resumeOwner != null) {
        agentRunner.endAuthoritativeRun(resumeOwner.runId);
      }
      if (terminalCommitted) {
        _onTerminalCommitted?.call(checkpoint.sessionId);
      }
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
        return _runtimeContextBuilder.buildWithoutWorkspace();
      }

      final workspace = await _workspaceRuntimeService.describeWorkspace(
        workspaceId,
      );
      workspacePath = workspace?['path'] as String?;
      workspaceName = workspace?['name'] as String?;
    }

    if (workspacePath == null || workspacePath.isEmpty) {
      return _runtimeContextBuilder.buildWithoutWorkspace();
    }

    return _runtimeContextBuilder.build(
      workspacePath: workspacePath,
      workspaceName: workspaceName,
      registry: agentRunner.registry,
    );
  }
}
