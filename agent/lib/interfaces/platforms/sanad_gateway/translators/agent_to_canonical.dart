import '../../../../core/models/view_image_media_metadata.dart';
import '../../../../core/models/message.dart';
import '../../../../core/models/persisted_tool_media.dart';
import '../../../../core/models/user_attachment.dart';
import '../../../../evolution/db/message_history_identity.dart';
import '../../../models/gateway_event.dart';
import '../../../wire_instant.dart';
import '../protocol/canonical_events.dart';
import '../protocol/failed_turn_event_projection.dart';

/// Translates Sanad Agent GatewayResponses to Canonical Protocol events.
class AgentToCanonical {
  /// Translates one gateway response: a canonical event the response already
  /// carries in metadata wins, and anything else falls back to [translate].
  static CanonicalEvent translateResponse(GatewayResponse response) {
    final metadata = response.message.metadata;
    final canonicalEventType = metadata?['canonical_event_type'] as String?;
    final rawCanonicalPayload = metadata?['canonical_payload'];
    final canonicalPayload = rawCanonicalPayload is Map<String, dynamic>
        ? rawCanonicalPayload
        : rawCanonicalPayload is Map
        ? Map<String, dynamic>.from(rawCanonicalPayload)
        : null;
    if (canonicalEventType != null && canonicalPayload != null) {
      return CanonicalEvent(
        type: canonicalEventType,
        sessionId: response.sessionId,
        runId: response.runId,
        payload: {
          ...canonicalPayload,
          if (response.turnId != null &&
              !canonicalPayload.containsKey('turn_id'))
            'turn_id': response.turnId,
        },
        eventId: response.eventId,
        delivery: response.delivery,
      );
    }
    return translate(response);
  }

