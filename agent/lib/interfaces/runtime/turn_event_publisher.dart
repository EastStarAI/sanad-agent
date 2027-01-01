import 'package:sanad_agent/capabilities/runtime/workspace_tool_path_identity.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_callbacks.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/runtime/stream_delta_sequencer.dart';

/// Run-ownership predicate supplied by the executor that owns the active-run
/// maps: only the current, non-invalidated owner of a run may publish.
typedef ActiveRunOwnershipCheck = bool Function(ActiveRun run);

/// Context-usage capture supplied by the executor, which owns the session
/// metadata projection the snapshot is written to.
typedef TurnContextUsageCapture =
    Future<Map<String, dynamic>?> Function({
      required String sessionId,
      required AgentRunner agentRunner,
    });

/// Publishes one turn's live events: tool lifecycle, thought and reasoning
/// deltas, the in-flight snapshot projection, and the completed pre-steer
/// segment.
///
/// Every publication stays owner-gated through [ownsRun] and the run's
/// cancellation scope, so this owner never decides admission, ownership, or
/// terminal commit — `SessionTurnExecutor` keeps the active-run maps, the
/// stream subscription, and the durable steer delivery commit.
class TurnEventPublisher {
  final void Function(GatewayResponse) emitResponse;
  final ActiveRunOwnershipCheck ownsRun;
  final TurnContextUsageCapture captureContextUsage;

  const TurnEventPublisher({
    required this.emitResponse,
    required this.ownsRun,
    required this.captureContextUsage,
  });

