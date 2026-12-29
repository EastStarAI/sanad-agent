import 'dart:async';
import 'dart:convert';
import 'package:logging/logging.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/view_image_media_metadata.dart';
import '../../capabilities/permissions/permission_manager.dart';
import '../../capabilities/runtime/interactive_user_input.dart';
import '../../capabilities/registry/tools_registry.dart';
import '../../capabilities/tools/background_call_arguments.dart';
import '../../capabilities/tools/base_tool.dart';
import '../../core/di.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import '../../evolution/session_manager.dart';
import '../../plugins/plugin_manager.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'deferred_tool_result.dart';
import 'run_cancellation_scope.dart';
import 'runner_admission_gate.dart';
import 'tool_background_registry.dart';
import 'tool_call_move_gate.dart';
import 'tool_execution_callbacks.dart';
import 'tool_output_guard.dart';
import 'tool_result_history.dart';
import 'tool_rejection.dart';

export 'tool_execution_callbacks.dart';

/// Executes tool-call batches (sequential or parallel), persists per-tool
/// completion checkpoints, and replays completed/interrupted tools safely on
/// resume — all without owning the conversation history.
///
/// **Ownership boundaries (Gate C refactor):**
/// - The coordinator owns tool *execution* and *checkpoint writing* during a
///   batch. It is the only writer to `currently_executing_tools` /
///   `completed_tool_results` / `completed_tool_outputs` inside a batch.
/// - It does **not** own `history`. All history appends go through the
///   [ToolExecutionCallbacks] so the runner remains the single source of
///   truth. The coordinator never holds a `List<Message>` reference.
/// - It delegates checkpoint persistence to
///   [ContinuationCheckpointCoordinator] (no duplicate DB writes).
class ToolExecutionCoordinator {
  static final Logger _logger = Logger('ToolExecutionCoordinator');

  /// Plain result the model receives when a restart freeze held a tool call
  /// that never started, so the call is not lost or reported as interrupted.
  static const String restartHeldToolNotRunMessage =
      'Error: This tool call did not run. The daemon restarted while it waited '
      'for the restart freeze to end, so the tool was never started and no '
      'result exists. Call it again if it is still needed.';

  final String sessionId;
  final ToolsRegistry registry;
  final SessionManager sessionManager;
  final PluginManager pluginManager;
  final ContinuationCheckpointCoordinator checkpointCoordinator;
  final DeferredToolResultResolver deferredToolResultResolver;
  final RunnerAdmissionGate? admissionGate;
  int _activeBatches = 0;
  final Set<Completer<void>> _batchSettledWaiters = {};

  ToolExecutionCoordinator({
    required this.sessionId,
    required this.registry,
    required this.sessionManager,
    required this.pluginManager,
    required this.checkpointCoordinator,
    DeferredToolResultResolver? deferredToolResultResolver,
    this.admissionGate,
  }) : deferredToolResultResolver =
           deferredToolResultResolver ?? const DeferredToolResultResolver();

  /// Completes when every executeToolCalls batch currently in flight has
  /// finished committing its tool results and checkpoint.
  Future<void> waitForBatchesSettled() {
    if (_activeBatches == 0) return Future<void>.value();
    final waiter = Completer<void>();
    _batchSettledWaiters.add(waiter);
    return waiter.future;
  }

  void _beginBatch() {
    _activeBatches += 1;
  }

  void _endBatch() {
    if (_activeBatches > 0) _activeBatches -= 1;
    if (_activeBatches != 0) return;
    final waiters = List<Completer<void>>.of(_batchSettledWaiters);
    _batchSettledWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  /// Stops one running tool at the restart freeze deadline without closing
  /// the turn's publication, so its interrupted result can be checkpointed.
  Future<void> interruptToolForRestart(String toolCallId) async {
    final registry = _backgroundRegistry;
    final task = registry?.taskForToolCall(sessionId, toolCallId);
    if (registry == null || task == null) return;
    await registry.cancel(task.taskId, reason: RunCancellationReason.restart);
  }

  Future<ToolStartLease> _acquireToolStart(List<ToolStartLease> leases) async {
    final gate = admissionGate;
    if (gate == null) {
      return ToolStartLease.immediate(ToolStartAdmission.proceed);
    }
    final lease = await gate.acquireToolStart();
    leases.add(lease);
    return lease;
  }

  void _recordNotRunTool({
    required ToolCall toolCall,
    required CheckpointContext ctx,
    required Map<String, ToolExecutionResult> typedResults,
    required Map<String, String> results,
    required Map<String, ({DateTime startedAt, DateTime terminalAt, int runtimeMs})>?
    toolTiming,
    List<String>? currentlyExecutingToolCallIds,
    bool removePriorResult = true,
  }) {
    final now = DateTime.now().toUtc();
    final typed = ToolExecutionResult.text(
      restartHeldToolNotRunMessage,
      isError: true,
      errorCode: ToolResultErrorCode.executionFailed,
    );
    typedResults[toolCall.id] = typed;
    results[toolCall.id] = typed.displayText;
    toolTiming?[toolCall.id] = (
      startedAt: now,
      terminalAt: now,
      runtimeMs: 0,
    );
    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      removeCompletedToolCallIds: removePriorResult ? [toolCall.id] : null,
      additionalToolResults: {toolCall.id: typed.displayText},
      additionalToolResultsV2: {toolCall.id: typed},
      additionalToolOutputs: {
        toolCall.id: checkpointCoordinator.toolOutputRecord(
          toolCall,
          typed.displayText,
          isError: true,
          sentToProvider: false,
        ),
      },
      currentlyExecutingToolCallIds:
          currentlyExecutingToolCallIds ?? const [],
    );
  }

