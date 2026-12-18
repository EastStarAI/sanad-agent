import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// Ends a composer acceptance wait when a daemon disposition proves no
/// canonical user message will arrive for the waiting draft.
class AcceptanceWaitRelease {
  AcceptanceWaitRelease._();

  static final UnifiedDeviceMapper _mapper = UnifiedDeviceMapper();

  static const Set<String> _commandRefusalCodes = {
    'duplicate_request',
    'request_id_conflict',
    'acceptance_evidence_expired',
    'history_repair_conflict',
  };

  /// End an acceptance wait when the daemon answers a retried send with a
  /// typed command-result disposition on the existing
  /// `session.message_classified` path. The command result never enters the
  /// conversation timeline or retained refusals; it only releases the matching
  /// draft wait so the user can edit or retry instead of waiting forever.
  static void releaseCommandRefusal({
    required ConversationCacheRepository? repository,
    required String deviceId,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> event,
  }) {
    if (repository == null) return;
    final code = payload['code']?.toString() ?? payload['outcome']?.toString();
    if (code == null || !_commandRefusalCodes.contains(code)) return;
    final sessionId = payload['session_id']?.toString() ?? event['session_id']?.toString();
    final requestId =
        payload['target_request_id']?.toString() ??
        payload['request_id']?.toString() ??
        event['request_id']?.toString();
    if (sessionId == null || sessionId.isEmpty || requestId == null || requestId.isEmpty) {
      return;
    }
    repository.releaseRefusedDraft(deviceId, sessionId, requestId);
  }

  /// End an acceptance wait whose send the daemon refused before accepting it.
  ///
  /// A turn can reach a terminal state without the daemon ever accepting (and
  /// persisting) the message: a typed refusal (`final_answer.error_code`) and a
  /// `blocked` runtime notice are the only such outcomes. Neither publishes the
  /// canonical `user_message` a draft waits for, so the wait ends here and the
  /// user's text stays editable for a retry. Identity comes from the mapped
  /// canonical event, the same wire→domain boundary the conversation store
  /// uses, so a refusal that names another request never releases this wait.
  static void releaseRefusedWait({
    required ConversationCacheRepository? repository,
    required String? eventName,
    required String deviceId,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> event,
  }) {
    if (repository == null) return;
    final canonical = _mapper.mapLiveEvent(event);
    final sessionId = canonical?.sessionId ?? payload['session_id'] as String? ?? event['session_id'] as String?;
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
    if (eventName != 'session.runtime_notice' || payload['status']?.toString() != 'blocked') {
      return;
    }
    final requestId = payload['request_id']?.toString() ?? event['request_id']?.toString();
    // An accepted turn can block while a newer send waits, so an unattributed
    // notice proves nothing about that wait and must leave it alone.
    if (requestId == null || requestId.isEmpty) return;
    repository.releaseRefusedDraft(deviceId, sessionId, requestId);
  }
}
