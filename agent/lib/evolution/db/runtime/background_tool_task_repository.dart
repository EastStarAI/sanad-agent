import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../engine/runtime/run_cancellation_scope.dart';
import '../../../engine/runtime/work_notification_attribution.dart';
import '../agent_state_database.dart';
import '../suspended_checkpoint_repository.dart';

/// Durable status of one background tool task.
///
/// The vocabulary is the shared tool terminal one (`running`, `done`,
/// `error`, `cancelled`, `timedOut`, `interrupted`) plus the two states only a
/// background entry has: `awaitingUser` (an interactive call waiting for the
/// user) and `delivered` (the second entry reached history). The names are kept
/// identical to `ToolTerminalStatus` so a reader of the tool record reads the
/// task record the same way; the engine owns the parity check.
enum BackgroundToolTaskStatus {
  running,
  awaitingUser,
  done,
  error,
  cancelled,
  timedOut,
  interrupted,
  delivered;

  /// The stored spelling: the enum name, except the two-word state.
  String get storageName => this == awaitingUser ? 'awaiting_user' : name;

  static BackgroundToolTaskStatus fromStorage(String raw) => values.firstWhere(
    (value) => value.storageName == raw,
    orElse: () =>
        throw FormatException('Unknown background tool task status: $raw'),
  );

  /// Whether no further outcome can arrive. `delivered` is terminal too: the
  /// second entry is in history.
  bool get isTerminal => this != running && this != awaitingUser;

  /// Whether the task still owns live work.
  bool get isUnfinished => !isTerminal;
}

/// One durable background tool task row.
///
/// It is the session-scoped record of a call that outlived its turn: identity,
/// the run that moved it, its status, when it moved and its deadline, the
/// process fingerprint a restart terminates it from, the message id of the
/// second entry once one is delivered, and — for a `cancelled` row — who
/// stopped it, spelled as the engine's cancellation-reason name
/// (`userStop`, `assistantStop`, …) or null when no stop caused it.
class BackgroundToolTaskRecord {
  final String taskId;
  final String sessionId;
  final String toolCallId;
  final String toolName;
  final String runId;
  final int generation;
  final BackgroundToolTaskStatus status;
  final DateTime? movedAt;
  final DateTime? deadlineAt;
  final Map<String, dynamic>? processFingerprint;
  final String? resultMessageId;

  /// Who stopped a `cancelled` task, as the engine cancellation-reason name;
  /// null for every other outcome and for rows written before the column.
  final String? cancelReason;

  /// The originating work's attribution at move time, so settlement, wake, and
  /// a restored task keep the CLI or schedule eligibility. Null is ordinary
  /// user work.
  final WorkNotificationAttribution? attribution;
  final DateTime createdAt;
  final DateTime updatedAt;

