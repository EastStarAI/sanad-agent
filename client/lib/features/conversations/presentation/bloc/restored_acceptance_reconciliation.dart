import 'dart:async';

import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';

import 'conversation_input_state.dart';

/// Ends an acceptance wait the daemon's state proves is over.
///
/// A send's draft keeps `pendingRequestId` until the canonical acceptance
/// arrives, so a Client restart restores the wait from disk. The daemon's live
/// state then lists every request it still holds - accepted rows, queued rows,
/// pending-steer projections, the owner snapshot and its notice - so a pending
/// request that is none of them was refused while the Client was away and its
/// wait ends here. An accepted row clears the draft the same way the live
/// acceptance would; anything still live keeps waiting.
void reconcileRestoredAcceptance({
  required ConversationCacheRepository? draftRepository,
  required String deviceId,
  required String sessionId,
  required List<CanonicalEvent> messages,
  required List<CanonicalEvent> queuedMessages,
  required SessionAttentionState? attention,
}) {
  final pendingRequestId =
      draftRepository?.sessionDraft(deviceId, sessionId)?.pendingRequestId;
  if (draftRepository == null ||
      pendingRequestId == null ||
      pendingRequestId.isEmpty) {
    return;
  }
  final accepted = messages.any(
    (event) =>
        event.kind == EventKind.userMessage &&
        event.requestId == pendingRequestId &&
        event.metadata?['pending_steer_state'] == null,
  );
  if (accepted) {
    draftRepository.applyUserMessageAccepted(
      deviceId,
      sessionId,
      requestId: pendingRequestId,
    );
    return;
  }
  final liveRequestIds = <String?>{
    attention?.executionSnapshot.requestId,
    attention?.runtimeNotice?.requestId,
    attention?.pendingSuspendedRequest?.requestId,
    for (final queued in queuedMessages) queued.requestId,
    for (final event in messages)
      if (event.metadata?['pending_steer_state'] != null) event.requestId,
  };
  if (liveRequestIds.contains(pendingRequestId)) return;
  draftRepository.releaseRefusedDraft(deviceId, sessionId, pendingRequestId);
}

/// Reconciles the restored acceptance of the open conversation on every
/// settled composer state.
///
/// The composer mirrors the daemon's messages, queued messages and attention
/// for the active session; once one of those is present for [sessionId] the
/// state is no longer a blank pre-history view and [reconcileRestoredAcceptance]
/// can judge the persisted wait. The call is idempotent: after the first
/// release the draft has no pending request and later states are no-ops.
StreamSubscription<ConversationInputState>
subscribeToRestoredAcceptanceReconciliation({
  required Stream<ConversationInputState> states,
  required ConversationCacheRepository? draftRepository,
  required String? Function() deviceId,
  required String? Function() sessionId,
  required List<CanonicalEvent> Function() messages,
}) {
  return states.listen((state) {
    final device = deviceId();
    final session = sessionId();
    if (device == null || session == null || session.isEmpty) return;
    if (state.activeSessionId != session) return;
    final currentMessages = messages();
    if (state.attentionState == null && currentMessages.isEmpty) return;
    reconcileRestoredAcceptance(
      draftRepository: draftRepository,
      deviceId: device,
      sessionId: session,
      messages: currentMessages,
      queuedMessages: state.queuedMessages,
      attention: state.attentionState,
    );
  });
}