  static CanonicalEvent translate(GatewayResponse response) {
    final String type;
    final Map<String, dynamic> payload;

    if (response.isSessionCreated) {
      type = 'session_created';
      payload = {
        'id': response.sessionId,
        'session_id': response.sessionId,
        'title': response.message.content ?? 'New Chat',
        'created_at': WireInstant.encode(DateTime.now()),
        'updated_at': WireInstant.encode(DateTime.now()),
        ...?response.sessionPayload,
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        if (response.runId != null) 'request_id': response.runId,
      };
    } else if (response.isSessionUpdated) {
      type = 'session_updated';
      payload = {
        'id': response.sessionId,
        'session_id': response.sessionId,
        'title': response.message.content ?? '',
        'updated_at': WireInstant.encode(DateTime.now()),
        ...?response.sessionPayload,
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
      };
    } else if (response.message.role == MessageRole.user) {
      type = 'user_message';
      final metadata = WireInstant.normalizeMetadata(
        response.message.metadata,
      );
      payload = {
        'id': 'msg_${DateTime.now().millisecondsSinceEpoch}',
        'content': response.message.content ?? '',
        if (response.message.attachments.isNotEmpty)
          'attachments': UserAttachmentPolicy.publicProjection(
            response.message.attachments,
          ),
        'status': 'done',
        'timestamp':
            metadata?['received_at'] ?? WireInstant.encode(DateTime.now()),
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        'metadata': ?metadata,
        if (metadata?['request_id'] != null)
          'request_id': metadata?['request_id'],
        if (metadata?['history_revision'] != null)
          'history_revision': metadata?['history_revision'],
        ...MessageHistoryIdentity.wireFields(response.message),
      };
    } else if (response.isToolUse) {
      type = 'tool_use';
      payload = {
        'tool': response.toolName,
        'input': response.message.content,
        'status': 'running',
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        if (response.modelStepId != null) 'model_step_id': response.modelStepId,
        if (response.toolCallId != null) 'tool_call_id': response.toolCallId,
        if (response.contextUsage != null)
          'context_usage': response.contextUsage,
        if (response.message.metadata?['started_at'] != null)
          'started_at': WireInstant.normalizeOrNull(
            response.message.metadata!['started_at'],
          ),
        if (response.message.metadata?['workspace_relative_path'] != null)
          'workspace_relative_path':
              response.message.metadata!['workspace_relative_path'],
        // Additive start-event permission: false withholds the move control.
        if (response.message.metadata?['background_move'] == false)
          'background_move': false,
      };
    } else if (response.isToolResult) {
      type = 'tool_result';
      final terminalMetadata = response.message.metadata;
      final media =
          ViewImageMediaProjection.project(
            sessionId: response.sessionId,
            toolName: response.toolName,
            toolCallId: response.toolCallId,
            result: response.message.toolResult,
            persisted: PersistedToolImageMedia.readFromMetadata(
              terminalMetadata,
            ),
          ) ??
          (ViewImageMediaMetadata.isMediaTool(response.toolName) &&
                  !response.isToolError &&
                  !response.isToolCancelled
              ? ViewImageMediaMetadata.fromPublicJson(
                  terminalMetadata?['media'],
                )
              : null);
      payload = {
        'tool': response.toolName,
        'output': response.message.content,
        'isError': response.isToolError,
        // Typed outcome (for example permission_denied: the tool never ran).
        'errorCode': ?(response.message.toolResult?.errorCodeWire ??
            terminalMetadata?['error_code']?.toString()),
        // User-facing failure text when the result text also carries
        // model-directed instructions. Additive; older readers ignore it.
        if ((response.message.toolResult?.displayError ??
                terminalMetadata?['display_error'])
            case final String displayError when displayError.isNotEmpty)
          'displayError': displayError,
        'status': response.isToolCancelled
            ? 'cancelled'
            : (response.isToolError ? 'error' : 'done'),
        if (media != null) 'media': media.toPublicJson(),
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        if (response.modelStepId != null) 'model_step_id': response.modelStepId,
        if (response.toolCallId != null) 'tool_call_id': response.toolCallId,
        if (terminalMetadata?['generation'] != null)
          'generation': terminalMetadata!['generation'],
        if (terminalMetadata?['revision'] != null)
          'revision': terminalMetadata!['revision'],
        if (terminalMetadata?['reason'] != null)
          'reason': terminalMetadata!['reason'],
        if (terminalMetadata?['started_at'] != null)
          'started_at': WireInstant.normalizeOrNull(
            terminalMetadata!['started_at'],
          ),
        if (terminalMetadata?['terminal_at'] != null)
          'terminal_at': WireInstant.normalizeOrNull(
            terminalMetadata!['terminal_at'],
          ),
        if (terminalMetadata?['runtime_ms'] != null)
          'runtime_ms': terminalMetadata!['runtime_ms'],
        if (terminalMetadata?['cleanup_outcome'] != null)
          'cleanup_outcome': terminalMetadata!['cleanup_outcome'],
        // Additive background state of a call that moved out of the turn. It
        // sits inside the open payload map: an older reader ignores the key and
        // no event type or status value changes.
        if (terminalMetadata?['background'] is Map)
          'background': terminalMetadata!['background'],
      };
    } else if (MessageHistoryIdentity.isDisplayOnlyFailedTurn(
      response.message,
    )) {
      type = CanonicalEventTypes.failedTurn;
      final identity = MessageHistoryIdentity.read(response.message);
      payload = FailedTurnEventProjection.payload(
        message: response.message,
        id: identity.messageId.isNotEmpty
            ? identity.messageId
            : 'failed_turn_${DateTime.now().millisecondsSinceEpoch}',
        requestId: response.requestId,
        runId: response.runId,
        turnId: response.turnId,
      );
    } else if (response.isComplete) {
      type = CanonicalEventTypes.finalAnswer;
      payload = {
        'id': 'msg_${DateTime.now().millisecondsSinceEpoch}',
        'content': response.message.content,
        'status': 'done',
        // Prefer the reply's stored completion instant so the live footer
        // and the reopened-history footer show the same minute. A
        // received_at here would be the user's send time from request
        // metadata, never the reply's own time.
        'timestamp':
            WireInstant.normalizeOrNull(
              response.message.metadata?['completed_at'],
            ) ??
            WireInstant.encode(DateTime.now()),
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        if (response.modelStepId != null) 'model_step_id': response.modelStepId,
        if (response.model != null) 'model': response.model,
        if (response.modelDisplay != null)
          'model_display': response.modelDisplay,
        if (response.provider != null) 'provider': response.provider,
        if (response.usage != null) 'usage': response.usage,
        if (response.contextUsage != null)
          'context_usage': response.contextUsage,
        if (response.runtimeMs != null) 'runtime_ms': response.runtimeMs,
        if (response.contextTokens != null)
          'context_tokens': response.contextTokens,
        // A terminal answer that no provider call completed keeps the identity
        // of the request it answers, so a waiting client releases exactly that
        // send instead of any other turn on the session.
        if (response.requestId != null) 'request_id': response.requestId,
        // A typed pre-dispatch rejection (no provider call) keeps its code so
        // a consumer never reads the rejection text as a completed turn.
        if (response.message.metadata?['error_code'] is String)
          'error_code': response.message.metadata!['error_code'],
        ...MessageHistoryIdentity.wireFields(response.message),
      };
    } else {
      // Distinguish reasoning content from intermediate thought text.
      // When the adapter populated [Message.reasoning], the stream carries
      // provider chain-of-thought tokens that must be rendered separately
      // from the final answer in the UI. The field's presence decides the
      // surface, never its visible weight: a whitespace-only reasoning chunk
      // (a newline inside a reasoning chain) was already numbered on the
      // reasoning key, so classifying it as ordinary text would both drop the
      // chunk and desynchronize the key from the event it belongs to.
      final isReasoning = response.message.reasoning != null;
      type = isReasoning
          ? CanonicalEventTypes.reasoningStream
          : CanonicalEventTypes.thoughtStream;
      payload = {
        'content': isReasoning
            ? response.message.reasoning
            : response.message.thought ?? response.message.content,
        'status': 'running',
        // Run-owned ordinal of this delta within its stream key. Additive and
        // optional: a consumer that does not know it keeps arrival order, and a
        // producer that does not send it stays a valid legacy producer.
        'stream_seq': ?response.streamSeq,
        if (response.runId != null) 'run_id': response.runId,
        if (response.turnId != null) 'turn_id': response.turnId,
        if (response.modelStepId != null) 'model_step_id': response.modelStepId,
      };
    }

    return CanonicalEvent(
      type: type,
      payload: payload,
      sessionId: response.sessionId,
      runId: response.runId,
      eventId: response.eventId,
      delivery: response.delivery,
    );
  }
}
