import 'dart:async';
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../../core/models/message.dart';
import '../../attachments/attachment_store.dart';
import '../../models/session_execution_snapshot.dart';
import '../../models/suspended_checkpoint.dart';
import '../../models/stop_recovery_outcome.dart';
import '../session_history_revision_repository.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../persisted_runtime_state_repository.dart';
import '../suspended_checkpoint_repository.dart';
import 'manual_owner_projection.dart';
import 'pending_input_repository.dart';
import 'queue_steer_promotion.dart';
import 'session_execution_snapshot_repository.dart';
import 'session_work_item_repository.dart';
import 'stop_draft_recovery_capture.dart';
import 'suspended_decision_claims.dart';
import 'tool_terminal_commit_coordinator.dart';

export 'queue_steer_promotion.dart'
    show QueueMutationOutcome, QueueMutationResult;
export 'suspended_decision_claims.dart' show SuspendedDecisionClaim;
export 'tool_terminal_commit_coordinator.dart'
    show ToolTerminalCommitOutcome, ToolTerminalCommitResult;

/// Atomic owner of the durable session execution aggregate.
///
/// Every work-state mutation and the corresponding aggregate recomputation
/// commit on the same [AgentStateDatabase] transaction. Protocol delivery is
/// intentionally outside this owner and happens only after a returned change
/// has committed.
class SessionExecutionStateCoordinator {
  final AgentStateDatabase _state;
  final SessionWorkItemRepository _workItems;
  final SessionExecutionSnapshotRepository _snapshots;
  final PendingInputRepository? _pendingInputs;
  final ToolTerminalCommitCoordinator _toolTerminals;
  late final StopDraftRecoveryCapture _stopDraftRecovery;
  late final SuspendedDecisionClaims _claims;
  final StreamController<SessionExecutionSnapshot> _changes =
      StreamController<SessionExecutionSnapshot>.broadcast(sync: true);

  Stream<SessionExecutionSnapshot> get changes => _changes.stream;

  final ManualOwnerProjection manualOwners = ManualOwnerProjection();

  SessionExecutionStateCoordinator({
    required AgentStateDatabase state,
    required SessionWorkItemRepository workItems,
    required SessionExecutionSnapshotRepository snapshots,
    PendingInputRepository? pendingInputs,
    AttachmentStore? attachmentStore,
  }) : _state = state,
       _workItems = workItems,
       _snapshots = snapshots,
       _pendingInputs = pendingInputs,
       _toolTerminals = ToolTerminalCommitCoordinator(
         state: state,
         workItems: workItems,
       ) {
    _stopDraftRecovery = StopDraftRecoveryCapture(
      state: state,
      workItems: workItems,
      pendingInputs: pendingInputs,
      attachmentStore: attachmentStore,
      recomputeExecution: _recomputeInTransaction,
    );
    _claims = SuspendedDecisionClaims(
      state: state,
      workItems: workItems,
      recompute: _recomputeInTransaction,
      publish: _publish,
    );
  }

  /// Exposes the extracted checked cancelled-tool-terminal owner.
  ToolTerminalCommitCoordinator get toolTerminals => _toolTerminals;

  QueueMutationResult promoteQueuedToPendingSteer({
    required String sessionId,
    required String requestId,
    required String runId,
    required int generation,
    required String text,
    required DateTime receivedAt,
    List<String> attachmentIds = const [],
    bool runCommandTurn = false,
  }) => promoteQueuedWorkItemToPendingSteer(
    state: _state,
    workItems: _workItems,
    pendingInputs: _pendingInputs,
    recomputeExecution: _recomputeInTransaction,
    publishExecution: _publish,
    sessionId: sessionId,
    requestId: requestId,
    runId: runId,
    generation: generation,
    text: text,
    receivedAt: receivedAt,
    attachmentIds: attachmentIds,
    runCommandTurn: runCommandTurn,
  );

