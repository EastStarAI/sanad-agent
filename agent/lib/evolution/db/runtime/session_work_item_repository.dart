import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart';
import '../persisted_runtime_state_repository.dart';
import '../agent_state_database.dart';
import 'precommitted_root_release.dart';

/// Work-item CRUD and FIFO/accessatomic transition graph for the
/// `session_work_items` table — the single durable source of truth for
/// queued and active runtime work (Gate C.1).
///
/// Shares the same `AgentStateDatabase` connection as
/// [`RuntimeStateRepository`] and other runtime repositories so that
/// cross-table cleanup operations stay atomic.
class SessionWorkItemRepository {
  final AgentStateDatabase _state;

  static const String _restorableStatesSql =
      "('queued', 'running', 'waiting', 'blocked', 'resuming')";

  Database get _db => _state.db;

  static const Map<SessionWorkState, Set<SessionWorkState>>
  _allowedTransitions = {
    SessionWorkState.queued: {
      SessionWorkState.queued,
      SessionWorkState.running,
      SessionWorkState.resuming,
      SessionWorkState.cancelled,
    },
    SessionWorkState.running: {
      SessionWorkState.queued,
      SessionWorkState.running,
      SessionWorkState.waiting,
      SessionWorkState.blocked,
      SessionWorkState.completed,
      SessionWorkState.cancelled,
    },
    SessionWorkState.waiting: {
      SessionWorkState.waiting,
      SessionWorkState.resuming,
      SessionWorkState.blocked,
      SessionWorkState.cancelled,
    },
    SessionWorkState.blocked: {
      SessionWorkState.blocked,
      SessionWorkState.resuming,
      SessionWorkState.cancelled,
    },
    SessionWorkState.resuming: {
      SessionWorkState.resuming,
      SessionWorkState.waiting,
      SessionWorkState.blocked,
      SessionWorkState.completed,
      SessionWorkState.cancelled,
    },
    SessionWorkState.completed: {SessionWorkState.completed},
    SessionWorkState.cancelled: {SessionWorkState.cancelled},
  };

  SessionWorkItemRepository(this._state);

  @visibleForTesting
  Database get db => _db;