  /// Media-bearing tools whose image event must be published only after the
  /// durable tool-result write, so a client fetch triggered by the event cannot
  /// race persistence. Other tools keep their immediate completion event.
  static bool _defersMediaEvent(String toolName) =>
      ViewImageMediaMetadata.isMediaTool(toolName);

  late final ToolCallMoveGate _moveGate = ToolCallMoveGate(registry);

  static String _eventInputFor(ToolCall toolCall) {
    if (toolCall.name != 'view_image') return jsonEncode(toolCall.arguments);
    return jsonEncode({
      'path': '[local image path redacted]',
      if (toolCall.arguments['detail'] != null)
        'detail': toolCall.arguments['detail'],
    });
  }

  /// Executes a batch of tool calls sequentially or in parallel.
  ///
  /// [callbacks] bridge history mutations and history-save back to the runner
  /// so this coordinator never owns `history`. [ctx] supplies the live
  /// turn/run ids for checkpoint writes.
  Future<void> executeToolCalls(
    List<ToolCall> toolCalls, {
    required bool parallel,
    required ToolExecutionCallbacks callbacks,
    required CheckpointContext ctx,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
  }) async {
    final heldLeases = <ToolStartLease>[];
    _beginBatch();
    try {
      await _executeToolCallsBatch(
        toolCalls,
        parallel: parallel,
        callbacks: callbacks,
        ctx: ctx,
        cancellationScope: cancellationScope,
        onToolEvent: onToolEvent,
        heldLeases: heldLeases,
      );
    } finally {
      for (final lease in heldLeases) {
        lease.markSettled();
      }
      _endBatch();
    }
  }

  Future<void> _executeToolCallsBatch(
    List<ToolCall> toolCalls, {
    required bool parallel,
    required ToolExecutionCallbacks callbacks,
    required CheckpointContext ctx,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
    required List<ToolStartLease> heldLeases,
  }) async {
    if (!_canPublishToolEvents(cancellationScope)) return;
    final repo = getIt.isRegistered<PersistedRuntimeStateRepository>()
        ? getIt<PersistedRuntimeStateRepository>()
        : null;
    final activeItem = repo?.findActiveWorkItem(sessionId);
    final checkpointMeta = activeItem?.continuationMetadata ?? const {};
    final completedResults = Map<String, String>.from(
      checkpointMeta['completed_tool_results'] as Map? ?? const {},
    );
    final restoredTypedResults = checkpointCoordinator
        .restoreCompletedToolResultsV2();
    final currentlyExecuting = List<String>.from(
      checkpointMeta['currently_executing_tools'] as List? ?? const [],
    );
    final deferredResults = Map<String, dynamic>.from(
      checkpointMeta['deferred_tool_results'] as Map? ?? const {},
    );

    final currentModelStepId = ctx.currentModelStepId;

    final finalResults = <String, String>{};
    final typedResults = <String, ToolExecutionResult>{};
    final toolCallsToRun = <ToolCall>[];
    final interruptedTools = <String, String>{};
    final toolReplaySafety = _moveGate.restartReplaySafety(toolCalls);

    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      toolReplaySafety: toolReplaySafety,
    );

    for (final toolCall in toolCalls) {
      final deferred = DeferredToolResultDescriptor.tryParseMetadata(
        deferredResults[toolCall.id],
      );
      if (deferred != null &&
          deferred.requesterSessionId == sessionId &&
          deferred.requesterToolCallId == toolCall.id) {
        final resolution = await deferredToolResultResolver.resolve(deferred);
        completedResults[toolCall.id] = resolution.output;
        final typedResolution = ToolExecutionResult.text(
          resolution.output,
          isError: resolution.isError,
          errorCode: resolution.isError
              ? ToolResultErrorCode.executionFailed
              : null,
        );
        restoredTypedResults[toolCall.id] = typedResolution;
        checkpointCoordinator.saveCheckpoint(
          ctx: ctx,
          additionalToolResults: {toolCall.id: resolution.output},
          additionalToolResultsV2: {toolCall.id: typedResolution},
          additionalToolOutputs: {
            toolCall.id: checkpointCoordinator.toolOutputRecord(
              toolCall,
              resolution.output,
              isError: resolution.isError,
              sentToProvider: false,
            ),
          },
          removeDeferredToolCallIds: [toolCall.id],
          currentlyExecutingToolCallIds: currentlyExecuting
              .where((id) => id != toolCall.id)
              .toList(),
        );
      }
      final freshMeta = _currentContinuationMetadata();
      // Reuse a completed result only under its causal model step. When no
      // causal step is supplied (runner invoked outside the model loop) or the
      // record is a legacy untagged durable result, fall back to durable
      // id-based reuse to preserve recovery semantics.
      final reusable = currentModelStepId == null
          ? completedResults.containsKey(toolCall.id) ||
                restoredTypedResults.containsKey(toolCall.id)
          : checkpointCoordinator.isCompletedResultForCausalToolCall(
              freshMeta,
              toolCall,
              modelStepId: currentModelStepId,
            );
      if (reusable) {
        final restored = restoredTypedResults[toolCall.id];
        if (restored != null) typedResults[toolCall.id] = restored;
        final storedRecord = checkpointCoordinator.completedToolOutputFor(
          freshMeta,
          toolCall.id,
        );
        finalResults[toolCall.id] =
            restored?.displayText ??
            storedRecord?['result']?.toString() ??
            completedResults[toolCall.id] ??
            'Error: No result for tool call';
        _logger.info(
          '🔄 [Agent] Resuming tool call ${toolCall.name} from checkpoint (model step $currentModelStepId).',
        );
      } else if (currentlyExecuting.contains(toolCall.id) &&
          toolReplaySafety[toolCall.id] != true) {
        final errMsg =
            'Error: Tool execution was interrupted by a daemon crash/restart. Non-idempotent tool cannot be safely re-run.';
        finalResults[toolCall.id] = errMsg;
        interruptedTools[toolCall.id] = errMsg;
        typedResults[toolCall.id] = ToolExecutionResult.text(
          errMsg,
          isError: true,
          errorCode: ToolResultErrorCode.executionFailed,
        );
        _logger.warning(
          '⚠️ [Agent] Tool call ${toolCall.name} was interrupted in a non-idempotent state. Skipping re-execution for safety.',
        );
      } else {
        toolCallsToRun.add(toolCall);
      }
    }

