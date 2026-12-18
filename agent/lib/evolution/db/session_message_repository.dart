import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../compaction/compaction_history_anchor.dart';
import '../compaction/model_context_projection.dart';
import '../models/compaction_operation_record.dart';
import '../models/session_history_page.dart';
import '../search/session_search_projection.dart';
import 'agent_state_database.dart';
import 'displayed_history_generation.dart';
import 'message_history_identity.dart';
import 'session_history_revision_repository.dart';
import 'session_history_summary.dart';
import 'sqlite_transaction.dart';
import 'terminal_assistant_classifier.dart';

/// Originating tool-call context resolved from persisted session history.
class OriginatingToolCallContext {
  final ToolCall toolCall;
  final String? runId;
  final String? modelStepId;

  const OriginatingToolCallContext({
    required this.toolCall,
    this.runId,
    this.modelStepId,
  });
}

/// Persistent storage for session messages, history projections, and tool results.
class SessionMessageRepository {
  final AgentStateDatabase _state;

  SessionMessageRepository(this._state);

  Database get _db => _state.db;

  void replaceMessages(String sessionId, List<Message> messages) {
    SqliteTransaction.runVoid(_db, () {
      _replaceMessagesInDatabase(_db, sessionId, messages);
    });
  }

  /// Persists history inside an aggregate transaction owned by the caller.
  /// This is used when history and another session-owned lifecycle row must
  /// become authoritative at the same commit boundary.
  List<Message> replaceMessagesInTransaction(
    String sessionId,
    List<Message> messages,
    AgentStateTransaction transaction,
  ) => _replaceMessagesInDatabase(transaction.db, sessionId, messages);

  /// Rewrites the active history of [sessionId] to [messages].
  ///
  /// Rows are aligned by `message_id`, never by content: every aligned row is
  /// updated in place (keeping `messages.id`) when its data differs, so
  /// content transforms such as image pruning, provider-state clearing, steer
  /// stamping, and metadata edits keep every row id and therefore every
  /// compaction boundary endpoint. Only the first structural divergence (an
  /// insertion, removal, reorder, or identity change) re-inserts the remaining
  /// suffix, because `messages.id` is the only ordering key. The suffix delete
  /// is scoped to the replaced active rows, so superseded audit rows survive.
  /// A replacement with the same `message_id` as a stored row that carries the
  /// terminal stamp keeps that stamp (see
  /// [TerminalAssistantClassifier.carryForwardStamp]); only the terminal
  /// commit writes it, and a rewrite from an older copy must not erase it.
  /// Duplicate `message_id`s fail with [StateError] before any write.
  List<Message> _replaceMessagesInDatabase(
    Database db,
    String sessionId,
    List<Message> messages,
  ) {
    final existing = getPersistedMessages(sessionId);
    final existingIdentities = existing
        .map((entry) => MessageHistoryIdentity.read(entry.message))
        .toList(growable: false);
    final stampedById = <String, Message>{
      for (var i = 0; i < existing.length; i++)
        if (existingIdentities[i].messageId.isNotEmpty &&
            TerminalAssistantClassifier.hasStamp(existing[i].message))
          existingIdentities[i].messageId: existing[i].message,
    };
    final assigned = [
      for (final message in MessageHistoryIdentity.assignIdentities(
        messages,
        existingActive: existingIdentities,
      ))
        switch (stampedById[MessageHistoryIdentity.read(message).messageId]) {
          final stored? => TerminalAssistantClassifier.carryForwardStamp(
            stored: stored,
            replacement: message,
          ),
          null => message,
        },
    ];
    MessageHistoryIdentity.requireUniqueMessageIds(assigned);
    var alignedLength = 0;
    var rewritesDisplayedRows = false;
    final comparableLength = existing.length < assigned.length
        ? existing.length
        : assigned.length;
    while (alignedLength < comparableLength) {
      final existingId = existingIdentities[alignedLength].messageId;
      final replacement = assigned[alignedLength];
      final replacementIdentity = MessageHistoryIdentity.read(replacement);
      final aligned = existingId.isEmpty
          // A legacy row without durable identity aligns only by position
          // with a message that carried no explicit identity of its own.
          ? MessageHistoryIdentity.read(
              messages[alignedLength],
            ).messageId.isEmpty
          : existingId == replacementIdentity.messageId;
      if (!aligned) break;
      if (existingIdentities[alignedLength].historyStatus !=
              MessageHistoryIdentity.superseded &&
          replacementIdentity.historyStatus ==
              MessageHistoryIdentity.superseded) {
        // A displayed row left the visible set without being deleted.
        rewritesDisplayedRows = true;
      }
      final current = existing[alignedLength];
      if (jsonEncode(current.message.toJson()) !=
          jsonEncode(replacement.toJson())) {
        MessageHistoryIdentity.persist(
          db,
          sessionId,
          replacement,
          sqliteId: current.rowId,
        );
        // Updating the newest displayed row is how a turn stamps its terminal
        // result; rewriting any earlier row changes history already shown.
        if (alignedLength != existing.length - 1) rewritesDisplayedRows = true;
      }
      alignedLength++;
    }
    if (alignedLength < existing.length) {
      // Every active row from the divergence onward is deleted and re-inserted
      // with a new `messages.id`, even when the same `message_id`s survive (a
      // healed tool result inserted mid-history keeps every surviving identity).
      // That id is the ordering, pagination, and cursor-boundary key, so the
      // displayed history was rewritten whether or not an identity disappeared.
      rewritesDisplayedRows = true;
      // Exactly the active rows being replaced: `existing` is the ordered
      // active set, so every active row from the divergence onward.
      final boundaryRowId = existing[alignedLength].rowId;
      db.execute(
        '''
        DELETE FROM messages
        WHERE session_id = ?
          AND id >= ?
          AND (history_status = 'active' OR history_status IS NULL)
        ''',
        [sessionId, boundaryRowId],
      );
      // The surviving row before the boundary is now the session's tail, so its
      // terminality may have changed; the projection re-derives it here rather
      // than waiting for a read to notice.
      SearchProjectionWriter.repairPredecessor(
        db,
        sessionId: sessionId,
        beforeRowId: boundaryRowId,
      );
    }
    for (final message in assigned.skip(alignedLength)) {
      MessageHistoryIdentity.persist(db, sessionId, message);
    }
    if (rewritesDisplayedRows) {
      DisplayedHistoryGeneration.bump(db, sessionId);
    }
    SessionHistoryRevisionRepository.bumpDatabase(db, sessionId);
    return getPersistedMessages(
      sessionId,
    ).map((entry) => entry.message).toList(growable: false);
  }

