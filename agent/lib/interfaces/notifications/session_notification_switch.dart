/// The per-conversation notification switch.
///
/// It is one boolean in the session metadata, so it needs no schema, request,
/// or event of its own: `update_session_preferences` writes it and
/// `session_updated` projects it. Absent means on, so every conversation that
/// never chose stays notifiable, and the switch can only silence: the ask card,
/// the attention mark, and the per-device declaration above it are unchanged.
library;

/// Session metadata key holding the switch.
const String notificationsEnabledMetadataKey = 'notifications_enabled';

/// Turn metadata key marking a delegated turn sent by `sanad run`.
///
/// Session creation reads it to seed notifications off (continuing an existing
/// conversation changes nothing), and tool preparation reads it to keep every
/// call in the foreground for that turn. It is never persisted as session
/// metadata.
const String runCommandTurnMetadataKey = 'run_command';

/// Whether a turn carrying [turnMetadata] may move tool calls to the background.
bool turnAllowsBackgroundTools(Map<String, dynamic>? turnMetadata) =>
    turnMetadata?[runCommandTurnMetadataKey] != true;

/// Whether durable event metadata records a delegated `sanad run` turn.
///
/// The marker rides at the top level for an in-process event and inside the
/// canonical `payload.session_metadata` after a restart.
bool runCommandMarkerInEventMetadata(Map<dynamic, dynamic>? eventMetadata) {
  if (eventMetadata == null) return false;
  if (eventMetadata[runCommandTurnMetadataKey] == true) return true;
  final payload = eventMetadata['payload'];
  if (payload is! Map) return false;
  final sessionMetadata = payload['session_metadata'];
  return sessionMetadata is Map &&
      sessionMetadata[runCommandTurnMetadataKey] == true;
}

/// Whether [metadata] allows Agent notifications for the conversation.
bool sessionNotificationsEnabled(Map<String, dynamic>? metadata) =>
    metadata?[notificationsEnabledMetadataKey] != false;