  /// Inserts a new work item into the database.
  void insertWorkItem(
    SessionWorkItem item, {
    AgentStateTransaction? transaction,
  }) {
    final db = transaction?.db ?? _db;
    db.execute(
      '''
      INSERT INTO session_work_items (
        work_item_id, session_id, request_id, sequence,
        provider_instance_id, model_id, workspace_id,
        payload_json, attempt, state, continuation_metadata,
        created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        item.workItemId,
        item.sessionId,
        item.requestId,
        item.sequence,
        item.providerInstanceId,
        item.modelId,
        item.workspaceId,
        jsonEncode(item.payload),
        item.attempt,
        item.state.name,
        jsonEncode(item.continuationMetadata),
        item.createdAt.toUtc().toIso8601String(),
        item.updatedAt.toUtc().toIso8601String(),
      ],
    );
  }

  /// Inserts a work item while assigning the next FIFO sequence atomically
  /// inside the same transaction.
  SessionWorkItem enqueueWorkItem({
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
    AgentStateTransaction? transaction,
  }) {
    SessionWorkItem enqueue(AgentStateTransaction tx) {
      final seq = _nextWorkItemSeqInTransaction(sessionId, tx: tx);
      final now = DateTime.now();
      final item = SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        sequence: seq,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        workspaceId: workspaceId,
        payload: payload,
        attempt: attempt,
        state: state,
        continuationMetadata: continuationMetadata,
        createdAt: now,
        updatedAt: now,
      );
      insertWorkItem(item, transaction: tx);
      return item;
    }

    return transaction == null
        ? _state.transaction(enqueue)
        : enqueue(transaction);
  }

  /// Finds a work item by ID.
  SessionWorkItem? findWorkItem(
    String workItemId, {
    AgentStateTransaction? transaction,
  }) {
    final rows = (transaction?.db ?? _db).select(
      'SELECT * FROM session_work_items WHERE work_item_id = ?',
      [workItemId],
    );
    if (rows.isEmpty) return null;
    return SessionWorkItem.fromRow(rows.first);
  }

  SessionWorkItem? findByRequestId(
    String sessionId,
    String requestId, {
    AgentStateTransaction? transaction,
  }) {
    final rows = (transaction?.db ?? _db).select(
      '''SELECT * FROM session_work_items
         WHERE session_id = ? AND request_id = ? LIMIT 1''',
      [sessionId, requestId],
    );
    return rows.isEmpty ? null : SessionWorkItem.fromRow(rows.first);
  }

  /// Finds the single active (non-terminal) work item for a session, or null.
  SessionWorkItem? findActiveWorkItem(String sessionId) {
    final rows = _db.select(
      '''
      SELECT * FROM session_work_items
      WHERE session_id = ?
        AND state IN ('running', 'resuming', 'waiting', 'blocked')
      LIMIT 1
      ''',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    return SessionWorkItem.fromRow(rows.first);
  }

  /// Whether the session's active work item still executes [toolCallId].
  ///
  /// The work item's `currently_executing_tools` is the durable ownership of an
  /// in-flight call: session recovery replays it or terminalizes it, so another
  /// owner must not delete the checkpoint it is working from.
  bool isExecutingTool(String sessionId, String toolCallId) {
    final active = findActiveWorkItem(sessionId);
    if (active == null) return false;
    final executing =
        active.continuationMetadata['currently_executing_tools'] as List? ??
        const [];
    return executing.contains(toolCallId);
  }

  /// Finds all queued work items in FIFO order.
  List<SessionWorkItem> findQueuedWorkItems(String sessionId) {
    final rows = _db.select(
      '''
      SELECT * FROM session_work_items
      WHERE session_id = ?
        AND state = 'queued'
      ORDER BY sequence ASC
      ''',
      [sessionId],
    );
    return rows.map(SessionWorkItem.fromRow).toList();
  }

  /// Atomically claims the oldest queued work item for a session by moving it
  /// to [toState]. Returns the claimed item after transition, or null when no
  /// queued item exists.
  /// Claims the oldest queued row, but only when it is [expectedWorkItemId].
  ///
  /// The expected-head check runs inside the claim transaction, before the
  /// row is mutated, so a stale FIFO entry can never promote a different item.
  SessionWorkItem? claimNextQueuedWorkItem(
    String sessionId, {
    SessionWorkState toState = SessionWorkState.running,
    String? expectedWorkItemId,
    AgentStateTransaction? transaction,
  }) {
    final allowedTargets = {
      SessionWorkState.running,
      SessionWorkState.resuming,
      SessionWorkState.cancelled,
    };
    if (!allowedTargets.contains(toState)) {
      throw Exception(
        'claimNextQueuedWorkItem only supports queued -> running|resuming|cancelled',
      );
    }

    SessionWorkItem? claim(AgentStateTransaction tx) {
      final activeRows = tx.db.select(
        '''
        SELECT work_item_id FROM session_work_items
        WHERE session_id = ?
          AND state IN ('running', 'resuming', 'waiting', 'blocked')
        LIMIT 1
        ''',
        [sessionId],
      );
      if (activeRows.isNotEmpty) {
        return null;
      }

      final rows = tx.db.select(
        '''
        SELECT * FROM session_work_items
        WHERE session_id = ?
          AND state = 'queued'
        ORDER BY sequence ASC
        LIMIT 1
        ''',
        [sessionId],
      );
      if (rows.isEmpty) {
        return null;
      }

      final current = SessionWorkItem.fromRow(rows.first);
      if (expectedWorkItemId != null &&
          current.workItemId != expectedWorkItemId) {
        return null;
      }
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET state = ?,
            updated_at = ?
        WHERE work_item_id = ?
          AND state = 'queued'
        ''',
        [
          toState.name,
          DateTime.now().toUtc().toIso8601String(),
          current.workItemId,
        ],
      );
      final claimedRows = tx.db.select(
        'SELECT * FROM session_work_items WHERE work_item_id = ?',
        [current.workItemId],
      );
      final claimed = claimedRows.isEmpty
          ? null
          : SessionWorkItem.fromRow(claimedRows.first);
      return claimed;
    }

