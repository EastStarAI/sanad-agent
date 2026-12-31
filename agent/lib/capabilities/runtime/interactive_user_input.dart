import 'dart:async';

import 'package:sanad_agent/capabilities/hooks/lifecycle_hooks.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';

/// The card ended without an answer: the call was stopped, or the
/// `timeout_ms` the model gave elapsed.
class InteractiveInputCancelled implements Exception {
  const InteractiveInputCancelled(this.message, {this.timedOut = false});

  final String message;

  /// Whether the call's task deadline ended the card. A stop or a close is a
  /// plain cancellation instead.
  final bool timedOut;

  @override
  String toString() => message;
}

/// Suspends a tool call on one interactive user-input request
/// (`system_ask_user`, `system_request_secret`): persists the durable
/// checkpoint first, waits for the client decision through the runtime
/// bridge, and leaves an answered checkpoint for the result transaction to
/// remove. Only an unanswered wait is removed here when the wait ends; a
/// wait ended by its deadline instead claims its timed-out decision into
/// the checkpoint (see the `finally` below).
///
/// There is no built-in time limit: the card waits until the user answers,
/// closes it, or the call is stopped. A `timeout_ms` the model gave is the
/// task deadline owned by `ToolBackgroundRegistry`, so this class only reacts
/// to its scope being cancelled.
class InteractiveUserInput {
  InteractiveUserInput({
    required PlatformRuntimeBridge bridge,
    SuspendedCheckpointStore Function()? checkpointStore,
    ToolBackgroundRegistry? backgroundTasks,
  }) : _bridge = bridge,
       _checkpointStore =
           checkpointStore ?? (() => getIt<SuspendedCheckpointStore>()),
       _backgroundTasks = backgroundTasks;

  final PlatformRuntimeBridge _bridge;
  final SuspendedCheckpointStore Function() _checkpointStore;
  final ToolBackgroundRegistry? _backgroundTasks;

  /// The owner's user-cancel text.
  static const String cancelledMessage =
      InteractiveRequestAnswer.cancelledText;

  ToolBackgroundRegistry? get _tasks =>
      _backgroundTasks ??
      (getIt.isRegistered<ToolBackgroundRegistry>()
          ? getIt<ToolBackgroundRegistry>()
          : null);

  /// Requests input for [toolName]. [fields] become the request payload next
  /// to the identity fields; [args] are the original tool arguments kept in
  /// the checkpoint for redisplay and resume.
  Future<Map<String, dynamic>> request({
    required String toolName,
    required String checkpointPrefix,
    required ToolContext? context,
    required Map<String, dynamic> args,
    required Map<String, dynamic> fields,
  }) async {
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    final toolContext =
        context ??
        ToolContext(
          sessionId: 'default',
          toolCallId: '$checkpointPrefix-call-$requestId',
        );
    final toolCallId =
        toolContext.toolCallId ?? '$checkpointPrefix-call-$requestId';
    final payload = <String, dynamic>{
      'request_id': requestId,
      'tool_name': toolName,
      'session_id': toolContext.sessionId,
      'tool_call_id': toolCallId,
      ...fields,
      'workspace_id': toolContext.metadata['workspace_id'],
    };

    final checkpointStore = _checkpointStore();
    final now = DateTime.now();
    await checkpointStore.save(
      SuspendedCheckpoint(
        checkpointId: '$checkpointPrefix-$requestId',
        sessionId: toolContext.sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: toolName,
        status: 'awaiting_permission',
        toolArguments: Map<String, dynamic>.from(args),
        permissionPayload: payload,
        createdAt: now,
        updatedAt: now,
      ),
    );
    // A waiting card never holds the session queue.
    _tasks?.markAwaitingUserForCall(toolContext.sessionId, toolCallId);
    // Beside-the-conversation Notification hook: fired, never awaited, with
    // a generic message that carries no question or secret content.
    if (getIt.isRegistered<LifecycleHookService>()) {
      final isSecret =
          toolName == InteractiveRequestAnswer.secretRequestToolName;
      unawaited(
        getIt<LifecycleHookService>().runNotification(
          sessionId: toolContext.sessionId,
          kind: isSecret
              ? LifecycleHookService.kindSecret
              : LifecycleHookService.kindQuestion,
          message: isSecret
              ? 'Waiting for a secret.'
              : 'Waiting for an answer to a question.',
        ),
      );
    }

    // A stopped call or an elapsed task deadline cancels this scope; the card
    // is then resolved as cancelled instead of waiting forever.
    RunCancellationResourceHandle? cancellationHandle;
    final scope = toolContext.cancellationScope;
    if (scope != null) {
      cancellationHandle = scope.register(
        'interactive_input:$requestId',
        () async {
          _bridge.cancelPermissionRequest(
            requestId: requestId,
            sessionId: toolContext.sessionId,
          );
        },
      );
    }
    var answered = false;
    var timedOut = false;
    try {
      final decision = await _bridge.requestToolPermission(
        sessionId: toolContext.sessionId,
        payload: payload,
      );
      if (decision['cancelled'] == true) {
        timedOut = scope?.reason == RunCancellationReason.timeout;
        throw InteractiveInputCancelled(
          scope?.reason == RunCancellationReason.assistantStop
              ? InteractiveRequestAnswer.forCancel(
                  toolName: toolName,
                  byAssistant: true,
                ).text
              : InteractiveRequestAnswer.forDecision(
                  toolName: toolName,
                  arguments: args,
                  decision: decision,
                  timedOut: timedOut,
                ).text,
          timedOut: timedOut,
        );
      }
      answered = true;
      return decision;
    } finally {
      cancellationHandle?.release();
      if (!answered) {
        if (timedOut) {
          // One status-checked write settles answer-or-timeout: only an
          // awaiting row with no stored decision becomes decision_ready, so
          // an answer that won the same moment keeps its row and a later
          // answer cannot claim this one. The result transaction removes
          // the settled checkpoint on the live path; a stop between this
          // write and that delivery leaves startup resume to tell the model
          // the time ran out, exactly once.
          await checkpointStore.claimDecision(
            requestId: requestId,
            status: 'decision_ready',
            resolvedDecision: InteractiveRequestAnswer.timedOutDecision(
              toolName,
            ),
          );
        } else {
          await checkpointStore.deleteUnresolvedByRequestId(requestId);
        }
      }
    }
  }
}
