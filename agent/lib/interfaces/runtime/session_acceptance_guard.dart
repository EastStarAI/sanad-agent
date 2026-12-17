import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/root_acceptance_evidence.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/session_command_outcome_publisher.dart';

/// Classifies a raw send against durable acceptance evidence before the
/// orchestrator admits new work, and disposes duplicate, conflict or expired
/// requests through the existing request-correlated typed refusal path.
class SessionAcceptanceGuard {
  const SessionAcceptanceGuard();

  /// Replay admissions commit their replacement root with evidence before
  /// dispatch; the dispatched event executes that accepted root instead of
  /// being reclassified as a duplicate raw send.
  static bool isReplayDispatch(AgentTurnRequest turnRequest) =>
      turnRequest.metadata['turn_replay_action'] != null &&
      turnRequest.metadata['replayed_request_id'] != null;

  bool disposeIfNeeded(
    GatewayEvent event,
    AgentTurnRequest turnRequest,
    PersistedRuntimeStateRepository? persistedState,
    SessionCommandOutcomePublisher outcomePublisher,
  ) {
    if ((event.type != 'message' && event.type != 'think') ||
        turnRequest.metadata['root_precommitted'] == true ||
        isReplayDispatch(turnRequest)) {
      return false;
    }
    final requestId = turnRequest.requestId;
    if (requestId == null || requestId.isEmpty || persistedState == null) {
      return false;
    }
    final rawAttachmentIds = turnRequest.metadata['attachment_ids'];
    final attachmentIds = rawAttachmentIds is List
        ? rawAttachmentIds.whereType<String>().toList(growable: false)
        : const <String>[];
    final digest = RootAcceptanceEvidence.digestFor(
      content: event.message.content ?? '',
      attachmentIds: attachmentIds,
    );
    final classification = const RootAcceptanceStore().classify(
      db: persistedState.state.db,
      sessionId: event.sessionId,
      requestId: requestId,
      incomingDigest: digest,
    );
    if (classification.isAcceptedNew) return false;
    final code = classification.code;
    if (code == null) return false;
    outcomePublisher.acceptanceDisposition(
      sessionId: event.sessionId,
      requestId: requestId,
      code: code,
      targetMessageId: classification.existingMessageId,
      targetTurnId: classification.turnId,
    );
    return true;
  }
}
