import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';

import 'support/agent_event_envelope.dart';

/// Owns `session.pending_steer_send_now`: validates the thin intent payload and
/// delegates the atomic interruption/promotion to the runtime owner.
///
/// The runtime entry point publishes the authoritative result (and every
/// ordered event before it), so this handler never emits a second result on the
/// success path. It emits only the validation/unsupported rejections it owns
/// before calling the runtime, and it never reads text, attachments, stop,
/// draft-recovery, or resend fields.
class SessionPendingSteerSendNowCommandHandler {
  final SessionRunOrchestrator? _orchestrator;

  SessionPendingSteerSendNowCommandHandler({
    SessionRunOrchestrator? orchestrator,
  }) : _orchestrator = orchestrator;

  Future<void> handle(
    CanonicalEvent event,
    Future<void> Function(Map<String, dynamic> envelope) emitEnvelope,
  ) async {
    final payload = event.payload;
    final sessionId = _nonEmpty(
      event.sessionId ?? payload['session_id']?.toString(),
    );
    final requestId = _nonEmpty(payload['request_id']?.toString());
    final messageId = _nonEmpty(payload['message_id']?.toString());
    if (sessionId == null || requestId == null || messageId == null) {
      await emitEnvelope(
        _errorEnvelope(
          sessionId: sessionId,
          requestId: requestId,
          messageId: messageId,
          code: 'invalid_request',
          message:
              'session.pending_steer_send_now requires non-empty request_id, '
              'session_id, and message_id.',
        ),
      );
      return;
    }
    final orchestrator = _orchestrator;
    if (orchestrator == null) {
      await emitEnvelope(
        _errorEnvelope(
          sessionId: sessionId,
          requestId: requestId,
          messageId: messageId,
          code: 'pending_steer_unsupported',
          message:
              'This agent runtime does not support pending-steer send-now.',
        ),
      );
      return;
    }
    await orchestrator.sendPendingSteerNow(
      sessionId: sessionId,
      messageId: messageId,
      requestId: requestId,
    );
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static Map<String, dynamic> _errorEnvelope({
    required String? sessionId,
    required String? requestId,
    required String? messageId,
    required String code,
    required String message,
  }) {
    return buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionPendingSteerSendNowResult,
        sessionId: sessionId,
        payload: {
          'request_id': ?requestId,
          'session_id': ?sessionId,
          'target_message_id': messageId ?? '',
          'outcome': 'error',
          'stopped_tool_call_ids': const <String>[],
          'promoted': const <Map<String, dynamic>>[],
          'error': {'code': code, 'message': message},
        },
      ),
    );
  }
}
