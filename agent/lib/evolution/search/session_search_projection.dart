import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import '../db/message_history_identity.dart';
import '../db/schema/search_projection_schema.dart';
import '../db/terminal_assistant_classifier.dart';
import '../models/session_search.dart';

/// One searchable surface of a message or of a session title.
///
/// [rawText] is the stored text the snippet is derived from; [normalizedText]
/// is the only form that ever enters the projection or the read predicate.
class SearchSurface {
  final String kind;
  final int anchorOrdinal;
  final int candidatePriority;
  final String sourceField;
  final String rawText;

  const SearchSurface({
    required this.kind,
    required this.anchorOrdinal,
    required this.candidatePriority,
    required this.sourceField,
    required this.rawText,
  });

  String get normalizedText => SessionSearchRequest.normalize(rawText);
}

/// The next active history row of a session, reduced to the two facts the
/// terminal classifier reads from it.
class SearchNextRow {
  final MessageRole role;
  final bool steer;
  final bool machineOrigin;

  const SearchNextRow({
    required this.role,
    required this.steer,
    this.machineOrigin = false,
  });

  bool get isRootUser =>
      role == MessageRole.user && !steer && !machineOrigin;
}

/// The one definition of the searchable surface of a history row.
///
/// This mirrors, leg for leg, the five visible-text branches of the legacy
/// session search statement: user content, a terminal assistant answer, a
/// visible thought, a non-terminal assistant text body, and the text of a tool
/// calling assistant row. It is used by the live write path, by the backfill,
/// and by the offline benchmark, so a search hit cannot depend on which of them
/// produced the row.
class SearchSurfaceDefinition {
  const SearchSurfaceDefinition._();

  static const String userMessageKind = 'user_message';
  static const String finalAnswerKind = 'final_answer';
  static const String thoughtKind = 'thought';

  /// Surfaces for one stored history row.
  ///
  /// [next] is the next *active* row of the same session, or null when this is
  /// the newest active row. It only matters for a non-tool assistant candidate,
  /// which is the only row whose terminality depends on its successor.
  static List<SearchSurface> forMessage(
    Message message, {
    required SearchNextRow? next,
  }) {
    final identity = MessageHistoryIdentity.read(message);
    if (identity.historyStatus != MessageHistoryIdentity.active) {
      return const <SearchSurface>[];
    }
    if (_isSetToOne(message.metadata?['superseded_by_steer'])) {
      return const <SearchSurface>[];
    }
    if (MessageHistoryIdentity.isDisplayOnlyFailedTurn(message) ||
        MessageHistoryIdentity.isMachineOrigin(message)) {
      return const <SearchSurface>[];
    }
    switch (message.role) {
      case MessageRole.user:
        return _userSurfaces(message);
      case MessageRole.assistant:
        return _assistantSurfaces(message, next: next);
      case MessageRole.system:
      case MessageRole.tool:
        return const <SearchSurface>[];
    }
  }

  /// The title surface of a session, or null when the title can never match a
  /// non-empty query (absent, empty, or whitespace only).
  static SearchSurface? forTitle(String? title) {
    if (title == null) return null;
    final surface = SearchSurface(
      kind: SearchProjectionSchema.titleKind,
      anchorOrdinal: 0,
      candidatePriority: 1,
      sourceField: SearchProjectionSchema.titleKind,
      rawText: title,
    );
    return surface.normalizedText.isEmpty ? null : surface;
  }

  static List<SearchSurface> _userSurfaces(Message message) {
    final content = message.content;
    if (!_hasText(content)) return const <SearchSurface>[];
    return <SearchSurface>[
      SearchSurface(
        kind: userMessageKind,
        anchorOrdinal: 0,
        candidatePriority: 1,
        sourceField: 'content',
        rawText: content!,
      ),
    ];
  }

