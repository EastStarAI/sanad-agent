import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/stop_recovery_outcome.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

/// Shapes the canonical events a session command answers with and hands them to
/// the orchestrator's single response sink.
///
/// The publisher owns event shape only: it never reads or mutates admission,
/// active-run, queue, suspension, or compaction state. `SessionRunOrchestrator`
/// remains the one owner that decides whether a command is published at all, so
/// only the current non-invalidated owner can produce an outcome.
class SessionCommandOutcomePublisher {
  const SessionCommandOutcomePublisher({
    required void Function(GatewayResponse response) emit,
  }) : _emit = emit;

  final void Function(GatewayResponse response) _emit;

  void messageClassified(
    GatewayEvent event, {
    required String requestId,
    required String classification,
    DateTime? receivedAt,
  }) {
    _emit(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': 'session.message_classified',
            'canonical_payload': {
              'session_id': event.sessionId,
              'request_id': requestId,
              'classification': classification,
              if (receivedAt != null)
                'received_at': receivedAt.toUtc().toIso8601String(),
            },
          },
        ),
        isComplete: true,
        runId: event.runId,
      ),
    );
  }

  void pendingSteerChanged(String? platformId, PendingSteerRecord? record) {
    if (record == null) return;
    _emit(
      GatewayResponse(
        sessionId: record.sessionId,
        platformId: platformId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': 'session.pending_steer_changed',
            'canonical_payload': record.toPayload(),
          },
        ),
        isComplete: true,
        runId: record.runId,
      ),
    );
  }

  void stopDraftRecovery(StopRecoveryOutcome outcome) {
    _emit(
      GatewayResponse(
        sessionId: outcome.sessionId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': 'session.stop_draft_recovery',
            'canonical_payload': outcome.toPayload(),
          },
        ),
        isComplete: true,
      ),
    );
  }

  /// The canonical payload of a correlated steer refusal.
  ///
  /// One owner for the refusal shape: [steerRejected] publishes it for a
  /// runtime `steer_only` rejection, and the gateway ingress publishes the
  /// identical event for an explicit attachment-bearing steer it refuses before
  /// translation.
  static Map<String, dynamic> steerRefusalPayload({
    required String sessionId,
    required String? requestId,
    required String code,
    required String message,
  }) => {
    'session_id': sessionId,
    'request_id': ?requestId,
    'code': code,
    'message': message,
    'is_fatal': false,
  };

  /// Emits the typed rejection for a `steer_only` command that found no live
  /// owner, or for a pending-steer retry whose ordered attachment list differs
  /// from the durable admission (`request_conflict`).
  ///
  /// A `steer_only` steer exists so a non-interactive caller can never turn a
  /// correction into a fresh turn or a queued turn. The rejection is correlated
  /// by the command's own `request_id` and names `no_active_turn` (or
  /// `request_conflict` for a conflicting attachment-list retry), so one code
  /// means one condition for every caller. The rejection is always published,
  /// even when the steer carries no request id to correlate it with: a silent
  /// rejection would leave a caller waiting for an answer that cannot arrive.
  void steerRejected({
    required GatewayEvent event,
    required String? requestId,
    required String code,
    required String message,
  }) {
    _emit(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': 'error',
            'canonical_payload': steerRefusalPayload(
              sessionId: event.sessionId,
              requestId: requestId,
              code: code,
              message: message,
            ),
          },
        ),
        isComplete: true,
        runId: event.runId,
      ),
    );
  }

  /// Emits one cancelled tool terminal for the live surface, matching the
  /// shape the stop path has always published.
  void toolTerminalCancelled({
    required String sessionId,
    required ToolTerminalRecord record,
    String? turnId,
    String? modelStepId,
  }) {
    _emit(
      GatewayResponse(
        sessionId: sessionId,
        message: Message(
          role: MessageRole.tool,
          content: record.resultContent,
          metadata: record.toHistoryMetadata(modelStepId: modelStepId),
        ),
        isComplete: true,
        runId: record.runId,
        turnId: turnId,
        modelStepId: modelStepId,
        toolCallId: record.toolCallId,
        toolName: record.toolName,
        isToolResult: true,
        isToolError: record.isError,
        isToolCancelled: record.isTerminalCancelled,
      ),
    );
  }

  /// Emits the reused `stopped` acknowledgement.
  void stopped({
    required String sessionId,
    String? runId,
    String? turnId,
    String? modelStepId,
  }) {
    _emit(
      GatewayResponse(
        sessionId: sessionId,
        message: Message(
          role: MessageRole.assistant,
          content: 'Execution stopped.',
          metadata: {
            'canonical_event_type': 'stopped',
            'canonical_payload': {
              'session_id': sessionId,
              'run_id': ?runId,
              'turn_id': ?turnId,
              'model_step_id': ?modelStepId,
            },
          },
        ),
        isComplete: true,
        runId: runId,
        turnId: turnId,
        modelStepId: modelStepId,
      ),
    );
  }

  /// Emits one canonical user-message row for a promoted root user message.
  void promotedUserMessage({
    required String sessionId,
    required Message message,
    required String turnId,
    String? platformId,
    String? runId,
    String? requestId,
  }) {
    _emit(
      GatewayResponse(
        sessionId: sessionId,
        platformId: platformId,
        message: message,
        isComplete: true,
        runId: runId,
        turnId: turnId,
        requestId: requestId,
      ),
    );
  }

  /// Emits the authoritative `session.pending_steer_send_now_result` event.
  void pendingSteerSendNowResult(PendingSteerSendNowResult result) {
    _emit(
      GatewayResponse(
        sessionId: result.sessionId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': 'session.pending_steer_send_now_result',
            'canonical_payload': result.toPayload(),
          },
        ),
        isComplete: true,
      ),
    );
  }

  void commandOutcome({
    required String sessionId,
    required String type,
    required String targetRequestId,
    required String commandRequestId,
    required String outcome,
  }) {
    _emit(
      GatewayResponse(
        sessionId: sessionId,
        message: Message(
          role: MessageRole.system,
          metadata: {
            'canonical_event_type': type,
            'canonical_payload': {
              'session_id': sessionId,
              'target_request_id': targetRequestId,
              'command_request_id': commandRequestId,
              'outcome': outcome,
            },
          },
        ),
        isComplete: true,
      ),
    );
  }


  /// Emits one bounded, request-correlated acceptance disposition (duplicate,
  /// conflict, expired or unresolved heal conflict) on the existing
  /// `session.message_classified` command-result path: no durable row, work
  /// item, provider call, timeline row or live user echo is created.
  void acceptanceDisposition({
    required String sessionId,
    required String? requestId,
    required String code,
    String? targetMessageId,
    String? targetTurnId,
    String? platformId,
    String? runId,
  }) {
    final content = 'Request rejected: $code';
    _emit(
      GatewayResponse(
        sessionId: sessionId,
        platformId: platformId,
        message: Message(
          role: MessageRole.system,
          content: content,
          metadata: {
            'canonical_event_type': 'session.message_classified',
            'canonical_payload': {
              'session_id': sessionId,
              'classification': 'rejected',
              'code': code,
              'outcome': code,
              'message': content,
              'request_id': ?requestId,
              'target_request_id': ?requestId,
              'target_message_id': ?targetMessageId,
              'target_turn_id': ?targetTurnId,
            },
            'error_code': code,
            'request_id': ?requestId,
            'origin_message_id': ?targetMessageId,
          },
        ),
        isComplete: true,
        runId: runId,
        requestId: requestId,
        turnId: targetTurnId,
      ),
    );
  }

  static String wireName(String value) {
    return value.replaceAllMapped(
      RegExp(r'[A-Z]'),
      (match) => '_${match.group(0)!.toLowerCase()}',
    );
  }
}
