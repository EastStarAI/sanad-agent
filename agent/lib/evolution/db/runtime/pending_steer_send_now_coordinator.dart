import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../../capabilities/permissions/command_authority.dart';
import '../../../core/models/message.dart';
import '../../../core/models/user_attachment.dart';
import '../../attachments/attachment_store.dart';
import '../../attachments/steer_attachment_claim.dart';
import '../../models/pending_steer_record.dart';
import '../../models/pending_steer_send_now.dart';
import '../../models/session_execution_snapshot.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../session_history_revision_repository.dart';
import 'pending_input_repository.dart';
import 'session_execution_state_coordinator.dart';
import 'session_work_item_repository.dart';

/// Read-only result of the pre-interruption evaluation.
///
/// When [terminalResult] is non-null the request must be answered with that
/// result only and must not interrupt, mutate, or publish anything else.
class SendNowPrecheck {
  final PendingSteerSendNowResult? terminalResult;
  final PendingSteerRecord? target;

  const SendNowPrecheck({this.terminalResult, this.target});

  bool get canProceed => terminalResult == null;
}

/// One promoted canonical user row in receipt order for post-commit publication.
class PromotedSteerPublication {
  final PromotedSteerEntry entry;
  final Message rootMessage;

  const PromotedSteerPublication({
    required this.entry,
    required this.rootMessage,
  });
}

/// Singular dispatch descriptor for one promoted batch turn.
///
/// Every pending steer promoted by one send-now batch shares one fresh
/// `turn_id`; the first receipt-order row (the anchor) owns the only promoted
/// work item and the single queued run. Sibling rows stay durable history in
/// the shared turn and never dispatch separately.
class PromotedSteerDispatch {
  final String turnId;
  final String workItemId;
  final String requestId;
  final String text;
  final DateTime receivedAt;
  final String? providerInstanceId;
  final String? modelId;
  final String? thinkingMode;
  final String? workspaceId;
  final Map<String, dynamic> eventMetadata;
  final List<String> attachmentIds;

  const PromotedSteerDispatch({
    required this.turnId,
    required this.workItemId,
    required this.requestId,
    required this.text,
    required this.receivedAt,
    required this.providerInstanceId,
    required this.modelId,
    required this.thinkingMode,
    required this.workspaceId,
    required this.eventMetadata,
    this.attachmentIds = const [],
  });
}

/// Result of one send-now promotion attempt.
///
/// [_result] stays private so the passive handoff can commit the same batch
/// without inventing a Send now result: [result] is only read by a caller that
/// had a command to answer.
class SendNowPromotionCommit {
  final PendingSteerSendNowResult? _result;
  PendingSteerSendNowResult get result => _result!;
  final bool exactReceiptRetry;
  final List<String> committedToolCallIds;
  final List<PendingSteerRecord> promotedRecords;
  final List<PromotedSteerPublication> publicationRows;
  final PromotedSteerDispatch? dispatch;
  final SessionExecutionSnapshotChange? executionChange;

  const SendNowPromotionCommit({
    PendingSteerSendNowResult? result,
    this.exactReceiptRetry = false,
    this.committedToolCallIds = const [],
    this.promotedRecords = const [],
    this.publicationRows = const [],
    this.dispatch,
    this.executionChange,
  }) : _result = result;

  bool get promoted =>
      _result?.outcome == PendingSteerSendNowOutcome.promoted;
}

/// One committed promoted batch without a Send now command or receipt.
class PromotedSteerBatch {
  final List<PendingSteerRecord> promotedRecords;
  final List<PromotedSteerPublication> publicationRows;
  final PromotedSteerDispatch? dispatch;
  final SessionExecutionSnapshotChange? executionChange;

  const PromotedSteerBatch({
    this.promotedRecords = const [],
    this.publicationRows = const [],
    this.dispatch,
    this.executionChange,
  });
}

class _PromotionConflict implements Exception {
  const _PromotionConflict();
}

/// Durable cleanup of an interruption whose promotion did not commit.
class SendNowInterruptionFinalization {
  final List<String> committedToolCallIds;
  final SessionExecutionSnapshotChange executionChange;

  const SendNowInterruptionFinalization({
    required this.committedToolCallIds,
    required this.executionChange,
  });
}

