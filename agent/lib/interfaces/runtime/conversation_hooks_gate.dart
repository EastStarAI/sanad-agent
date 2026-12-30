import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';

import '../models/agent_turn_request.dart';
import 'session_input_classifier.dart';

/// The one owner of the conversation-hooks ingress gate (Task 720): which
/// turn metadata may carry a hooks document, and how the document is kept
/// out of every stored or projected shape. Provenance is the storage key —
/// only local admission writes [admittedConversationHooksMetadataKey], so
/// scrubbing both keys everywhere else means a value planted by any generic
/// metadata write (including a pre-upgrade row under the legacy key) can
/// never be read back as hooks.

/// Whether [request] carries a settings document on either key. Used to
/// refuse a settings-bearing turn that cannot start directly instead of
/// queueing its document.
bool carriesConversationHooksRequest(AgentTurnRequest request) =>
    request.metadata.containsKey(conversationHooksMetadataKey) ||
    request.metadata.containsKey(admittedConversationHooksMetadataKey);

/// Whether a settings-bearing turn must be refused because its admission
/// disposition cannot start it directly (queued or steered): modelling the
/// document in a queue/steer retains it in some paths and loses it in
/// others, so it is refused before anything is queued or stored.
bool conversationHooksBlocked(
  SessionInputDisposition disposition,
  AgentTurnRequest request,
) =>
    (disposition == SessionInputDisposition.queue ||
        disposition == SessionInputDisposition.steer) &&
    carriesConversationHooksRequest(request);

/// A copy of [metadata] with both hooks keys removed.
Map<String, dynamic> scrubConversationHooksMetadata(
  Map<String, dynamic> metadata,
) => Map<String, dynamic>.from(metadata)
  ..remove(conversationHooksMetadataKey)
  ..remove(admittedConversationHooksMetadataKey);

/// A scrubbed deep copy of one stored event-metadata envelope: the top-level
/// keys and the nested `payload.session_metadata` copy both lose the hooks
/// keys, so a queued or restored work row never retains the document.
Map<String, dynamic> scrubConversationHooksFromEventMetadata(
  Map<String, dynamic> eventMetadata,
) {
  final scrubbed = scrubConversationHooksMetadata(eventMetadata);
  final payload = scrubbed['payload'];
  if (payload is Map<String, dynamic>) {
    final sessionMetadata = payload['session_metadata'];
    if (sessionMetadata is Map<String, dynamic>) {
      scrubbed['payload'] = {
        ...payload,
        'session_metadata': scrubConversationHooksMetadata(sessionMetadata),
      };
    }
  } else if (payload is Map) {
    final sessionMetadata = payload['session_metadata'];
    if (sessionMetadata is Map) {
      scrubbed['payload'] = {
        ...payload,
        'session_metadata': scrubConversationHooksMetadata(
          sessionMetadata.cast<String, dynamic>(),
        ),
      };
    }
  }
  return scrubbed;
}
