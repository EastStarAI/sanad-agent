import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../engine/runtime/steer_coordinator.dart';
import '../../evolution/attachments/attachment_store.dart';
import '../../evolution/attachments/steer_attachment_claim.dart';
import '../../evolution/db/agent_state_database.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/session_history_revision_repository.dart';
import '../../evolution/models/pending_steer_record.dart';
import '../../evolution/session_manager.dart';

/// Commits delivered steer history, attachment claims, and pending-steer
/// completion in one state transaction.
///
/// The owner is addressed by its primitive identity so this routine never
/// depends on the executor's active-run type. Attachment storage is resolved
/// only when a placement actually carries admitted ids, so a text-only steer
/// delivery cannot fail on an embedding that never registered the store.
PendingSteerDeliveryCommit commitSteerDelivery({
  required String sessionId,
  required String runId,
  required int generation,
  required List<Message> history,
  required List<PendingSteerPlacement> placements,
}) {
  final state = getIt<AgentStateDatabase>();
  final persistedState = getIt<PersistedRuntimeStateRepository>();
  final sessionManager = getIt<SessionManager>();
  return state.transaction((transaction) {
    final persisted = sessionManager.saveSessionHistoryInTransaction(
      sessionId,
      history,
      transaction,
    );
    final historyRevision = SessionHistoryRevisionRepository(state)
        .readInTransaction(transaction, sessionId)
        ?.value;
    if (historyRevision == null) {
      throw StateError('Session history revision is missing after steer commit.');
    }
    final records = <PendingSteerRecord>[];
    for (final placement in placements) {
      final requestId = placement.steer.requestId;
      final attachmentIds = placement.steer.attachmentIds;
      final placementIndex = placement.anchorIndex;
      if (requestId == null ||
          placementIndex < 0 ||
          placementIndex >= persisted.length) {
        if (attachmentIds.isNotEmpty) {
          throw const SteerAttachmentClaimException('placement');
        }
        continue;
      }
      final deliveredAt = persisted[placementIndex];
      final isSteerRow = MessageHistoryIdentity.isSteer(deliveredAt);
      if (attachmentIds.isNotEmpty) {
        requireSteerAttachmentRow(
          deliveredAt,
          requestId: requestId,
          expectedIds: attachmentIds,
        );
        final store = getIt.isRegistered<AttachmentStore>()
            ? getIt<AttachmentStore>()
            : null;
        if (store == null) {
          throw const SteerAttachmentClaimException('store_unavailable');
        }
        store.claimAdmissionRows(
          transaction,
          sessionId: sessionId,
          admissionId: requestId,
          attachmentIds: attachmentIds,
          messageId: MessageHistoryIdentity.read(deliveredAt).messageId,
        );
      }
      final deliveredIdentity = isSteerRow
          ? MessageHistoryIdentity.read(deliveredAt)
          : _embeddedSteerIdentity(deliveredAt, requestId);
      if (deliveredIdentity == null || deliveredIdentity.messageId.isEmpty) {
        throw StateError('Persisted steer identity is missing after commit.');
      }
      final anchorIndex = isSteerRow ? placementIndex - 1 : placementIndex;
      final anchor = anchorIndex >= 0 ? persisted[anchorIndex] : null;
      final anchorIdentity = anchor == null
          ? null
          : MessageHistoryIdentity.read(anchor);
      final record = persistedState.pendingInputs.markDelivered(
        sessionId: sessionId,
        requestId: requestId,
        runId: runId,
        generation: generation,
        messageId: deliveredIdentity.messageId,
        turnId: deliveredIdentity.turnId,
        anchorMessageId: anchorIdentity?.messageId,
        anchorToolCallId:
            anchor?.toolCallId ??
            anchor?.metadata?['tool_call_id']?.toString(),
        historyRevision: historyRevision,
        transaction: transaction,
      );
      if (record == null) {
        throw StateError(
          'Pending steer owner changed during delivery commit.',
        );
      }
      records.add(record);
    }
    return PendingSteerDeliveryCommit(history: persisted, records: records);
  });
}

MessageHistoryIdentity? _embeddedSteerIdentity(
  Message anchor,
  String requestId,
) {
  final raw = anchor.metadata?['steer_messages'];
  if (raw is! List) return null;
  for (final item in raw) {
    if (item is! Map || item['request_id']?.toString() != requestId) continue;
    return MessageHistoryIdentity.read(
      Message(
        role: MessageRole.user,
        content: item['text']?.toString(),
        metadata: Map<String, dynamic>.from(item),
      ),
    );
  }
  return null;
}