  static List<SearchSurface> _assistantSurfaces(
    Message message, {
    required SearchNextRow? next,
  }) {
    final content = message.content;
    final thought = message.thought;
    final reasoning = message.reasoning;
    final toolCount = message.toolCalls?.length ?? 0;
    final trimmedContent = _sqlTrim(content);
    final trimmedThought = _sqlTrim(thought);
    final hasContent = _hasText(content);
    final hasThought = _hasText(thought);
    final hasReasoning = _hasText(reasoning);

    if (toolCount > 0) {
      // Tool-calling assistant rows expose the thought when present and the
      // content otherwise; a copy of the reasoning channel is not searchable.
      final String text;
      final String field;
      if (hasThought) {
        text = thought!;
        field = 'thought';
      } else if (hasContent) {
        text = content!;
        field = 'content';
      } else {
        return const <SearchSurface>[];
      }
      final compared = hasThought ? trimmedThought! : trimmedContent!;
      if (hasReasoning && compared == reasoning) {
        return const <SearchSurface>[];
      }
      return <SearchSurface>[
        SearchSurface(
          kind: thoughtKind,
          anchorOrdinal: 0,
          candidatePriority: 2,
          sourceField: field,
          rawText: text,
        ),
      ];
    }

    final surfaces = <SearchSurface>[];
    // Leg 3: a visible thought that is not a copy of the reasoning channel.
    final thoughtVisible =
        hasThought && (!hasReasoning || thought != reasoning);
    if (thoughtVisible) {
      surfaces.add(
        SearchSurface(
          kind: thoughtKind,
          anchorOrdinal: 0,
          candidatePriority: 2,
          sourceField: 'thought',
          rawText: thought!,
        ),
      );
    }
    final terminal = _isTerminal(message, next: next);
    if (terminal) {
      // Leg 2: the terminal answer of its turn.
      if (hasContent) {
        surfaces.add(
          SearchSurface(
            kind: finalAnswerKind,
            anchorOrdinal: 0,
            candidatePriority: 0,
            sourceField: 'content',
            rawText: content!,
          ),
        );
      }
      return surfaces;
    }
    // Leg 4: the text body of a non-terminal assistant row, unless it is only a
    // copy of the reasoning or of the visible thought already indexed above.
    if (hasContent &&
        (!hasReasoning || content != reasoning) &&
        (!hasThought || content != thought)) {
      surfaces.add(
        SearchSurface(
          kind: thoughtKind,
          anchorOrdinal: thoughtVisible ? 1 : 0,
          candidatePriority: 3,
          sourceField: 'content',
          rawText: content!,
        ),
      );
    }
    return surfaces;
  }

  static bool _isTerminal(Message message, {required SearchNextRow? next}) {
    if (!TerminalAssistantClassifier.isCandidate(message)) return false;
    if (TerminalAssistantClassifier.hasStamp(message)) return true;
    return next == null || next.isRootUser;
  }

  /// `NULLIF(TRIM(value), '') IS NOT NULL`, evaluated exactly as SQLite does:
  /// `TRIM` without a character list removes spaces only.
  static bool _hasText(String? value) {
    final trimmed = _sqlTrim(value);
    return trimmed != null && trimmed.isNotEmpty;
  }

  static String? _sqlTrim(String? value) {
    if (value == null) return null;
    var start = 0;
    var end = value.length;
    while (start < end && value.codeUnitAt(start) == 0x20) {
      start++;
    }
    while (end > start && value.codeUnitAt(end - 1) == 0x20) {
      end--;
    }
    return value.substring(start, end);
  }

  /// `COALESCE(json_extract(data, '$.metadata.<key>'), 0) != 1`: only a JSON
  /// numeric `1` (or `true`, which SQLite reads as 1) marks the row.
  static bool _isSetToOne(Object? value) => value == 1 || value == true;
}

/// The single writer of `search_surfaces` and `search_projection_state`.
///
/// Every mutation below belongs to the caller's transaction, on the shared
/// connection, so a history write and its projection rows commit together.
/// [MessageHistoryIdentity.persist] starts one when it finds the connection in
/// autocommit, so a caller that forgot a boundary still cannot leave a stale
/// surface behind a committed row.
class SearchProjectionWriter {
  const SearchProjectionWriter._();