  void upsertMessageList(String sessionId, List<Message> messages) {
    // The scattered delete and the rebuild that follows it must not be split by
    // a failure: a half-applied list would leave re-derived surfaces for rows
    // that no longer exist, or a session still marked complete over a missing
    // one.
    SqliteTransaction.joinOrRun(
      _db,
      () => _upsertMessageList(sessionId, messages),
    );
  }

  void _upsertMessageList(String sessionId, List<Message> messages) {
    final existingActive = getMessages(
      sessionId,
    ).map(MessageHistoryIdentity.read).toList(growable: false);
    final assigned = MessageHistoryIdentity.assignIdentities(
      messages,
      existingActive: existingActive,
    );
    final visibleStatusById = <String, String?>{
      for (final identity in existingActive) identity.messageId: identity.historyStatus,
    };
    var rewritesDisplayedRows = false;
    final incomingIds = <String>{};
    for (final message in assigned) {
      final persisted = MessageHistoryIdentity.persist(_db, sessionId, message);
      final identity = MessageHistoryIdentity.read(persisted);
      if (identity.historyStatus == MessageHistoryIdentity.superseded &&
          visibleStatusById[identity.messageId] !=
              MessageHistoryIdentity.superseded) {
        // A rewind hides already displayed rows without deleting them.
        rewritesDisplayedRows = true;
      }
      incomingIds.add(identity.messageId);
    }
    if (incomingIds.isEmpty) {
      _db.execute(
        "DELETE FROM messages WHERE session_id = ? AND history_status = 'active'",
        [sessionId],
      );
      if (existingActive.isNotEmpty) {
        DisplayedHistoryGeneration.bump(_db, sessionId);
      }
      // Every row the display could have shown is gone, and the rebuild that
      // follows must not be split from the delete by a failure.
      SearchProjectionWriter.rebuildSession(_db, sessionId);
      return;
    }
    final placeholders = List.filled(incomingIds.length, '?').join(', ');
    _db.execute(
      '''
      DELETE FROM messages
      WHERE session_id = ?
        AND history_status = 'active'
        AND message_id NOT IN ($placeholders)
      ''',
      [sessionId, ...incomingIds],
    );
    if (_db.updatedRows > 0) rewritesDisplayedRows = true;
    if (rewritesDisplayedRows) {
      DisplayedHistoryGeneration.bump(_db, sessionId);
    }
    // A scattered delete can change the terminality of any surviving row, and
    // this path already rewrites the whole active list, so one session-scoped
    // rebuild is the cheapest exact answer.
    SearchProjectionWriter.rebuildSession(_db, sessionId);
  }

