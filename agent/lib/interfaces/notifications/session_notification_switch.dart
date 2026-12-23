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

/// Turn metadata key marking a turn sent by `sanad run`.
///
/// Only the creation of a session reads it: a run that starts a conversation
/// seeds the switch off, while a run that continues one changes nothing. It is
/// never persisted as session metadata.
const String runCommandTurnMetadataKey = 'run_command';

/// Whether [metadata] allows Agent notifications for the conversation.
bool sessionNotificationsEnabled(Map<String, dynamic>? metadata) =>
    metadata?[notificationsEnabledMetadataKey] != false;
