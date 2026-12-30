import '../../attachments/attachment_store.dart';
import '../../attachments/recovery_attachments.dart';
import '../../models/pending_steer_record.dart';
import '../../models/session_execution_snapshot.dart';
import '../../models/stop_recovery_outcome.dart';
import '../agent_state_database.dart';
import '../persisted_runtime_state_repository.dart';
import 'pending_input_repository.dart';
import 'queue_steer_promotion.dart';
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

/// Result of atomically deleting one queued message and, when a recovery
/// owner token was supplied and the message was still queued, durably
/// capturing it as draft recovery on the pending-delete path.
class QueuedMessageDeleteCapture {
  final QueueMutationOutcome outcome;
  final SessionExecutionSnapshotChange? execution;
  final StopRecoveryOutcome? recoveryOutcome;

  const QueuedMessageDeleteCapture({
    required this.outcome,
    this.execution,
    this.recoveryOutcome,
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

  StopRecoveryOutcome? capture({
    required String sessionId,
    required String stopRequestId,
    String? recoveryOwnerToken,
  }) {
    final token = recoveryOwnerToken;
    final ownerOwned = token != null && token.isNotEmpty;
    final pendingInputs = _pendingInputs;
    if (pendingInputs == null) {
      return ownerOwned
          ? StopRecoveryOutcome(
              sessionId: sessionId,
              stopRequestId: stopRequestId,
              items: const [],
              createdAt: DateTime.now().toUtc(),
            )
          : null;
    }
    return _state.transaction((tx) {
      // Repeated delivery of one stop id must not capture a second time.
      final existing = pendingInputs.findStopOutcome(
        stopRequestId,
        transaction: tx,
      );
      if (existing != null) {
        return existing.sessionId == sessionId ? existing : null;
      }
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
      // An outside stop with nothing waiting writes no outcome; the app's own
      // Stop keeps its existing empty owner outcome.
      if (!ownerOwned) {
        if (items.isEmpty) return null;
        // Queued messages and pending steers can arrive interleaved.
        if (pending.isNotEmpty && queued.isNotEmpty) {
          items.sort((a, b) {
            final byTime = a.receivedAt.compareTo(b.receivedAt);
            return byTime == 0 ? a.requestId.compareTo(b.requestId) : byTime;
          });
        }
      }
      return pendingInputs.saveStopOutcome(
        sessionId: sessionId,
        stopRequestId: stopRequestId,
        items: items,
        recoveryReason: ownerOwned ? 'user_stop' : 'daemon_restart',
        claimRequired: !ownerOwned,
        recoveryOwnerToken: ownerOwned ? token : null,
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

  /// Deletes one queued message and, in the same transaction, captures it
  /// as a `pending_delete` recovery outcome when a recovery owner token was
  /// supplied.
  ///
  /// Only a still-queued ordinary message is captured: a message that began
  /// running (`alreadyProcessed`), was already removed
  /// (`alreadyRemoved`), is missing (`notFound`), or is already-promoted
  /// batch work whose user rows are durable history captures nothing, while
  /// the cancel itself keeps today's semantics in every case. A token-less
  /// delete (older Client) persists no outcome, exactly as before.
  QueuedMessageDeleteCapture captureQueuedMessageDelete({
    required String sessionId,
    required String targetRequestId,
    required String commandRequestId,
    String? recoveryOwnerToken,
  }) {
    return _state.transaction((tx) {
      final target = _workItems.findByRequestId(
        sessionId,
        targetRequestId,
        transaction: tx,
      );
      if (target == null) {
        return const QueuedMessageDeleteCapture(
          outcome: QueueMutationOutcome.notFound,
        );
      }
      if (target.state == SessionWorkState.cancelled) {
        return const QueuedMessageDeleteCapture(
          outcome: QueueMutationOutcome.alreadyRemoved,
        );
      }
      if (target.state != SessionWorkState.queued) {
        return const QueuedMessageDeleteCapture(
          outcome: QueueMutationOutcome.alreadyProcessed,
        );
      }
      final item = _isPromotedBatchWork(target)
          ? null
          : _queuedDraftItem(target, transaction: tx, sessionId: sessionId);
      _workItems.cancelQueuedWorkItem(
        sessionId,
        targetRequestId,
        transaction: tx,
      );
      final execution = _recomputeExecution(sessionId, tx);
      final token = recoveryOwnerToken;
      final pendingInputs = _pendingInputs;
      final StopRecoveryOutcome? recoveryOutcome =
          item != null &&
              pendingInputs != null &&
              token != null &&
              token.isNotEmpty
          ? pendingInputs.saveStopOutcome(
              sessionId: sessionId,
              stopRequestId: commandRequestId,
              items: [item],
              recoveryReason: 'pending_delete',
              recoveryOwnerToken: token,
              transaction: tx,
            )
          : null;
      return QueuedMessageDeleteCapture(
        outcome: QueueMutationOutcome.deleted,
        execution: execution,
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