    if (interruptedTools.isNotEmpty) {
      checkpointCoordinator.saveCheckpoint(
        ctx: ctx,
        additionalToolResults: interruptedTools,
        additionalToolResultsV2: {
          for (final toolCallId in interruptedTools.keys)
            toolCallId: typedResults[toolCallId]!,
        },
        additionalToolOutputs: {
          for (final entry in interruptedTools.entries)
            entry.key: checkpointCoordinator.toolOutputRecord(
              toolCalls.firstWhere((tc) => tc.id == entry.key),
              entry.value,
              isError: true,
              sentToProvider: false,
            ),
        },
      );
    }

    final toolTiming =
        <String, ({DateTime startedAt, DateTime terminalAt, int runtimeMs})>{};
    // A call whose arguments could not be decoded is answered without running:
    // it never starts and never marks itself executing. Its one terminal event
    // is published at the end, after the checkpoint that makes it durable.
    final rejectedCalls = toolCallsToRun
        .where((call) => call.argumentParseError != null)
        .toList();
    toolCallsToRun.removeWhere((call) => call.argumentParseError != null);
    for (final toolCall in rejectedCalls) {
      typedResults[toolCall.id] = ToolRejection.forCall(
        registry,
        toolCall.name,
        argumentParseError: toolCall.argumentParseError,
      );
    }
    if (toolCallsToRun.isNotEmpty) {
      final executedResults = parallel
          ? await _executeParallel(
              toolCallsToRun,
              callbacks: callbacks,
              ctx: ctx,
              typedResults: typedResults,
              cancellationScope: cancellationScope,
              onToolEvent: onToolEvent,
              toolTiming: toolTiming,
              heldLeases: heldLeases,
            )
          : await _executeSequential(
              toolCallsToRun,
              callbacks: callbacks,
              ctx: ctx,
              typedResults: typedResults,
              cancellationScope: cancellationScope,
              onToolEvent: onToolEvent,
              toolTiming: toolTiming,
              heldLeases: heldLeases,
            );
      finalResults.addAll(executedResults);
    }

    // Stop owns terminalization once publication closes. Late tool futures are
    // allowed to settle internally, but must not mutate checkpoints or history.
    if (!_canPublishToolEvents(cancellationScope)) return;

