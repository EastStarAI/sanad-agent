import '../../attachments/attachment_store.dart';
import '../../attachments/recovery_attachments.dart';
import '../../models/pending_steer_record.dart';
import '../../models/session_execution_snapshot.dart';
import '../../models/stop_recovery_outcome.dart';
import '../agent_state_database.dart';
import '../persisted_runtime_state_repository.dart';
import 'pending_input_repository.dart';
import 'session_work_item_repository.dart';

/// Result of atomically cancelling one pending steer and, when requested and
/// actually cancelled, durably capturing its text as draft recovery.
class PendingSteerDeleteCapture {
  final PendingSteerMutation<PendingSteerCancelOutcome> mutation;
  final StopRecoveryOutcome? recoveryOutcome;

  const PendingSteerDeleteCapture({
    required this.mutation,
    required this.recoveryOutcome,
  });
}

/// Atomic owner of Stop draft-recovery capture.
///
/// One transaction recovers genuinely pending steers, classifies recoverable
/// draft items, cancels every queued work item, recomputes the execution
/// snapshot, and persists the durable outcome.
///
/// Recoverable items are genuinely pending steers in receipt order followed by
/// ordinary queued work in FIFO order. Already-promoted batch work is never a
/// draft item because its user rows are durable history delivered before
/// dispatch; it is still cancelled (which releases its precommitted root
/// markers), and its rows remain ordinary historical context.
class StopDraftRecoveryCapture {
  final AgentStateDatabase _state;
  final SessionWorkItemRepository _workItems;
  final PendingInputRepository? _pendingInputs;
  final AttachmentStore? _attachmentStore;
  final SessionExecutionSnapshotChange Function(
    String sessionId,
    AgentStateTransaction transaction,
  )
  _recomputeExecution;

  StopDraftRecoveryCapture({
    required AgentStateDatabase state,
    required SessionWorkItemRepository workItems,
    required PendingInputRepository? pendingInputs,
    AttachmentStore? attachmentStore,
    required SessionExecutionSnapshotChange Function(
      String sessionId,
      AgentStateTransaction transaction,
    )
    recomputeExecution,
  }) : _state = state,
       _workItems = workItems,
       _pendingInputs = pendingInputs,
       _attachmentStore = attachmentStore,
       _recomputeExecution = recomputeExecution;

  StopRecoveryOutcome capture({
    required String sessionId,
    required String stopRequestId,
    required String recoveryOwnerToken,
  }) {
    final pendingInputs = _pendingInputs;
    if (pendingInputs == null) {
      return StopRecoveryOutcome(
        sessionId: sessionId,
        stopRequestId: stopRequestId,
        items: const [],
        createdAt: DateTime.now().toUtc(),
      );
    }
    return _state.transaction((tx) {
      final pending = pendingInputs.recoverPendingForStop(
        sessionId,
        transaction: tx,
      );
      final queued = _workItems.findQueuedWorkItems(sessionId);
      final items = <StopRecoveryItem>[
        ...pending.map(
          (record) => StopRecoveryItem(
            requestId: record.requestId,
            source: 'pending_steer',
            text: record.text,
            receivedAt: record.receivedAt,
            attachments: recoveryAttachmentsForAdmission(
              tx.db,
              sessionId: sessionId,
              admissionId: record.requestId,
              attachmentStore: _attachmentStore,
            ),
          ),
        ),
        ...queued
            .where(
              (item) => item.requestId != null && !_isPromotedBatchWork(item),
            )
            .map(
              (item) => _queuedDraftItem(
                item,
                transaction: tx,
                sessionId: sessionId,
              ),
            ),
      ];
      _workItems.cancelWorkItems(
        queued.map((item) => item.workItemId),
        transaction: tx,
      );
      _recomputeExecution(sessionId, tx);
      return pendingInputs.saveStopOutcome(
        sessionId: sessionId,
        stopRequestId: stopRequestId,
        items: items,
        recoveryOwnerToken: recoveryOwnerToken,
        transaction: tx,
      );
    });
  }

  /// Cancels one pending steer and, in the same transaction, captures its text
  /// as a `pending_delete` recovery outcome when the cancel wins and a recovery
  /// owner token was supplied.
  ///
  /// Non-cancelled outcomes (`already_delivered`, `already_cancelled`,
  /// `not_found`, `stale_owner`, `delivery_in_progress`) and token-less
  /// legacy commands persist no outcome.
  PendingSteerDeleteCapture capturePendingSteerDelete({
    required String sessionId,
    required String targetRequestId,
    required String commandRequestId,
    required String runId,
    required int generation,
    String? recoveryOwnerToken,
  }) {
    final pendingInputs = _pendingInputs;
    if (pendingInputs == null) {
      return const PendingSteerDeleteCapture(
        mutation: PendingSteerMutation(
          PendingSteerCancelOutcome.notFound,
          null,
        ),
        recoveryOutcome: null,
      );
    }
    return _state.transaction((tx) {
      final mutation = pendingInputs.cancel(
        sessionId: sessionId,
        requestId: targetRequestId,
        runId: runId,
        generation: generation,
        transaction: tx,
      );
      final token = recoveryOwnerToken;
      final record = mutation.record;
      final StopRecoveryOutcome? recoveryOutcome =
          mutation.outcome == PendingSteerCancelOutcome.cancelled &&
              token != null &&
              token.isNotEmpty &&
              record != null
          ? pendingInputs.saveStopOutcome(
              sessionId: sessionId,
              stopRequestId: commandRequestId,
              items: [
                StopRecoveryItem(
                  requestId: record.requestId,
                  source: 'pending_steer',
                  text: record.text,
                  receivedAt: record.receivedAt,
                  attachments: recoveryAttachmentsForAdmission(
                    tx.db,
                    sessionId: sessionId,
                    admissionId: record.requestId,
                    attachmentStore: _attachmentStore,
                  ),
                ),
              ],
              recoveryReason: 'pending_delete',
              recoveryOwnerToken: token,
              transaction: tx,
            )
          : null;
      return PendingSteerDeleteCapture(
        mutation: mutation,
        recoveryOutcome: recoveryOutcome,
      );
    });
  }

  static bool _isPromotedBatchWork(SessionWorkItem item) {
    final eventMetadata = item.payload['eventMetadata'];
    return eventMetadata is Map && eventMetadata['root_precommitted'] == true;
  }

  StopRecoveryItem _queuedDraftItem(
    SessionWorkItem item, {
    required AgentStateTransaction transaction,
    required String sessionId,
  }) {
    return StopRecoveryItem(
      requestId: item.requestId!,
      source: 'queued',
      text: item.payload['message']?.toString() ?? '',
      receivedAt:
          DateTime.tryParse(
            item.payload['eventMetadata']?['payload']?['received_at']
                    ?.toString() ??
                '',
          )?.toUtc() ??
          item.createdAt.toUtc(),
      attachments: recoveryAttachmentsForAdmission(
        transaction.db,
        sessionId: sessionId,
        admissionId: item.requestId!,
        attachmentStore: _attachmentStore,
      ),
    );
  }
}
