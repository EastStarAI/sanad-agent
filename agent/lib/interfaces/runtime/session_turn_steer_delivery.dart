import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/steer_coordinator.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/attachments/steer_attachment_claim.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

/// Commits delivered pending steers against the persisted history snapshot.
///
/// Plan 566 delivers every new steer as a separate root user row whose
/// metadata carries the request id; legacy rows (`input_kind: steer` or
/// embedded `steer_messages`) remain readable and keep their historical
/// anchor shape.
PendingSteerDeliveryCommit commitPendingSteerDeliveryInTransaction({
  required AgentStateDatabase state,
  required PersistedRuntimeStateRepository persistedState,
  required SessionManager sessionManager,
  required String sessionId,
  required String runId,
  required int generation,
  required List<Message> history,
  required List<PendingSteerPlacement> placements,
  AttachmentStore? attachmentStore,
}) {
  return state.transaction((transaction) {
    final persisted = sessionManager.saveSessionHistoryInTransaction(
      sessionId,
      history,
      transaction,
    );
    final historyRevision = SessionHistoryRevisionRepository(
      state,
    ).readInTransaction(transaction, sessionId)?.value;
    if (historyRevision == null) {
      throw StateError(
        'Session history revision is missing after steer commit.',
      );
    }
    final committedHistory = List<Message>.of(persisted);
    final records = <PendingSteerRecord>[];
    for (final placement in placements) {
      final requestId = placement.steer.requestId;
      if (requestId == null ||
          placement.anchorIndex < 0 ||
          placement.anchorIndex >= persisted.length) {
        continue;
      }
      final deliveredAt = persisted[placement.anchorIndex];
      final isLegacySteerRow = MessageHistoryIdentity.isSteer(deliveredAt);
      final isRootRow = MessageHistoryIdentity.isRootUser(deliveredAt);
      final MessageHistoryIdentity? deliveredIdentity;
      if (isLegacySteerRow) {
        deliveredIdentity = MessageHistoryIdentity.read(deliveredAt);
      } else if (isRootRow) {
        deliveredIdentity = MessageHistoryIdentity.read(deliveredAt);
      } else {
        deliveredIdentity = _embeddedSteerIdentity(deliveredAt, requestId);
      }
      if (deliveredIdentity == null || deliveredIdentity.messageId.isEmpty) {
        throw StateError('Persisted steer identity is missing after commit.');
      }
      if (isRootRow) {
        final durablePending = persistedState.pendingInputs.find(
          sessionId,
          requestId,
          transaction: transaction,
        );
        if (durablePending == null ||
            durablePending.runId != runId ||
            durablePending.generation != generation) {
          throw StateError(
            'Pending steer admission is missing or owned elsewhere at commit.',
          );
        }
        final expectedAttachmentIds = durablePending.attachmentIds;
        if (expectedAttachmentIds.isNotEmpty || deliveredAt.attachments.isNotEmpty) {
          requireRootSteerAttachmentRow(
            deliveredAt,
            requestId: requestId,
            expectedIds: expectedAttachmentIds,
          );
          if (expectedAttachmentIds.isNotEmpty) {
            final store = attachmentStore;
            if (store == null) {
              throw const SteerAttachmentClaimException('store_unavailable');
            }
            store.claimAdmissionRows(
              transaction,
              sessionId: sessionId,
              admissionId: requestId,
              attachmentIds: expectedAttachmentIds,
              messageId: deliveredIdentity.messageId,
            );
          }
        }
      }
      final anchorIndex = isLegacySteerRow || isRootRow
          ? placement.anchorIndex - 1
          : placement.anchorIndex;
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
        deliveryMode: isRootRow ? 'user_row' : null,
        transaction: transaction,
      );
      if (record == null) {
        throw StateError('Pending steer owner changed during delivery commit.');
      }
      if (isRootRow && placement.anchorIndex < committedHistory.length) {
        final rowWithRevision = committedHistory[placement.anchorIndex].copyWith(
          metadata: {
            ...?committedHistory[placement.anchorIndex].metadata,
            'history_revision': historyRevision,
          },
        );
        MessageHistoryIdentity.persist(transaction.db, sessionId, rowWithRevision);
        committedHistory[placement.anchorIndex] = rowWithRevision;
      }
      records.add(record);
    }
    return PendingSteerDeliveryCommit(
      history: committedHistory,
      records: records,
    );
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