  /// Writes the projection rows of one just-persisted history row.
  ///
  /// [freshInsert] is true when the caller inserted a new `messages` row, so no
  /// surface rows can exist for [rowId] yet. It does **not** imply the row is
  /// the session's newest: an importer, a replay, or a healed tool result can
  /// insert below the maximum, and such a row is its successor's predecessor.
  /// Only a genuine append skips the successor lookup; every other insert also
  /// re-derives the row after it, because this write can change whether that
  /// row is terminal. [repairPredecessor] is false only for a bulk rebuild that
  /// already re-created every row of the session.
  static void syncRow(
    Database db, {
    required String sessionId,
    required int rowId,
    required Message message,
    bool freshInsert = false,
    bool repairPredecessor = true,
  }) {
    final active =
        MessageHistoryIdentity.read(message).historyStatus ==
        MessageHistoryIdentity.active;
    final appended =
        freshInsert && (!active || _isNewestActiveRow(db, sessionId, rowId));
    final surfaces = active
        ? SearchSurfaceDefinition.forMessage(
            message,
            next: appended ? null : _readNextActiveRow(db, sessionId, rowId),
          )
        : const <SearchSurface>[];
    _replaceMessageSurfaces(
      db,
      sessionId: sessionId,
      rowId: rowId,
      surfaces: surfaces,
      assumeAbsent: freshInsert,
    );
    if (freshInsert && active && !appended) {
      _repairSuccessor(db, sessionId: sessionId, afterRowId: rowId);
      assert(
        _successorSurfaceIsExact(db, sessionId, rowId),
        'non-append insert left its successor projection stale',
      );
    }
    if (repairPredecessor) {
      _repairPredecessor(
        db,
        sessionId: sessionId,
        beforeRowId: rowId,
        written: active ? message : null,
      );
    }
  }

  /// Recomputes the predecessor of a deleted or re-inserted boundary.
  static void repairPredecessor(
    Database db, {
    required String sessionId,
    required int beforeRowId,
  }) {
    _repairPredecessor(
      db,
      sessionId: sessionId,
      beforeRowId: beforeRowId,
      written: null,
    );
  }

