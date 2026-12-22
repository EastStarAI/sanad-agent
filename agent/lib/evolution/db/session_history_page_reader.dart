import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import '../compaction/model_context_projection.dart';
import '../models/session_history_page.dart';
import 'agent_state_database.dart';
import 'displayed_history_generation.dart';
import 'message_history_identity.dart';
import 'sqlite_transaction.dart';

/// Reads one authoritative persisted history page for [sessionId].
///
/// Owns pagination, cursor validation, byte budgeting, and the displayed-history
/// generation token observed inside the same read snapshot as the rows.
class SessionHistoryPageReader {
  final AgentStateDatabase _state;

  SessionHistoryPageReader(this._state);

  Database get _db => _state.db;

  PersistedMessage persistedMessageFromRow(Row row) {
    return PersistedMessage(
      rowId: row['id'] as int,
      message: MessageHistoryIdentity.fromRow(row),
    );
  }

  SessionHistoryPage getPersistedMessagePage(
    String sessionId, {
    int limit = defaultSessionHistoryPageSize,
    String? cursor,
    int? anchorRowId,
    int maxPersistedBytes = defaultSessionHistoryPageBytes,
    void Function()? debugBeforeGenerationRead,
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
}