  const BackgroundToolTaskRecord({
    required this.taskId,
    required this.sessionId,
    required this.toolCallId,
    required this.toolName,
    required this.runId,
    required this.generation,
    required this.status,
    this.movedAt,
    this.deadlineAt,
    this.processFingerprint,
    this.resultMessageId,
    this.cancelReason,
    this.attribution,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Whether the user stopped this task. The durable cause of a stop, so a
  /// restart between the stop and the delivery still knows it: the delivery
  /// owner writes the entry but starts no wake for it.
  bool get stoppedByUser =>
      status == BackgroundToolTaskStatus.cancelled &&
      cancelReason == 'userStop';

  /// The durable cancel cause as a typed reason, for a carrier restored
  /// after a restart. Null when the row records no (known) cause.
  RunCancellationReason? get restoredCancelReason => RunCancellationReason
      .values
      .where((reason) => reason.name == cancelReason)
      .firstOrNull;

  /// The additive `background` wire block for this durable task record.
  Map<String, dynamic> toEventBlock() => {
    'state': status.storageName,
    'task_id': taskId,
    if (movedAt != null) 'moved_at': movedAt!.toUtc().toIso8601String(),
    if (deadlineAt != null)
      'deadline_at': deadlineAt!.toUtc().toIso8601String(),
  };

  factory BackgroundToolTaskRecord.fromRow(Map<String, dynamic> row) {
    final fingerprint = row['process_fingerprint']?.toString();
    return BackgroundToolTaskRecord(
      taskId: row['task_id'] as String,
      sessionId: row['session_id'] as String,
      toolCallId: row['tool_call_id'] as String,
      toolName: row['tool_name'] as String,
      runId: row['run_id'] as String,
      generation: row['generation'] as int,
      status: BackgroundToolTaskStatus.fromStorage(row['status'] as String),
      movedAt: _tryDate(row['moved_at']),
      deadlineAt: _tryDate(row['deadline_at']),
      processFingerprint: fingerprint == null || fingerprint.isEmpty
          ? null
          : _decodeMap(fingerprint),
      resultMessageId: row['result_message_id'] as String?,
      cancelReason: row['cancel_reason'] as String?,
      attribution: WorkNotificationAttribution.fromMetadata({
        workNotificationAttributionMetadataKey: row['work_attribution'] == null
            ? null
            : _decodeMap(row['work_attribution'] as String),
      }),
      createdAt: DateTime.parse(row['created_at'] as String),
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  BackgroundToolTaskRecord copyWith({
    BackgroundToolTaskStatus? status,
    DateTime? movedAt,
    DateTime? deadlineAt,
    Map<String, dynamic>? processFingerprint,
    String? resultMessageId,
    String? cancelReason,
    WorkNotificationAttribution? attribution,
    DateTime? updatedAt,
  }) => BackgroundToolTaskRecord(
    taskId: taskId,
    sessionId: sessionId,
    toolCallId: toolCallId,
    toolName: toolName,
    runId: runId,
    generation: generation,
    status: status ?? this.status,
    movedAt: movedAt ?? this.movedAt,
    deadlineAt: deadlineAt ?? this.deadlineAt,
    processFingerprint: processFingerprint ?? this.processFingerprint,
    resultMessageId: resultMessageId ?? this.resultMessageId,
    cancelReason: cancelReason ?? this.cancelReason,
    attribution: attribution ?? this.attribution,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

DateTime? _tryDate(Object? raw) {
  if (raw == null) return null;
  return DateTime.tryParse(raw.toString());
}

Map<String, dynamic>? _decodeMap(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
  } catch (_) {}
  return null;
}

/// Owns every read and write of `background_tool_tasks`, the session-scoped
/// record of tool calls that moved to the background.
///
/// The table is written by `ToolBackgroundRegistry` (engine) through this one
/// aggregate owner on the shared agent-state connection. Stop never deletes a
/// task; session deletion cascades. The transition graph is validated here
/// rather than by a SQL CHECK so a later added state stays an additive change.
class BackgroundToolTaskRepository {
  static const String tableName = 'background_tool_tasks';

  final AgentStateDatabase _state;
  final bool Function(String sessionId, String toolCallId)?
  _isOwnedBySessionRecovery;

  /// Called after a committed write that can change a session's live counts:
  /// a task moved, waited, resumed, ended or was removed.
  final void Function(String sessionId)? _onSessionChanged;

  Database get _db => _state.db;

  BackgroundToolTaskRepository(
    this._state, {
    bool Function(String sessionId, String toolCallId)?
    isOwnedBySessionRecovery,
    void Function(String sessionId)? onSessionChanged,
  }) : _isOwnedBySessionRecovery = isOwnedBySessionRecovery,
       _onSessionChanged = onSessionChanged;

  @visibleForTesting
  Database get db => _db;

  static const Map<BackgroundToolTaskStatus, Set<BackgroundToolTaskStatus>>
  _allowedTransitions = {
    BackgroundToolTaskStatus.running: {
      BackgroundToolTaskStatus.running,
      BackgroundToolTaskStatus.awaitingUser,
      BackgroundToolTaskStatus.done,
      BackgroundToolTaskStatus.error,
      BackgroundToolTaskStatus.cancelled,
      BackgroundToolTaskStatus.timedOut,
      BackgroundToolTaskStatus.interrupted,
    },
    BackgroundToolTaskStatus.awaitingUser: {
      BackgroundToolTaskStatus.awaitingUser,
      BackgroundToolTaskStatus.running,
      BackgroundToolTaskStatus.done,
      BackgroundToolTaskStatus.error,
      BackgroundToolTaskStatus.cancelled,
      BackgroundToolTaskStatus.timedOut,
      BackgroundToolTaskStatus.interrupted,
    },
    BackgroundToolTaskStatus.done: {BackgroundToolTaskStatus.delivered},
    BackgroundToolTaskStatus.error: {BackgroundToolTaskStatus.delivered},
    BackgroundToolTaskStatus.cancelled: {BackgroundToolTaskStatus.delivered},
    BackgroundToolTaskStatus.timedOut: {BackgroundToolTaskStatus.delivered},
    BackgroundToolTaskStatus.interrupted: {BackgroundToolTaskStatus.delivered},
    BackgroundToolTaskStatus.delivered: {BackgroundToolTaskStatus.delivered},
  };

  static bool canTransition(
    BackgroundToolTaskStatus from,
    BackgroundToolTaskStatus to,
  ) => _allowedTransitions[from]!.contains(to);

  /// Inserts one task row. A repeated [BackgroundToolTaskRecord.taskId] is a
  /// uniqueness error from the primary key, never a silent overwrite.
  void insertTask(
    BackgroundToolTaskRecord record, {
    AgentStateTransaction? transaction,
  }) {
    final db = transaction?.db ?? _db;
    db.execute(
      '''
      INSERT INTO $tableName (
        task_id, session_id, tool_call_id, tool_name, run_id, generation,
        status, moved_at, deadline_at, process_fingerprint, result_message_id,
        cancel_reason, work_attribution, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        record.taskId,
        record.sessionId,
        record.toolCallId,
        record.toolName,
        record.runId,
        record.generation,
        record.status.storageName,
        record.movedAt?.toUtc().toIso8601String(),
        record.deadlineAt?.toUtc().toIso8601String(),
        record.processFingerprint == null
            ? null
            : jsonEncode(record.processFingerprint),
        record.resultMessageId,
        record.cancelReason,
        record.attribution == null
            ? null
            : jsonEncode(record.attribution!.toJson()),
        record.createdAt.toUtc().toIso8601String(),
        record.updatedAt.toUtc().toIso8601String(),
      ],
    );
    _onSessionChanged?.call(record.sessionId);
  }

  BackgroundToolTaskRecord? findTask(
    String taskId, {
    AgentStateTransaction? transaction,
  }) {
    final db = transaction?.db ?? _db;
    final rows = db.select('SELECT * FROM $tableName WHERE task_id = ?', [
      taskId,
    ]);
    if (rows.isEmpty) return null;
    return BackgroundToolTaskRecord.fromRow(
      Map<String, dynamic>.from(rows.first),
    );
  }

  /// Every task that has not reached `delivered`, oldest first, across
  /// sessions. Startup reconciliation reads exactly this set: a record that
  /// is still owed an outcome, an entry, or another owner's settlement.
  List<BackgroundToolTaskRecord> findUnsettledTasks() {
    final rows = _db.select(
      'SELECT * FROM $tableName WHERE status != ? '
      'ORDER BY created_at ASC, task_id ASC',
      [BackgroundToolTaskStatus.delivered.storageName],
    );
    return [
      for (final row in rows)
        BackgroundToolTaskRecord.fromRow(Map<String, dynamic>.from(row)),
    ];
  }

  /// Every task whose stored attribution names this exact schedule run, in
  /// any session. The attribution JSON is the only place the run id is
  /// recorded, so the narrow candidate scan is verified after parsing.
  List<BackgroundToolTaskRecord> findTasksByScheduleRunId(String runId) {
    // Candidate scan only: run ids are system-generated, and any LIKE
    // over-match is rejected by the exact post-parse check below.
    final rows = _db.select(
      "SELECT * FROM $tableName WHERE work_attribution LIKE ? "
      'ORDER BY created_at ASC, task_id ASC',
      ['%"schedule_run_id":"$runId"%'],
    );
    return [
      for (final row in rows)
        if (row['work_attribution'] != null)
          BackgroundToolTaskRecord.fromRow(Map<String, dynamic>.from(row)),
    ].where((task) => task.attribution?.scheduleRunId == runId).toList();
  }

  /// Every task of one session, oldest first.
  List<BackgroundToolTaskRecord> findTasksForSession(String sessionId) {
    final rows = _db.select(
      'SELECT * FROM $tableName WHERE session_id = ? '
      'ORDER BY created_at ASC, task_id ASC',
      [sessionId],
    );
    return [
      for (final row in rows)
        BackgroundToolTaskRecord.fromRow(Map<String, dynamic>.from(row)),
    ];
  }

  /// Live tasks of one session (running or awaiting the user), oldest first.
  List<BackgroundToolTaskRecord> findUnfinishedTasksForSession(
    String sessionId,
  ) {
    final rows = _db.select(
      'SELECT * FROM $tableName WHERE session_id = ? AND status IN (?, ?) '
      'ORDER BY created_at ASC, task_id ASC',
      [
        sessionId,
        BackgroundToolTaskStatus.running.storageName,
        BackgroundToolTaskStatus.awaitingUser.storageName,
      ],
    );
    return [
      for (final row in rows)
        BackgroundToolTaskRecord.fromRow(Map<String, dynamic>.from(row)),
    ];
  }

  /// Live (running and awaiting) task counts of every named session in one
  /// query, so a session list page never counts per row.
  Map<String, ({int running, int awaiting})> unfinishedCountsBySession(
    Iterable<String> sessionIds,
  ) {
    final ids = sessionIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = _db.select(
      '''
      SELECT session_id,
             SUM(CASE WHEN status = ? THEN 1 ELSE 0 END) AS running,
             SUM(CASE WHEN status = ? THEN 1 ELSE 0 END) AS awaiting
      FROM $tableName
      WHERE session_id IN ($placeholders) AND status IN (?, ?)
      GROUP BY session_id
      ''',
      [
        BackgroundToolTaskStatus.running.storageName,
        BackgroundToolTaskStatus.awaitingUser.storageName,
        ...ids,
        BackgroundToolTaskStatus.running.storageName,
        BackgroundToolTaskStatus.awaitingUser.storageName,
      ],
    );
    return {
      for (final row in rows)
        row['session_id'] as String: (
          running: (row['running'] as int?) ?? 0,
          awaiting: (row['awaiting'] as int?) ?? 0,
        ),
    };
  }

  /// Live counts and awaiting tool-call identities of one session, read from
  /// the same unfinished rows the live counts summarize.
  ({
    int running,
    int awaiting,
    List<String> awaitingToolCallIds,
  }) unfinishedSummaryForSession(String sessionId) {
    var running = 0;
    var awaiting = 0;
    final awaitingToolCallIds = <String>[];
    final runningStatus = BackgroundToolTaskStatus.running.storageName;
    final awaitingStatus = BackgroundToolTaskStatus.awaitingUser.storageName;
    final rows = _db.select(
      'SELECT status, tool_call_id FROM $tableName '
      'WHERE session_id = ? AND status IN (?, ?) '
      'ORDER BY created_at ASC, task_id ASC',
      [sessionId, runningStatus, awaitingStatus],
    );
    for (final row in rows) {
      if (row['status'] == runningStatus) {
        running++;
      } else {
        awaiting++;
        final toolCallId = (row['tool_call_id'] as String).trim();
        if (toolCallId.isNotEmpty) awaitingToolCallIds.add(toolCallId);
      }
    }
    return (
      running: running,
      awaiting: awaiting,
      awaitingToolCallIds: awaitingToolCallIds,
    );
  }

  /// Awaiting tool-call identities for every named session in one grouped
  /// query, so a session-list page never reads rows per session.
  Map<String, List<String>> unfinishedAwaitingToolCallIdsBySession(
    Iterable<String> sessionIds,
  ) {
    final ids = sessionIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = _db.select(
      '''
      SELECT session_id, tool_call_id
      FROM $tableName
      WHERE session_id IN ($placeholders) AND status = ? AND tool_call_id <> ''
      ORDER BY created_at ASC, task_id ASC
      ''',
      [
        ...ids,
        BackgroundToolTaskStatus.awaitingUser.storageName,
      ],
    );
    final identities = <String, List<String>>{};
    for (final row in rows) {
      final sessionId = row['session_id'] as String;
      final toolCallId = (row['tool_call_id'] as String).trim();
      if (toolCallId.isEmpty) continue;
      identities.putIfAbsent(sessionId, () => <String>[]).add(toolCallId);
    }
    return identities;
  }

  /// Live counts of one session: the same reading
  /// [unfinishedCountsBySession] makes for a page.
  ({int running, int awaiting}) unfinishedCountsForSession(String sessionId) =>
      unfinishedCountsBySession(<String>[sessionId])[sessionId] ??
      (running: 0, awaiting: 0);

  /// One page of finished tasks of [sessionId], newest finish first.
  ///
  /// A keyset page: [beforeUpdatedAt] and [beforeTaskId] are the finish pair
  /// (`updated_at`, `task_id`) of the last row the caller already read. The
  /// query reads [limit] plus one row to prove whether more exist. With
  /// [commandsOnly] the query includes only terminal `shell_execute` rows,
  /// so other tools cannot consume page slots or affect `hasMore`.
  ({List<BackgroundToolTaskRecord> records, bool hasMore}) findFinishedPage(
    String sessionId, {
    required int limit,
    DateTime? beforeUpdatedAt,
    String? beforeTaskId,
    bool commandsOnly = false,
  }) {
    final keyset = beforeUpdatedAt != null && beforeTaskId != null;
    final before = beforeUpdatedAt?.toUtc().toIso8601String();
    final rows = _db.select(
      '''
      SELECT * FROM $tableName
      WHERE session_id = ? AND status NOT IN (?, ?)
      ${commandsOnly ? "AND tool_name = 'shell_execute'" : ''}
      ${keyset ? 'AND (updated_at < ? OR (updated_at = ? AND task_id < ?))' : ''}
      ORDER BY updated_at DESC, task_id DESC
      LIMIT ?
      ''',
      [
        sessionId,
        BackgroundToolTaskStatus.running.storageName,
        BackgroundToolTaskStatus.awaitingUser.storageName,
        if (keyset) ...[before, before, beforeTaskId],
        limit + 1,
      ],
    );
    final records = [
      for (final row in rows.take(limit))
        BackgroundToolTaskRecord.fromRow(Map<String, dynamic>.from(row)),
    ];
    return (records: records, hasMore: rows.length > limit);
  }

  /// The bounded list view of one session: every live task (`running` or
  /// `awaiting_user`), the [recentFinishedLimit] most recent finished tasks
  /// oldest first, and how many older finished tasks the list leaves out.
  ///
  /// It is one reading of the same rows [findUnfinishedTasksForSession] and
  /// [findFinishedPage] return, so the list view and the paged source never
  /// disagree about which tasks are live, finished or newer.
  ({
    List<BackgroundToolTaskRecord> live,
    List<BackgroundToolTaskRecord> recentFinished,
    int olderFinishedCount,
  })
  findListForSession(String sessionId, {int recentFinishedLimit = 5}) {
    final live = findUnfinishedTasksForSession(sessionId);
    final recentFinished = findFinishedPage(
      sessionId,
      limit: recentFinishedLimit,
    ).records.reversed.toList(growable: false);
    final finished =
        _db.select(
              'SELECT COUNT(*) AS total FROM $tableName WHERE session_id = ? '
              'AND status NOT IN (?, ?)',
              [
                sessionId,
                BackgroundToolTaskStatus.running.storageName,
                BackgroundToolTaskStatus.awaitingUser.storageName,
              ],
            ).first['total']
            as int;
    return (
      live: live,
      recentFinished: recentFinished,
      olderFinishedCount: finished - recentFinished.length,
    );
  }

  /// Applies one validated status transition and returns the stored row.
  ///
  /// The read and the write share one transaction, so a concurrent writer
  /// either commits before the read or waits after the write. A same-state
  /// write is an idempotent metadata update; an illegal one throws and writes
  /// nothing. Optional fields are written only when supplied.
  BackgroundToolTaskRecord? transition({
    required String taskId,
    required BackgroundToolTaskStatus to,
    Map<String, dynamic>? processFingerprint,
    String? resultMessageId,
    String? cancelReason,
    DateTime? deadlineAt,
    DateTime? at,
  }) {
    final updated = _state.transaction(
      (tx) => _transitionIn(
        tx,
        taskId: taskId,
        to: to,
        processFingerprint: processFingerprint,
        resultMessageId: resultMessageId,
        cancelReason: cancelReason,
        deadlineAt: deadlineAt,
        at: at,
      ),
    );
    if (updated != null) _onSessionChanged?.call(updated.sessionId);
    return updated;
  }

  BackgroundToolTaskRecord? _transitionIn(
    AgentStateTransaction tx, {
    required String taskId,
    required BackgroundToolTaskStatus to,
    Map<String, dynamic>? processFingerprint,
    String? resultMessageId,
    String? cancelReason,
    DateTime? deadlineAt,
    DateTime? at,
  }) {
    final current = findTask(taskId, transaction: tx);
    if (current == null) return null;
    if (!canTransition(current.status, to)) {
      throw StateError(
        'Illegal background task transition ${current.status.name} -> '
        '${to.name} for $taskId',
      );
    }
    // Delivery changes the bookkeeping state, not when the task finished.
    final updatedAt = to == BackgroundToolTaskStatus.delivered
        ? current.updatedAt.toUtc()
        : (at ?? DateTime.now()).toUtc();
    tx.db.execute(
      '''
      UPDATE $tableName SET
        status = ?,
        process_fingerprint = COALESCE(?, process_fingerprint),
        result_message_id = COALESCE(?, result_message_id),
        cancel_reason = COALESCE(?, cancel_reason),
        deadline_at = COALESCE(?, deadline_at),
        updated_at = ?
      WHERE task_id = ?
      ''',
      [
        to.storageName,
        processFingerprint == null ? null : jsonEncode(processFingerprint),
        resultMessageId,
        cancelReason,
        deadlineAt?.toUtc().toIso8601String(),
        updatedAt.toIso8601String(),
        taskId,
      ],
    );
    if (to.isTerminal) _releaseCheckpoint(tx.db, current);
    return current.copyWith(
      status: to,
      processFingerprint: processFingerprint,
      resultMessageId: resultMessageId,
      cancelReason: cancelReason,
      deadlineAt: deadlineAt,
      updatedAt: updatedAt,
    );
  }

  /// The unfinished durable task of one call in one session, or null.
  BackgroundToolTaskRecord? findUnfinishedTaskForToolCall(
    String sessionId,
    String toolCallId, {
    AgentStateTransaction? transaction,
  }) {
    final rows = (transaction?.db ?? _db).select(
      '''
      SELECT * FROM $tableName
      WHERE session_id = ? AND tool_call_id = ?
        AND status IN ('running', 'awaiting_user')
      ORDER BY created_at DESC LIMIT 1
      ''',
      [sessionId, toolCallId],
    );
    if (rows.isEmpty) return null;
    return BackgroundToolTaskRecord.fromRow(
      Map<String, dynamic>.from(rows.first),
    );
  }

  /// Ends the durable wait of one call in one session and returns the terminal
  /// record, or null when nothing waits or a decision already owns the wait.
  ///
  /// The terminal write and the checkpoint removal commit together. The
  /// checkpoint row is the one mutex between this Cancel and a claim: a claim
  /// moves it to `decision_ready` in a status-checked update, so the
  /// status-checked removal below only wins while the wait is unresolved. When
  /// it loses, no terminal record and no second entry is written; the persisted
  /// decision resumes instead. When it wins, the user ended the wait
  /// explicitly, so the checkpoint goes even when a work item still lists the
  /// call; the delivery owner then writes the one entry the model sees.
  BackgroundToolTaskRecord? cancelWaitingTask(
    String sessionId,
    String toolCallId, {
    String? cancelReason,
  }) => cancelWaitingTaskWithRequest(
    sessionId,
    toolCallId,
    cancelReason: cancelReason,
  )?.record;

  /// Ends a restored wait and returns both the terminal record and the request
  /// id whose checkpoint was removed, so a late answer can be told the wait
  /// was already resolved. The terminal write and the checkpoint removal
  /// commit together.
  ({BackgroundToolTaskRecord record, String? requestId})?
  cancelWaitingTaskWithRequest(
    String sessionId,
    String toolCallId, {
    String? cancelReason,
  }) {
    final cancelled = _state.transaction((tx) {
      final task = findUnfinishedTaskForToolCall(
        sessionId,
        toolCallId,
        transaction: tx,
      );
      if (task == null) return null;
      final wait =
          SuspendedCheckpointRepository.cancelUnresolvedForSessionAndToolCall(
            tx.db,
            sessionId,
            toolCallId,
          );
      if (wait.outcome != WaitCancellationOutcome.cancelled) return null;
      final record = _transitionIn(
        tx,
        taskId: task.taskId,
        to: BackgroundToolTaskStatus.cancelled,
        cancelReason: cancelReason,
      );
      if (record == null) return null;
      return (record: record, requestId: wait.requestId);
    });
    if (cancelled != null) _onSessionChanged?.call(cancelled.record.sessionId);
    return cancelled;
  }

  /// Ends a live call's wait through the same checkpoint row a claim uses.
  ///
  /// [WaitCancellationOutcome.cancelled] is the only outcome that authorizes
  /// cancelling the live scope: a claimed decision or a started command owns
  /// the row and the caller must leave the call alone.
  ({WaitCancellationOutcome outcome, String? requestId}) cancelUnresolvedWait(
    String sessionId,
    String toolCallId,
  ) => _state.transaction(
    (tx) => SuspendedCheckpointRepository.cancelUnresolvedForSessionAndToolCall(
      tx.db,
      sessionId,
      toolCallId,
    ),
  );

  /// Deletes the suspended checkpoint of [task] unless the session's active
  /// work item still executes the call, in which case session recovery owns
  /// that checkpoint.
  ///
  /// Runs inside the task write's transaction, so a terminal record and the
  /// removal of its answer path commit or roll back together.
  void _releaseCheckpoint(Database db, BackgroundToolTaskRecord task) {
    if (_isOwnedBySessionRecovery?.call(task.sessionId, task.toolCallId) ??
        false) {
      return;
    }
    SuspendedCheckpointRepository.deleteForSessionAndToolCall(
      db,
      task.sessionId,
      task.toolCallId,
    );
  }

  /// Deletes one task row and its checkpoint. Session deletion removes the
  /// rest through the foreign key; Stop never calls this.
  void deleteTask(String taskId) {
    final sessionId = _state.transaction((tx) {
      final task = findTask(taskId, transaction: tx);
      if (task != null) _releaseCheckpoint(tx.db, task);
      tx.db.execute('DELETE FROM $tableName WHERE task_id = ?', [taskId]);
      return task?.sessionId;
    });
    if (sessionId != null) _onSessionChanged?.call(sessionId);
  }
}
