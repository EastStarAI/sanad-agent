import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../models/suspended_checkpoint.dart';
import 'agent_state_database.dart';
import 'sqlite_transaction.dart';

/// What removing a call's wait through its checkpoint row did.
///
/// [cancelled] means this removal won and ended an unresolved wait.
/// [alreadyResolved] means a claimed or answered wait owns the row, so Cancel
/// must write nothing. [noWait] means no checkpoint exists for the call.
enum WaitCancellationOutcome { cancelled, alreadyResolved, noWait }

/// Persistent storage for suspended checkpoints and work-item state.
class SuspendedCheckpointRepository {
  final AgentStateDatabase _state;

  SuspendedCheckpointRepository(this._state);

  Database get _db => _state.db;

  void saveSuspendedCheckpoint(SuspendedCheckpoint checkpoint) {
    final row = checkpoint.toRow();
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
      INSERT INTO suspended_checkpoints (
        checkpoint_id,
        session_id,
        request_id,
        tool_call_id,
        tool_name,
        status,
        tool_arguments,
        permission_payload,
        resolved_decision,
        created_at,
        updated_at
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(request_id) DO UPDATE SET
        checkpoint_id = excluded.checkpoint_id,
        session_id = excluded.session_id,
        tool_call_id = excluded.tool_call_id,
        tool_name = excluded.tool_name,
        status = excluded.status,
        tool_arguments = excluded.tool_arguments,
        permission_payload = excluded.permission_payload,
        resolved_decision = excluded.resolved_decision,
        updated_at = excluded.updated_at;
    ''',
        [
          row['checkpoint_id'],
          row['session_id'],
          row['request_id'],
          row['tool_call_id'],
          row['tool_name'],
          row['status'],
          row['tool_arguments'],
          row['permission_payload'],
          row['resolved_decision'],
          row['created_at'],
          row['updated_at'],
        ],
      );
    });
  }

  SuspendedCheckpoint? getSuspendedCheckpointByRequestId(String requestId) {
    final result = _db.select(
      'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
      [requestId],
    );
    if (result.isEmpty) {
      return null;
    }
    return SuspendedCheckpoint.fromRow(Map<String, Object?>.from(result.first));
  }

  /// Whether [requestId] is still waiting for its answer in [sessionId].
  ///
  /// This is the single owner of request openness: the checkpoint row is
  /// created when the question, permission, or secret is raised and leaves
  /// `awaiting_permission` on the first answer, cancel, timeout, or session
  /// deletion. A request moved to the background keeps the same row, so turn
  /// end, Stop of the turn, or a new turn never close it.
  bool isRequestOpen(String sessionId, String requestId) {
    if (sessionId.isEmpty || requestId.isEmpty) return false;
    final rows = _db.select(
      'SELECT 1 FROM suspended_checkpoints '
      'WHERE session_id = ? AND request_id = ? AND status = ? LIMIT 1',
      [sessionId, requestId, 'awaiting_permission'],
    );
    return rows.isNotEmpty;
  }

  /// Whether [sessionId] has any question, permission, or secret request
  /// still waiting for its answer, including one that moved to the background
  /// and waits for the user.
  bool hasOpenRequest(String sessionId) {
    if (sessionId.isEmpty) return false;
    final rows = _db.select(
      'SELECT 1 FROM suspended_checkpoints '
      'WHERE session_id = ? AND status = ? LIMIT 1',
      [sessionId, 'awaiting_permission'],
    );
    return rows.isNotEmpty;
  }

  List<SuspendedCheckpoint> listSuspendedCheckpoints({String? status}) {
    final result = status == null
        ? _db.select(
            'SELECT * FROM suspended_checkpoints ORDER BY created_at ASC',
          )
        : _db.select(
            'SELECT * FROM suspended_checkpoints WHERE status = ? ORDER BY created_at ASC',
            [status],
          );
    return result
        .map(
          (row) => SuspendedCheckpoint.fromRow(Map<String, Object?>.from(row)),
        )
        .toList(growable: false);
  }

  /// The resume boundary's status update, terminal delete, and fallback claim
  /// each join a caller's transaction or open the shared write boundary, so a
  /// held lock delays a resume instead of ending it. Each statement runs at
  /// most once: only the `BEGIN` is retried.
  void updateSuspendedCheckpointStatus({
    required String requestId,
    required String status,
  }) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        'UPDATE suspended_checkpoints SET status = ?, updated_at = ? WHERE request_id = ?',
        [status, DateTime.now().toIso8601String(), requestId],
      );
    });
  }

  bool claimSuspendedCheckpointDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) {
    final decisionJson = resolvedDecision == null
        ? null
        : jsonEncode(resolvedDecision);
    return SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
        UPDATE suspended_checkpoints
        SET status = ?, resolved_decision = COALESCE(?, resolved_decision),
            updated_at = ?
        WHERE request_id = ? AND status = 'awaiting_permission'
          AND resolved_decision IS NULL
        ''',
        [status, decisionJson, DateTime.now().toIso8601String(), requestId],
      );
      return _db.updatedRows == 1;
    });
  }

  /// Updates a claimed decision after its vault write succeeded; a row that is
  /// no longer claimed stays untouched.
  void updateResolvedDecision({
    required String requestId,
    required Map<String, dynamic> resolvedDecision,
  }) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
        UPDATE suspended_checkpoints
        SET resolved_decision = ?, updated_at = ?
        WHERE request_id = ? AND status = 'decision_ready'
        ''',
        [
          jsonEncode(resolvedDecision),
          DateTime.now().toIso8601String(),
          requestId,
        ],
      );
    });
  }

  /// Removes checkpoints whose own tool result is already in history, so a
  /// crash between the result commit and the checkpoint delete cannot resume a
  /// call that already finished. A background move notice or an unfinished task
  /// is not an outcome and keeps its card.
  static void deleteWithResultInHistory(Database db) {
    db.execute('''
      DELETE FROM suspended_checkpoints
      WHERE EXISTS (
        SELECT 1 FROM messages AS message
        WHERE message.session_id = suspended_checkpoints.session_id
          AND (message.history_status = 'active' OR
               message.history_status IS NULL)
          AND json_extract(message.data, '\$.role') = 'tool'
          AND json_extract(message.data, '\$.toolCallId') =
              suspended_checkpoints.tool_call_id
          AND (
            json_extract(message.data, '\$.metadata.background.state') IN
              ('done', 'error', 'cancelled', 'timedOut', 'interrupted',
               'delivered')
            OR (
              json_extract(message.data, '\$.metadata.background') IS NULL
              AND instr(
                COALESCE(json_extract(message.data, '\$.content'), ''),
                'Still running in the background as task '
              ) = 0
            )
          )
      )
    ''');
  }

  void deleteWithResultInHistoryNow() {
    SqliteTransaction.joinOrRun(_db, () => deleteWithResultInHistory(_db));
  }

  /// Retires checkpoint statuses older builds wrote after a live answer.
  ///
  /// `approved` had not proved the side effect did not start, so it becomes a
  /// conservative started marker. `denied` never ran the tool and is safe to
  /// resume with the one refusal decision it recorded. No recovery branch
  /// needs to know either legacy status after this startup step.
  static void retireLegacyDecisionStatuses(Database db) {
    final now = DateTime.now().toUtc().toIso8601String();
    db.execute(
      '''
      UPDATE suspended_checkpoints
      SET status = 'executing_tool', updated_at = ?
      WHERE status = 'approved'
      ''',
      [now],
    );
    db.execute(
      '''
      UPDATE suspended_checkpoints
      SET status = 'decision_ready',
          resolved_decision = COALESCE(resolved_decision, ?), updated_at = ?
      WHERE status = 'denied'
      ''',
      [
        jsonEncode(const {'allowed': false}),
        now,
      ],
    );
  }

  void retireLegacyDecisionStatusesNow() {
    SqliteTransaction.joinOrRun(_db, () => retireLegacyDecisionStatuses(_db));
  }

  void deleteSuspendedCheckpointByRequestId(String requestId) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute('DELETE FROM suspended_checkpoints WHERE request_id = ?', [
        requestId,
      ]);
    });
  }

  /// Deletes one wait only while it is still unresolved.
  bool deleteUnresolvedSuspendedCheckpointByRequestId(String requestId) {
    return SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
        DELETE FROM suspended_checkpoints
        WHERE request_id = ? AND status = 'awaiting_permission'
          AND resolved_decision IS NULL
        ''',
        [requestId],
      );
      return _db.updatedRows > 0;
    });
  }

  /// Deletes the suspended checkpoints of [toolCallId] that no live background
  /// task owns.
  ///
  /// A checkpoint owned by a live background task is that task's durable
  /// answer path: a tool message, a rich-result promotion or a Stop must not
  /// delete the card it is still waiting for. The task's own cleanup, its
  /// final delivery, or an explicit delete removes it later. Every by-call
  /// delete uses this one rule.
  ///
  /// Ownership is checked inside the checkpoint's own session: a provider call
  /// id is unique only there, so a sibling session's task with the same id must
  /// never protect this checkpoint.
  static void deleteByToolCallId(Database db, String toolCallId) {
    db.execute(
      '''
      DELETE FROM suspended_checkpoints
      WHERE tool_call_id = ?
        AND NOT EXISTS (
          SELECT 1 FROM background_tool_tasks AS task
          WHERE task.tool_call_id = suspended_checkpoints.tool_call_id
            AND task.session_id = suspended_checkpoints.session_id
            AND task.status IN ('running', 'awaiting_user')
        )
      ''',
      [toolCallId],
    );
  }

  void deleteSuspendedCheckpointByToolCallId(String toolCallId) {
    SqliteTransaction.joinOrRun(_db, () => deleteByToolCallId(_db, toolCallId));
  }

  /// Deletes an answered checkpoint when its real tool result is saved, even
  /// while a background task row is still live; an unresolved wait stays.
  static void deleteAnsweredByToolCallId(Database db, String toolCallId) {
    db.execute(
      '''
      DELETE FROM suspended_checkpoints
      WHERE tool_call_id = ?
        AND (status <> 'awaiting_permission' OR resolved_decision IS NOT NULL)
      ''',
      [toolCallId],
    );
  }

  void deleteAnsweredSuspendedCheckpointByToolCallId(String toolCallId) {
    SqliteTransaction.joinOrRun(
      _db,
      () => deleteAnsweredByToolCallId(_db, toolCallId),
    );
  }

  /// Deletes the checkpoint of one call in one session, whatever owns it.
  ///
  /// This is an explicit end of the wait (the user cancelled the card) rather
  /// than a settlement, so it does not consult background ownership.
  static void deleteForSessionAndToolCall(
    Database db,
    String sessionId,
    String toolCallId,
  ) {
    db.execute(
      'DELETE FROM suspended_checkpoints '
      'WHERE session_id = ? AND tool_call_id = ?',
      [sessionId, toolCallId],
    );
  }

  /// Ends one call's wait only while no decision owns it, and reports whether
  /// this removal won.
  ///
  /// A claimed checkpoint (`decision_ready`, carrying its persisted decision)
  /// and a command that already started (`executing_tool`) belong to that
  /// decision: a later Cancel matches nothing and must write nothing. The
  /// claim's status-checked `UPDATE` and this status-checked `DELETE` contend
  /// on the same row, so exactly one of them wins.
  static bool deleteUnresolvedForSessionAndToolCall(
    Database db,
    String sessionId,
    String toolCallId,
  ) {
    db.execute(
      '''
      DELETE FROM suspended_checkpoints
      WHERE session_id = ? AND tool_call_id = ?
        AND status = 'awaiting_permission' AND resolved_decision IS NULL
      ''',
      [sessionId, toolCallId],
    );
    return db.updatedRows > 0;
  }

  /// Ends one call's wait when it is still unresolved and reports what won.
  ///
  /// The returned request id is the removed wait on [WaitCancellationOutcome.cancelled],
  /// or the row that already owns the call on
  /// [WaitCancellationOutcome.alreadyResolved]. A claimed decision, an
  /// executing command, or any other status is never removed here.
  static ({WaitCancellationOutcome outcome, String? requestId})
  cancelUnresolvedForSessionAndToolCall(
    Database db,
    String sessionId,
    String toolCallId,
  ) {
    final unresolved = _findCheckpointRequestId(
      db,
      sessionId,
      toolCallId,
      unresolvedOnly: true,
    );
    if (unresolved != null &&
        deleteUnresolvedForSessionAndToolCall(db, sessionId, toolCallId)) {
      return (
        outcome: WaitCancellationOutcome.cancelled,
        requestId: unresolved,
      );
    }
    final existing = _findCheckpointRequestId(
      db,
      sessionId,
      toolCallId,
      unresolvedOnly: false,
    );
    if (existing != null) {
      return (
        outcome: WaitCancellationOutcome.alreadyResolved,
        requestId: existing,
      );
    }
    return (outcome: WaitCancellationOutcome.noWait, requestId: null);
  }

  static String? _findCheckpointRequestId(
    Database db,
    String sessionId,
    String toolCallId, {
    required bool unresolvedOnly,
  }) {
    final rows = db.select(
      unresolvedOnly
          ? '''
            SELECT request_id FROM suspended_checkpoints
            WHERE session_id = ? AND tool_call_id = ?
              AND status = 'awaiting_permission' AND resolved_decision IS NULL
            LIMIT 1
            '''
          : '''
            SELECT request_id FROM suspended_checkpoints
            WHERE session_id = ? AND tool_call_id = ?
            LIMIT 1
            ''',
      [sessionId, toolCallId],
    );
    if (rows.isEmpty) return null;
    return rows.first['request_id'] as String?;
  }

  /// Deletes every checkpoint of [sessionId], whatever owns it.
  ///
  /// Session deletion also removes the session's background tasks (foreign
  /// key), so no checkpoint may outlive the session that answers it.
  static void deleteAllForSession(Database db, String sessionId) {
    db.execute('DELETE FROM suspended_checkpoints WHERE session_id = ?', [
      sessionId,
    ]);
  }

  /// Deletes the checkpoints of [sessionId] that no live background task owns.
  ///
  /// An explicit Stop terminalizes the session's interactive waits, so a
  /// leftover `awaiting_permission` row must not outlive it: the history
  /// projection would keep reporting `pending_permission_request` for a
  /// session that is already stopped. A card whose call moved to the
  /// background is not a wait Stop ends - the background record still owns it
  /// and its live wait survives - so this SQL is the single owner of that rule
  /// and keeps the checkpoint of every unfinished background task. Returning
  /// the surviving ids from the same transaction avoids an async gap and a
  /// separate lookup before the `stopped` payload is built.
  Set<String> deleteSuspendedCheckpointsForSession(String sessionId) {
    return SqliteTransaction.joinOrRun(_db, () {
      // A checkpoint owned by a live background task belongs to that task, not
      // to the stopped turn: Stop leaves background tasks and their pending
      // cards running.
      _db.execute(
        '''
        DELETE FROM suspended_checkpoints
        WHERE session_id = ?
          AND NOT EXISTS (
            SELECT 1 FROM background_tool_tasks
            WHERE session_id = suspended_checkpoints.session_id
              AND tool_call_id = suspended_checkpoints.tool_call_id
              AND status IN ('running', 'awaiting_user')
          )
        ''',
        [sessionId],
      );
      final rows = _db.select(
        '''
        SELECT sc.request_id
        FROM suspended_checkpoints sc
        WHERE sc.session_id = ?
          AND sc.status IN (
            'awaiting_permission', 'decision_ready', 'executing_tool'
          )
          AND EXISTS (
            SELECT 1 FROM background_tool_tasks bt
            WHERE bt.session_id = sc.session_id
              AND bt.tool_call_id = sc.tool_call_id
              AND bt.status IN ('running', 'awaiting_user')
          )
        ''',
        [sessionId],
      );
      return {for (final row in rows) row['request_id'] as String};
    });
  }
}
