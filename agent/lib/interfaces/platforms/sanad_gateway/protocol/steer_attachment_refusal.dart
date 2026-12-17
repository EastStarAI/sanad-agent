import 'package:sanad_agent/interfaces/runtime/session_command_outcome_publisher.dart';

import '../translators/canonical_to_agent.dart';
import 'canonical_events.dart';

/// The one correlated typed refusal for an explicit attachment-bearing steer.
///
/// A steer can never own staged bytes, so both gateway ingresses reject that
/// shape before the command and turn translators: nothing is classified,
/// admitted, queued, or widened into a fresh turn, and a text-only steer still
/// falls through to its normal route. The payload comes from the same owner as
/// the runtime's `no_active_turn` rejection, so one code means one condition on
/// every transport.
CanonicalEvent? buildSteerAttachmentRefusal(
  Map<String, dynamic> data, {
  String? sessionId,
  String? requestId,
}) {
  if (!CanonicalToAgent.isAttachmentBearingSteer(data)) return null;
  final rawPayload = data['payload'];
  final payload = rawPayload is Map<String, dynamic>
      ? rawPayload
      : rawPayload is Map
      ? Map<String, dynamic>.from(rawPayload)
      : <String, dynamic>{};
  final payloadSessionId = payload['session_id']?.toString().trim();
  final resolvedSessionId = sessionId?.trim().isNotEmpty == true
      ? sessionId!.trim()
      : payloadSessionId?.isNotEmpty == true
      ? payloadSessionId!
      : 'default';
  final payloadRequestId = payload['request_id']?.toString().trim();
  final envelopeRequestId = data['request_id']?.toString().trim();
  final resolvedRequestId = requestId?.trim().isNotEmpty == true
      ? requestId!.trim()
      : payloadRequestId?.isNotEmpty == true
      ? payloadRequestId
      : envelopeRequestId;
  return CanonicalEvent(
    type: 'error',
    sessionId: resolvedSessionId,
    payload: SessionCommandOutcomePublisher.steerRefusalPayload(
      sessionId: resolvedSessionId,
      requestId: resolvedRequestId,
      code: 'steer_attachments_unsupported',
      message:
          'An explicit steer cannot carry attachments. Nothing was started, '
          'queued, or admitted; send the files as a new message instead.',
    ),
  );
}