  QueueMutationResult deleteQueuedMessage({
    required String sessionId,
    required String requestId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) {
    final capture = _stopDraftRecovery.captureQueuedMessageDelete(
      sessionId: sessionId,
      targetRequestId: requestId,
      commandRequestId: commandRequestId ?? requestId,
      recoveryOwnerToken: recoveryOwnerToken,
    );
    final execution = capture.execution;
    if (execution != null) _publish(execution);
    return QueueMutationResult(
      capture.outcome,
      execution: execution,
      recoveryOutcome: capture.recoveryOutcome,
    );
  }

  /// Exposes the extracted atomic Stop/pending-delete recovery capture owner.
  StopDraftRecoveryCapture get stopDraftRecovery => _stopDraftRecovery;

  StopRecoveryOutcome? captureStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? recoveryOwnerToken,
  }) => _stopDraftRecovery.capture(
    sessionId: sessionId,
    stopRequestId: stopRequestId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  SessionExecutionMutation<SessionWorkItem> enqueueWorkItem({
    required String workItemId,
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
    String? workspaceId,
    Map<String, dynamic> payload = const {},
    int attempt = 0,
    SessionWorkState state = SessionWorkState.queued,
    Map<String, dynamic> continuationMetadata = const {},
  }) {
    final mutation = _state.transaction((tx) {
      final requiresClaim =
          state == SessionWorkState.running ||
          state == SessionWorkState.resuming;
      var item = _workItems.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        workspaceId: workspaceId,
        payload: payload,
        attempt: attempt,
        state: requiresClaim ? SessionWorkState.queued : state,
        continuationMetadata: continuationMetadata,
        transaction: tx,
      );
      if (requiresClaim) {
        final claimed = _workItems.claimNextQueuedWorkItem(
          sessionId,
          toState: state,
          transaction: tx,
        );
        if (claimed == null || claimed.workItemId != workItemId) {
          throw StateError(
            'Could not claim newly enqueued work item $workItemId',
          );
        }
        item = claimed;
      }
      return SessionExecutionMutation(
        value: item,
        execution: _recomputeInTransaction(sessionId, tx),
        applied: true,
      );
    });
    _publish(mutation.execution);
    return mutation;
  }

  /// Atomically decides whether newly accepted work starts immediately or is
  /// queued behind the session's durable active owner.
  ///
  /// The partial unique index on active work is the final invariant. The
  /// transaction keeps the active-work read and the insert/claim decision on
  /// one owner so callers never perform a check-then-insert sequence.
  SessionExecutionMutation<SessionWorkItem> admitWorkItem({
    required String workItemId,
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
    String? workspaceId,
    Map<String, dynamic> payload = const {},
    int attempt = 0,
    void Function(AgentStateTransaction transaction, SessionWorkItem item)?
    onAdmittedRunning,
  }) {
    SessionExecutionMutation<SessionWorkItem> admit({
      required bool forceQueued,
    }) {
      return _state.transaction((tx) {
        final hasActiveOwner =
            forceQueued || _workItems.findActiveWorkItem(sessionId) != null;
        var item = _workItems.enqueueWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          requestId: requestId,
          providerInstanceId: providerInstanceId,
          modelId: modelId,
          workspaceId: workspaceId,
          payload: payload,
          attempt: attempt,
          state: SessionWorkState.queued,
          transaction: tx,
        );
        if (!hasActiveOwner) {
          final claimed = _workItems.claimNextQueuedWorkItem(
            sessionId,
            toState: SessionWorkState.running,
            transaction: tx,
          );
          if (claimed == null || claimed.workItemId != workItemId) {
            throw StateError(
              'Could not claim newly admitted work item $workItemId',
            );
          }
          item = claimed;
          // Runs on the admission transaction so an idle Send stores the
          // running owner and its root message as one commit.
          onAdmittedRunning?.call(tx, item);
        }
        return SessionExecutionMutation(
          value: item,
          execution: _recomputeInTransaction(sessionId, tx),
          applied: true,
        );
      });
    }

    late final SessionExecutionMutation<SessionWorkItem> mutation;
    try {
      mutation = admit(forceQueued: false);
    } on SqliteException catch (error) {
      if (!_isActiveWorkConflict(error)) rethrow;
      // A second connection may have won admission after our preflight. The
      // failed transaction has rolled back, so retry as queued and preserve a
      // normal acceptance outcome instead of leaking SqliteException.
      mutation = admit(forceQueued: true);
    }
    _publish(mutation.execution);
    return mutation;
  }

  static bool _isActiveWorkConflict(SqliteException error) {
    final message = error.message;
    return message.contains(
          'UNIQUE constraint failed: session_work_items.session_id',
        ) &&
        !message.contains('session_work_items.request_id');
  }

  /// Binds the durable work owner to the executor identity before streaming.
  bool bindRunOwnership({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
  }) {
    final mutation = _state.transaction((tx) {
      final active = _workItems.findActiveWorkItem(sessionId);
      if (active == null ||
          active.workItemId != workItemId ||
          (active.state != SessionWorkState.running &&
              active.state != SessionWorkState.resuming)) {
        return false;
      }
      _workItems.updateWorkItem(
        active.copyWith(
          continuationMetadata: {
            ...active.continuationMetadata,
            'owner_run_id': runId,
            'owner_generation': generation,
          },
        ),
        transaction: tx,
      );
      return true;
    });
    return mutation;
  }

  /// Claims a recovery-owned work item for an automatic retry performed by
  /// the same authoritative run. The exact durable owner must still match;
  /// otherwise a stop, manual retry, provider change, or newer generation has
  /// already won and the stale retry must not continue.
  SessionExecutionMutation<SessionWorkItem?> claimOwnedAutomaticRetry({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    String? requestId,
  }) {
    final mutation = _state.transaction((tx) {
      final active = _workItems.findActiveWorkItem(sessionId);
      final ownsRecovery =
          active != null &&
          active.workItemId == workItemId &&
          (active.state == SessionWorkState.waiting ||
              active.state == SessionWorkState.blocked) &&
          active.continuationMetadata['owner_run_id'] == runId &&
          active.continuationMetadata['owner_generation'] == generation &&
          (requestId == null || active.requestId == requestId);
      if (!ownsRecovery) {
        return SessionExecutionMutation(
          value: active,
          execution: SessionExecutionSnapshotChange(
            snapshot: _snapshots.getSnapshot(sessionId),
            changed: false,
          ),
          applied: false,
        );
      }

      _workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: active.state,
        toState: SessionWorkState.resuming,
        transaction: tx,
      );
      return SessionExecutionMutation(
        value: _workItems.findWorkItem(workItemId),
        execution: _recomputeInTransaction(sessionId, tx),
        applied: true,
      );
    });
    _publish(mutation.execution);
    return mutation;
  }

  SuspendedDecisionClaim? claimSuspendedDecision({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) => _claims.claim(
    checkpoint: checkpoint,
    decision: decision,
    reclaimPersistedDecision: reclaimPersistedDecision,
  );

  SuspendedDecisionClaim? claimBackgroundSuspendedDecision({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) => _claims.claimBackground(
    checkpoint: checkpoint,
    decision: decision,
    reclaimPersistedDecision: reclaimPersistedDecision,
  );

  /// Persists the final assistant result and closes the exact owning work item
  /// in one transaction. Transport delivery deliberately happens only after a
  /// [TerminalCommitOutcome.committed] result is returned.
  TerminalCommitOutcome commitTerminal({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Message assistantResult,
  }) {
    SessionExecutionSnapshotChange? publishedChange;
    late final TerminalCommitOutcome outcome;
    try {
      outcome = _state.transaction((tx) {
        final active = _workItems.findActiveWorkItem(sessionId);
        if (active == null || active.workItemId != workItemId) {
          return TerminalCommitOutcome.staleOwner;
        }
        if (active.state == SessionWorkState.waiting ||
            active.state == SessionWorkState.blocked) {
          return TerminalCommitOutcome.recoveryOwnsState;
        }
        if (active.state != SessionWorkState.running &&
            active.state != SessionWorkState.resuming) {
          return TerminalCommitOutcome.staleOwner;
        }
        if (active.continuationMetadata['owner_run_id'] != runId ||
            active.continuationMetadata['owner_generation'] != generation) {
          return TerminalCommitOutcome.staleOwner;
        }

        _persistAssistantResult(
          tx,
          sessionId: sessionId,
          workItemId: workItemId,
          runId: runId,
          generation: generation,
          assistantResult: assistantResult,
        );
        _workItems.transitionWorkItemState(
          workItemId: workItemId,
          fromState: active.state,
          toState: SessionWorkState.completed,
          transaction: tx,
        );
        publishedChange = _recomputeInTransaction(sessionId, tx);
        return TerminalCommitOutcome.committed;
      });
    } catch (_) {
      return TerminalCommitOutcome.persistenceFailed;
    }
    final change = publishedChange;
    if (change != null) {
      try {
        _publish(change);
      } catch (_) {
        // The durable commit already succeeded. Projection delivery failure
        // must not be misreported as persistence failure or trigger a second
        // terminal outcome.
      }
    }
    return outcome;
  }

  /// Atomically appends one owner-bound rich tool result to canonical history
  /// and removes its temporary checkpoint copy. Repeated promotion is accepted
  /// only when the same tool message is already durable.
  bool promoteCompletedToolResult({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required String toolCallId,
    required Message historyMessage,
  }) {
    return _state.transaction((tx) {
      final active = _workItems.findActiveWorkItem(sessionId);
      if (active == null ||
          active.workItemId != workItemId ||
          (active.state != SessionWorkState.running &&
              active.state != SessionWorkState.resuming) ||
          active.continuationMetadata['owner_run_id'] != runId ||
          active.continuationMetadata['owner_generation'] != generation ||
          historyMessage.role != MessageRole.tool ||
          historyMessage.toolCallId != toolCallId ||
          historyMessage.toolResult == null) {
        return false;
      }

      final rows = tx.db.select(
        '''
        SELECT id, data, message_id, turn_id, history_status, input_kind,
               request_id, run_id, superseded_by_turn_id
        FROM messages
        WHERE session_id = ?
          AND (history_status = 'active' OR history_status IS NULL)
        ORDER BY id ASC
        ''',
        [sessionId],
      );
      Message? durableToolMessage;
      for (final row in rows) {
        final message = MessageHistoryIdentity.fromRow(row);
        if (message.role == MessageRole.tool &&
            message.toolCallId == toolCallId) {
          durableToolMessage = message;
          break;
        }
      }

      final metadata = Map<String, dynamic>.from(active.continuationMetadata);
      final richResults = Map<String, dynamic>.from(
        metadata['completed_tool_results_v2'] as Map? ?? const {},
      );
      final rawEnvelope = richResults[toolCallId];
      if (durableToolMessage != null) {
        if (jsonEncode(durableToolMessage.toolResult?.toJson()) !=
            jsonEncode(historyMessage.toolResult!.toJson())) {
          return false;
        }
        if (rawEnvelope != null) {
          richResults.remove(toolCallId);
          _storeRichCheckpointMap(metadata, richResults);
          _workItems.transitionWorkItemState(
            workItemId: workItemId,
            fromState: active.state,
            toState: active.state,
            continuationMetadata: metadata,
            transaction: tx,
          );
        }
        return true;
      }
      if (rawEnvelope is! Map) return false;
      final envelope = Map<String, dynamic>.from(rawEnvelope);
      final rawResult = envelope['result'];
      if (envelope['schema_version'] != 2 ||
          envelope['session_id'] != sessionId ||
          envelope['work_item_id'] != workItemId ||
          envelope['run_id'] != runId ||
          envelope['generation'] != generation ||
          envelope['tool_call_id'] != toolCallId ||
          rawResult is! Map ||
          jsonEncode(rawResult) !=
              jsonEncode(historyMessage.toolResult!.toJson())) {
        return false;
      }

      MessageHistoryIdentity.persist(tx.db, sessionId, historyMessage);
      SessionHistoryRevisionRepository.bumpDatabase(tx.db, sessionId);
      SuspendedCheckpointRepository.deleteByToolCallId(tx.db, toolCallId);
      richResults.remove(toolCallId);
      _storeRichCheckpointMap(metadata, richResults);
      _workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: active.state,
        toState: active.state,
        continuationMetadata: metadata,
        transaction: tx,
      );
      return true;
    });
  }

  static void _storeRichCheckpointMap(
    Map<String, dynamic> metadata,
    Map<String, dynamic> richResults,
  ) {
    if (richResults.isEmpty) {
      metadata.remove('completed_tool_results_v2');
    } else {
      metadata['completed_tool_results_v2'] = richResults;
    }
  }

  /// Commits cancelled tool terminals for the exact active run owner.
  ///
  /// Checkpoint outputs and their history messages are written in one
  /// transaction. A completed tool, stale run/generation, or repeated call is
  /// a no-op, so cancellation can never replace another terminal outcome or
  /// emit a second revision.
  ToolTerminalCommitResult commitCancelledToolTerminals({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Map<String, Map<String, dynamic>> checkpointOutputs,
    required Map<String, Message> historyMessages,
  }) => commitToolTerminals(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    checkpointOutputs: checkpointOutputs,
    historyMessages: historyMessages,
  );

  ToolTerminalCommitResult commitToolTerminals({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Map<String, Map<String, dynamic>> checkpointOutputs,
    required Map<String, Message> historyMessages,
  }) => _toolTerminals.commit(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    checkpointOutputs: checkpointOutputs,
    historyMessages: historyMessages,
  );

  /// Commits cancelled tool terminals on a caller-owned transaction, so the
  /// atomic send-now promotion can compose them with its own writes.
  ToolTerminalCommitResult commitToolTerminalsInTransaction(
    AgentStateTransaction transaction, {
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Map<String, Map<String, dynamic>> checkpointOutputs,
    required Map<String, Message> historyMessages,
    bool allowParkedOwner = false,
  }) => _toolTerminals.commitInTransaction(
    transaction,
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    checkpointOutputs: checkpointOutputs,
    historyMessages: historyMessages,
    allowParkedOwner: allowParkedOwner,
  );

  void _persistAssistantResult(
    AgentStateTransaction transaction, {
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required Message assistantResult,
  }) {
    final rows = transaction.db.select(
      '''
      SELECT id, data, message_id, turn_id, history_status, input_kind,
             request_id, run_id, superseded_by_turn_id
      FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      ''',
      [sessionId],
    );
    int? matchingMessageId;
    Message? matchingMessage;
    for (final row in rows) {
      final message = MessageHistoryIdentity.fromRow(row);
      if (message.role != MessageRole.assistant) continue;
      final metadata = message.metadata;
      if (metadata?['terminal_work_item_id'] == workItemId ||
          metadata?['run_id'] == runId) {
        matchingMessageId = row['id'] as int;
        matchingMessage = message;
        break;
      }
    }

    final durableResult = (matchingMessage ?? assistantResult).copyWith(
      content: assistantResult.content,
      metadata: {
        ...?matchingMessage?.metadata,
        ...?assistantResult.metadata,
        'run_id': runId,
        'terminal_work_item_id': workItemId,
        'terminal_generation': generation,
        // Completion instant of this reply, written only here by the
        // terminal commit (card 773): request metadata such as the user's
        // send received_at is never copied into it, so history projection
        // shows the completion minute instead of a synthetic offset after
        // a reopen. An existing stamp (repeated commit) is kept, never
        // resampled.
        if (matchingMessage?.metadata?['completed_at'] == null &&
            assistantResult.metadata?['completed_at'] == null)
          'completed_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
    if (matchingMessageId == null) {
      MessageHistoryIdentity.persist(transaction.db, sessionId, durableResult);
      SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
    } else {
      MessageHistoryIdentity.persist(
        transaction.db,
        sessionId,
        durableResult,
        sqliteId: matchingMessageId,
      );
      // The in-place stamp changes durable history: revision-keyed history
      // caches must not keep serving the unstamped copy.
      SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
    }
  }

  SessionExecutionMutation<SessionWorkItem?> claimNext(
    String sessionId, {
    bool isResume = false,
    SessionWorkState? toState,
    String? expectedWorkItemId,
  }) {
    final mutation = _state.transaction((tx) {
      final targetState =
          toState ??
          (isResume ? SessionWorkState.resuming : SessionWorkState.running);
      final item = _workItems.claimNextQueuedWorkItem(
        sessionId,
        toState: targetState,
        expectedWorkItemId: expectedWorkItemId,
        transaction: tx,
      );
      return SessionExecutionMutation(
        value: item,
        execution: _recomputeInTransaction(sessionId, tx),
        applied: item != null,
      );
    });
    _publish(mutation.execution);
    return mutation;
  }

  SessionExecutionMutation<SessionWorkItem> transitionWorkItem({
    required String workItemId,
    required SessionWorkState fromState,
    required SessionWorkState toState,
    int? attempt,
    Map<String, dynamic>? continuationMetadata,
    String? providerInstanceId,
    String? modelId,
  }) {
    final mutation = _state.transaction((tx) {
      final current = _workItems.findWorkItem(workItemId);
      if (current == null) {
        throw StateError('Work item $workItemId not found');
      }
      _workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: fromState,
        toState: toState,
        attempt: attempt,
        continuationMetadata: continuationMetadata,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        transaction: tx,
      );
      return SessionExecutionMutation(
        value: _workItems.findWorkItem(workItemId)!,
        execution: _recomputeInTransaction(current.sessionId, tx),
        applied: true,
      );
    });
    _publish(mutation.execution);
    return mutation;
  }

  /// Applies a callback-owned transition only while [workItemId] is still the
  /// session's active durable owner. A stale generation becomes a no-op and
  /// cannot mutate the aggregate for a newer run.
  SessionExecutionMutation<SessionWorkItem?> transitionOwnedWorkItem({
    required String sessionId,
    required String workItemId,
    required SessionWorkState toState,
  }) {
    final mutation = _state.transaction((tx) {
      final active = _workItems.findActiveWorkItem(sessionId);
      if (active == null || active.workItemId != workItemId) {
        return SessionExecutionMutation(
          value: active,
          execution: SessionExecutionSnapshotChange(
            snapshot: _snapshots.getSnapshot(sessionId),
            changed: false,
          ),
          applied: false,
        );
      }
      _workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: active.state,
        toState: toState,
        transaction: tx,
      );
      return SessionExecutionMutation(
        value: _workItems.findWorkItem(workItemId),
        execution: _recomputeInTransaction(sessionId, tx),
        applied: true,
      );
    });
    _publish(mutation.execution);
    return mutation;
  }

  SessionExecutionSnapshotChange markStopping(
    String sessionId, {
    String? expectedWorkItemId,
  }) {
    final change = _state.transaction((tx) {
      final representative = _representativeWorkItem(sessionId);
      if (expectedWorkItemId != null &&
          representative?.workItemId != expectedWorkItemId) {
        return SessionExecutionSnapshotChange(
          snapshot: _snapshots.getSnapshot(sessionId),
          changed: false,
        );
      }
      return _snapshots.updateSnapshot(
        sessionId: sessionId,
        state: SessionExecutionState.stopping,
        workItemId: representative?.workItemId,
        requestId: representative?.requestId,
        transaction: tx,
        turnStartedAt: representative?.createdAt,
      );
    });
    _publish(change);
    return change;
  }

  SessionExecutionSnapshotChange cancelAll(
    String sessionId, {
    bool publish = true,
  }) {
    final change = _state.transaction((tx) {
      _workItems.cancelAllActiveAndQueuedWorkItems(sessionId, transaction: tx);
      return _recomputeInTransaction(sessionId, tx, preserveStopping: false);
    });
    if (publish) _publish(change);
    return change;
  }

  SessionExecutionSnapshotChange cancelWorkItems(
    String sessionId,
    Iterable<String> workItemIds, {
    bool publish = true,
  }) {
    final change = _state.transaction((tx) {
      _workItems.cancelWorkItems(workItemIds, transaction: tx);
      return _recomputeInTransaction(sessionId, tx, preserveStopping: false);
    });
    if (publish) _publish(change);
    return change;
  }

  SessionExecutionSnapshotChange recompute(String sessionId) {
    final change = _state.transaction(
      (tx) => _recomputeInTransaction(sessionId, tx),
    );
    _publish(change);
    return change;
  }

  /// Rebuilds a snapshot from durable work after a process restart.
  ///
  /// Unlike normal recomputation this deliberately does not preserve the
  /// transient `stopping` projection: the new process derives authority from
  /// the work rows it actually restored.
  SessionExecutionSnapshotChange normalizeAfterRestart(String sessionId) {
    final change = _state.transaction(
      (tx) => _recomputeInTransaction(sessionId, tx, preserveStopping: false),
    );
    _publish(change);
    return change;
  }

  void _publish(SessionExecutionSnapshotChange change) {
    if (change.changed) {
      _changes.add(change.snapshot);
    }
  }

  /// Publishes a snapshot change committed atomically by another aggregate
  /// coordinator on the same state database.
  ///
  /// Automatic failover owns a cross-table transaction that includes the
  /// work-item claim, route mutation, and execution snapshot. It delegates
  /// the post-commit notification here so every execution transition still
  /// leaves through the single authoritative [changes] stream.
  void publishCommittedChange(SessionExecutionSnapshotChange change) {
    _publish(change);
  }

  /// Recomputes the session snapshot on a caller-owned transaction and returns
  /// the change for deferred post-commit publication.
  SessionExecutionSnapshotChange recomputeCommittedInTransaction(
    String sessionId,
    AgentStateTransaction transaction, {
    bool preserveStopping = false,
  }) => _recomputeInTransaction(
    sessionId,
    transaction,
    preserveStopping: preserveStopping,
  );

  SessionExecutionSnapshotChange _recomputeInTransaction(
    String sessionId,
    AgentStateTransaction transaction, {
    bool preserveStopping = true,
  }) {
    final currentSnapshot = _snapshots.getSnapshot(sessionId);
    if (preserveStopping &&
        currentSnapshot.state == SessionExecutionState.stopping) {
      return SessionExecutionSnapshotChange(
        snapshot: currentSnapshot,
        changed: false,
      );
    }
    final active = _workItems.findActiveWorkItem(sessionId);
    if (active != null) {
      return _snapshots.updateSnapshot(
        sessionId: sessionId,
        state: _executionStateFor(active.state),
        workItemId: active.workItemId,
        requestId: active.requestId,
        transaction: transaction,
        turnStartedAt: active.createdAt,
      );
    }
    final manual = manualOwners.update(sessionId, transaction, _snapshots);
    if (manual != null) return manual;
    final queued = _workItems.findQueuedWorkItems(sessionId);
    if (queued.isNotEmpty) {
      final head = queued.first;
      return _snapshots.updateSnapshot(
        sessionId: sessionId,
        state: SessionExecutionState.queued,
        workItemId: head.workItemId,
        requestId: head.requestId,
        transaction: transaction,
        turnStartedAt: head.createdAt,
      );
    }
    return _snapshots.updateSnapshot(
      sessionId: sessionId,
      state: SessionExecutionState.idle,
      transaction: transaction,
    );
  }

  SessionWorkItem? _representativeWorkItem(String sessionId) {
    return _workItems.findActiveWorkItem(sessionId) ??
        _workItems.findQueuedWorkItems(sessionId).firstOrNull;
  }

  static SessionExecutionState _executionStateFor(SessionWorkState state) {
    return switch (state) {
      SessionWorkState.running => SessionExecutionState.running,
      SessionWorkState.waiting => SessionExecutionState.waiting,
      SessionWorkState.blocked => SessionExecutionState.blocked,
      SessionWorkState.resuming => SessionExecutionState.resuming,
      SessionWorkState.queued => SessionExecutionState.queued,
      SessionWorkState.completed ||
      SessionWorkState.cancelled => SessionExecutionState.idle,
    };
  }
}

class SessionExecutionMutation<T> {
  final T value;
  final SessionExecutionSnapshotChange execution;
  final bool applied;

  const SessionExecutionMutation({
    required this.value,
    required this.execution,
    required this.applied,
  });
}

enum TerminalCommitOutcome {
  committed,
  staleOwner,
  recoveryOwnsState,
  persistenceFailed,
}
