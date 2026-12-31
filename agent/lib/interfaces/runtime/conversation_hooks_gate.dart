import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';

import '../models/agent_turn_request.dart';
import 'session_input_classifier.dart';

/// The conversation-hooks admission gate (Task 720): which turns may carry
/// a settings document, and the refusals for turns that cannot start
/// directly. The document itself never rides stored metadata: local
/// admission takes it off the turn and writes the `conversation_hooks`
/// table, so provenance is the table, not a metadata key.

/// Whether [request] carries a settings document on the ingress key.
bool carriesConversationHooksRequest(AgentTurnRequest request) =>
    request.metadata.containsKey(conversationHooksMetadataKey);

/// Whether [platformId] is a delivery the Agent itself assigned to a local
/// surface (never a payload field).
bool isLocalHooksPlatform(String? platformId) =>
    platformId == 'local_gateway' || platformId == 'standalone_cli';

/// Whether a settings-bearing turn must be refused because its admission
/// disposition cannot start it directly (queued or steered): modelling the
/// document in a queue/steer retains it in some paths and loses it in
/// others, so it is refused before anything is queued or stored. Only a
/// local-platform turn can be admitted at all, so only it is refused here;
/// a forged copy on any other platform is stripped at admission and the
/// turn proceeds without hooks.
bool conversationHooksBlocked(
  SessionInputDisposition disposition,
  String? platformId,
  AgentTurnRequest request,
) =>
    isLocalHooksPlatform(platformId) &&
    (disposition == SessionInputDisposition.queue ||
        disposition == SessionInputDisposition.steer) &&
    carriesConversationHooksRequest(request);

/// Whether a settings-bearing turn must be refused because a manual
/// compaction owns the conversation: the turn would otherwise be consumed
/// as a steer under the compaction owner before the classifier decides.
bool conversationHooksBlockedByCompaction(
  Object? compactionOwner,
  String? platformId,
  AgentTurnRequest request,
) =>
    compactionOwner != null &&
    isLocalHooksPlatform(platformId) &&
    carriesConversationHooksRequest(request);

/// A scrubbed deep copy of one stored event-metadata envelope: the nested
/// `payload.session_metadata` copy loses the ingress hooks key, so a
/// queued work row never retains a settings document.
Map<String, dynamic> scrubConversationHooksFromEventMetadata(
  Map<String, dynamic> eventMetadata,
) {
  final payload = eventMetadata['payload'];
  if (payload is! Map) return eventMetadata;
  final sessionMetadata = payload['session_metadata'];
  if (sessionMetadata is! Map) return eventMetadata;
  return {
    ...eventMetadata,
    'payload': {
      ...payload,
      'session_metadata': Map<String, dynamic>.from(sessionMetadata)
        ..remove(conversationHooksMetadataKey),
    },
  };
}