  /// Re-creates every searchable surface of [sessionId] from stored rows.
  ///
  /// One pass over the active history computes each row's terminality from the
  /// row that follows it, so no per-row successor query is needed.
  /// Returns false when a stored row cannot be decoded, in which case the
  /// session deliberately stays incomplete and is served by the fallback scan
  /// instead of being reported as indexed with a missing surface.
  static bool rebuildSession(
    Database db,
    String sessionId, {
    bool markComplete = true,
  }) {
    final rows = db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      ''',
      [sessionId],
    );
    final decoded = <Message>[];
    for (final row in rows) {
      final message = decodeStoredMessage(row);
      if (message == null) return false;
      decoded.add(message);
    }
    db.execute(
      "DELETE FROM $searchSurfacesTable WHERE session_id = ? AND surface_kind != ?",
      [sessionId, SearchProjectionSchema.titleKind],
    );
    final insert = db.prepare(_insertSurfaceSql);
    try {
      for (var index = 0; index < decoded.length; index++) {
        final next = index + 1 < decoded.length
            ? _nextRowOf(decoded[index + 1])
            : null;
        for (final surface in SearchSurfaceDefinition.forMessage(
          decoded[index],
          next: next,
        )) {
          _insertSurface(insert, sessionId, rows[index]['id'] as int, surface);
        }
      }
    } finally {
      insert.dispose();
    }
    final titleRows = db.select(
      'SELECT title FROM sessions WHERE session_id = ?',
      [sessionId],
    );
    syncTitle(
      db,
      sessionId,
      titleRows.isEmpty ? null : titleRows.first['title'] as String?,
    );
    if (markComplete) markSessionComplete(db, sessionId);
    return true;
  }

  /// Rebuilds one bounded slice of a session's message surfaces.
  ///
  /// The unit of work is a **message count**, not a session count: a session with
  /// thousands of rows would otherwise be one transaction, and the daemon's pump
  /// would wait for all of it however few sessions the chunk contained.
  ///
  /// Correctness across slices is carried by the completeness watermark, not by
  /// the transaction: `complete = 1` is written only by the slice that reaches the
  /// end, so a session interrupted mid-way keeps `complete = 0` and the read path
  /// serves it from the exact fallback. Partial surface rows are therefore never
  /// visible as results — and the next rebuild deletes them before writing.
  ///
  /// The last slice validates [expectedFingerprint] **inside its own write
  /// transaction** and immediately before publishing the watermark, so the
  /// publish and the proof are one atomic unit for a reader on another
  /// connection. A mismatch drops the watermark instead of publishing it.
  ///
  /// A slice that meets a row whose stored payload cannot be decoded returns
  /// [SearchRebuildSlice.blocked] without advancing, so the caller can defer the
  /// session instead of retrying the same offset forever.
  ///
  /// [afterRowId] resumes after the last row of the previous slice; pass `0` and
  /// [first] to start a session from scratch.
  static SearchRebuildSlice rebuildSessionSlice(
    Database db,
    String sessionId, {
    required int afterRowId,
    required int maxMessages,
    required bool first,
    ({int count, int maxId})? expectedFingerprint,
  }) {
    if (first) {
      db.execute(
        "DELETE FROM $searchSurfacesTable WHERE session_id = ? AND surface_kind != ?",
        [sessionId, SearchProjectionSchema.titleKind],
      );
    }
    // One extra row, because a row's surfaces depend on the row that follows it.
    final rows = db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
        AND id > ?
      ORDER BY id ASC
      LIMIT ?
      ''',
      [sessionId, afterRowId, maxMessages + 1],
    );
    final emit = rows.length > maxMessages ? maxMessages : rows.length;
    // The write path projects a session in its own transaction, so a row in this
    // range may already carry surfaces written while this rebuild was between
    // slices. Re-deriving the range is idempotent only if the old rows go first,
    // and it keeps the newer derivation rather than aborting the slice.
    if (emit > 0) {
      db.execute(
        'DELETE FROM $searchSurfacesTable WHERE session_id = ? '
        'AND message_row_id BETWEEN ? AND ?',
        [sessionId, rows.first['id'], rows[emit - 1]['id']],
      );
    }
    final insert = db.prepare(_insertSurfaceSql);
    var inserted = 0;
    var blocked = false;
    try {
      for (var index = 0; index < emit; index++) {
        final message = decodeStoredMessage(rows[index]);
        if (message == null) {
          blocked = true;
          break;
        }
        final next = index + 1 < rows.length
            ? decodeStoredMessage(rows[index + 1])
            : null;
        for (final surface in SearchSurfaceDefinition.forMessage(
          message,
          next: next == null ? null : _nextRowOf(next),
        )) {
          _insertSurface(insert, sessionId, rows[index]['id'] as int, surface);
          inserted++;
        }
      }
    } finally {
      insert.dispose();
    }
    if (blocked) {
      // A stored row whose payload cannot be decoded can never produce a
      // surface, and retrying the same offset would never advance: that is a
      // livelock, not a retry. Drop what this attempt wrote and report the
      // slice as blocked, so the caller defers the whole session for this run.
      // The completeness watermark is untouched, so the session keeps being
      // answered by the exact fallback and is retried on the next pass.
      db.execute(
        "DELETE FROM $searchSurfacesTable WHERE session_id = ? AND surface_kind != ?",
        [sessionId, SearchProjectionSchema.titleKind],
      );
      return SearchRebuildSlice(
        done: false,
        blocked: true,
        afterRowId: afterRowId,
        inserted: inserted,
      );
    }
    final lastRowId = emit == 0 ? afterRowId : rows[emit - 1]['id'] as int;
    final done = rows.length <= maxMessages;
    if (!done) {
      return SearchRebuildSlice(
        done: false,
        afterRowId: lastRowId,
        inserted: inserted,
      );
    }
    // The completeness watermark is published inside this transaction and only
    // after the session's active row set is proven unchanged since the rebuild
    // started. A separate reader connection therefore can never observe
    // `complete = 1` over rows this rebuild did not cover: either the publish
    // and the validation commit together, or the session keeps `complete = 0`
    // and stays on the exact fallback.
    if (expectedFingerprint != null &&
        sessionFingerprint(db, sessionId) != expectedFingerprint) {
      markSessionIncomplete(db, sessionId);
      return SearchRebuildSlice(
        done: false,
        invalidated: true,
        afterRowId: lastRowId,
        inserted: inserted,
      );
    }
    final titleRows = db.select(
      'SELECT title FROM sessions WHERE session_id = ?',
      [sessionId],
    );
    syncTitle(
      db,
      sessionId,
      titleRows.isEmpty ? null : titleRows.first['title'] as String?,
    );
    markSessionComplete(db, sessionId);
    return SearchRebuildSlice(
      done: true,
      afterRowId: lastRowId,
      inserted: inserted,
    );
  }

  /// Writes (or clears) the title surface of one session.
  static void syncTitle(Database db, String sessionId, String? title) {
    final surface = SearchSurfaceDefinition.forTitle(title);
    if (surface == null) {
      db.execute(
        "DELETE FROM $searchSurfacesTable WHERE session_id = ? AND surface_kind = ?",
        [sessionId, SearchProjectionSchema.titleKind],
      );
      return;
    }
    db.execute(
      '''
      INSERT INTO $searchSurfacesTable (
        session_id, message_row_id, surface_kind, anchor_ordinal,
        candidate_priority, normalized_text, source_field
      ) VALUES (?, NULL, ?, ?, ?, ?, ?)
      ON CONFLICT(session_id) WHERE surface_kind = 'title'
      DO UPDATE SET
        anchor_ordinal = excluded.anchor_ordinal,
        candidate_priority = excluded.candidate_priority,
        normalized_text = excluded.normalized_text,
        source_field = excluded.source_field
      ''',
      [
        sessionId,
        surface.kind,
        surface.anchorOrdinal,
        surface.candidatePriority,
        surface.normalizedText,
        surface.sourceField,
      ],
    );
  }

  /// Marks a session as fully projected. Never downgrades: a session that is
  /// already complete stays complete.
  /// A cheap, exact invalidation token for one session's active history.
  ///
  /// A multi-slice rebuild reads a moving target: a row inserted below the slice
  /// cursor mid-rebuild would never be visited, and the run would then claim the
  /// session is complete with a surface missing. The pair (count, max id) changes
  /// on every insert and on every delete, so a session that changed between its
  /// first slice and its last is not marked complete; the next pass rebuilds it.
  /// A same-row content rewrite keeps the pair stable but is already handled by
  /// the write path, which re-derives that row's surfaces in its own transaction.
  static ({int count, int maxId}) sessionFingerprint(
    Database db,
    String sessionId,
  ) {
    final row = db
        .select(
          '''
      SELECT COUNT(*) AS c, COALESCE(MAX(id), 0) AS m
      FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ''',
          [sessionId],
        )
        .first;
    return (count: row['c'] as int, maxId: row['m'] as int);
  }

  /// Drops a session back to the fallback path.
  ///
  /// Used when a rebuild cannot prove it covered the whole session: a stale
  /// `complete = 1` would hide a row from every later search.
  static void markSessionIncomplete(Database db, String sessionId) {
    db.execute(
      'DELETE FROM ${SearchProjectionSchema.stateTable} WHERE session_id = ?',
      [sessionId],
    );
  }

  static void markSessionComplete(Database db, String sessionId) {
    db.execute(
      '''
      INSERT INTO ${SearchProjectionSchema.stateTable} (session_id, complete)
      VALUES (?, 1)
      ON CONFLICT(session_id) DO UPDATE SET complete = 1
      ''',
      [sessionId],
    );
  }

  /// A brand-new session has no history to project, so it starts complete and
  /// the write path keeps it exact from its first message on. A session that
  /// already has a state row is never upgraded here: an unbackfilled legacy
  /// session must stay on the fallback path.
  static void registerNewSession(Database db, String sessionId) {
    db.execute(
      '''
      INSERT INTO ${SearchProjectionSchema.stateTable} (session_id, complete)
      VALUES (?, 1)
      ON CONFLICT(session_id) DO NOTHING
      ''',
      [sessionId],
    );
  }

  /// Sessions whose projection rows are not authoritative yet, in session-id
  /// order after [afterSessionId], so a caller can page past sessions it chose
  /// to skip without revisiting them in the same run.
  static List<String> incompleteSessions(
    Database db, {
    required int limit,
    String afterSessionId = '',
  }) {
    return db
        .select(
          '''
          SELECT s.session_id AS session_id
          FROM sessions s
          LEFT JOIN ${SearchProjectionSchema.stateTable} p
            ON p.session_id = s.session_id
          WHERE (p.session_id IS NULL OR p.complete = 0)
            AND s.session_id > ?
          ORDER BY s.session_id ASC
          LIMIT ?
          ''',
          [afterSessionId, limit],
        )
        .map((row) => row['session_id'] as String)
        .toList(growable: false);
  }

  static bool hasIncompleteSessions(Database db) {
    return db.select('''
          SELECT 1 FROM sessions s
          LEFT JOIN ${SearchProjectionSchema.stateTable} p
            ON p.session_id = s.session_id
          WHERE p.session_id IS NULL OR p.complete = 0
          LIMIT 1
          ''').isNotEmpty;
  }

  static void _repairPredecessor(
    Database db, {
    required String sessionId,
    required int beforeRowId,
    required Message? written,
  }) {
    final rows = db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND id < ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId, beforeRowId],
    );
    if (rows.isEmpty) return;
    final row = rows.first;
    final predecessorId = row['id'] as int;
    final predecessor = MessageHistoryIdentity.fromRow(row);
    final SearchNextRow? next;
    if (written != null) {
      next = _nextRowOf(written);
    } else if (predecessor.role == MessageRole.assistant &&
        (predecessor.toolCalls == null || predecessor.toolCalls!.isEmpty)) {
      next = _readNextActiveRow(db, sessionId, predecessorId);
    } else {
      next = null;
    }
    _replaceMessageSurfaces(
      db,
      sessionId: sessionId,
      rowId: predecessorId,
      surfaces: SearchSurfaceDefinition.forMessage(predecessor, next: next),
    );
  }

  /// True when [rowId] is the newest active row of its session.
  ///
  /// [syncRow] uses this instead of trusting its caller: the predecessor of a
  /// row is fixed by the insert, but the successor of a mid-history insert is
  /// not, and guessing would leave a permanently wrong terminality behind a
  /// `complete = 1` session.
  static bool _isNewestActiveRow(Database db, String sessionId, int rowId) {
    final rows = db.select(
      '''
      SELECT id FROM messages
      WHERE session_id = ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId],
    );
    return rows.isNotEmpty && rows.first['id'] == rowId;
  }

  static ({int id, Message message})? _readNextActiveMessage(
    Database db,
    String sessionId,
    int rowId,
  ) {
    final rows = db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND id > ?
        AND (history_status = 'active' OR history_status IS NULL)
      ORDER BY id ASC
      LIMIT 1
      ''',
      [sessionId, rowId],
    );
    if (rows.isEmpty) return null;
    return (
      id: rows.first['id'] as int,
      message: MessageHistoryIdentity.fromRow(rows.first),
    );
  }

  static SearchNextRow? _readNextActiveRow(
    Database db,
    String sessionId,
    int rowId,
  ) {
    final next = _readNextActiveMessage(db, sessionId, rowId);
    return next == null ? null : _nextRowOf(next.message);
  }

  /// Re-derives the surfaces of the row that follows [afterRowId].
  static void _repairSuccessor(
    Database db, {
    required String sessionId,
    required int afterRowId,
  }) {
    final successor = _readNextActiveMessage(db, sessionId, afterRowId);
    if (successor == null) return;
    _replaceMessageSurfaces(
      db,
      sessionId: sessionId,
      rowId: successor.id,
      surfaces: SearchSurfaceDefinition.forMessage(
        successor.message,
        next: _readNextActiveRow(db, sessionId, successor.id),
      ),
    );
  }

  /// Debug-only check that a non-append insert left its successor exact.
  static bool _successorSurfaceIsExact(
    Database db,
    String sessionId,
    int afterRowId,
  ) {
    final successor = _readNextActiveMessage(db, sessionId, afterRowId);
    if (successor == null) return true;
    return _matches(
      _storedSurfaces(db, successor.id),
      SearchSurfaceDefinition.forMessage(
        successor.message,
        next: _readNextActiveRow(db, sessionId, successor.id),
      ),
    );
  }

  static SearchNextRow _nextRowOf(Message message) => SearchNextRow(
    role: message.role,
    steer: MessageHistoryIdentity.isSteer(message),
    machineOrigin: MessageHistoryIdentity.isMachineOrigin(message),
  );

  static void _replaceMessageSurfaces(
    Database db, {
    required String sessionId,
    required int rowId,
    required List<SearchSurface> surfaces,
    bool assumeAbsent = false,
  }) {
    final existing = assumeAbsent ? const <Row>[] : _storedSurfaces(db, rowId);
    if (existing.isEmpty && surfaces.isEmpty) return;
    if (_matches(existing, surfaces)) return;
    if (surfaces.isEmpty) {
      db.execute('DELETE FROM $searchSurfacesTable WHERE message_row_id = ?', [
        rowId,
      ]);
      return;
    }
    if (existing.isNotEmpty) {
      final keep = surfaces
          .map((surface) => '(surface_kind = ? AND anchor_ordinal = ?)')
          .join(' OR ');
      db.execute(
        '''
        DELETE FROM $searchSurfacesTable
        WHERE message_row_id = ? AND NOT ($keep)
        ''',
        [
          rowId,
          for (final surface in surfaces) ...[
            surface.kind,
            surface.anchorOrdinal,
          ],
        ],
      );
    }
    final statement = db.prepare(_upsertSurfaceSql);
    try {
      for (final surface in surfaces) {
        _upsertSurface(statement, sessionId, rowId, surface);
      }
    } finally {
      statement.dispose();
    }
  }

  /// The stored surface rows of one message row.
  static List<Row> _storedSurfaces(Database db, int rowId) => db
      .select(
        '''
        SELECT surface_kind, anchor_ordinal, candidate_priority,
               normalized_text, source_field
        FROM $searchSurfacesTable WHERE message_row_id = ?
        ''',
        [rowId],
      )
      .toList(growable: false);

  static bool _matches(List<Row> existing, List<SearchSurface> surfaces) {
    if (existing.length != surfaces.length) return false;
    for (final surface in surfaces) {
      Row? row;
      for (final candidate in existing) {
        if (candidate['surface_kind'] == surface.kind &&
            candidate['anchor_ordinal'] == surface.anchorOrdinal) {
          row = candidate;
          break;
        }
      }
      if (row == null) return false;
      if (row['candidate_priority'] != surface.candidatePriority) return false;
      if (row['source_field'] != surface.sourceField) return false;
      if (row['normalized_text'] != surface.normalizedText) return false;
    }
    return true;
  }

  static const String searchSurfacesTable =
      SearchProjectionSchema.surfacesTable;

  static const String _insertSurfaceSql =
      '''
    INSERT INTO $searchSurfacesTable (
      session_id, message_row_id, surface_kind, anchor_ordinal,
      candidate_priority, normalized_text, source_field
    ) VALUES (?, ?, ?, ?, ?, ?, ?)
  ''';

  static const String _upsertSurfaceSql =
      '''
    INSERT INTO $searchSurfacesTable (
      session_id, message_row_id, surface_kind, anchor_ordinal,
      candidate_priority, normalized_text, source_field
    ) VALUES (?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(message_row_id, surface_kind, anchor_ordinal)
    DO UPDATE SET
      session_id = excluded.session_id,
      candidate_priority = excluded.candidate_priority,
      normalized_text = excluded.normalized_text,
      source_field = excluded.source_field
  ''';

  static void _insertSurface(
    PreparedStatement statement,
    String sessionId,
    int rowId,
    SearchSurface surface,
  ) {
    statement.execute([
      sessionId,
      rowId,
      surface.kind,
      surface.anchorOrdinal,
      surface.candidatePriority,
      surface.normalizedText,
      surface.sourceField,
    ]);
  }

  static void _upsertSurface(
    PreparedStatement statement,
    String sessionId,
    int rowId,
    SearchSurface surface,
  ) {
    statement.execute([
      sessionId,
      rowId,
      surface.kind,
      surface.anchorOrdinal,
      surface.candidatePriority,
      surface.normalizedText,
      surface.sourceField,
    ]);
  }
}

