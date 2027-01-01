import 'dart:async';
import 'package:logging/logging.dart';
import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/view_image_media_metadata.dart';
import '../../core/provider_runtime/image_generation/image_generation_binding.dart';
import '../../capabilities/hooks/tool_hooks.dart';
import '../../capabilities/registry/tools_registry.dart';
import '../../capabilities/tools/background_call_arguments.dart';
import '../../core/di.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/session_manager.dart';
import '../../plugins/plugin_manager.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'deferred_tool_result.dart';
import 'run_cancellation_scope.dart';
import 'tool_background_registry.dart';
import 'tool_call_runner.dart';
import 'tool_execution_callbacks.dart';
import 'tool_output_guard.dart';
import 'tool_result_history.dart';
import 'tool_rejection.dart';
import 'tool_start_freeze.dart';

export 'tool_execution_callbacks.dart';

/// Drops only paid calls repeated with the same id and arguments.
List<ToolCall>? withoutRepeatedPaidCalls(List<ToolCall>? calls) {
  final paidArgumentsById = <String, List<Map<String, dynamic>>>{};
  return calls?.where((call) {
    if (call.name != 'generate_image') return true;
    final previous = paidArgumentsById.putIfAbsent(call.id, () => []);
    if (previous.any(
      (arguments) => ContinuationCheckpointCoordinator.jsonLikeEquals(
        arguments,
        call.arguments,
      ),
    )) {
      return false;
    }
    previous.add(call.arguments);
    return true;
  }).toList();
}