    // After execution, collect results from checkpoint to build finalResults
    // in original order for the history-merge step.
    final updatedMeta =
        (repo?.findActiveWorkItem(sessionId)?.continuationMetadata) ?? const {};
    final allCompleted = Map<String, dynamic>.from(
      updatedMeta['completed_tool_results'] as Map? ?? const {},
    );
    final allOutputs = Map<String, dynamic>.from(
      updatedMeta['completed_tool_outputs'] as Map? ?? const {},
    );
    for (final toolCall in toolCalls) {
      final outputRecord = allOutputs[toolCall.id];
      final legacyIsError =
          checkpointCoordinator.lateCancelledRecord(toolCall.id) != null ||
          (outputRecord is Map && outputRecord['is_error'] == true);
      typedResults.putIfAbsent(
        toolCall.id,
        () => ToolExecutionResult.text(
          allCompleted[toolCall.id]?.toString() ??
              finalResults[toolCall.id] ??
              'Error: No result for tool call',
          isError: legacyIsError,
          errorCode: legacyIsError ? ToolResultErrorCode.executionFailed : null,
        ),
      );
    }
    final batchGuardedResults = ToolOutputGuard.guardTypedBatch(typedResults);
    typedResults
      ..clear()
      ..addAll(batchGuardedResults);
    finalResults
      ..clear()
      ..addEntries(
        typedResults.entries.map(
          (entry) => MapEntry(entry.key, entry.value.displayText),
        ),
      );
    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      additionalToolResults: finalResults,
      additionalToolResultsV2: typedResults,
    );

    // Add all guarded results to history in the original tool-call order.
    // Presence checks preserve idempotency for resumed single-tool paths.
    for (final toolCall in toolCalls) {
      if (!_canPublishToolEvents(cancellationScope)) return;
      final result = typedResults[toolCall.id]!;
      final alreadyAdded = callbacks.isToolMessagePresent(toolCall.id);
      if (!alreadyAdded) {
        final timing = toolTiming[toolCall.id];
        await appendToolResultMessage(
          callbacks,
          checkpointCoordinator,
          toolCall,
          result,
          startedAt: timing?.startedAt,
          terminalAt: timing?.terminalAt,
          runtimeMs: timing?.runtimeMs,
        );
      }
    }
    if (!_canPublishToolEvents(cancellationScope)) return;
    callbacks.saveHistory();
    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      checkpointKind:
          ContinuationCheckpointCoordinator.checkpointKindAfterToolResult,
      resumeHistoryLength: callbacks.currentHistoryLength(),
      removeRestartTerminalizedToolCallIds: toolCalls.map((call) => call.id),
    );
    if (onToolEvent != null) {
      for (final toolCall in [
        ...toolCallsToRun.where((call) => _defersMediaEvent(call.name)),
        ...rejectedCalls,
      ]) {
        final result = typedResults[toolCall.id]!;
        final timing = toolTiming[toolCall.id];
        await _maybeEmitToolEvent(
          cancellationScope,
          emit: () => onToolEvent(
            toolName: toolCall.name,
            output: result.displayText,
            media: ViewImageMediaMetadata.project(
              sessionId: sessionId,
              toolName: toolCall.name,
              toolCallId: toolCall.id,
              result: result,
            ),
            isError: result.isError,
            isStart: false,
            errorCode: result.errorCodeWire,
            toolRunId: toolCall.id,
            startedAt: timing?.startedAt,
            terminalAt: timing?.terminalAt,
            runtimeMs: timing?.runtimeMs,
          ),
        );
      }
    }
    callbacks.applyPendingSteerToToolResults(toolCalls.length);
  }

  ToolContext _toolContextFor(
    ToolCall toolCall, {
    ToolExecutionCallbacks? callbacks,
    RunCancellationScope? cancellationScope,
    void Function(Map<String, dynamic> progress)? onExecutionProgress,
  }) {
    return ToolContext(
      sessionId: sessionId,
      metadata: sessionManager.getSessionMetadata(sessionId) ?? const {},
      toolCallId: toolCall.id,
      runId: cancellationScope?.runId,
      generation: cancellationScope?.generation,
      cancellationScope: cancellationScope,
      onExecutionProgress:
          onExecutionProgress ??
          (progress) => checkpointCoordinator.saveExecutingToolProgress(
            toolCall.id,
            progress,
          ),
      imageSupport:
          callbacks?.currentImageSupport() ?? RouteImageSupport.unknown,
    );
  }

  ToolBackgroundRegistry? get _backgroundRegistry =>
      getIt.isRegistered<ToolBackgroundRegistry>()
      ? getIt<ToolBackgroundRegistry>()
      : null;

  bool _canPublishToolEvents(RunCancellationScope? cancellationScope) =>
      cancellationScope?.isPublicationOpen ?? true;

  ({DateTime startedAt, DateTime terminalAt, int runtimeMs}) _toolTimingFor(
    DateTime startedAt,
  ) {
    final terminalAt = DateTime.now().toUtc();
    return (
      startedAt: startedAt,
      terminalAt: terminalAt,
      runtimeMs: terminalAt.difference(startedAt).inMilliseconds,
    );
  }

  /// Returns the live continuation metadata for the active work item, used to
  /// validate result ownership against the persisted checkpoint on every reuse
  /// decision (so deferred/tool resolution in-flight writes are observed).
  Map<String, dynamic> _currentContinuationMetadata() {
    final repo = getIt.isRegistered<PersistedRuntimeStateRepository>()
        ? getIt<PersistedRuntimeStateRepository>()
        : null;
    final item = repo?.findActiveWorkItem(sessionId);
    return item?.continuationMetadata ?? const {};
  }

  Future<void> _maybeEmitToolEvent(
    RunCancellationScope? cancellationScope, {
    required Future<void> Function()? emit,
  }) async {
    if (emit == null || !_canPublishToolEvents(cancellationScope)) {
      return;
    }
    await emit();
  }

  Future<Map<String, String>> _executeSequential(
    List<ToolCall> toolCallsToRun, {
    required ToolExecutionCallbacks callbacks,
    required CheckpointContext ctx,
    required Map<String, ToolExecutionResult> typedResults,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
    Map<String, ({DateTime startedAt, DateTime terminalAt, int runtimeMs})>?
    toolTiming,
    required List<ToolStartLease> heldLeases,
  }) async {
    final results = <String, String>{};
    for (final toolCall in toolCallsToRun) {
      if (!_canPublishToolEvents(cancellationScope)) return results;
      final lease = await _acquireToolStart(heldLeases);
      if (lease.admission == ToolStartAdmission.cancelled ||
          !_canPublishToolEvents(cancellationScope)) {
        return results;
      }
      if (lease.admission == ToolStartAdmission.notRun) {
        _recordNotRunTool(
          toolCall: toolCall,
          ctx: ctx,
          typedResults: typedResults,
          results: results,
          toolTiming: toolTiming,
        );
        continue;
      }
      // Reserved background arguments never reach the tool or the event.
      final effectiveCall = BackgroundCallArguments.withoutReserved(toolCall);
      final argumentsString = _eventInputFor(effectiveCall);
      _logger.info('🛠️ [Agent] Requesting tool call: ${toolCall.name}');
      final startedAt = DateTime.now().toUtc();
      if (onToolEvent != null && toolCall.name != 'view_image') {
        await _maybeEmitToolEvent(
          cancellationScope,
          emit: () => onToolEvent(
            toolName: toolCall.name,
            input: argumentsString,
            isError: false,
            isStart: true,
            toolRunId: toolCall.id,
            startedAt: startedAt,
            backgroundMove: _moveGate.backgroundMoveFlag(toolCall),
          ),
        );
      }
      if (!_canPublishToolEvents(cancellationScope)) return results;

      // Mark as currently executing. A genuinely-new execution of a reused id
      // purges any prior-step result so a crash mid-execution is never masked
      // by an older step's completed outcome.
      checkpointCoordinator.saveCheckpoint(
        ctx: ctx,
        removeCompletedToolCallIds: [toolCall.id],
        currentlyExecutingToolCallIds: [toolCall.id],
        backgroundMoveBlockedToolCallIds: _moveGate.backgroundMoveBlockedIds([
          toolCall,
        ]),
      );

      final execution = await _executeSingleToolCall(
        toolCall,
        callbacks: callbacks,
        cancellationScope: cancellationScope,
        onToolEvent: onToolEvent,
        emitStartEvent: false,
        appendToHistory: false,
        startedAtOverride: startedAt,
        allowBackgroundMove: true,
      );
      var terminalAt = DateTime.now().toUtc();
      var runtimeMs = terminalAt.difference(startedAt).inMilliseconds;
      toolTiming?[toolCall.id] = (
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
      );
      var typedResult = execution.result;
      var result = typedResult.displayText;
      if (!_canPublishToolEvents(cancellationScope)) return results;
      final deferred = DeferredToolResultDescriptor.tryParseToolResult(
        result,
        sessionId: sessionId,
        toolCallId: toolCall.id,
      );
      if (deferred != null) {
        checkpointCoordinator.saveCheckpoint(
          ctx: ctx,
          additionalDeferredToolResults: {toolCall.id: deferred.toJson()},
          currentlyExecutingToolCallIds: [toolCall.id],
        );
        final resolution = await deferredToolResultResolver.resolve(deferred);
        if (!_canPublishToolEvents(cancellationScope)) return results;
        typedResult = ToolExecutionResult.text(
          resolution.output,
          isError: resolution.isError,
          errorCode: resolution.isError
              ? ToolResultErrorCode.executionFailed
              : null,
        );
        result = typedResult.displayText;
        terminalAt = DateTime.now().toUtc();
        runtimeMs = terminalAt.difference(startedAt).inMilliseconds;
        toolTiming?[toolCall.id] = (
          startedAt: startedAt,
          terminalAt: terminalAt,
          runtimeMs: runtimeMs,
        );
        if (onToolEvent != null && !_defersMediaEvent(toolCall.name)) {
          await _maybeEmitToolEvent(
            cancellationScope,
            emit: () => onToolEvent(
              toolName: toolCall.name,
              output: result,
              media: ViewImageMediaMetadata.project(
                sessionId: sessionId,
                toolName: toolCall.name,
                toolCallId: toolCall.id,
                result: typedResult,
              ),
              isError: typedResult.isError,
              isStart: false,
              errorCode: typedResult.errorCodeWire,
              toolRunId: toolCall.id,
              startedAt: startedAt,
              terminalAt: terminalAt,
              runtimeMs: runtimeMs,
            ),
          );
        }
      }
      typedResults[toolCall.id] = typedResult;
      results[toolCall.id] = result;

      // Save result and clear executing
      checkpointCoordinator.saveCheckpoint(
        ctx: ctx,
        additionalToolResults: {toolCall.id: result},
        additionalToolResultsV2: {toolCall.id: typedResult},
        additionalToolOutputs: {
          toolCall.id: checkpointCoordinator.toolOutputRecord(
            toolCall,
            result,
            isError: typedResult.isError,
            sentToProvider: false,
          ),
        },
        removeDeferredToolCallIds: [toolCall.id],
        currentlyExecutingToolCallIds: const [],
      );
    }
    return results;
  }

  Future<Map<String, String>> _executeParallel(
    List<ToolCall> toolCallsToRun, {
    required ToolExecutionCallbacks callbacks,
    required CheckpointContext ctx,
    required Map<String, ToolExecutionResult> typedResults,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
    Map<String, ({DateTime startedAt, DateTime terminalAt, int runtimeMs})>?
    toolTiming,
    required List<ToolStartLease> heldLeases,
  }) async {
    _logger.info(
      '⚡ Executing ${toolCallsToRun.length} tool calls concurrently: ${toolCallsToRun.map((tc) => tc.name).join(', ')}',
    );

    final leasesByTool = <String, ToolStartLease>{};
    final gate = admissionGate;
    if (gate != null) {
      // The batch starts atomically while the freeze is open; the synchronous
      // claim loop cannot be interleaved by a drain that begins later.
      var blocked = false;
      for (final toolCall in toolCallsToRun) {
        final lease = gate.tryAcquireToolStart();
        if (lease == null) {
          blocked = true;
          break;
        }
        leasesByTool[toolCall.id] = lease;
        heldLeases.add(lease);
      }
      if (blocked) {
        leasesByTool.clear();
        for (final toolCall in toolCallsToRun) {
          final lease = await _acquireToolStart(heldLeases);
          if (lease.admission == ToolStartAdmission.cancelled) {
            return const {};
          }
          leasesByTool[toolCall.id] = lease;
        }
      }
    }
    final runnableCalls = <ToolCall>[];
    final notRunCalls = <ToolCall>[];
    for (final toolCall in toolCallsToRun) {
      final admission =
          leasesByTool[toolCall.id]?.admission ?? ToolStartAdmission.proceed;
      if (admission == ToolStartAdmission.cancelled) return const {};
      if (admission == ToolStartAdmission.notRun) {
        notRunCalls.add(toolCall);
      } else {
        runnableCalls.add(toolCall);
      }
    }

    final startedAtByTool = <String, DateTime>{
      for (final tc in runnableCalls) tc.id: DateTime.now().toUtc(),
    };
    if (onToolEvent != null && runnableCalls.isNotEmpty) {
      await Future.wait(
        runnableCalls.map((toolCall) {
          return _maybeEmitToolEvent(
            cancellationScope,
            emit: () => onToolEvent(
              toolName: toolCall.name,
              input: _eventInputFor(
                BackgroundCallArguments.withoutReserved(toolCall),
              ),
              isError: false,
              isStart: true,
              toolRunId: toolCall.id,
              startedAt: startedAtByTool[toolCall.id],
              backgroundMove: _moveGate.backgroundMoveFlag(toolCall),
            ),
          );
        }),
      );
    }
    if (!_canPublishToolEvents(cancellationScope)) return const {};

    final executionResults = <String, String>{};
    final notRunResults = <String, String>{};
    final notRunTyped = <String, ToolExecutionResult>{};
    final notRunOutputs = <String, Map<String, dynamic>>{};
    for (final toolCall in notRunCalls) {
      final now = DateTime.now().toUtc();
      final typed = ToolExecutionResult.text(
        restartHeldToolNotRunMessage,
        isError: true,
        errorCode: ToolResultErrorCode.executionFailed,
      );
      typedResults[toolCall.id] = typed;
      executionResults[toolCall.id] = typed.displayText;
      notRunResults[toolCall.id] = typed.displayText;
      notRunTyped[toolCall.id] = typed;
      notRunOutputs[toolCall.id] = checkpointCoordinator.toolOutputRecord(
        toolCall,
        typed.displayText,
        isError: true,
        sentToProvider: false,
      );
      toolTiming?[toolCall.id] = (
        startedAt: now,
        terminalAt: now,
        runtimeMs: 0,
      );
    }

    // Mark runnable calls as currently executing and purge prior-step entries
    // for every batch id so a crash is never masked by an older outcome.
    final allIds = toolCallsToRun.map((tc) => tc.id).toList();
    final idsToRun = runnableCalls.map((tc) => tc.id).toList();
    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      removeCompletedToolCallIds: allIds,
      additionalToolResults: notRunResults.isEmpty ? null : notRunResults,
      additionalToolResultsV2: notRunTyped.isEmpty ? null : notRunTyped,
      additionalToolOutputs: notRunOutputs.isEmpty ? null : notRunOutputs,
      currentlyExecutingToolCallIds: idsToRun,
      backgroundMoveBlockedToolCallIds: _moveGate.backgroundMoveBlockedIds(
        runnableCalls,
      ),
    );

    final remainingExecuting = {...idsToRun};

    // Settle one sibling: persist its checkpoint, then publish its non-media
    // completion descriptor (media stays deferred past the group history commit).
    Future<void> finishCall(
      ToolCall toolCall,
      ToolExecutionResult typedResult,
      DateTime startedAt, {
      BackgroundToolTask? movedTask,
    }) async {
      final result = typedResult.displayText;
      final timing = _toolTimingFor(startedAt);
      toolTiming?[toolCall.id] = timing;
      typedResults[toolCall.id] = typedResult;
      executionResults[toolCall.id] = result;
      final nextExecuting = remainingExecuting
          .where((id) => id != toolCall.id)
          .toList();
      checkpointCoordinator.saveCheckpoint(
        ctx: ctx,
        additionalToolResults: {toolCall.id: result},
        additionalToolResultsV2: {toolCall.id: typedResult},
        additionalToolOutputs: {
          toolCall.id: checkpointCoordinator.toolOutputRecord(
            toolCall,
            result,
            isError: typedResult.isError,
            sentToProvider: false,
          ),
        },
        currentlyExecutingToolCallIds: nextExecuting,
      );
      remainingExecuting.remove(toolCall.id);
      if (onToolEvent != null && !_defersMediaEvent(toolCall.name)) {
        await _maybeEmitToolEvent(
          cancellationScope,
          emit: () => onToolEvent(
            toolName: toolCall.name,
            output: result,
            media: ViewImageMediaMetadata.project(
              sessionId: sessionId,
              toolName: toolCall.name,
              toolCallId: toolCall.id,
              result: typedResult,
            ),
            isError: typedResult.isError,
            isStart: false,
            errorCode: typedResult.errorCodeWire,
            toolRunId: toolCall.id,
            startedAt: startedAt,
            terminalAt: timing.terminalAt,
            runtimeMs: timing.runtimeMs,
            background: movedTask?.toEventBlock(),
          ),
        );
      }
      if (typedResult.isError) {
        _logger.warning('❌ [Agent] Tool call ${toolCall.name} failed: $result');
      } else {
        _logger.info(
          '✅ [Agent] Tool call ${toolCall.name} executed successfully.',
        );
      }
    }

    await Future.wait(
      runnableCalls.map((toolCall) async {
        _logger.info(
          '🛠️ [Agent] Concurrent request: ${toolCall.name} (arguments: ${toolCall.arguments})',
        );
        final startedAt =
            startedAtByTool[toolCall.id] ?? DateTime.now().toUtc();
        // The same single-call executor as the sequential path owns the
        // reserved arguments, the move, the deadline and the hold. Its own
        // completion event is suppressed: finishCall publishes after the
        // sibling checkpoint write.
        final execution = await _executeSingleToolCall(
          toolCall,
          callbacks: callbacks,
          cancellationScope: cancellationScope,
          emitStartEvent: false,
          appendToHistory: false,
          startedAtOverride: startedAt,
          allowBackgroundMove: true,
        );
        if (!_canPublishToolEvents(cancellationScope)) {
          toolTiming?[toolCall.id] = _toolTimingFor(startedAt);
          return;
        }
        await finishCall(
          toolCall,
          execution.result,
          startedAt,
          movedTask: execution.moved,
        );
      }),
    );
    return executionResults;
  }

  /// Executes a single tool call: emits start event, runs the tool, emits
  /// completion event, appends the tool result message to history via
  /// callbacks, and notifies plugins.
  ///
  /// Used for both sequential batch execution and single-tool resume paths.
  Future<String> executeSingleToolCall(
    ToolCall toolCall, {
    required ToolExecutionCallbacks callbacks,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
    bool emitStartEvent = true,
    String? forcedOutput,
    bool forcedIsError = false,
    ToolResultErrorCode? forcedErrorCode,
    bool adoptClaimedBackgroundTask = false,
  }) async {
    final leases = <ToolStartLease>[];
    final lease = await _acquireToolStart(leases);
    try {
      if (lease.admission == ToolStartAdmission.cancelled) {
        return 'Error: Tool execution cancelled.';
      }
      final heldNotRun = lease.admission == ToolStartAdmission.notRun;
      final execution = await _executeSingleToolCall(
        toolCall,
        callbacks: callbacks,
        cancellationScope: cancellationScope,
        onToolEvent: onToolEvent,
        emitStartEvent: heldNotRun ? false : emitStartEvent,
        forcedOutput: heldNotRun
            ? restartHeldToolNotRunMessage
            : forcedOutput,
        forcedIsError: heldNotRun ? true : forcedIsError,
        forcedErrorCode: heldNotRun
            ? ToolResultErrorCode.executionFailed
            : forcedErrorCode,
        appendToHistory: true,
        allowBackgroundMove: !heldNotRun,
        adoptClaimedBackgroundTask: heldNotRun
            ? false
            : adoptClaimedBackgroundTask,
      );
      return execution.result.displayText;
    } finally {
      for (final held in leases) {
        held.markSettled();
      }
    }
  }

  Future<({ToolExecutionResult result, BackgroundToolTask? moved})>
  _executeSingleToolCall(
    ToolCall toolCall, {
    required ToolExecutionCallbacks callbacks,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
    bool emitStartEvent = true,
    String? forcedOutput,
    bool forcedIsError = false,
    ToolResultErrorCode? forcedErrorCode,
    required bool appendToHistory,
    DateTime? startedAtOverride,
    bool allowBackgroundMove = false,
    bool adoptClaimedBackgroundTask = false,
  }) async {
    // The reserved background arguments are read once and never reach the
    // tool: the shared wrapper owns their defaults and clamping.
    final (
      call: effectiveToolCall,
      options: backgroundOptions,
    ) = BackgroundCallArguments.split(
      toolCall,
      execution: registry.getSpec(toolCall.name)?.execution ?? const {},
      backgroundAllowed: registry.backgroundToolsAllowed,
    );
    final argumentsString = _eventInputFor(effectiveToolCall);
    final startedAt = startedAtOverride ?? DateTime.now().toUtc();
    if (emitStartEvent && onToolEvent != null && toolCall.argumentParseError == null) {
      await _maybeEmitToolEvent(
        cancellationScope,
        emit: () => onToolEvent(
          toolName: toolCall.name,
          input: argumentsString,
          isError: false,
          isStart: true,
          toolRunId: toolCall.id,
          startedAt: startedAt,
          backgroundMove: _moveGate.backgroundMoveFlag(toolCall),
        ),
      );
    }
    if (!_canPublishToolEvents(cancellationScope)) {
      return (
        result: ToolExecutionResult.text(
          'Error: Tool execution cancelled.',
          isError: true,
          errorCode: ToolResultErrorCode.executionFailed,
        ),
        moved: null,
      );
    }

    ToolExecutionResult typedResult;
    BackgroundToolTask? movedTask;
    Map<String, dynamic>? terminalBackgroundBlock;
    // The task claimed for this resume, if any. It exists for every answer
    // kind, not only for calls that execute, so every ending can report it.
    final claimedTask = adoptClaimedBackgroundTask
        ? _backgroundRegistry?.taskForToolCall(sessionId, toolCall.id)
        : null;
    if (forcedOutput != null) {
      typedResult = ToolExecutionResult.text(
        forcedOutput,
        isError: forcedIsError,
        errorCode:
            forcedErrorCode ??
            (forcedIsError ? ToolResultErrorCode.executionFailed : null),
      );
    } else {
      final resolution = registry.resolveCall(effectiveToolCall);
      if (resolution == null) {
        typedResult = ToolRejection.forCall(registry, toolCall.name, argumentParseError: toolCall.argumentParseError);
      } else {
        // Only a call whose action may move gets the registry; the others
        // run plainly, exactly as a non-background tool.
        final backgroundRegistry =
            resolution.tool.backgroundCapable &&
                resolution.tool.backgroundCapableFor(resolution.arguments)
            ? _backgroundRegistry
            : null;
        ToolExecutionResult? lateResult;
        Object? lateError;
        try {
          final execution = await runOrMoveWhenPossible(
            registry:
                (adoptClaimedBackgroundTask && claimedTask?.isMoved == true) ||
                    allowBackgroundMove
                ? backgroundRegistry
                : null,
            sessionId: sessionId,
            toolCall: effectiveToolCall,
            runScope: cancellationScope,
            options: backgroundOptions,
            adoptClaimedTask: adoptClaimedBackgroundTask,
            allowMove: registry.backgroundToolsAllowed,
            run: (scope, onProgress) => resolution.tool.executeResult(
              resolution.arguments,
              context: _toolContextFor(
                toolCall,
                callbacks: callbacks,
                cancellationScope: scope,
                onExecutionProgress: onProgress,
              ),
            ),
            onForegroundProgress: (progress) => checkpointCoordinator
                .saveExecutingToolProgress(toolCall.id, progress),
          );
          lateResult = execution.result;
          movedTask = execution.moved;
        } catch (e) {
          lateError = e;
        }
        if (lateError != null) {
          typedResult = ToolExecutionResult.text(
            'Error executing tool: $lateError',
            isError: true,
            errorCode: _errorCodeFor(lateError),
          );
        } else {
          typedResult = checkpointCoordinator.isolateLateResult(
            toolCall.id,
            lateResult!,
          );
        }
      }
    }
    if (claimedTask != null && claimedTask.isMoved) {
      // One path for every background-owned resume: a closed call (Stop or its
      // deadline) reports its own cancellation instead of a late return or
      // throw, and the block always states the call's real end. It is committed
      // on the history row before the event that carries it.
      if (!_canPublishToolEvents(claimedTask.cancellationScope)) {
        typedResult = _backgroundRegistry!
            .claimedCancellationOutcome(claimedTask)
            .result;
      }
      movedTask = claimedTask;
      terminalBackgroundBlock = claimedTask.toEventBlock(
        state: _terminalBackgroundState(claimedTask, typedResult),
      );
    }
    typedResult = ToolOutputGuard.guardTypedResult(typedResult);
    final result = typedResult.displayText;
    final terminalAt = DateTime.now().toUtc();
    final runtimeMs = terminalAt.difference(startedAt).inMilliseconds;
    if (!_canPublishToolEvents(cancellationScope)) {
      return (result: typedResult, moved: null);
    }

    final isDeferredResult =
        DeferredToolResultDescriptor.tryParseToolResult(
          result,
          sessionId: sessionId,
          toolCallId: toolCall.id,
        ) !=
        null;
    // A terminal background block belongs to the result row: commit that row
    // before publishing the block, so a crash in between leaves history with
    // the outcome instead of a Client-shown terminal state no row holds.
    final commitsBackgroundFirst = terminalBackgroundBlock != null;
    if (appendToHistory &&
        (_defersMediaEvent(toolCall.name) || commitsBackgroundFirst)) {
      await appendToolResultMessage(
        callbacks,
        checkpointCoordinator,
        toolCall,
        typedResult,
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
        background: terminalBackgroundBlock,
      );
      callbacks.saveHistory();
    }
    if (onToolEvent != null &&
        !isDeferredResult &&
        (!_defersMediaEvent(toolCall.name) || appendToHistory)) {
      await _maybeEmitToolEvent(
        cancellationScope,
        emit: () => onToolEvent(
          toolName: toolCall.name,
          output: result,
          media: ViewImageMediaMetadata.project(
            sessionId: sessionId,
            toolName: toolCall.name,
            toolCallId: toolCall.id,
            result: typedResult,
          ),
          isError: typedResult.isError,
          isStart: false,
          errorCode: typedResult.errorCodeWire,
          toolRunId: toolCall.id,
          startedAt: startedAt,
          terminalAt: terminalAt,
          runtimeMs: runtimeMs,
          // A moved call keeps its real outcome in the task; this turn records
          // only the first entry, so the model continues.
          background: terminalBackgroundBlock ?? movedTask?.toEventBlock(),
        ),
      );
    }

    if (appendToHistory &&
        !_defersMediaEvent(toolCall.name) &&
        !commitsBackgroundFirst) {
      await appendToolResultMessage(
        callbacks,
        checkpointCoordinator,
        toolCall,
        typedResult,
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
      );
    }
    return (result: typedResult, moved: movedTask);
  }

  /// The terminal state of a background-owned resume's real end.
  ///
  /// A closed call reports its own reason; otherwise the result decides.
  static BackgroundToolTaskStatus _terminalBackgroundState(
    BackgroundToolTask task,
    ToolExecutionResult result,
  ) {
    if (task.cancellationScope.reason == RunCancellationReason.timeout ||
        result.errorCode == ToolResultErrorCode.timedOut) {
      return BackgroundToolTaskStatus.timedOut;
    }
    if (task.cancellationScope.reason != null) {
      return BackgroundToolTaskStatus.cancelled;
    }
    return result.isError
        ? BackgroundToolTaskStatus.error
        : BackgroundToolTaskStatus.done;
  }

  /// A refused call (user denial or policy deny) never ran; a card ended by
  /// the task deadline is a timeout, a card stopped or closed is a plain
  /// cancellation; every other exception is an execution failure.
  static ToolResultErrorCode? _errorCodeFor(Object error) {
    if (error is ToolPermissionDeniedException) {
      return ToolResultErrorCode.permissionDenied;
    }
    if (error is InteractiveInputCancelled) {
      return error.timedOut ? ToolResultErrorCode.timedOut : null;
    }
    return ToolResultErrorCode.executionFailed;
  }
}

/// Marker that wins the move race when the timer, not the call, completes.