/// Decodes a stored message row, or null when its JSON payload is unusable.
///
/// The projection never rewrites a row it cannot decode: a rebuild stops on it
/// and reports the session as blocked, the backfill defers that session for the
/// run, and the completeness watermark stays unpublished, so the session keeps
/// being answered by the exact fallback rather than being reported as indexed.
Message? decodeStoredMessage(Row row) {
  try {
    return MessageHistoryIdentity.fromRow(row);
  } on Object {
    return null;
  }
}

/// Outcome of one bounded projection rebuild slice.
///
/// Exactly one of the three terminal states holds: [done] published the
/// completeness watermark, [blocked] stopped on a stored row that cannot be
/// decoded (the caller defers the session for this run), or [invalidated]
/// reached the end but found the session's active row set changed since the
/// rebuild started, so the watermark was dropped instead of published.
class SearchRebuildSlice {
  /// The slice reached the end of the session and published `complete = 1`.
  final bool done;

  /// The slice stopped on an undecodable stored row and cannot advance.
  final bool blocked;

  /// The session changed shape during its rebuild, so completeness was dropped.
  final bool invalidated;

  /// The last row this slice covered, or the incoming offset when it covered none.
  final int afterRowId;

  /// Surface rows this slice wrote.
  final int inserted;

  const SearchRebuildSlice({
    required this.done,
    required this.afterRowId,
    required this.inserted,
    this.blocked = false,
    this.invalidated = false,
  });
}
