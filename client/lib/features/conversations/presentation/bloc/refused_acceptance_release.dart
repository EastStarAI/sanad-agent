import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// End an acceptance wait whose send the daemon refused before accepting it.
///
/// A turn can reach a terminal state without the daemon ever accepting (and
/// persisting) the message: a typed refusal (`final_answer.error_code`), a
/// `blocked` runtime notice, and a canonical `error` refusal (for example the
/// replacement settlement rolling back on a storage failure) are the only
/// such outcomes. None publishes the canonical `user_message` a draft waits
/// for, so the wait ends here and the user's text stays editable for a retry.
/// Identity comes from the mapped canonical event or the refusal payload, the
/// same wire→domain boundary the conversation store uses, so a refusal that
/// names another request never releases this wait.
void releaseRefusedAcceptanceWait({
  required ConversationCacheRepository? repository,
  required DeviceEventMapper mapper,
  required String? eventName,
  required String deviceId,
  required Map<String, dynamic> payload,
  required Map<String, dynamic> event,
}) {
  if (repository == null) return;
  final canonical = mapper.mapLiveEvent(event);
  final sessionId =
      canonical?.sessionId ??
      payload['session_id'] as String? ??
      event['session_id'] as String?;
  if (sessionId == null) return;
  final refusedAnswer =
      canonical != null &&
      canonical.kind == EventKind.finalAnswer &&
      canonical.metadata?['error_code']?.toString().isNotEmpty == true;
  if (refusedAnswer) {
    final requestId = canonical.requestId;
    repository.releaseRefusedDraft(
      deviceId,
      sessionId,
      requestId,
      // An older agent refuses the turn without naming the request it
      // answers. The composer admits one acceptance wait per session, so a
      // typed refusal without identity can only concern that wait.
      sessionScoped: requestId == null,
    );
    return;
  }
  if (canonical?.kind == EventKind.error) {
    final requestId =
        payload['request_id']?.toString() ?? event['request_id']?.toString();
    // The refusal names the send it refused; an unattributed error proves
    // nothing about this wait.
    if (requestId == null || requestId.isEmpty) return;
    repository.releaseRefusedDraft(deviceId, sessionId, requestId);
    return;
  }
  if (eventName != 'session.runtime_notice' ||
      payload['status']?.toString() != 'blocked') {
    return;
  }
  final requestId =
      payload['request_id']?.toString() ?? event['request_id']?.toString();
  // An accepted turn can block while a newer send waits, so an unattributed
  // notice proves nothing about that wait and must leave it alone.
  if (requestId == null || requestId.isEmpty) return;
  repository.releaseRefusedDraft(deviceId, sessionId, requestId);
}
