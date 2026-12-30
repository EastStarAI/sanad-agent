/// The per-conversation notification switch.
///
/// It is one boolean in the session metadata, so it needs no schema, request,
/// or event of its own: `update_session_preferences` writes it and
/// `session_updated` projects it. Absent means on, so every conversation that
/// never chose stays notifiable, and the switch can only silence: the ask card,
/// the attention mark, and the per-device declaration above it are unchanged.
library;

import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';

export 'package:sanad_agent/engine/runtime/work_notification_attribution.dart'
    show
        isBackgroundWakeRequestId,
        isRunCommandTurnMetadata,
        runCommandMarkerInEventMetadata,
        runCommandTurnMetadataKey,
        workNotificationAttributionMetadataKey;

/// Session metadata key holding the switch.
const String notificationsEnabledMetadataKey = 'notifications_enabled';

/// Whether a turn carrying [turnMetadata] may move tool calls to the background.
bool turnAllowsBackgroundTools(Map<String, dynamic>? turnMetadata) =>
    turnMetadata?[runCommandTurnMetadataKey] != true;

/// Whether [metadata] allows Agent notifications for the conversation.
bool sessionNotificationsEnabled(Map<String, dynamic>? metadata) =>
    metadata?[notificationsEnabledMetadataKey] != false;