  List<Message> getMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) {
    return getPersistedMessages(
      sessionId,
      includeSuperseded: includeSuperseded,
    ).map((entry) => entry.message).toList(growable: false);
  }

  /// Whole-session projected history counts without reading a history page,
  /// projecting rows, decoding message objects, or retaining row content.
  SessionHistorySummary summarizeProjectedHistory(String sessionId) =>
      SqliteTransaction.readSnapshot(
        _db,
        () => _summarizeProjectedHistory(sessionId),
      );

  /// Whole-session status projection: summary plus visible compaction count
  /// and latest visible compaction operation from one active snapshot.
  SessionHistoryStatusProjection projectStatusHistory(
    String sessionId,
    Iterable<CompactionOperationRecord> compactionOperations,
  ) {
    return SqliteTransaction.readSnapshot(_db, () {
      final summary = _summarizeProjectedHistory(sessionId);
      final failedTurns = _failedTurnStatus(sessionId);
      final visibility = _compactionVisibility(
        sessionId,
        compactionOperations.toList(growable: false),
      );
      return SessionHistoryStatusProjection(
        summary: summary,
        latestCompaction: visibility.latest,
        visibleCompactionCount: visibility.visibleCount,
        failedTurnCount: failedTurns.count,
        latestFailedTurn: failedTurns.latest,
      );
    });
  }

  ({int count, Message? latest}) _failedTurnStatus(String sessionId) {
    const failedTurnFilter = '''
      session_id = ?
      AND (history_status = 'active' OR history_status IS NULL)
      AND json_extract(data, '\$.metadata.display_kind') = 'failed_turn'
    ''';
    final countRows = _db.select(
      'SELECT COUNT(*) AS failed_turn_count FROM messages WHERE $failedTurnFilter',
      [sessionId],
    );
    final count = (countRows.first['failed_turn_count'] as int?) ?? 0;
    if (count == 0) return (count: 0, latest: null);
    final latestRows = _db.select(
      'SELECT * FROM messages WHERE $failedTurnFilter ORDER BY id DESC LIMIT 1',
      [sessionId],
    );
    return (
      count: count,
      latest: latestRows.isEmpty
          ? null
          : persistedMessageFromRow(latestRows.first).message,
    );
  }

  SessionHistorySummary _summarizeProjectedHistory(String sessionId) {
    final builder = SessionHistorySummaryBuilder();
    final statement = _db.prepare('''
      SELECT
        role,
        CASE
          WHEN role = 'assistant'
            AND COALESCE(
              json_extract(data, '\$.metadata.superseded_by_steer'),
              0
            ) = 1
          THEN 1 ELSE 0
        END AS superseded_by_steer,
        CASE
          WHEN role = 'assistant'
            AND substr(json_extract(data, '\$.toolCalls'), 1, 1) = '['
          THEN json_array_length(json_extract(data, '\$.toolCalls'))
          ELSE 0
        END AS tool_calls_count,
        CASE
          WHEN role NOT IN ('user', 'tool')
          THEN json_extract(data, '\$.reasoning')
        END AS reasoning,
        CASE
          WHEN role NOT IN ('user', 'tool')
          THEN json_extract(data, '\$.thought')
        END AS thought,
        CASE
          WHEN role NOT IN ('user', 'tool')
          THEN json_extract(data, '\$.content')
        END AS content,
        CASE
          WHEN role = 'tool'
            AND substr(
              json_extract(data, '\$.metadata.steer_messages'),
              1,
              1
            ) = '['
          THEN json_extract(data, '\$.metadata.steer_messages')
        END AS steer_messages,
        CASE
          WHEN role = 'assistant'
            AND json_extract(data, '\$.metadata.terminal_work_item_id')
              IS NOT NULL
          THEN 1 ELSE 0
        END AS has_terminal_stamp,
        CASE
          WHEN role = 'user'
            AND COALESCE(
              NULLIF(input_kind, ''),
              json_extract(data, '\$.metadata.input_kind'),
              ''
            ) != 'steer'
            AND COALESCE(json_extract(data, '\$.metadata.steer'), 0) != 1
          THEN 1 ELSE 0
        END AS is_root_user
      FROM (
        SELECT
          id,
          input_kind,
          data,
          json_extract(data, '\$.role') AS role
        FROM messages
        WHERE session_id = ?
          AND (history_status = 'active' OR history_status IS NULL)
        ORDER BY id ASC
      )
      ORDER BY id ASC
    ''');
    try {
      final cursor = statement.selectCursor([sessionId]);
      while (cursor.moveNext()) {
        final row = cursor.current;
        final steerMessagesJson = row['steer_messages'];
        var embeddedUserMessages = 0;
        if (steerMessagesJson is String && steerMessagesJson.isNotEmpty) {
          try {
            embeddedUserMessages = SessionHistorySummaryRow.embeddedSteerCount(
              jsonDecode(steerMessagesJson),
            );
          } on FormatException {
            embeddedUserMessages = 0;
          }
        }
        builder.addRow(
          SessionHistorySummaryRow(
            role: row['role']?.toString(),
            supersededBySteer: _sqliteFlag(row['superseded_by_steer']),
            toolCallCount: (row['tool_calls_count'] as int?) ?? 0,
            reasoning: row['reasoning']?.toString(),
            thought: row['thought']?.toString(),
            content: row['content']?.toString(),
            embeddedUserMessages: embeddedUserMessages,
            isRootUser: _sqliteFlag(row['is_root_user']),
            hasTerminalStamp: _sqliteFlag(row['has_terminal_stamp']),
          ),
        );
      }
    } finally {
      statement.dispose();
    }
    return builder.build();
  }

  CompactionHistoryVisibility _compactionVisibility(
    String sessionId,
    List<CompactionOperationRecord> operations,
  ) {
    if (operations.isEmpty) return CompactionHistoryVisibility.empty;
    final bounds = _db.select(
      '''
      SELECT MIN(id) AS first_id, MAX(id) AS last_id
      FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ''',
      [sessionId],
    );
    if (bounds.isEmpty) return CompactionHistoryVisibility.empty;
    final firstRowId = bounds.first['first_id'] as int?;
    final lastRowId = bounds.first['last_id'] as int?;
    if (firstRowId == null || lastRowId == null) {
      return CompactionHistoryVisibility.empty;
    }
    return CompactionHistoryAnchor.visibility(
      operations: operations,
      lookup: _SqliteCompactionAnchorLookup(_db, sessionId),
      firstRowId: firstRowId,
      lastRowId: lastRowId,
      insertionRank: (anchorRowId) =>
          _activeInsertionRank(sessionId, anchorRowId),
    );
  }

  int _activeInsertionRank(String sessionId, int anchorRowId) {
    final rows = _db.select(
      '''
      SELECT COUNT(*) AS row_count
      FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
        AND id <= ?
      ''',
      [sessionId, anchorRowId],
    );
    return (rows.first['row_count'] as int?) ?? 0;
  }

  static bool _sqliteFlag(Object? value) => value == 1 || value == true;

  List<PersistedMessage> getPersistedMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) {
    final result = _db.select(
      includeSuperseded
          ? 'SELECT * FROM messages WHERE session_id = ? ORDER BY id ASC'
          : '''
            SELECT * FROM messages
            WHERE session_id = ?
              AND (history_status = 'active' OR history_status IS NULL)
            ORDER BY id ASC
            ''',
      [sessionId],
    );
    return result.map(persistedMessageFromRow).toList(growable: false);
  }

  SessionHistoryPage getPersistedMessagePage(
    String sessionId, {
    int limit = defaultSessionHistoryPageSize,
    String? cursor,
    int? anchorRowId,
    int maxPersistedBytes = defaultSessionHistoryPageBytes,
    @visibleForTesting void Function()? debugBeforeGenerationRead,
  }) {
    if (limit <= 0 || limit > maxSessionHistoryPageSize) {
      throw RangeError.range(limit, 1, maxSessionHistoryPageSize, 'limit');
    }
    // One read snapshot: the rows, the revision, and the generation token that
    // describes them are all observed at the same durable state. A write that
    // commits between two statements is therefore either fully before or fully
    // after this page, so a page can never describe rows from one state with a
    // token from the next.
    return SqliteTransaction.readSnapshot(
      _db,
      () => _readPersistedMessagePage(
        sessionId,
        limit: limit,
        cursor: cursor,
        anchorRowId: anchorRowId,
        maxPersistedBytes: maxPersistedBytes,
        debugBeforeGenerationRead: debugBeforeGenerationRead,
      ),
    );
  }

  SessionHistoryPage _readPersistedMessagePage(
    String sessionId, {
    required int limit,
    required String? cursor,
    required int? anchorRowId,
    required int maxPersistedBytes,
    void Function()? debugBeforeGenerationRead,
  }) {
    final revisionRows = _db.select(
      'SELECT history_revision FROM sessions WHERE session_id = ?',
      [sessionId],
    );
    final historyRevision = revisionRows.isEmpty
        ? 0
        : revisionRows.first['history_revision'] as int;
    SessionHistoryCursor? decodedCursor;
    if (cursor != null) {
      decodedCursor = SessionHistoryCursor.decode(cursor);
      if (decodedCursor.sessionId != sessionId) {
        throw const SessionHistoryCursorStaleException(
          'cursor_session_mismatch',
        );
      }
      final boundaryRows = _db.select(
        '''SELECT * FROM messages
           WHERE session_id = ? AND id = ?
             AND (history_status = 'active' OR history_status IS NULL)''',
        [sessionId, decodedCursor.beforeRowId],
      );
      if (boundaryRows.isEmpty) {
        throw const SessionHistoryCursorStaleException(
          'cursor_boundary_missing',
        );
      }
      final boundary = persistedMessageFromRow(boundaryRows.first);
      if (SessionHistoryCursor.fingerprint(boundary.message) !=
          decodedCursor.boundaryFingerprint) {
        throw const SessionHistoryCursorStaleException(
          'cursor_boundary_changed',
        );
      }
    }

    if (decodedCursor != null && anchorRowId != null) {
      throw ArgumentError('cursor and anchorRowId are mutually exclusive');
    }
    if (anchorRowId != null) {
      final anchorRows = _db.select(
        '''SELECT 1 FROM messages
           WHERE session_id = ? AND id = ?
             AND (history_status = 'active' OR history_status IS NULL)''',
        [sessionId, anchorRowId],
      );
      if (anchorRows.isEmpty) {
        throw const SessionHistoryAnchorNotFoundException();
      }
    }

    final isAnchoredPage = anchorRowId != null;
    final isNewerPage =
        decodedCursor?.direction == SessionHistoryCursorDirection.newer;
    final boundaryRowId = decodedCursor?.beforeRowId;
    final readsForward = isAnchoredPage || isNewerPage;
    final rows = _db.select(
      isAnchoredPage
          ? '''
            SELECT * FROM messages
            WHERE session_id = ? AND id >= ?
              AND (history_status = 'active' OR history_status IS NULL)
            ORDER BY id ASC
            LIMIT ?
            '''
          : isNewerPage
          ? '''
            SELECT * FROM messages
            WHERE session_id = ? AND id > ?
              AND (history_status = 'active' OR history_status IS NULL)
            ORDER BY id ASC
            LIMIT ?
            '''
          : boundaryRowId == null
          ? '''
            SELECT * FROM messages
            WHERE session_id = ?
              AND (history_status = 'active' OR history_status IS NULL)
            ORDER BY id DESC
            LIMIT ?
            '''
          : '''
            SELECT * FROM messages
            WHERE session_id = ? AND id < ?
              AND (history_status = 'active' OR history_status IS NULL)
            ORDER BY id DESC
            LIMIT ?
            ''',
      isAnchoredPage
          ? [sessionId, anchorRowId, limit + 1]
          : boundaryRowId == null
          ? [sessionId, limit + 1]
          : [sessionId, boundaryRowId, limit + 1],
    );
    final selectedRows = <Row>[];
    var persistedBytes = 0;
    for (final row in rows) {
      if (selectedRows.length >= limit) break;
      final rowBytes = utf8.encode(row['data'] as String).length;
      if (selectedRows.isNotEmpty &&
          persistedBytes + rowBytes > maxPersistedBytes) {
        break;
      }
      selectedRows.add(row);
      persistedBytes += rowBytes;
    }
    final hasMore = isAnchoredPage
        ? _db
              .select(
                '''SELECT 1 FROM messages
               WHERE session_id = ? AND id < ?
                 AND (history_status = 'active' OR history_status IS NULL)
               LIMIT 1''',
                [sessionId, anchorRowId],
              )
              .isNotEmpty
        : !isNewerPage && rows.length > selectedRows.length;
    final hasNewer = readsForward && rows.length > selectedRows.length;
    final chronologicalRows = readsForward
        ? selectedRows
        : selectedRows.reversed;
    final messages = chronologicalRows
        .map(persistedMessageFromRow)
        .toList(growable: false);
    final oldest = messages.firstOrNull;
    final newest = messages.lastOrNull;
    final nextCursor = hasMore && oldest != null
        ? SessionHistoryCursor(
            sessionId: sessionId,
            beforeRowId: oldest.rowId,
            historyRevision: historyRevision,
            boundaryFingerprint: SessionHistoryCursor.fingerprint(
              oldest.message,
            ),
          ).encode()
        : null;
    final nextNewerCursor = hasNewer && newest != null
        ? SessionHistoryCursor(
            sessionId: sessionId,
            beforeRowId: newest.rowId,
            historyRevision: historyRevision,
            boundaryFingerprint: SessionHistoryCursor.fingerprint(
              newest.message,
            ),
            direction: SessionHistoryCursorDirection.newer,
          ).encode()
        : null;
    return SessionHistoryPage(
      messages: messages,
      hasMore: hasMore,
      nextCursor: nextCursor,
      hasNewer: hasNewer,
      nextNewerCursor: nextNewerCursor,
      historyRevision: historyRevision,
      // Read inside the same snapshot as the rows, so a generation observed here
      // describes exactly the rows this page carries.
      displayedHistoryGeneration: _displayedHistoryGeneration(
        sessionId,
        debugBeforeGenerationRead: debugBeforeGenerationRead,
      ),
      persistedBytes: persistedBytes,
      followingMessage: newest == null
          ? null
          : _firstActiveMessageAfter(sessionId, newest.rowId),
    );
  }

  int _displayedHistoryGeneration(
    String sessionId, {
    void Function()? debugBeforeGenerationRead,
  }) {
    debugBeforeGenerationRead?.call();
    return DisplayedHistoryGeneration.read(_db, sessionId) ?? 0;
  }

  Message? _firstActiveMessageAfter(String sessionId, int rowId) {
    final rows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND id > ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      LIMIT 1
      ''',
      [sessionId, rowId],
    );
    return rows.isEmpty ? null : persistedMessageFromRow(rows.first).message;
  }

  /// The `message_id` of the newest active row, i.e. the last durable
  /// timeline position at the time of the call (route-transition anchor).
  String? latestActiveMessageId(String sessionId) {
    final rows = _db.select(
      '''
      SELECT message_id FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    final id = rows.first['message_id'] as String?;
    return id == null || id.isEmpty ? null : id;
  }

  /// Row id of the active row carrying [messageId], or null when that
  /// identity is absent or superseded.
  int? activeRowIdForMessageId(String sessionId, String messageId) {
    final rows = _db.select(
      '''
      SELECT id FROM messages
      WHERE session_id = ? AND message_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId, messageId],
    );
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  /// Newest active message of [role] matching [requestId] or [runId].
  ///
  /// A bounded single-row lookup for turn admission: it never decodes the
  /// session's full history. `COALESCE(NULLIF(...))` matches
  /// [MessageHistoryIdentity.overlayFromRow], so a non-empty identity column
  /// wins over the JSON metadata copy and a legacy row whose column is unset
  /// still matches its stored metadata field. `LIMIT 1` bounds rows returned,
  /// not SQLite scan work for a fresh request id miss.
  Message? latestActiveDurableMessage({
    required String sessionId,
    required MessageRole role,
    String? requestId,
    String? runId,
  }) {
    if (requestId == null && runId == null) return null;
    final matches = <String>[];
    final params = <Object?>[sessionId, role.name];
    void match(String column, String field, String value) {
      matches.add(
        "COALESCE(NULLIF($column, ''), "
        "json_extract(data, '\$.metadata.$field')) = ?",
      );
      params.add(value);
    }

    if (requestId != null) match('request_id', 'request_id', requestId);
    if (runId != null) match('run_id', 'run_id', runId);
    final rows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
        AND json_extract(data, '\$.role') = ?
        AND (${matches.join(' OR ')})
      ORDER BY id DESC
      LIMIT 1
      ''',
      params,
    );
    return rows.isEmpty ? null : MessageHistoryIdentity.fromRow(rows.first);
  }

  /// `turn_id` of the newest active row carrying a non-empty turn id.
  ///
  /// SQL picks the newest qualifying row; identity decodes through
  /// [MessageHistoryIdentity.fromRow] so a legacy column-less value keeps Dart
  /// string form (`true`/`false`, not `json_extract`'s `1`/`0`).
  String? latestActiveTurnId(String sessionId) {
    const resolved =
        "COALESCE(NULLIF(turn_id, ''), "
        "json_extract(data, '\$.metadata.turn_id'))";
    final rows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
        AND $resolved IS NOT NULL
        AND $resolved != ''
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    final turnId = MessageHistoryIdentity.read(
      MessageHistoryIdentity.fromRow(rows.first),
    ).turnId;
    return turnId.isEmpty ? null : turnId;
  }

  /// Row id of the active root user row that accepted [requestId].
  int? activeRootRowIdForRequest(String sessionId, String requestId) {
    final rows = _db.select(
      '''
      SELECT id FROM messages
      WHERE session_id = ? AND request_id = ?
        AND (input_kind IS NULL OR input_kind = 'root_turn')
        AND json_extract(data, '\$.role') = 'user'
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      LIMIT 1
      ''',
      [sessionId, requestId],
    );
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  /// Session-scoped anchor for a legacy route notice without
  /// `anchor_message_id`: the newest active tool-result row of [requestId]'s
  /// turn whose `terminal_at` is no later than [at], else the turn's root user
  /// row. Null when the request has no active root row. Page-independent, so
  /// the notice lands on exactly one page.
  int? legacyRouteNoticeAnchorRowId(
    String sessionId,
    String requestId,
    DateTime at,
  ) {
    final rootRowId = activeRootRowIdForRequest(sessionId, requestId);
    if (rootRowId == null) return null;
    final nextRoot = _db.select(
      '''
      SELECT MIN(id) AS id FROM messages
      WHERE session_id = ? AND id > ?
        AND (input_kind IS NULL OR input_kind = 'root_turn')
        AND json_extract(data, '\$.role') = 'user'
        AND (history_status = 'active' OR history_status IS NULL)
      ''',
      [sessionId, rootRowId],
    );
    final turnEnd = nextRoot.isEmpty ? null : nextRoot.first['id'] as int?;
    final toolRows = _db.select(
      '''
      SELECT id, json_extract(data, '\$.metadata.terminal_at') AS terminal_at
      FROM messages
      WHERE session_id = ? AND id > ? ${turnEnd == null ? '' : 'AND id < ?'}
        AND json_extract(data, '\$.role') = 'tool'
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      ''',
      [sessionId, rootRowId, ?turnEnd],
    );
    for (final row in toolRows) {
      final terminalAt = DateTime.tryParse(
        row['terminal_at']?.toString() ?? '',
      );
      if (terminalAt != null && !terminalAt.isAfter(at)) {
        return row['id'] as int;
      }
    }
    return rootRowId;
  }

  /// Row id of the newest active row copied by a fork (`origin_message_id`
  /// set): the end of a child's copied prefix. Post-fork rows never carry an
  /// origin, so the answer is page-independent.
  int? lastActiveForkCopiedRowId(String sessionId) {
    final rows = _db.select(
      '''
      SELECT MAX(id) AS id FROM messages
      WHERE session_id = ? AND origin_message_id IS NOT NULL
        AND (history_status = 'active' OR history_status IS NULL)
      ''',
      [sessionId],
    );
    return rows.isEmpty ? null : rows.first['id'] as int?;
  }

  PersistedMessage persistedMessageFromRow(Row row) {
    return PersistedMessage(
      rowId: row['id'] as int,
      message: MessageHistoryIdentity.fromRow(row),
    );
  }

  /// Resolves the originating assistant [ToolCall] and execution context for a
  /// specific tool call ID from persisted session history without loading the
  /// full timeline or tool output bytes.
  OriginatingToolCallContext? findOriginatingToolCall(
    String sessionId, {
    required String toolCallId,
    String? turnId,
  }) {
    if (sessionId.isEmpty || toolCallId.isEmpty) return null;

    final hasTurn = turnId != null && turnId.isNotEmpty;
    final sql = '''
      SELECT
        m.id AS message_row_id,
        m.session_id,
        m.turn_id,
        m.run_id,
        json_extract(m.data, '\$.metadata.run_id') AS metadata_run_id,
        json_extract(m.data, '\$.metadata.model_step_id') AS metadata_model_step_id,
        tc.value AS tool_call_json
      FROM messages m,
           json_each(json_extract(m.data, '\$.toolCalls')) tc
      WHERE m.session_id = ?
        ${hasTurn ? 'AND m.turn_id = ?' : ''}
        AND (m.history_status = 'active' OR m.history_status IS NULL)
        AND json_extract(m.data, '\$.role') = 'assistant'
        AND json_extract(tc.value, '\$.id') = ?
      ORDER BY m.id DESC
      LIMIT 2
    ''';

    final params = <Object?>[
      sessionId,
      if (hasTurn) turnId,
      toolCallId,
    ];

    final rows = _db.select(sql, params);
    if (rows.isEmpty) return null;

    // Enforce honest ambiguity handling: if multiple active origins exist,
    // do not guess which one owns the call.
    if (rows.length > 1) {
      return null;
    }

    final row = rows.first;
    final toolCallJsonRaw = row['tool_call_json'];
    if (toolCallJsonRaw == null || toolCallJsonRaw is! String) return null;

    try {
      final parsed = jsonDecode(toolCallJsonRaw);
      if (parsed is! Map) return null;
      final toolCall = ToolCall.fromJson(
        Map<String, dynamic>.from(parsed),
      );
      return OriginatingToolCallContext(
        toolCall: toolCall,
        runId: row['run_id']?.toString() ?? row['metadata_run_id']?.toString(),
        modelStepId: row['metadata_model_step_id']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Narrow active-row anchor lookup for status compaction visibility.
///
/// Existing anchors resolve with a single-row existence check. A relocated
/// anchor (rare) streams candidate rows one at a time until the fingerprint
/// occurrence matches, never retaining the row list.
final class _SqliteCompactionAnchorLookup implements CompactionAnchorLookup {
  final Database _db;
  final String _sessionId;

  const _SqliteCompactionAnchorLookup(this._db, this._sessionId);

  @override
  bool containsRowId(int rowId) {
    final rows = _db.select(
      '''
      SELECT 1 AS present
      FROM messages
      WHERE session_id = ?
        AND id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      LIMIT 1
      ''',
      [_sessionId, rowId],
    );
    return rows.isNotEmpty;
  }

  @override
  int? rowIdByFingerprintOccurrence({
    required String fingerprint,
    required int occurrence,
  }) {
    final statement = _db.prepare('''
      SELECT
        id,
        data,
        message_id,
        turn_id,
        history_status,
        input_kind,
        request_id,
        run_id,
        superseded_by_turn_id,
        origin_message_id
      FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
    ''');
    try {
      final cursor = statement.selectCursor([_sessionId]);
      var seen = 0;
      while (cursor.moveNext()) {
        final row = cursor.current;
        final message = MessageHistoryIdentity.fromRow(row);
        if (CompactionMessageAnchor.fingerprint(message) != fingerprint) {
          continue;
        }
        seen++;
        if (seen == occurrence) return row['id'] as int;
      }
      return null;
    } finally {
      statement.dispose();
    }
  }
}
