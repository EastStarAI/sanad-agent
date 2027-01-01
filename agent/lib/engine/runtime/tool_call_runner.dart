import 'dart:async';
import 'dart:convert';

import '../../capabilities/discovery/discovery_bridges.dart';
import '../../capabilities/hooks/tool_hooks.dart';
import '../../capabilities/permissions/permission_manager.dart';
import '../../capabilities/runtime/interactive_user_input.dart';
import '../../capabilities/registry/tools_registry.dart';
import '../../capabilities/tools/background_call_arguments.dart';
import '../../capabilities/tools/base_tool.dart';
import '../../core/di.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/view_image_media_metadata.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import '../../evolution/session_manager.dart';
import 'continuation_checkpoint_coordinator.dart';
import 'deferred_tool_result.dart';
import 'run_cancellation_scope.dart';
import 'tool_background_registry.dart';
import 'tool_call_move_gate.dart';
import 'tool_execution_callbacks.dart';
import 'tool_output_guard.dart';
import 'tool_result_history.dart';
import 'tool_rejection.dart';
import 'tool_start_freeze.dart';

/// Runs one tool call — its start and completion events, background move,
/// result shaping, and history row — for the batch coordinator and the
/// single-tool resume path.
///
/// It owns nothing durable: checkpoints go through
/// [ContinuationCheckpointCoordinator] and history through the callbacks, so
/// the batch coordinator keeps the single writer boundary for a batch.
class ToolCallRunner {
  ToolCallRunner({
    required this.sessionId,
    required this.registry,
    required this.sessionManager,
    required this.checkpointCoordinator,
    required this.toolStartFreeze,
    this.toolHooks,
  });

  final String sessionId;
  final ToolsRegistry registry;
  final SessionManager sessionManager;
  final ContinuationCheckpointCoordinator checkpointCoordinator;
  final ToolStartFreeze? toolStartFreeze;

  /// The tool-event hook owner (Pre/PostToolUse). Falls back to the
  /// process-wide DI singleton, which is how the runner and every
  /// sub-agent runner share one owner. Null disables the seat entirely:
  /// no settings read and no process for an unconfigured tool call.
  final ToolHookService? toolHooks;

  ToolHookService? get _toolHooks =>
      toolHooks ??
      (getIt.isRegistered<ToolHookService>() ? getIt<ToolHookService>() : null);

  /// Admits one tool start through the restart freeze, when this run has one.
  /// The synchronous answer adds no tick while no freeze holds it.
  ToolStartAdmission? _tryAdmitToolStart() => toolStartFreeze == null
      ? ToolStartAdmission.proceed
      : toolStartFreeze!.tryAdmit();

  /// Media-bearing tools whose image event must be published only after the
  /// durable tool-result write, so a client fetch triggered by the event cannot
  /// race persistence. Other tools keep their immediate completion event.
  static bool defersMediaEvent(String toolName) =>
      ViewImageMediaMetadata.isMediaTool(toolName);

  late final ToolCallMoveGate moveGate = ToolCallMoveGate(registry);

  /// The identity hooks see for one call. A call routed through the
  /// `tool_call` bridge — explicitly, or a deferred name the model emitted
  /// directly (`resolution.routedName`) — is matched and described as its
  /// real target with the target's input, once, under the original call;
  /// a matcher naming `tool_call` itself is not supported.
  static ({String name, Map<String, dynamic> arguments}) _hookIdentity(
    ToolCall toolCall,
    ToolResolution resolution,
  ) {
    final routed = resolution.routedName;
    if (routed != null) {
      return (name: routed, arguments: toolCall.arguments);
    }
    return hookIdentityFor(toolCall.name, toolCall.arguments);
  }