/// Transaction-aware owner of the Plan 566 atomic pending-steer promotion.
///
/// One SQLite transaction composes the checked cancelled tool terminals,
/// active-work-item cancellation, FIFO queue-head promotion of every pending
/// steer in receipt order as separate root user rows of one shared batch turn,
/// one anchor-owned queued work item ahead of older queued work, the execution
/// snapshot recomputation, and the durable `(session_id, request_id)` receipt.
/// Any failure rolls the whole transaction back, leaving every pending row
/// retryable.
class PendingSteerSendNowCoordinator {
  static const _uuid = Uuid();
  final AgentStateDatabase _state;
  final PendingInputRepository _pendingInputs;
  final SessionWorkItemRepository _workItems;
  final SessionExecutionStateCoordinator _executionState;
  final AttachmentStore? _attachmentStore;

  PendingSteerSendNowCoordinator({
    required AgentStateDatabase state,
    required PendingInputRepository pendingInputs,
    required SessionWorkItemRepository workItems,
    required SessionExecutionStateCoordinator executionState,
    AttachmentStore? attachmentStore,
  }) : _state = state,
       _pendingInputs = pendingInputs,
       _workItems = workItems,
       _executionState = executionState,
       _attachmentStore = attachmentStore;

  /// Evaluates receipt idempotency, session existence, and target state
  /// without mutating anything.
  SendNowPrecheck precheck({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) {
    final receipt = _pendingInputs.findSendNowReceipt(sessionId, requestId);
    if (receipt != null) {
      if (receipt.targetMessageId != messageId) {
        return SendNowPrecheck(
          terminalResult: _errorResult(
            sessionId: sessionId,
            requestId: requestId,
            messageId: messageId,
            outcome: PendingSteerSendNowOutcome.error,
            code: PendingSteerSendNowErrorCodes.requestConflict,
            message:
                'This request_id was already used for a different pending '
                'steer target.',
          ),
        );
      }
      return SendNowPrecheck(terminalResult: receipt.toResult());
    }
    if (!_sessionExists(sessionId)) {
      return SendNowPrecheck(
        terminalResult: _errorResult(
          sessionId: sessionId,
          requestId: requestId,
          messageId: messageId,
          outcome: PendingSteerSendNowOutcome.error,
          code: PendingSteerSendNowErrorCodes.sessionNotFound,
          message: 'Session was not found.',
        ),
      );
    }
    final target = _pendingInputs.findByMessageId(sessionId, messageId);
    if (target == null) {
      return SendNowPrecheck(
        terminalResult: _errorResult(
          sessionId: sessionId,
          requestId: requestId,
          messageId: messageId,
          outcome: PendingSteerSendNowOutcome.notFound,
          code: PendingSteerSendNowErrorCodes.pendingSteerNotFound,
          message: 'The pending steer target was not found in this session.',
        ),
      );
    }
    final terminal = _terminalResultForState(
      target,
      sessionId: sessionId,
      requestId: requestId,
      messageId: messageId,
    );
    if (terminal != null) {
      return SendNowPrecheck(terminalResult: terminal);
    }
    return SendNowPrecheck(target: target);
  }

  bool _sessionExists(String sessionId) {
    final rows = _state.db.select(
      'SELECT session_id FROM sessions WHERE session_id = ? LIMIT 1',
      [sessionId],
    );
    return rows.isNotEmpty;
  }

  PendingSteerSendNowResult? _terminalResultForState(
    PendingSteerRecord target, {
    required String sessionId,
    required String requestId,
    required String messageId,
  }) {
    switch (target.state) {
      case PendingSteerState.pending:
        return null;
      case PendingSteerState.delivering:
      case PendingSteerState.delivered:
        return PendingSteerSendNowResult(
          requestId: requestId,
          sessionId: sessionId,
          targetMessageId: messageId,
          outcome: PendingSteerSendNowOutcome.alreadyDelivered,
        );
      case PendingSteerState.cancelled:
      case PendingSteerState.recovered:
        return PendingSteerSendNowResult(
          requestId: requestId,
          sessionId: sessionId,
          targetMessageId: messageId,
          outcome: PendingSteerSendNowOutcome.alreadyCancelled,
        );
    }
  }

  /// Runs the atomic promotion transaction.
  ///
  /// [activeWorkItemIds] are the active (never queued) durable work items to
  /// cancel. [checkpointOutputs]/[toolHistoryMessages] are the prepared
  /// cancelled tool terminals for [toolWorkItemId]/[toolRunId]/
  /// [toolGeneration].
  SendNowPromotionCommit promote({
    required String sessionId,
    required String messageId,
    required String commandRequestId,
    required List<String> activeWorkItemIds,
    String? interruptedTurnId,
    bool compactionCancelled = false,
    String? toolWorkItemId,
    String? toolRunId,
    int? toolGeneration,
    Map<String, Map<String, dynamic>> checkpointOutputs = const {},
    Map<String, Message> toolHistoryMessages = const {},
  }) {
    try {
      return _state.transaction(
        (tx) => _promoteInTransaction(
          tx,
          sessionId: sessionId,
          messageId: messageId,
          commandRequestId: commandRequestId,
          activeWorkItemIds: activeWorkItemIds,
          interruptedTurnId: interruptedTurnId,
          compactionCancelled: compactionCancelled,
          toolWorkItemId: toolWorkItemId,
          toolRunId: toolRunId,
          toolGeneration: toolGeneration,
          checkpointOutputs: checkpointOutputs,
          toolHistoryMessages: toolHistoryMessages,
        ),
      );
    } on SqliteException catch (_) {
      return _storageUnavailable(
        sessionId: sessionId,
        requestId: commandRequestId,
        messageId: messageId,
      );
    } on _PromotionConflict catch (_) {
      return _storageUnavailable(
        sessionId: sessionId,
        requestId: commandRequestId,
        messageId: messageId,
      );
    } on AttachmentStoreException catch (_) {
      return _storageUnavailable(
        sessionId: sessionId,
        requestId: commandRequestId,
        messageId: messageId,
      );
    } on SteerAttachmentClaimException catch (_) {
      return _storageUnavailable(
        sessionId: sessionId,
        requestId: commandRequestId,
        messageId: messageId,
      );
    }
  }

  /// Passively hands off [ownerRunId]'s still-pending rows as one ordinary
  /// batch at its normal FIFO position, without a Send now receipt.
  ///
  /// Returns null (and commits nothing) when the owner has no pending row or
  /// the transaction fails, so the rows stay retryable.
  PromotedSteerBatch? handOff({
    required String sessionId,
    required String ownerRunId,
  }) {
    try {
      final commit = _state.transaction(
        (tx) => _promoteInTransaction(
          tx,
          sessionId: sessionId,
          messageId: null,
          commandRequestId: null,
          activeWorkItemIds: const [],
          interruptedTurnId: null,
          prepend: false,
          ownedByRunId: ownerRunId,
        ),
      );
      if (commit.dispatch == null) return null;
      return PromotedSteerBatch(
        promotedRecords: commit.promotedRecords,
        publicationRows: commit.publicationRows,
        dispatch: commit.dispatch,
        executionChange: commit.executionChange,
      );
    } catch (_) {
      return null;
    }
  }

  /// Commits the cancelled tool terminals, cancels the interrupted active work
  /// items, and recomputes the execution snapshot when send-now interrupted a
  /// turn but the promotion transaction did not commit. Returns null when the
  /// cleanup itself cannot be persisted.
  SendNowInterruptionFinalization? finalizeInterruption({
    required String sessionId,
    required List<String> activeWorkItemIds,
    String? toolWorkItemId,
    String? toolRunId,
    int? toolGeneration,
    Map<String, Map<String, dynamic>> checkpointOutputs = const {},
    Map<String, Message> toolHistoryMessages = const {},
  }) {
    try {
      return _state.transaction((tx) {
        var committedToolCallIds = const <String>[];
        if (toolWorkItemId != null &&
            toolRunId != null &&
            toolGeneration != null &&
            checkpointOutputs.isNotEmpty) {
          committedToolCallIds = _executionState
              .commitToolTerminalsInTransaction(
                tx,
                sessionId: sessionId,
                workItemId: toolWorkItemId,
                runId: toolRunId,
                generation: toolGeneration,
                checkpointOutputs: checkpointOutputs,
                historyMessages: toolHistoryMessages,
              )
              .committedToolCallIds;
        }
        _workItems.cancelActiveWorkItems(
          sessionId,
          activeWorkItemIds,
          transaction: tx,
        );
        final executionChange = _executionState
            .recomputeCommittedInTransaction(
              sessionId,
              tx,
              preserveStopping: false,
            );
        return SendNowInterruptionFinalization(
          committedToolCallIds: committedToolCallIds,
          executionChange: executionChange,
        );
      });
    } catch (_) {
      // Any cleanup failure (SQLite or unexpected nested error) must not leave
      // interrupted active work non-terminal or send-now busy guards stuck.
      // Retry only the minimal work cancellation and snapshot recomputation in
      // a fresh transaction so the post-failure owning turn can proceed.
      try {
        return _state.transaction((tx) {
          _workItems.cancelActiveWorkItems(
            sessionId,
            activeWorkItemIds,
            transaction: tx,
          );
          final executionChange = _executionState
              .recomputeCommittedInTransaction(
                sessionId,
                tx,
                preserveStopping: false,
              );
          return SendNowInterruptionFinalization(
            committedToolCallIds: const <String>[],
            executionChange: executionChange,
          );
        });
      } catch (_) {
        return null;
      }
    }
  }

  SendNowPromotionCommit _storageUnavailable({
    required String sessionId,
    required String requestId,
    required String messageId,
  }) {
    return SendNowPromotionCommit(
      result: _errorResult(
        sessionId: sessionId,
        requestId: requestId,
        messageId: messageId,
        outcome: PendingSteerSendNowOutcome.error,
        code: PendingSteerSendNowErrorCodes.storageUnavailable,
        message:
            'The pending steer promotion could not be committed. Retry with '
            'the same request_id.',
      ),
    );
  }

  SendNowPromotionCommit _promoteInTransaction(
    AgentStateTransaction tx, {
    required String sessionId,
    required String? messageId,
    required String? commandRequestId,
    required List<String> activeWorkItemIds,
    required String? interruptedTurnId,
    bool prepend = true,
    String? ownedByRunId,
    bool compactionCancelled = false,
    String? toolWorkItemId,
    String? toolRunId,
    int? toolGeneration,
    Map<String, Map<String, dynamic>> checkpointOutputs = const {},
    Map<String, Message> toolHistoryMessages = const {},
  }) {
    final receipt = commandRequestId == null
        ? null
        : _pendingInputs.findSendNowReceipt(
            sessionId,
            commandRequestId,
            transaction: tx,
          );
    if (receipt != null) {
      if (receipt.targetMessageId != messageId) {
        return SendNowPromotionCommit(
          result: _errorResult(
            sessionId: sessionId,
            requestId: commandRequestId!,
            messageId: messageId!,
            outcome: PendingSteerSendNowOutcome.error,
            code: PendingSteerSendNowErrorCodes.requestConflict,
            message:
                'This request_id was already used for a different pending '
                'steer target.',
          ),
        );
      }
      return SendNowPromotionCommit(
        result: receipt.toResult(),
        exactReceiptRetry: true,
      );
    }

    final sessionRows = tx.db.select(
      '''SELECT session_id, provider_id, model, thinking_mode, workspace_id
         FROM sessions WHERE session_id = ? LIMIT 1''',
      [sessionId],
    );
    if (sessionRows.isEmpty) {
      if (commandRequestId == null || messageId == null) {
        return const SendNowPromotionCommit();
      }
      return SendNowPromotionCommit(
        result: _errorResult(
          sessionId: sessionId,
          requestId: commandRequestId,
          messageId: messageId,
          outcome: PendingSteerSendNowOutcome.error,
          code: PendingSteerSendNowErrorCodes.sessionNotFound,
          message: 'Session was not found.',
        ),
      );
    }
    final sessionRow = sessionRows.first;

    if (messageId != null) {
      final target = _pendingInputs.findByMessageId(
        sessionId,
        messageId,
        transaction: tx,
      );
      if (target == null) {
        return SendNowPromotionCommit(
          result: _errorResult(
            sessionId: sessionId,
            requestId: commandRequestId!,
            messageId: messageId,
            outcome: PendingSteerSendNowOutcome.notFound,
            code: PendingSteerSendNowErrorCodes.pendingSteerNotFound,
            message: 'The pending steer target was not found in this session.',
          ),
        );
      }
      final terminal = _terminalResultForState(
        target,
        sessionId: sessionId,
        messageId: messageId,
        requestId: commandRequestId!,
      );
      if (terminal != null) {
        return SendNowPromotionCommit(result: terminal);
      }
    }

    var committedToolCallIds = const <String>[];
    if (toolWorkItemId != null &&
        toolRunId != null &&
        toolGeneration != null &&
        checkpointOutputs.isNotEmpty) {
      final commit = _executionState.commitToolTerminalsInTransaction(
        tx,
        sessionId: sessionId,
        workItemId: toolWorkItemId,
        runId: toolRunId,
        generation: toolGeneration,
        checkpointOutputs: checkpointOutputs,
        historyMessages: toolHistoryMessages,
      );
      committedToolCallIds = commit.committedToolCallIds;
    }

    _workItems.cancelActiveWorkItems(
      sessionId,
      activeWorkItemIds,
      transaction: tx,
    );

    final pending = _pendingInputs
        .findForSession(sessionId, transaction: tx)
        .where(
          (record) =>
              record.state == PendingSteerState.pending &&
              (ownedByRunId == null || record.runId == ownedByRunId),
        )
        .toList(growable: false);
    if (pending.isEmpty) {
      // A handoff has nothing to deliver; a Send now that lost every row to a
      // concurrent promotion/cancel must roll back.
      if (ownedByRunId != null) return const SendNowPromotionCommit();
      throw const _PromotionConflict();
    }
    if (prepend) {
      _workItems.shiftQueuedWorkItemSequences(
        sessionId,
        1,
        transaction: tx,
      );
    }
    final batchSequence = prepend
        ? 0
        : _workItems.nextWorkItemSeq(sessionId);

    final now = DateTime.now().toUtc();
    final nowIso = now.toIso8601String();
    final revisions = SessionHistoryRevisionRepository(_state);
    final promotionTurnId = _uuid.v4();
    final entries = <PromotedSteerEntry>[];
    final promotedRecords = <PendingSteerRecord>[];
    final publicationRows = <PromotedSteerPublication>[];
    PromotedSteerDispatch? dispatch;
    final providerInstanceId = sessionRow['provider_id'] as String?;
    final modelId = sessionRow['model']?.toString();
    final thinkingMode = sessionRow['thinking_mode']?.toString();
    final workspaceId = sessionRow['workspace_id'] as String?;

    for (var index = 0; index < pending.length; index++) {
      final row = pending[index];
      final promotedMessageId = row.messageId ?? _uuid.v4();
      final receivedAtIso = row.receivedAt.toUtc().toIso8601String();
      final attachments = _loadPendingAttachments(sessionId, row);
      final root = Message(
        role: MessageRole.user,
        content: row.text,
        attachments: attachments,
        metadata: {
          'request_id': row.requestId,
          'received_at': receivedAtIso,
          'message_id': promotedMessageId,
          'turn_id': promotionTurnId,
          'input_kind': MessageHistoryIdentity.rootTurn,
          'history_status': MessageHistoryIdentity.active,
          'root_precommitted': true,
        },
      );
      final persistedRoot = MessageHistoryIdentity.persist(
        tx.db,
        sessionId,
        root,
      );
      if (row.attachmentIds.isNotEmpty) {
        requireRootSteerAttachmentRow(
          persistedRoot,
          requestId: row.requestId,
          expectedIds: row.attachmentIds,
        );
        final store = _attachmentStore;
        if (store == null) {
          throw const SteerAttachmentClaimException('store_unavailable');
        }
        store.claimAdmissionRows(
          tx,
          sessionId: sessionId,
          admissionId: row.requestId,
          attachmentIds: row.attachmentIds,
          messageId: promotedMessageId,
        );
      }
      SessionHistoryRevisionRepository.bumpDatabase(tx.db, sessionId);
      tx.db.execute(
        '''UPDATE sessions
           SET last_user_message_at = ?, updated_at = ?
           WHERE session_id = ?''',
        [receivedAtIso, nowIso, sessionId],
      );
      final historyRevision =
          revisions.readInTransaction(tx, sessionId)?.value;
      if (historyRevision == null) {
        throw const _PromotionConflict();
      }
      final rootWithRevision = MessageHistoryIdentity.persist(
        tx.db,
        sessionId,
        persistedRoot.copyWith(
          metadata: {
            ...?persistedRoot.metadata,
            'history_revision': historyRevision,
          },
        ),
      );
      final record = _pendingInputs.markPromoted(
        sessionId: sessionId,
        requestId: row.requestId,
        commandRequestId: commandRequestId,
        messageId: promotedMessageId,
        turnId: promotionTurnId,
        historyRevision: historyRevision,
        transaction: tx,
      );
      if (record == null) {
        throw const _PromotionConflict();
      }

      final entry = PromotedSteerEntry(
        messageId: promotedMessageId,
        turnId: promotionTurnId,
        requestId: row.requestId,
      );
      entries.add(entry);
      promotedRecords.add(record);
      publicationRows.add(
        PromotedSteerPublication(entry: entry, rootMessage: rootWithRevision),
      );
      if (index != 0) continue;
      final eventMetadata = <String, dynamic>{
        'root_precommitted': true,
        if (compactionCancelled) 'compaction_cancel_promoted': true,
        CommandAuthority.payloadKey: CommandAuthority.current.value,
        'command': 'think',
        'payload': {
          'request_id': row.requestId,
          'session_id': sessionId,
          'message': row.text,
          'received_at': receivedAtIso,
          'input_kind': MessageHistoryIdentity.rootTurn,
          'message_id': promotedMessageId,
          'turn_id': promotionTurnId,
          if (row.attachmentIds.isNotEmpty)
            'attachment_ids': row.attachmentIds,
        },
      };
      final workItem = _workItems.upsertPromotedQueuedWorkItem(
        workItemId:
            'work_${DateTime.now().microsecondsSinceEpoch}_${_uuid.v4()}',
        sessionId: sessionId,
        requestId: row.requestId,
        sequence: batchSequence,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        workspaceId: workspaceId,
        payload: {
          'message': row.text,
          'eventMetadata': eventMetadata,
          'thinkingMode': thinkingMode,
        },
        transaction: tx,
      );
      dispatch = PromotedSteerDispatch(
        turnId: promotionTurnId,
        workItemId: workItem.workItemId,
        requestId: row.requestId,
        text: row.text,
        receivedAt: row.receivedAt,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        thinkingMode: thinkingMode,
        workspaceId: workspaceId,
        eventMetadata: eventMetadata,
        attachmentIds: row.attachmentIds,
      );
    }

    final executionChange = _executionState.recomputeCommittedInTransaction(
      sessionId,
      tx,
      preserveStopping: false,
    );
    final savedReceipt = commandRequestId == null
        ? null
        : _pendingInputs.saveSendNowReceipt(
            sessionId: sessionId,
            requestId: commandRequestId,
            targetMessageId: messageId!,
            outcome: PendingSteerSendNowOutcome.promoted.wireName,
            interruptedTurnId: interruptedTurnId,
            stoppedToolCallIds: committedToolCallIds,
            promoted: entries,
            transaction: tx,
            now: now,
          );

    return SendNowPromotionCommit(
      result: savedReceipt?.toResult(),
      committedToolCallIds: committedToolCallIds,
      promotedRecords: promotedRecords,
      publicationRows: publicationRows,
      dispatch: dispatch,
      executionChange: executionChange,
    );
  }

  List<UserAttachment> _loadPendingAttachments(
    String sessionId,
    PendingSteerRecord row,
  ) {
    if (row.attachmentIds.isEmpty) return const [];
    final store = _attachmentStore;
    if (store == null) {
      throw const SteerAttachmentClaimException('store_unavailable');
    }
    return store.loadAdmission(
      sessionId: sessionId,
      admissionId: row.requestId,
      attachmentIds: row.attachmentIds,
    );
  }

  PendingSteerSendNowResult _errorResult({
    required String sessionId,
    required String requestId,
    required String messageId,
    required PendingSteerSendNowOutcome outcome,
    required String code,
    required String message,
  }) {
    return PendingSteerSendNowResult(
      requestId: requestId,
      sessionId: sessionId,
      targetMessageId: messageId,
      outcome: outcome,
      errorCode: code,
      errorMessage: message,
    );
  }
}

