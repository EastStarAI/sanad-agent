import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';

/// Files of one recovery this Client applied to its own draft, handed to the
/// composer owner so they return beside the recovered text of [sessionId].
class RecoveredDraftAttachments {
  const RecoveredDraftAttachments({
    required this.agentId,
    required this.sessionId,
    required this.capability,
    required this.attachments,
  });

  final String agentId;
  final String sessionId;

  /// The Agent capability the composer admits attachments under.
  final Capability capability;
  final List<RecoveredAttachment> attachments;
}
