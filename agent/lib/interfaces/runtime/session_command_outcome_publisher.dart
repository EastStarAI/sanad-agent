import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/stop_recovery_outcome.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/wire_instant.dart';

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

  /// Emits the canonical queued user acknowledgement for one accepted Send.
  ///
  /// [runId] stays a parameter because the queued and immediate admissions
  /// name the run differently; this owner keeps only the shared shape.
  void queuedUserAccepted({
    required GatewayEvent event,
    required String? requestId,
    required DateTime receivedAt,
    String? runId,
  }) {
    _emit(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.user,
          content: event.message.content,
          metadata: {
            'queued': true,
            'request_id': requestId,
            'received_at': receivedAt.toUtc().toIso8601String(),
          },
        ),
        isComplete: true,
        runId: runId,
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

  /// Emits the typed refusal for a settings-bearing turn that cannot start
  /// directly (Task 720): modelling its hooks in a queue would retain the
  /// document in some paths and lose it in others, so the turn is refused
  /// before anything is queued or stored. The plain sentence is the whole
  /// user-facing reason; [code] lets the CLI exit 2 on it.
  void conversationHooksBusyRejected(
    GatewayEvent event, {
    required String? requestId,
  }) {
    _emit(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.assistant,
          content:
              'This conversation is busy, so --settings hooks were not '
              'applied and no turn was queued.',
          metadata: const {'error_code': 'conversation_hooks_busy'},
        ),
        isComplete: true,
        runId: event.runId,
        requestId: requestId,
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
  ///
  /// [keptRequestIds] names the pending cards the stop kept because the
  /// background still owns their call; it is omitted when empty so an ordinary
  /// stop payload stays byte-identical to the previous wire shape.
  ///
  /// [stoppedReply] is the assistant row a user's Stop stored for the part of
  /// the answer already shown. The same acknowledgement names it, so every
  /// device renders that text as the stopped reply without another request.
  void stopped({
    required String sessionId,
    String? runId,
    String? turnId,
    String? modelStepId,
    Set<String> keptRequestIds = const {},
    Message? stoppedReply,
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
              if (keptRequestIds.isNotEmpty)
                'kept_request_ids': keptRequestIds.toList(),
              if (stoppedReply != null)
                'stopped_reply': _stoppedReplyPayload(stoppedReply),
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

  /// The wire projection of the stored stopped reply: the answer text plus the
  /// identity every other history row carries, so the live row and the reloaded
  /// one are the same message.
  static Map<String, dynamic> _stoppedReplyPayload(Message message) => {
    'content': message.content ?? '',
    ...MessageHistoryIdentity.wireFields(message),
    if (message.metadata?['run_id'] != null)
      'run_id': message.metadata!['run_id'],
    if (message.metadata?['model_step_id'] != null)
      'model_step_id': message.metadata!['model_step_id'],
    // The stored partial's own completion instant, so live equals the
    // reopened row exactly — never a fresh clock reading at publish time.
    'timestamp':
        WireInstant.normalizeOrNull(message.metadata?['completed_at']) ??
        WireInstant.encode(DateTime.now()),
  };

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

  static String wireName(String value) {
    return value.replaceAllMapped(
      RegExp(r'[A-Z]'),
      (match) => '_${match.group(0)!.toLowerCase()}',
    );
  }
}