/// [message] with [withoutRepeatedPaidCalls] applied.
Message withExactPaidRepeatsRemoved(Message message) =>
    message.copyWith(toolCalls: withoutRepeatedPaidCalls(message.toolCalls));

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

  /// Gates every tool start of the run when the runner owns one.
  final ToolStartFreeze? toolStartFreeze;

  /// The tool-event hook owner handed to the single-call runner; null
  /// resolves the DI singleton there (root and sub-agent runners alike).
  final ToolHookService? toolHooks;

  ToolExecutionCoordinator({
    required this.sessionId,
    required this.registry,
    required this.sessionManager,
    required this.pluginManager,
    required this.checkpointCoordinator,
    DeferredToolResultResolver? deferredToolResultResolver,
    this.toolStartFreeze,
    this.toolHooks,
  }) : deferredToolResultResolver =
           deferredToolResultResolver ?? const DeferredToolResultResolver();

  /// Runs one tool call for every batch and single-tool resume path.
  late final ToolCallRunner _runner = ToolCallRunner(
    sessionId: sessionId,
    registry: registry,
    sessionManager: sessionManager,
    checkpointCoordinator: checkpointCoordinator,
    toolStartFreeze: toolStartFreeze,
    toolHooks: toolHooks,
  );

  /// Admits one tool start through the restart freeze, when this coordinator
  /// has one. The synchronous answer adds no tick while no freeze holds it.
  ToolStartAdmission? _tryAdmitToolStart() => toolStartFreeze == null
      ? ToolStartAdmission.proceed
      : toolStartFreeze!.tryAdmit();

  /// Executes a single tool call outside a batch, with the same restart-freeze
  /// admission every batch start passes.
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
  }) => _runner.executeSingleToolCall(
    toolCall,
    callbacks: callbacks,
    cancellationScope: cancellationScope,
    onToolEvent: onToolEvent,
    emitStartEvent: emitStartEvent,
    forcedOutput: forcedOutput,
    forcedIsError: forcedIsError,
    forcedErrorCode: forcedErrorCode,
    adoptClaimedBackgroundTask: adoptClaimedBackgroundTask,
  );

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
    toolStartFreeze?.batchStarted();
    try {
      await _executeToolCallsBatch(
        withoutRepeatedPaidCalls(toolCalls)!,
        parallel: parallel,
        callbacks: callbacks,
        ctx: ctx,
        cancellationScope: cancellationScope,
        onToolEvent: onToolEvent,
      );
    } finally {
      toolStartFreeze?.batchEnded();
    }
  }

  Future<void> _executeToolCallsBatch(
    List<ToolCall> toolCalls, {
    required bool parallel,
    required ToolExecutionCallbacks callbacks,
    required CheckpointContext ctx,
    RunCancellationScope? cancellationScope,
    ToolEventCallback? onToolEvent,
  }) async {
    if (!_runner.canPublish(cancellationScope)) return;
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
    final repeatedPaidCallIds = <String>{};
    final paidHistory = callbacks is PaidToolHistory
        ? callbacks as PaidToolHistory
        : null;
    final toolReplaySafety = _runner.moveGate.restartReplaySafety(toolCalls);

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
      // A paid call answered earlier in this user turn keeps that answer, also
      // when a later provider request (or fallback provider) repeats it.
      final paid = toolCall.name == 'generate_image'
          ? paidHistory?.paidResultInTurn(toolCall, ctx.currentTurnStartIndex)
          : null;
      if (paid != null) {
        typedResults[toolCall.id] = paid;
        finalResults[toolCall.id] = paid.displayText;
        repeatedPaidCallIds.add(toolCall.id);
        continue;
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
        final errMsg = toolCall.name == 'generate_image'
            ? imageGenerationUnknownOutcomeMessage
            : 'Error: Tool execution was interrupted by a daemon crash/restart. Non-idempotent tool cannot be safely re-run.';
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
    if (!_runner.canPublish(cancellationScope)) return;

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
      if (!_runner.canPublish(cancellationScope)) return;
      final result = typedResults[toolCall.id]!;
      // A repeat reuses an id history already holds: its latest call is what
      // still needs the answer.
      final alreadyAdded = repeatedPaidCallIds.contains(toolCall.id)
          ? paidHistory!.isLatestCallAnswered(toolCall.id)
          : callbacks.isToolMessagePresent(toolCall.id);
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
    if (!_runner.canPublish(cancellationScope)) return;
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
        ...toolCallsToRun.where(
          (call) => ToolCallRunner.defersMediaEvent(call.name),
        ),
        ...rejectedCalls,
      ]) {
        final result = typedResults[toolCall.id]!;
        final timing = toolTiming[toolCall.id];
        await _runner.emitEvent(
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
            displayError: result.displayError,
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
      if (!_runner.canPublish(cancellationScope)) return results;
      final admission = _tryAdmitToolStart() ?? await toolStartFreeze!.admit();
      if (admission == ToolStartAdmission.cancelled ||
          !_runner.canPublish(cancellationScope)) {
        return results;
      }
      if (admission == ToolStartAdmission.notRun) {
        final record = ToolStartFreeze.notRunRecords(
          calls: [toolCall],
          checkpointCoordinator: checkpointCoordinator,
        );
        final now = DateTime.now().toUtc();
        typedResults[toolCall.id] = record.typed[toolCall.id]!;
        results[toolCall.id] = record.results[toolCall.id]!;
        toolTiming?[toolCall.id] = (
          startedAt: now,
          terminalAt: now,
          runtimeMs: 0,
        );
        checkpointCoordinator.saveCheckpoint(
          ctx: ctx,
          removeCompletedToolCallIds: [toolCall.id],
          additionalToolResults: record.results,
          additionalToolResultsV2: record.typed,
          additionalToolOutputs: record.outputs,
          currentlyExecutingToolCallIds: const [],
        );
        continue;
      }
      // Reserved background arguments never reach the tool or the event.
      final effectiveCall = BackgroundCallArguments.withoutReserved(toolCall);
      final argumentsString = ToolCallRunner.eventInputFor(effectiveCall);
      _logger.info('🛠️ [Agent] Requesting tool call: ${toolCall.name}');
      final startedAt = DateTime.now().toUtc();
      if (onToolEvent != null && toolCall.name != 'view_image') {
        await _runner.emitEvent(
          cancellationScope,
          emit: () => onToolEvent(
            toolName: toolCall.name,
            input: argumentsString,
            isError: false,
            isStart: true,
            toolRunId: toolCall.id,
            startedAt: startedAt,
            backgroundMove: _runner.moveGate.backgroundMoveFlag(toolCall),
          ),
        );
      }
      if (!_runner.canPublish(cancellationScope)) return results;

      // Mark as currently executing. A genuinely-new execution of a reused id
      // purges any prior-step result so a crash mid-execution is never masked
      // by an older step's completed outcome.
      checkpointCoordinator.saveCheckpoint(
        ctx: ctx,
        removeCompletedToolCallIds: [toolCall.id],
        currentlyExecutingToolCallIds: [toolCall.id],
        backgroundMoveBlockedToolCallIds: _runner.moveGate
            .backgroundMoveBlockedIds([toolCall]),
      );

      final execution = await _runner.run(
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
      if (!_runner.canPublish(cancellationScope)) return results;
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
        if (!_runner.canPublish(cancellationScope)) return results;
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
        if (onToolEvent != null &&
            !ToolCallRunner.defersMediaEvent(toolCall.name)) {
          await _runner.emitEvent(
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
            displayError: typedResult.displayError,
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

    final runnableCalls = <ToolCall>[];
    final notRunCalls = <ToolCall>[];
    for (final toolCall in toolCallsToRun) {
      // Every call passes the freeze before any of them starts, so a restart
      // freeze that arrives mid-batch holds the calls not yet admitted.
      final admission = _tryAdmitToolStart() ?? await toolStartFreeze!.admit();
      if (admission == ToolStartAdmission.cancelled) return const {};
      (admission == ToolStartAdmission.notRun ? notRunCalls : runnableCalls)
          .add(toolCall);
    }

    final startedAtByTool = <String, DateTime>{
      for (final tc in runnableCalls) tc.id: DateTime.now().toUtc(),
    };
    if (onToolEvent != null && runnableCalls.isNotEmpty) {
      await Future.wait(
        runnableCalls.map((toolCall) {
          return _runner.emitEvent(
            cancellationScope,
            emit: () => onToolEvent(
              toolName: toolCall.name,
              input: ToolCallRunner.eventInputFor(
                BackgroundCallArguments.withoutReserved(toolCall),
              ),
              isError: false,
              isStart: true,
              toolRunId: toolCall.id,
              startedAt: startedAtByTool[toolCall.id],
              backgroundMove: _runner.moveGate.backgroundMoveFlag(toolCall),
            ),
          );
        }),
      );
    }
    if (!_runner.canPublish(cancellationScope)) return const {};

    final executionResults = <String, String>{};
    final notRun = ToolStartFreeze.notRunRecords(
      calls: notRunCalls,
      checkpointCoordinator: checkpointCoordinator,
    );
    for (final toolCall in notRunCalls) {
      final now = DateTime.now().toUtc();
      typedResults[toolCall.id] = notRun.typed[toolCall.id]!;
      executionResults[toolCall.id] = notRun.results[toolCall.id]!;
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
      additionalToolResults: notRun.results.isEmpty ? null : notRun.results,
      additionalToolResultsV2: notRun.typed.isEmpty ? null : notRun.typed,
      additionalToolOutputs: notRun.outputs.isEmpty ? null : notRun.outputs,
      currentlyExecutingToolCallIds: idsToRun,
      backgroundMoveBlockedToolCallIds: _runner.moveGate
          .backgroundMoveBlockedIds(runnableCalls),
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
      final timing = _runner.timingFor(startedAt);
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
      if (onToolEvent != null &&
          !ToolCallRunner.defersMediaEvent(toolCall.name)) {
        await _runner.emitEvent(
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
            displayError: typedResult.displayError,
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
        final execution = await _runner.run(
          toolCall,
          callbacks: callbacks,
          cancellationScope: cancellationScope,
          emitStartEvent: false,
          appendToHistory: false,
          startedAtOverride: startedAt,
          allowBackgroundMove: true,
        );
        if (!_runner.canPublish(cancellationScope)) {
          toolTiming?[toolCall.id] = _runner.timingFor(startedAt);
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

  ///
  /// A closed call reports its own reason; otherwise the result decides.
}

/// Marker that wins the move race when the timer, not the call, completes.