    return transaction == null ? _state.transaction(claim) : claim(transaction);
  }

  /// Rewrites the route for every non-terminal queued item atomically.
  void rewriteQueuedWorkItemRoute(
    String sessionId, {
    String? providerInstanceId,
    String? modelId,
    AgentStateTransaction? transaction,
  }) {
    void rewrite(AgentStateTransaction tx) {
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET provider_instance_id = COALESCE(?, provider_instance_id),
            model_id = COALESCE(?, model_id),
            updated_at = ?
        WHERE session_id = ? AND state = 'queued'
        ''',
        [
          providerInstanceId,
          modelId,
          DateTime.now().toUtc().toIso8601String(),
          sessionId,
        ],
      );
    }

    transaction == null ? _state.transaction(rewrite) : rewrite(transaction);
  }

  /// Gate E.2: rewrites the provider/model route for every non-terminal work
  /// item (queued, running, waiting, blocked, resuming) atomically. Used
  /// when the user changes provider/model after a restart so all outstanding
  /// work adopts the new route instead of only queued items.
  void rewriteAllNonTerminalWorkItemRoute(
    String sessionId, {
    String? providerInstanceId,
    String? modelId,
    AgentStateTransaction? transaction,
  }) {
    void rewrite(AgentStateTransaction tx) {
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET provider_instance_id = COALESCE(?, provider_instance_id),
            model_id = COALESCE(?, model_id),
            updated_at = ?
        WHERE session_id = ?
          AND state IN ('queued', 'running', 'waiting', 'blocked', 'resuming')
        ''',
        [
          providerInstanceId,
          modelId,
          DateTime.now().toUtc().toIso8601String(),
          sessionId,
        ],
      );
    }

    transaction == null ? _state.transaction(rewrite) : rewrite(transaction);
  }

  /// Finds all work items for a session.
  List<SessionWorkItem> findAllWorkItems(String sessionId) {
    final rows = _db.select(
      'SELECT * FROM session_work_items WHERE session_id = ? ORDER BY sequence ASC',
      [sessionId],
    );
    return rows.map(SessionWorkItem.fromRow).toList();
  }

  /// Finds only work that startup recovery can reconstruct or reclassify.
  /// Terminal history remains queryable through [findAllWorkItems] but is not
  /// decoded during daemon bootstrap.
  List<SessionWorkItem> findRestorableWorkItems(String sessionId) {
    final rows = _db.select(
      '''SELECT * FROM session_work_items
         WHERE session_id = ? AND state IN $_restorableStatesSql
         ORDER BY sequence ASC''',
      [sessionId],
    );
    return rows.map(SessionWorkItem.fromRow).toList();
  }

  /// Finds all distinct session IDs that have work items.
  List<String> findAllSessionIdsWithWorkItems() {
    final rows = _db.select(
      'SELECT DISTINCT session_id FROM session_work_items',
    );
    return rows.map((r) => r['session_id'] as String).toList();
  }

  /// Finds live sessions that have queued or active work relevant to restart.
  /// Legacy orphan rows are ignored without requiring a startup delete pass.
  List<String> findSessionIdsWithRestorableWorkItems() {
    final rows = _db.select('''SELECT DISTINCT wi.session_id
         FROM session_work_items wi
         INNER JOIN sessions s ON s.session_id = wi.session_id
         WHERE wi.state IN $_restorableStatesSql''');
    return rows.map((row) => row['session_id'] as String).toList();
  }

  /// Performs an atomic state transition with validation.
  void transitionWorkItemState({
    required String workItemId,
    required SessionWorkState fromState,
    required SessionWorkState toState,
    int? attempt,
    Map<String, dynamic>? continuationMetadata,
    String? providerInstanceId,
    String? modelId,
    AgentStateTransaction? transaction,
  }) {
    void transition(AgentStateTransaction tx) {
      final rows = tx.db.select(
        'SELECT session_id, request_id, state, attempt, continuation_metadata, provider_instance_id, model_id FROM session_work_items WHERE work_item_id = ?',
        [workItemId],
      );
      if (rows.isEmpty) {
        throw Exception('Work item $workItemId not found');
      }
      final current = rows.first;
      final currentState = current['state'] as String;
      if (currentState != fromState.name) {
        throw Exception(
          'Invalid state transition for $workItemId: expected ${fromState.name}, got $currentState',
        );
      }
      final allowedTargets = _allowedTransitions[fromState] ?? const {};
      if (!allowedTargets.contains(toState)) {
        throw Exception(
          'Transition ${fromState.name} -> ${toState.name} is not allowed for $workItemId',
        );
      }

      final nextAttempt = attempt ?? current['attempt'] as int;
      final nextMeta = continuationMetadata != null
          ? jsonEncode(continuationMetadata)
          : current['continuation_metadata'] as String;
      final nextProvider =
          providerInstanceId ?? current['provider_instance_id'] as String?;
      final nextModel = modelId ?? current['model_id'] as String?;

      tx.db.execute(
        '''
        UPDATE session_work_items
        SET state = ?,
            attempt = ?,
            continuation_metadata = ?,
            provider_instance_id = ?,
            model_id = ?,
            updated_at = ?
        WHERE work_item_id = ?
        ''',
        [
          toState.name,
          nextAttempt,
          nextMeta,
          nextProvider,
          nextModel,
          DateTime.now().toUtc().toIso8601String(),
          workItemId,
        ],
      );
      if (toState == SessionWorkState.cancelled) {
        PrecommittedRootRelease.releaseInTransaction(
          tx,
          current['session_id'] as String,
          [current['request_id'] as String?],
        );
      }
    }

    transaction == null
        ? _state.transaction(transition)
        : transition(transaction);
  }

  /// Directly updates other mutable fields of a work item.
  void updateWorkItem(
    SessionWorkItem item, {
    AgentStateTransaction? transaction,
  }) {
    final db = transaction?.db ?? _db;
    db.execute(
      '''
      UPDATE session_work_items
      SET provider_instance_id = ?,
          model_id = ?,
          workspace_id = ?,
          payload_json = ?,
          attempt = ?,
          state = ?,
          continuation_metadata = ?,
          updated_at = ?
      WHERE work_item_id = ?
      ''',
      [
        item.providerInstanceId,
        item.modelId,
        item.workspaceId,
        jsonEncode(item.payload),
        item.attempt,
        item.state.name,
        jsonEncode(item.continuationMetadata),
        DateTime.now().toUtc().toIso8601String(),
        item.workItemId,
      ],
    );
  }

  /// Deletes a specific work item.
  void deleteWorkItem(String workItemId) {
    _state.transaction((tx) {
      final rows = tx.db.select(
        'SELECT session_id, request_id FROM session_work_items WHERE work_item_id = ?',
        [workItemId],
      );
      tx.db.execute('DELETE FROM session_work_items WHERE work_item_id = ?', [
        workItemId,
      ]);
      if (rows.isNotEmpty) {
        PrecommittedRootRelease.releaseInTransaction(
          tx,
          rows.first['session_id'] as String,
          [rows.first['request_id'] as String?],
        );
      }
    });
  }

  /// Deletes all work items for a session.
  void deleteAllWorkItemsForSession(String sessionId) {
    _state.transaction((tx) {
      final requestIds = tx.db
          .select(
            'SELECT DISTINCT request_id FROM session_work_items WHERE session_id = ?',
            [sessionId],
          )
          .map((row) => row['request_id'] as String?)
          .toList(growable: false);
      tx.db.execute('DELETE FROM session_work_items WHERE session_id = ?', [
        sessionId,
      ]);
      PrecommittedRootRelease.releaseInTransaction(tx, sessionId, requestIds);
    });
  }

  /// Returns the next sequence number for a session.
  int nextWorkItemSeq(String sessionId) {
    return _nextWorkItemSeqInTransaction(sessionId);
  }

  /// Cancels all active and queued work items for a session.
  void cancelAllActiveAndQueuedWorkItems(
    String sessionId, {
    AgentStateTransaction? transaction,
  }) {
    void cancel(AgentStateTransaction tx) {
      final requestIds = tx.db
          .select(
            '''SELECT request_id FROM session_work_items
               WHERE session_id = ?
                 AND state IN ('queued', 'running', 'waiting', 'blocked', 'resuming')''',
            [sessionId],
          )
          .map((row) => row['request_id'] as String?)
          .toList(growable: false);
      tx.db.execute(
        '''
      UPDATE session_work_items
      SET state = 'cancelled',
          updated_at = ?
      WHERE session_id = ?
        AND state IN ('queued', 'running', 'waiting', 'blocked', 'resuming')
      ''',
        [DateTime.now().toUtc().toIso8601String(), sessionId],
      );
      PrecommittedRootRelease.releaseInTransaction(tx, sessionId, requestIds);
    }

    transaction == null ? _state.transaction(cancel) : cancel(transaction);
  }

  void cancelWorkItems(
    Iterable<String> workItemIds, {
    AgentStateTransaction? transaction,
  }) {
    final ids = workItemIds.toSet().toList(growable: false);
    if (ids.isEmpty) return;
    void cancel(AgentStateTransaction tx) {
      final placeholders = List.filled(ids.length, '?').join(', ');
      final rows = tx.db.select(
        '''SELECT session_id, request_id FROM session_work_items
           WHERE work_item_id IN ($placeholders)
             AND state IN ('queued', 'running', 'waiting', 'blocked', 'resuming')''',
        ids,
      );
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET state = 'cancelled', updated_at = ?
        WHERE work_item_id IN ($placeholders)
          AND state IN ('queued', 'running', 'waiting', 'blocked', 'resuming')
        ''',
        [DateTime.now().toUtc().toIso8601String(), ...ids],
      );
      final bySession = <String, List<String?>>{};
      for (final row in rows) {
        bySession
            .putIfAbsent(row['session_id'] as String, () => <String?>[])
            .add(row['request_id'] as String?);
      }
      for (final entry in bySession.entries) {
        PrecommittedRootRelease.releaseInTransaction(
          tx,
          entry.key,
          entry.value,
        );
      }
    }

    transaction == null ? _state.transaction(cancel) : cancel(transaction);
  }

  /// Cancels only active (non-queued, non-terminal) work items.
  ///
  /// Plan 566 atomic send-now interrupts the active turn while preserving
  /// every FIFO queued item, so it uses this narrow transition instead of the
  /// queued-inclusive `cancelWorkItems`.
  void cancelActiveWorkItems(
    String sessionId,
    Iterable<String> workItemIds, {
    AgentStateTransaction? transaction,
  }) {
    final ids = workItemIds.toSet().toList(growable: false);
    if (ids.isEmpty) return;
    void cancel(AgentStateTransaction tx) {
      final placeholders = List.filled(ids.length, '?').join(', ');
      final requestIds = tx.db
          .select(
            '''SELECT request_id FROM session_work_items
               WHERE session_id = ?
                 AND work_item_id IN ($placeholders)
                 AND state IN ('running', 'waiting', 'blocked', 'resuming')''',
            [sessionId, ...ids],
          )
          .map((row) => row['request_id'] as String?)
          .toList(growable: false);
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET state = 'cancelled', updated_at = ?
        WHERE session_id = ?
          AND work_item_id IN ($placeholders)
          AND state IN ('running', 'waiting', 'blocked', 'resuming')
        ''',
        [DateTime.now().toUtc().toIso8601String(), sessionId, ...ids],
      );
      PrecommittedRootRelease.releaseInTransaction(
        tx,
        sessionId,
        requestIds,
      );
    }

    transaction == null ? _state.transaction(cancel) : cancel(transaction);
  }

  /// Shifts every queued work item's FIFO sequence by [delta], freeing the
  /// head range for promoted pending-steer rows.
  void shiftQueuedWorkItemSequences(
    String sessionId,
    int delta, {
    AgentStateTransaction? transaction,
  }) {
    if (delta == 0) return;
    void shift(AgentStateTransaction tx) {
      tx.db.execute(
        '''
        UPDATE session_work_items
        SET sequence = sequence + ?, updated_at = ?
        WHERE session_id = ? AND state = 'queued'
        ''',
        [delta, DateTime.now().toUtc().toIso8601String(), sessionId],
      );
    }

    transaction == null ? _state.transaction(shift) : shift(transaction);
  }

  /// Inserts or revives a queued work item for an explicit `(session_id,
  /// request_id)` at [sequence].
  ///
  /// Queue-to-steer promotion leaves a cancelled row with the same request id;
  /// promoting that pending steer revives the row instead of colliding with
  /// `UNIQUE(session_id, request_id)`. A fresh work item is inserted when no
  /// row exists yet. Returns the durable row (its work item id is the
  /// authoritative one for in-memory queue ownership).
  SessionWorkItem upsertPromotedQueuedWorkItem({
    required String workItemId,
    required String sessionId,
    required String requestId,
    required int sequence,
    String? providerInstanceId,
    String? modelId,
    String? workspaceId,
    required Map<String, dynamic> payload,
    AgentStateTransaction? transaction,
  }) {
    SessionWorkItem upsert(AgentStateTransaction tx) {
      final now = DateTime.now();
      final existingRows = tx.db.select(
        '''SELECT * FROM session_work_items
           WHERE session_id = ? AND request_id = ? LIMIT 1''',
        [sessionId, requestId],
      );
      if (existingRows.isNotEmpty) {
        final existingId = existingRows.first['work_item_id'] as String;
        tx.db.execute(
          '''
          UPDATE session_work_items
          SET state = 'queued', sequence = ?, provider_instance_id = ?,
              model_id = ?, workspace_id = ?, payload_json = ?, attempt = 0,
              continuation_metadata = '{}', updated_at = ?
          WHERE work_item_id = ?
          ''',
          [
            sequence,
            providerInstanceId,
            modelId,
            workspaceId,
            jsonEncode(payload),
            now.toUtc().toIso8601String(),
            existingId,
          ],
        );
        final rows = tx.db.select(
          'SELECT * FROM session_work_items WHERE work_item_id = ?',
          [existingId],
        );
        return SessionWorkItem.fromRow(rows.first);
      }
      final item = SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        sequence: sequence,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
        workspaceId: workspaceId,
        payload: payload,
        attempt: 0,
        state: SessionWorkState.queued,
        createdAt: now,
        updatedAt: now,
      );
      insertWorkItem(item, transaction: tx);
      return item;
    }

    return transaction == null ? _state.transaction(upsert) : upsert(transaction);
  }

  bool cancelQueuedWorkItem(
    String sessionId,
    String requestId, {
    AgentStateTransaction? transaction,
  }) {
    bool cancel(AgentStateTransaction tx) {
      tx.db.execute(
        '''UPDATE session_work_items
           SET state = 'cancelled', updated_at = ?
           WHERE session_id = ? AND request_id = ? AND state = 'queued' ''',
        [DateTime.now().toUtc().toIso8601String(), sessionId, requestId],
      );
      final changed = tx.db.updatedRows == 1;
      if (changed) {
        PrecommittedRootRelease.releaseInTransaction(tx, sessionId, [
          requestId,
        ]);
      }
      return changed;
    }

    return transaction == null
        ? _state.transaction(cancel)
        : cancel(transaction);
  }

  /// Finds legacy/FK-off work-item rows whose owning session is absent.
  ///
  /// Discovery is separate from deletion so post-ready maintenance can delete
  /// bounded batches and yield to user work between them.
  List<String> findOrphanedWorkItemIds() {
    final rows = _db.select('''
      SELECT wi.work_item_id
      FROM session_work_items wi
      WHERE NOT EXISTS (
        SELECT 1 FROM sessions s WHERE s.session_id = wi.session_id
      )
      ''');
    return rows.map((row) => row['work_item_id'] as String).toList();
  }

  /// Deletes a previously discovered orphan batch, rechecking ownership so a
  /// newly created matching session cannot be removed accidentally.
  int deleteOrphanedWorkItemBatch(
    Iterable<String> workItemIds, {
    AgentStateTransaction? transaction,
  }) {
    final ids = workItemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    int cleanup(AgentStateTransaction tx) {
      final placeholders = List.filled(ids.length, '?').join(', ');
      tx.db.execute('''
        DELETE FROM session_work_items
        WHERE work_item_id IN ($placeholders)
          AND NOT EXISTS (
            SELECT 1 FROM sessions s
            WHERE s.session_id = session_work_items.session_id
          )
        ''', ids);
      return tx.db.updatedRows;
    }

    return transaction == null
        ? _state.transaction(cleanup)
        : cleanup(transaction);
  }

  /// Deletes all currently discovered orphan rows. Production startup does not
  /// call this unbounded compatibility helper; deferred maintenance uses the
  /// bounded batch API above.
  int cleanupOrphanedWorkItems({AgentStateTransaction? transaction}) {
    final ids = findOrphanedWorkItemIds();
    return deleteOrphanedWorkItemBatch(ids, transaction: transaction);
  }

  /// Finds terminal rows strictly older than [cutoffUtc] without decoding
  /// payloads. The returned identities are safe to process in bounded batches.
  List<String> findTerminalWorkItemIdsOlderThan(DateTime cutoffUtc) {
    final rows = _db.select(
      '''
      SELECT work_item_id
      FROM session_work_items
      WHERE state IN ('completed', 'cancelled')
        AND updated_at < ?
      ORDER BY updated_at, work_item_id
      ''',
      [cutoffUtc.toUtc().toIso8601String()],
    );
    return rows.map((row) => row['work_item_id'] as String).toList();
  }

  /// Deletes a bounded terminal batch, rechecking state and cutoff so rows that
  /// changed after discovery cannot be removed.
  int deleteTerminalWorkItemBatch(
    Iterable<String> workItemIds,
    DateTime cutoffUtc, {
    AgentStateTransaction? transaction,
  }) {
    final ids = workItemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    int delete(AgentStateTransaction tx) {
      final placeholders = List.filled(ids.length, '?').join(', ');
      tx.db.execute(
        '''
        DELETE FROM session_work_items
        WHERE work_item_id IN ($placeholders)
          AND state IN ('completed', 'cancelled')
          AND updated_at < ?
        ''',
        [...ids, cutoffUtc.toUtc().toIso8601String()],
      );
      return tx.db.updatedRows;
    }

    return transaction == null
        ? _state.transaction(delete)
        : delete(transaction);
  }

  /// Deletes every currently eligible terminal row. Deferred production
  /// maintenance uses [deleteTerminalWorkItemBatch] instead.
  int deleteTerminalWorkItemsOlderThan(
    DateTime cutoffUtc, {
    AgentStateTransaction? transaction,
  }) {
    final ids = findTerminalWorkItemIdsOlderThan(cutoffUtc);
    return deleteTerminalWorkItemBatch(
      ids,
      cutoffUtc,
      transaction: transaction,
    );
  }

  int _nextWorkItemSeqInTransaction(
    String sessionId, {
    AgentStateTransaction? tx,
  }) {
    final rows = (tx?.db ?? _db).select(
      'SELECT MAX(sequence) AS max_seq FROM session_work_items WHERE session_id = ?',
      [sessionId],
    );
    final maxSeq = rows.first['max_seq'];
    if (maxSeq == null) return 0;
    return (maxSeq as int) + 1;
  }
}