  /// Binds one run's tool callback to [emitToolEvent], so a turn caller hands
  /// the runner a stable callback without restating every field.
  ToolEventCallback toolEventCallback({
    required ActiveRun owner,
    required GatewayEvent event,
    required String runId,
    required void Function() onResetFullContent,
    required void Function() onAfterEmit,
  }) => ({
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
    await emitToolEvent(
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
      displayError: displayError,
      background: background,
      backgroundMove: backgroundMove,
      executionStarted: executionStarted,
      onResetFullContent: onResetFullContent,
    );
    onAfterEmit();
  };

  Future<void> emitToolEvent({
    required ActiveRun owner,
    required GatewayEvent event,
    required String runId,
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
    required void Function() onResetFullContent,
  }) async {
    if (!ownsRun(owner) || !owner.cancellationScope.isPublicationOpen) {
      return;
    }
    if (executionStarted == true) {
      // Additive evidence that the call really began running after its own
      // permission gate. An older Client ignores the unknown event type.
      emitResponse(
        GatewayResponse(
          sessionId: event.sessionId,
          platformId: event.platformId,
          message: Message(
            role: MessageRole.tool,
            metadata: {
              'canonical_event_type': CanonicalEventTypes.toolExecutionStarted,
              'canonical_payload': {
                'session_id': event.sessionId,
                'tool': toolName,
                'tool_call_id': toolRunId,
                'run_id': owner.runId,
                'turn_id': owner.turnId,
                'model_step_id': owner.agentRunner.currentModelStepId,
              },
            },
          ),
          isComplete: false,
          runId: owner.runId,
          turnId: owner.turnId,
          modelStepId: owner.agentRunner.currentModelStepId,
          toolCallId: toolRunId,
          toolName: toolName,
          isToolUse: false,
          isToolResult: false,
        ),
      );
      return;
    }
    final sessionManager = getIt<SessionManager>();
    // The Agent resolves and validates a file tool's workspace identity once;
    // the Client only reads this additive field and never re-derives it.
    // Filter first so a non-file tool never reads session metadata.
    final workspaceRelativePath =
        isStart && WorkspaceToolPathIdentity.filePathTools.contains(toolName)
        ? WorkspaceToolPathIdentity.resolve(
            workspaceRoot: sessionManager
                .getSessionMetadata(event.sessionId)?['workspace_path']
                ?.toString(),
            toolName: toolName,
            arguments:
                WorkspaceToolPathIdentity.decodeArguments(input) ??
                const <String, dynamic>{},
          )
        : null;
    if (isStart) {
      onResetFullContent();
      sessionManager.clearInFlightSnapshot(event.sessionId);
      final contextUsage = await captureContextUsage(
        sessionId: event.sessionId,
        agentRunner: owner.agentRunner,
      );
      emitResponse(
        GatewayResponse(
          sessionId: event.sessionId,
          platformId: event.platformId,
          message: Message(
            role: MessageRole.tool,
            content: input,
            metadata: {
              if (startedAt != null) 'started_at': startedAt.toIso8601String(),
              'workspace_relative_path': ?workspaceRelativePath,
              'background_move': ?backgroundMove,
            },
          ),
          isComplete: false,
          runId: owner.runId,
          turnId: owner.turnId,
          modelStepId: owner.agentRunner.currentModelStepId,
          toolCallId: toolRunId,
          usage: owner.agentRunner.lastUsage,
          contextUsage: contextUsage,
          toolName: toolName,
          isToolUse: true,
        ),
      );
      return;
    }
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.tool,
          content: output,
          metadata: {
            'media': ?media?.toPublicJson(),
            'started_at': ?startedAt?.toIso8601String(),
            'terminal_at': ?terminalAt?.toIso8601String(),
            'runtime_ms': ?runtimeMs,
            'error_code': ?errorCode,
            'display_error': ?displayError,
            // Additive: a call that moved out of the turn says so here; an
            // older consumer ignores the unknown metadata key.
            'background': ?background,
          },
        ),
        isComplete: false,
        runId: owner.runId,
        turnId: owner.turnId,
        modelStepId: owner.agentRunner.currentModelStepId,
        toolCallId: toolRunId,
        toolName: toolName,
        isToolResult: true,
        isToolError: isError,
      ),
    );
  }

  void emitThoughtDelta({
    required ActiveRun owner,
    required GatewayEvent event,
    required AgentRunner agentRunner,
    required String thought,
  }) {
    if (thought.isEmpty ||
        !ownsRun(owner) ||
        !owner.cancellationScope.isPublicationOpen) {
      return;
    }
    final modelStepId = agentRunner.currentModelStepId;
    final streamSeq = owner.streamDeltaSequencer.next(
      kind: StreamDeltaSequencer.thoughtKind,
      modelStepId: modelStepId,
    );
    appendInFlightSnapshot(
      sessionId: event.sessionId,
      runId: owner.runId,
      turnId: owner.turnId,
      modelStepId: modelStepId,
      type: CanonicalEventTypes.thoughtStream,
      delta: thought,
      seq: streamSeq,
    );
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(role: MessageRole.assistant, thought: thought),
        isComplete: false,
        runId: owner.runId,
        turnId: owner.turnId,
        modelStepId: modelStepId,
        streamSeq: streamSeq,
      ),
    );
  }

  void emitReasoningDelta({
    required ActiveRun owner,
    required GatewayEvent event,
    required AgentRunner agentRunner,
    required String fallbackRunId,
    required String reasoning,
  }) {
    if (reasoning.isEmpty ||
        !ownsRun(owner) ||
        !owner.cancellationScope.isPublicationOpen) {
      return;
    }
    final modelStepId = agentRunner.currentModelStepId;
    final streamSeq = owner.streamDeltaSequencer.next(
      kind: StreamDeltaSequencer.reasoningKind,
      modelStepId: modelStepId,
    );
    appendInFlightSnapshot(
      sessionId: event.sessionId,
      runId: owner.runId,
      turnId: owner.turnId,
      modelStepId: modelStepId,
      type: CanonicalEventTypes.reasoningStream,
      delta: reasoning,
      seq: streamSeq,
    );
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(role: MessageRole.assistant, reasoning: reasoning),
        isComplete: false,
        runId: owner.runId,
        turnId: owner.turnId,
        modelStepId: modelStepId,
        streamSeq: streamSeq,
      ),
    );
  }

  /// Publishes one streamed assistant-content delta.
  ///
  /// Ordinary streamed text is the surface the user reads as the answer while
  /// it is still being generated; it shares the run-owned ordinal allocator
  /// with [emitThoughtDelta] and [emitReasoningDelta] so one run never keeps two
  /// counters for the same stream.
  void emitContentDelta({
    required ActiveRun owner,
    required GatewayEvent event,
    required AgentRunner agentRunner,
    required String content,
  }) {
    if (content.isEmpty ||
        !ownsRun(owner) ||
        !owner.cancellationScope.isPublicationOpen) {
      return;
    }
    final modelStepId = agentRunner.currentModelStepId;
    final streamSeq = owner.streamDeltaSequencer.next(
      kind: StreamDeltaSequencer.thoughtKind,
      modelStepId: modelStepId,
    );
    appendInFlightSnapshot(
      sessionId: event.sessionId,
      runId: owner.runId,
      turnId: owner.turnId,
      modelStepId: modelStepId,
      type: CanonicalEventTypes.thoughtStream,
      delta: content,
      seq: streamSeq,
    );
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(role: MessageRole.assistant, content: content),
        isComplete: false,
        runId: owner.runId,
        turnId: owner.turnId,
        modelStepId: modelStepId,
        streamSeq: streamSeq,
      ),
    );
  }

  /// Appends one streamed delta to the session's in-flight projection.
  ///
  /// `SessionManager` owns that projection: it keeps the partial text in a
  /// growable buffer and materializes it only when a reader asks, so this path
  /// never rebuilds the whole accumulated answer per delta.
  void appendInFlightSnapshot({
    required String sessionId,
    required String runId,
    required String? turnId,
    required String? modelStepId,
    required String type,
    required String delta,
    int? seq,
  }) {
    if (delta.isEmpty) return;
    getIt<SessionManager>().appendInFlightDelta(
      sessionId: sessionId,
      runId: runId,
      turnId: turnId,
      modelStepId: modelStepId,
      type: type,
      delta: delta,
      seq: seq,
    );
  }

  void emitCompletedSteerSegment({
    required ActiveRun owner,
    required GatewayEvent event,
    required String content,
  }) {
    if (content.isEmpty ||
        !ownsRun(owner) ||
        !owner.cancellationScope.isPublicationOpen) {
      return;
    }
    final modelStepId = owner.agentRunner.currentModelStepId;
    emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.assistant,
          content: content,
          metadata: {
            'canonical_event_type': CanonicalEventTypes.thought,
            'canonical_payload': {
              'content': content,
              'status': 'done',
              'session_id': event.sessionId,
              'run_id': owner.runId,
              if (owner.turnId != null) 'turn_id': owner.turnId,
              'model_step_id': ?modelStepId,
            },
          },
        ),
        isComplete: false,
        runId: owner.runId,
        turnId: owner.turnId,
        modelStepId: modelStepId,
      ),
    );
  }
}