  /// The identity hooks see for one call by name and arguments: an explicit
  /// `tool_call` bridge call unwraps to its real target name and target
  /// input; every other call keeps its own. Shared with the
  /// PermissionRequest seat, which must match by the same real target.
  static ({String name, Map<String, dynamic> arguments}) hookIdentityFor(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName == ReservedToolNames.call) {
      final rawName = arguments['name'];
      if (rawName is String && rawName.trim().isNotEmpty) {
        final rawArgs = arguments['arguments'];
        return (
          name: rawName.trim(),
          arguments: rawArgs is Map
              ? Map<String, dynamic>.from(rawArgs)
              : const <String, dynamic>{},
        );
      }
    }
    return (name: toolName, arguments: arguments);
  }

  /// The tool input a hook command may see: the event projection, so the
  /// log-hidden `view_image` path is already redacted before it can reach
  /// a hook's stdin.
  static Map<String, dynamic> _hookToolInput(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName != 'view_image' && toolName != 'show_image') return arguments;
    final decoded = jsonDecode(
      eventInputFor(ToolCall(id: 'hook', name: toolName, arguments: arguments)),
    );
    return decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : const <String, dynamic>{};
  }

  /// Appends one hook text block to a tool result, preserving its images,
  /// error flag, and error code.
  static ToolExecutionResult _appendHookText(
    ToolExecutionResult result,
    String hookText,
    String label,
  ) {
    return ToolExecutionResult(
      blocks: [
        ...result.blocks,
        ToolTextBlock(text: '$label\n$hookText'),
      ],
      isError: result.isError,
      errorCode: result.errorCode,
    );
  }

  static String eventInputFor(ToolCall toolCall) {
    if (toolCall.name != 'view_image' && toolCall.name != 'show_image') {
      return jsonEncode(toolCall.arguments);
    }
    return jsonEncode({
      'path': '[local image path redacted]',
      if (toolCall.arguments['detail'] != null)
        'detail': toolCall.arguments['detail'],
    });
  }

  ToolContext toolContextFor(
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

  ToolBackgroundRegistry? get taskRegistry =>
      getIt.isRegistered<ToolBackgroundRegistry>()
      ? getIt<ToolBackgroundRegistry>()
      : null;

  bool canPublish(RunCancellationScope? cancellationScope) =>
      cancellationScope?.isPublicationOpen ?? true;

  ({DateTime startedAt, DateTime terminalAt, int runtimeMs}) timingFor(
    DateTime startedAt,
  ) {
    final terminalAt = DateTime.now().toUtc();
    return (
      startedAt: startedAt,
      terminalAt: terminalAt,
      runtimeMs: terminalAt.difference(startedAt).inMilliseconds,
    );
  }

  Future<void> emitEvent(
    RunCancellationScope? cancellationScope, {
    required Future<void> Function()? emit,
  }) async {
    if (emit == null || !canPublish(cancellationScope)) {
      return;
    }
    await emit();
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
    final admission = _tryAdmitToolStart() ?? await toolStartFreeze!.admit();
    if (admission == ToolStartAdmission.cancelled) {
      return 'Error: Tool execution cancelled.';
    }
    final heldNotRun = admission == ToolStartAdmission.notRun;
    final execution = await run(
      toolCall,
      callbacks: callbacks,
      cancellationScope: cancellationScope,
      onToolEvent: onToolEvent,
      emitStartEvent: !heldNotRun && emitStartEvent,
      forcedOutput: heldNotRun ? ToolStartFreeze.notRunMessage : forcedOutput,
      forcedIsError: heldNotRun || forcedIsError,
      forcedErrorCode: heldNotRun
          ? ToolResultErrorCode.executionFailed
          : forcedErrorCode,
      appendToHistory: true,
      adoptClaimedBackgroundTask: !heldNotRun && adoptClaimedBackgroundTask,
    );
    return execution.result.displayText;
  }

  Future<({ToolExecutionResult result, BackgroundToolTask? moved})> run(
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
    final argumentsString = eventInputFor(effectiveToolCall);
    final startedAt = startedAtOverride ?? DateTime.now().toUtc();
    if (emitStartEvent &&
        onToolEvent != null &&
        toolCall.argumentParseError == null) {
      await emitEvent(
        cancellationScope,
        emit: () => onToolEvent(
          toolName: toolCall.name,
          input: argumentsString,
          isError: false,
          isStart: true,
          toolRunId: toolCall.id,
          startedAt: startedAt,
          backgroundMove: moveGate.backgroundMoveFlag(toolCall),
        ),
      );
    }
    if (!canPublish(cancellationScope)) {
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
    // Tool-hook seat state: set only when a real tool was resolved and
    // reached execution (never for forced or rejected calls).
    ToolPreHookOutcome? preOutcome;
    ({String name, Map<String, dynamic> arguments})? hookIdentity;
    var hookDenied = false;
    var ranTool = false;
    // The task claimed for this resume, if any. It exists for every answer
    // kind, not only for calls that execute, so every ending can report it.
    final claimedTask = adoptClaimedBackgroundTask
        ? taskRegistry?.taskForToolCall(sessionId, toolCall.id)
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
        typedResult = ToolRejection.forCall(
          registry,
          toolCall.name,
          argumentParseError: toolCall.argumentParseError,
        );
      } else {
        // PreToolUse seat: before the tool runs and before its permission
        // question (which lives inside executeResult). A refusal skips
        // execution entirely; Stop during a hook ends the call here.
        hookIdentity = _hookIdentity(effectiveToolCall, resolution);
        final hooks = _toolHooks;
        if (hooks != null && canPublish(cancellationScope)) {
          preOutcome = await hooks.runPreToolUse(
            sessionId: sessionId,
            toolName: hookIdentity.name,
            toolInput: _hookToolInput(
              hookIdentity.name,
              hookIdentity.arguments,
            ),
            cancellationScope: cancellationScope,
          );
          if (!canPublish(cancellationScope)) {
            return (
              result: ToolExecutionResult.text(
                'Error: Tool execution cancelled.',
                isError: true,
                errorCode: ToolResultErrorCode.executionFailed,
              ),
              moved: null,
            );
          }
        }
        hookDenied = preOutcome?.denied ?? false;
        if (hookDenied) {
          typedResult = ToolExecutionResult.text(
            preOutcome!.denyText!,
            isError: true,
            errorCode: ToolResultErrorCode.permissionDenied,
          );
        } else {
          ranTool = true;
          // Only a call whose action may move gets the registry; the others
          // run plainly, exactly as a non-background tool.
          final backgroundRegistry =
              resolution.tool.backgroundCapable &&
                  resolution.tool.backgroundCapableFor(resolution.arguments)
              ? taskRegistry
              : null;
          ToolExecutionResult? lateResult;
          Object? lateError;
          try {
            final execution = await runOrMoveWhenPossible(
              // A restored foreground approval still belongs to its turn;
              // register it for cancellation without letting it detach.
              registry: adoptClaimedBackgroundTask || allowBackgroundMove
                  ? backgroundRegistry
                  : null,
              sessionId: sessionId,
              toolCall: effectiveToolCall,
              runScope: cancellationScope,
              options: backgroundOptions,
              adoptClaimedTask: adoptClaimedBackgroundTask,
              allowMove: allowBackgroundMove && registry.backgroundToolsAllowed,
              run: (scope, onProgress) => resolution.tool.executeResult(
                resolution.arguments,
                context: toolContextFor(
                  toolCall,
                  callbacks: callbacks,
                  cancellationScope: scope,
                  onExecutionProgress: onProgress,
                ),
              ),
              onForegroundProgress: (progress) {
                checkpointCoordinator.saveExecutingToolProgress(
                  toolCall.id,
                  progress,
                );
                if (progress['execution_started'] == true &&
                    onToolEvent != null) {
                  unawaited(
                    emitEvent(
                      cancellationScope,
                      emit: () => onToolEvent(
                        toolName: toolCall.name,
                        isError: false,
                        isStart: false,
                        toolRunId: toolCall.id,
                        executionStarted: true,
                      ),
                    ),
                  );
                }
              },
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
              errorCode: errorCodeFor(lateError),
            );
          } else {
            typedResult = checkpointCoordinator.isolateLateResult(
              toolCall.id,
              lateResult!,
            );
          }
        }
      }
    }
    if (claimedTask != null && claimedTask.isMoved) {
      // One path for every background-owned resume: a closed call (Stop or its
      // deadline) reports its own cancellation instead of a late return or
      // throw, and the block always states the call's real end. It is committed
      // on the history row before the event that carries it.
      if (!canPublish(claimedTask.cancellationScope)) {
        typedResult = taskRegistry!
            .claimedCancellationOutcome(claimedTask)
            .result;
      }
      movedTask = claimedTask;
      terminalBackgroundBlock = claimedTask.toEventBlock(
        state: terminalBackgroundState(claimedTask, typedResult),
      );
    }
    // PostToolUse/PostToolUseFailure seat: hook text is appended to this
    // tool's own result under a neutral label, never as an entry of its
    // own. Skipped for a hook refusal, a user/policy refusal, a
    // Stop-closed scope, a call moved to background mid-flight (its real
    // end runs the seat only when delivered through this same run path),
    // and a deferred result (its resolution replaces this text downstream
    // in the coordinator; PreToolUse context is likewise withheld so the
    // deferred envelope stays parseable).
    final toolHooks = _toolHooks;
    if (toolHooks != null &&
        hookIdentity != null &&
        ranTool &&
        !hookDenied &&
        canPublish(cancellationScope)) {
      var hooked = typedResult;
      final rawText = hooked.displayText;
      final deferred =
          DeferredToolResultDescriptor.tryParseToolResult(
            rawText,
            sessionId: sessionId,
            toolCallId: toolCall.id,
          ) !=
          null;
      final preText = preOutcome?.additionalContext;
      if (preText != null && !deferred) {
        hooked = _appendHookText(hooked, preText, ToolHookService.preToolLabel);
      }
      final refused = hooked.errorCode == ToolResultErrorCode.permissionDenied;
      final movedMidCall = movedTask != null && claimedTask == null;
      if (!refused && !movedMidCall && !deferred) {
        final failed = hooked.isError;
        final postText = await toolHooks.runPostToolUse(
          failed: failed,
          sessionId: sessionId,
          toolName: hookIdentity.name,
          toolInput: _hookToolInput(hookIdentity.name, hookIdentity.arguments),
          toolResponse: rawText,
          cancellationScope: cancellationScope,
        );
        if (postText != null && canPublish(cancellationScope)) {
          hooked = _appendHookText(
            hooked,
            postText,
            failed
                ? ToolHookService.postToolFailureLabel
                : ToolHookService.postToolLabel,
          );
        }
      }
      typedResult = hooked;
    }
    typedResult = ToolOutputGuard.guardTypedResult(typedResult);
    final result = typedResult.displayText;
    final terminalAt = DateTime.now().toUtc();
    final runtimeMs = terminalAt.difference(startedAt).inMilliseconds;
    if (!canPublish(cancellationScope)) {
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
        (defersMediaEvent(toolCall.name) || commitsBackgroundFirst)) {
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
        (!defersMediaEvent(toolCall.name) || appendToHistory)) {
      await emitEvent(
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
          // A moved call keeps its real outcome in the task; this turn records
          // only the first entry, so the model continues.
          background: terminalBackgroundBlock ?? movedTask?.toEventBlock(),
        ),
      );
    }

    if (appendToHistory &&
        !defersMediaEvent(toolCall.name) &&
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

  static BackgroundToolTaskStatus terminalBackgroundState(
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
  static ToolResultErrorCode? errorCodeFor(Object error) {
    if (error is ToolPermissionDeniedException) {
      return ToolResultErrorCode.permissionDenied;
    }
    if (error is InteractiveInputCancelled) {
      return error.timedOut ? ToolResultErrorCode.timedOut : null;
    }
    return ToolResultErrorCode.executionFailed;
  }
}
