import 'dart:async';
import 'dart:convert';
import 'package:logging/logging.dart';
import '../../core/models/message.dart';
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
import '../../evolution/session_manager.dart';
import '../../plugins/plugin_manager.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'deferred_tool_result.dart';
import 'run_cancellation_scope.dart';
import 'tool_background_registry.dart';
import 'tool_output_guard.dart';
import 'tool_rejection.dart';

typedef ToolEventCallback =
    Future<void> Function({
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
      // Typed outcome wire value (for example `permission_denied`).
      String? errorCode,
      // Additive background state of a call that moved out of the turn. An
      // older consumer ignores the unknown key.
      Map<String, dynamic>? background,
    });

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

  final String sessionId;
  final ToolsRegistry registry;
  final SessionManager sessionManager;
  final PluginManager pluginManager;
  final ContinuationCheckpointCoordinator checkpointCoordinator;
  final DeferredToolResultResolver deferredToolResultResolver;

  ToolExecutionCoordinator({
    required this.sessionId,
    required this.registry,
    required this.sessionManager,
    required this.pluginManager,
    required this.checkpointCoordinator,
    DeferredToolResultResolver? deferredToolResultResolver,
  }) : deferredToolResultResolver =
           deferredToolResultResolver ?? const DeferredToolResultResolver();

  /// Media-bearing tools whose image event must be published only after the
  /// durable tool-result write, so a client fetch triggered by the event cannot
  /// race persistence. Other tools keep their immediate completion event.
  static bool _defersMediaEvent(String toolName) =>
      ViewImageMediaMetadata.isMediaTool(toolName);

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
    final toolReplaySafety = <String, bool>{
      for (final toolCall in toolCalls)
        toolCall.id: registry.isRestartReplaySafe(toolCall.name),
    };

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
            )
          : await _executeSequential(
              toolCallsToRun,
              callbacks: callbacks,
              ctx: ctx,
              typedResults: typedResults,
              cancellationScope: cancellationScope,
              onToolEvent: onToolEvent,
              toolTiming: toolTiming,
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
        await _appendToolMessage(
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
      for (final toolCall in toolCallsToRun.where(
        (call) => _defersMediaEvent(call.name),
      )) {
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
  }) async {
    final results = <String, String>{};
    for (final toolCall in toolCallsToRun) {
      if (!_canPublishToolEvents(cancellationScope)) return results;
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
  }) async {
    _logger.info(
      '⚡ Executing ${toolCallsToRun.length} tool calls concurrently: ${toolCallsToRun.map((tc) => tc.name).join(', ')}',
    );

    final startedAtByTool = <String, DateTime>{
      for (final tc in toolCallsToRun) tc.id: DateTime.now().toUtc(),
    };
    // The reserved background arguments are read once per call and never
    // reach the tool or its start event, exactly as on the sequential path.
    final prepared = <
      String,
      ({ToolCall call, BackgroundCallArguments options})
    >{
      for (final tc in toolCallsToRun)
        tc.id: BackgroundCallArguments.split(
          tc,
          execution: registry.getSpec(tc.name)?.execution ?? const {},
        ),
    };

    if (onToolEvent != null) {
      await Future.wait(
        toolCallsToRun.map((toolCall) {
          return _maybeEmitToolEvent(
            cancellationScope,
            emit: () => onToolEvent(
              toolName: toolCall.name,
              input: _eventInputFor(prepared[toolCall.id]!.call),
              isError: false,
              isStart: true,
              toolRunId: toolCall.id,
              startedAt: startedAtByTool[toolCall.id],
            ),
          );
        }),
      );
    }
    if (!_canPublishToolEvents(cancellationScope)) return const {};

    // Mark all as currently executing. Purging prior-step entries for these ids
    // guarantees a crash during any of them is never masked by an older step's
    // completed outcome.
    final idsToRun = toolCallsToRun.map((tc) => tc.id).toList();
    checkpointCoordinator.saveCheckpoint(
      ctx: ctx,
      removeCompletedToolCallIds: idsToRun,
      currentlyExecutingToolCallIds: idsToRun,
    );

    final remainingExecuting = {...idsToRun};
    final executionResults = <String, String>{};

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
      toolCallsToRun.map((toolCall) async {
        _logger.info(
          '🛠️ [Agent] Concurrent request: ${toolCall.name} (arguments: ${toolCall.arguments})',
        );
        final startedAt =
            startedAtByTool[toolCall.id] ?? DateTime.now().toUtc();
        final preparedCall = prepared[toolCall.id]!;
        final resolution = registry.resolveCall(preparedCall.call);
        if (resolution == null) {
          // A call that resolves to nothing is either unknown or withheld by
          // the workspace's tool group policy; the rejection names which.
          await finishCall(
            toolCall,
            ToolRejection.forCall(registry, toolCall.name),
            startedAt,
          );
          return;
        }
        ToolExecutionResult typedResult;
        BackgroundToolTask? movedTask;
        try {
          // The same wrapper as the sequential path: one owner of the move,
          // the deadline, the hold and the first entry.
          final execution = await runOrMoveWhenPossible(
            registry: resolution.tool.backgroundCapable
                ? _backgroundRegistry
                : null,
            sessionId: sessionId,
            toolCall: preparedCall.call,
            runScope: cancellationScope,
            options: preparedCall.options,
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
          movedTask = execution.moved;
          typedResult = ToolOutputGuard.guardTypedResult(
            checkpointCoordinator.isolateLateResult(
              toolCall.id,
              execution.result,
            ),
          );
        } catch (e) {
          typedResult = ToolOutputGuard.guardTypedResult(
            ToolExecutionResult.text(
              'Error executing tool: $e',
              isError: true,
              errorCode: _errorCodeFor(e),
            ),
          );
        }
        if (!_canPublishToolEvents(cancellationScope)) {
          toolTiming?[toolCall.id] = _toolTimingFor(startedAt);
          return;
        }
        await finishCall(
          toolCall,
          typedResult,
          startedAt,
          movedTask: movedTask,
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
  }) async {
    final execution = await _executeSingleToolCall(
      toolCall,
      callbacks: callbacks,
      cancellationScope: cancellationScope,
      onToolEvent: onToolEvent,
      emitStartEvent: emitStartEvent,
      forcedOutput: forcedOutput,
      forcedIsError: forcedIsError,
      forcedErrorCode: forcedErrorCode,
      appendToHistory: true,
      allowBackgroundMove: true,
    );
    return execution.result.displayText;
  }

  Future<({ToolExecutionResult result})> _executeSingleToolCall(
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
  }) async {
    // The reserved background arguments are read once and never reach the
    // tool: the shared wrapper owns their defaults and clamping.
    final (
      call: effectiveToolCall,
      options: backgroundOptions,
    ) = BackgroundCallArguments.split(
      toolCall,
      execution: registry.getSpec(toolCall.name)?.execution ?? const {},
    );
    final argumentsString = _eventInputFor(effectiveToolCall);
    final startedAt = startedAtOverride ?? DateTime.now().toUtc();
    if (emitStartEvent && onToolEvent != null) {
      await _maybeEmitToolEvent(
        cancellationScope,
        emit: () => onToolEvent(
          toolName: toolCall.name,
          input: argumentsString,
          isError: false,
          isStart: true,
          toolRunId: toolCall.id,
          startedAt: startedAt,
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
      );
    }

    ToolExecutionResult typedResult;
    BackgroundToolTask? movedTask;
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
        typedResult = ToolRejection.forCall(registry, toolCall.name);
      } else {
        try {
          final execution = await runOrMoveWhenPossible(
            registry: allowBackgroundMove && resolution.tool.backgroundCapable
                ? _backgroundRegistry
                : null,
            sessionId: sessionId,
            toolCall: effectiveToolCall,
            runScope: cancellationScope,
            options: backgroundOptions,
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
          typedResult = checkpointCoordinator.isolateLateResult(
            toolCall.id,
            execution.result,
          );
          movedTask = execution.moved;
        } catch (e) {
          typedResult = ToolExecutionResult.text(
            'Error executing tool: $e',
            isError: true,
            errorCode: _errorCodeFor(e),
          );
        }
      }
    }
    typedResult = ToolOutputGuard.guardTypedResult(typedResult);
    final result = typedResult.displayText;
    final terminalAt = DateTime.now().toUtc();
    final runtimeMs = terminalAt.difference(startedAt).inMilliseconds;
    if (!_canPublishToolEvents(cancellationScope)) {
      return (result: typedResult);
    }

    final isDeferredResult =
        DeferredToolResultDescriptor.tryParseToolResult(
          result,
          sessionId: sessionId,
          toolCallId: toolCall.id,
        ) !=
        null;
    if (appendToHistory && _defersMediaEvent(toolCall.name)) {
      await _appendToolMessage(
        callbacks,
        checkpointCoordinator,
        toolCall,
        typedResult,
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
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
          background: movedTask?.toEventBlock(),
        ),
      );
    }

    if (appendToHistory && !_defersMediaEvent(toolCall.name)) {
      await _appendToolMessage(
        callbacks,
        checkpointCoordinator,
        toolCall,
        typedResult,
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
      );
    }
    return (result: typedResult);
  }

  static Future<void> _appendToolMessage(
    ToolExecutionCallbacks callbacks,
    ContinuationCheckpointCoordinator checkpointCoordinator,
    ToolCall toolCall,
    ToolExecutionResult result, {
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) {
    checkpointCoordinator.promoteCompletedToolResult(
      Message(
        role: MessageRole.tool,
        toolResult: result,
        toolCallId: toolCall.id,
        metadata: {
          'tool_call_id': toolCall.id,
          'is_error': result.isError,
          'started_at': ?startedAt?.toIso8601String(),
          'terminal_at': ?terminalAt?.toIso8601String(),
          'runtime_ms': ?runtimeMs,
        },
      ),
    );
    if (callbacks is TypedToolExecutionCallbacks) {
      return (callbacks as TypedToolExecutionCallbacks).addTypedToolMessage(
        toolCall,
        result,
        startedAt: startedAt,
        terminalAt: terminalAt,
        runtimeMs: runtimeMs,
      );
    }
    return callbacks.addToolMessage(
      toolCall,
      result.displayText,
      isError: result.isError,
      startedAt: startedAt,
      terminalAt: terminalAt,
      runtimeMs: runtimeMs,
    );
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

abstract interface class TypedToolExecutionCallbacks {
  Future<void> addTypedToolMessage(
    ToolCall toolCall,
    ToolExecutionResult result, {
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  });
}

/// Bridges history mutations from the coordinator back to the runner so the
/// coordinator never owns a history list.
abstract class ToolExecutionCallbacks {
  /// Appends a tool-result [Message] for [toolCall] with [result], notifies
  /// plugins, saves history, and deletes the suspended checkpoint for the
  /// tool call id.
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  });

  /// Returns true if a tool message with [toolCallId] already exists in
  /// history (used to avoid duplicate appends after sequential execution).
  bool isToolMessagePresent(String toolCallId);

  /// Persists the current history to the session manager.
  void saveHistory();

  /// Returns the current history length.
  int currentHistoryLength();

  /// Delivers pending steer messages into the last tool-result messages after
  /// a tool batch completes.
  void applyPendingSteerToToolResults(int numToolCalls);

  /// Returns the frozen image input support capability of the active turn.
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;
}

/// Marker that wins the move race when the timer, not the call, completes.
