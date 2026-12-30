import 'dart:async';
import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../models/session_query.dart';
import '../models/session_search.dart';
import '../models/session_state.dart';
import '../models/session_workspace_scope.dart';
import '../search/search_projection_backfill.dart';
import '../search/session_search_projection.dart';
import '../search/session_search_query.dart';
import 'agent_state_database.dart';
import 'session_message_repository.dart';
import 'sqlite_transaction.dart';
import 'suspended_checkpoint_repository.dart';

/// Persistent storage for workspaces and sessions (lifecycle, metadata, titles).
class SessionRepository {
  final AgentStateDatabase _state;
  final SessionMessageRepository _messages;
  final SearchProjectionBackfill? _searchBackfillOverride;

  SessionRepository(this._state, [SessionMessageRepository? messages])
    : _messages = messages ?? SessionMessageRepository(_state),
      _searchBackfillOverride = null,
      _searchEngine = SessionSearchQueryEngine(_state.db);

  @visibleForTesting
  SessionRepository.withSearchBackfill(
    this._state,
    SearchProjectionBackfill searchBackfill, [
    SessionMessageRepository? messages,
  ]) : _messages = messages ?? SessionMessageRepository(_state),
       _searchBackfillOverride = searchBackfill,
       _searchEngine = SessionSearchQueryEngine(_state.db);

  Database get _db => _state.db;

  void saveWorkspace({
    required String path,
    required String source,
    String? updatedAt,
  }) {
    createOrGetWorkspace(path: path, source: source, updatedAt: updatedAt);
  }

  Map<String, dynamic> createOrGetWorkspace({
    String? id,
    String? displayName,
    required String path,
    required String source,
    String? updatedAt,
  }) {
    final resolvedUpdatedAt =
        updatedAt ?? DateTime.now().toUtc().toIso8601String();
    final resolvedId = id ?? const Uuid().v4();
    final resolvedName = _workspaceDisplayName(displayName, path);
    _db.execute(
      '''
      INSERT INTO workspaces (
        id, display_name, path, source, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(path) DO UPDATE SET
        source = excluded.source,
        updated_at = excluded.updated_at
      ''',
      [
        resolvedId,
        resolvedName,
        path,
        source,
        resolvedUpdatedAt,
        resolvedUpdatedAt,
      ],
    );
    return getWorkspaceByPath(path)!;
  }

  List<Map<String, dynamic>> getStoredWorkspaces() {
    final results = _db.select(
      'SELECT id, display_name, path, source, created_at, updated_at '
      'FROM workspaces ORDER BY updated_at DESC',
    );
    return results.map(_workspaceFromRow).toList(growable: false);
  }

  Map<String, dynamic>? getWorkspaceById(String id) {
    final results = _db.select(
      'SELECT id, display_name, path, source, created_at, updated_at '
      'FROM workspaces WHERE id = ? LIMIT 1',
      [id],
    );
    return results.isEmpty ? null : _workspaceFromRow(results.first);
  }

  Map<String, dynamic>? getWorkspaceByPath(String path) {
    final results = _db.select(
      'SELECT id, display_name, path, source, created_at, updated_at '
      'FROM workspaces WHERE path = ? LIMIT 1',
      [path],
    );
    return results.isEmpty ? null : _workspaceFromRow(results.first);
  }

  Map<String, dynamic>? renameWorkspace(String id, String displayName) {
    _db.execute(
      'UPDATE workspaces SET display_name = ?, updated_at = ? WHERE id = ?',
      [displayName, DateTime.now().toUtc().toIso8601String(), id],
    );
    return getWorkspaceById(id);
  }

  Map<String, dynamic>? relocateWorkspace(String id, String path) {
    _db.execute('UPDATE workspaces SET path = ?, updated_at = ? WHERE id = ?', [
      path,
      DateTime.now().toUtc().toIso8601String(),
      id,
    ]);
    return getWorkspaceById(id);
  }

  bool removeWorkspace(String id) {
    _db.execute('DELETE FROM workspaces WHERE id = ?', [id]);
    return _db.updatedRows == 1;
  }

  static String _workspaceDisplayName(String? displayName, String path) {
    final trimmed = displayName?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    final withoutTrailingSeparators = path.replaceAll(RegExp(r'[\\/]+$'), '');
    final basename = p.basename(withoutTrailingSeparators).trim();
    return basename.isEmpty ? path : basename;
  }

  static Map<String, dynamic> _workspaceFromRow(Row row) {
    return {
      'id': row['id'] as String,
      'display_name': row['display_name'] as String,
      'path': row['path'] as String,
      'source': row['source'] as String,
      'created_at': row['created_at'] as String,
      'updated_at': row['updated_at'] as String,
    };
  }

  void saveSession(SessionState session) {
    // The session row, its completeness marker, and its title surface are one
    // unit: no reader may see a session whose title is already stored while the
    // session claims completeness without a title surface.
    SqliteTransaction.joinOrRun(_db, () => _saveSession(session));
  }

  void _saveSession(SessionState session) {
    final normalizedWorkspaceId = _normalizeWorkspaceId(session.workspaceId);
    final normalizedCreatedAt = _normalizeDateTime(session.createdAt);
    final normalizedUpdatedAt = _normalizeDateTime(session.updatedAt);
    final normalizedLastUserMessageAt = session.lastUserMessageAt == null
        ? null
        : _normalizeDateTime(session.lastUserMessageAt!);
    final stmt = _db.prepare('''
      INSERT INTO sessions (
        session_id,
        model,
        provider_id,
        thinking_mode,
        title,
        title_status,
        workspace_id,
        created_at,
        updated_at,
        last_user_message_at,
        route_revision,
        route_updated_at,
        history_revision,
        lineage_id,
        parent_session_id,
        forked_from_message_id,
        forked_from_turn_id,
        fork_sequence,
        lineage_base_title,
        fork_request_id
      )
      VALUES (
        ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, ?), ?, ?, COALESCE(?, 0),
        ?, ?, ?, ?, COALESCE(?, 0), ?, ?
      )
      ON CONFLICT(session_id) DO UPDATE SET
        model = excluded.model,
        provider_id = COALESCE(excluded.provider_id, sessions.provider_id),
        thinking_mode = excluded.thinking_mode,
        title = COALESCE(excluded.title, sessions.title),
        title_status = excluded.title_status,
        workspace_id = excluded.workspace_id,
        updated_at = excluded.updated_at,
        last_user_message_at = COALESCE(?, sessions.last_user_message_at);
    ''');
    stmt.execute([
      session.sessionId,
      session.model,
      session.providerId,
      session.thinkingMode,
      session.title,
      session.titleStatus.wireValue,
      normalizedWorkspaceId,
      normalizedCreatedAt,
      normalizedUpdatedAt,
      normalizedLastUserMessageAt,
      normalizedCreatedAt,
      session.routeRevision,
      _normalizeDateTime(session.routeUpdatedAt),
      session.historyRevision,
      session.lineageId,
      session.parentSessionId,
      session.forkedFromMessageId,
      session.forkedFromTurnId,
      session.forkSequence,
      session.lineageBaseTitle,
      session.forkRequestId,
      normalizedLastUserMessageAt,
    ]);
    stmt.dispose();
    // A new session starts fully projected (it has no history yet) so the write
    // path keeps it exact from its first message on; an existing unbackfilled
    // session keeps its incomplete state. The title is projected here because
    // this statement is one of the three writers of `sessions.title`.
    SearchProjectionWriter.registerNewSession(_db, session.sessionId);
    if (session.title != null) {
      SearchProjectionWriter.syncTitle(_db, session.sessionId, session.title);
    }
  }

  void updateSessionLastUserMessageAt(String sessionId, DateTime timestamp) {
    // `order_at` is search-observable (it is the page's sort key), so this write
    // and its epoch bump share one transaction.
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        'UPDATE sessions SET last_user_message_at = ?, updated_at = ? WHERE session_id = ?',
        [
          _normalizeDateTime(timestamp),
          _normalizeDateTime(DateTime.now()),
          sessionId,
        ],
      );
    });
  }

  SessionQueryResult getSessions(SessionQueryRequest query) {
    final limit = query.limit.clamp(1, SessionQueryRequest.maxLimit);

    String? cursorLastUserMessageAt;
    String? cursorSessionId;
    if (query.cursor != null) {
      final decoded = _decodeCursor(query.cursor!);
      if (decoded == null) {
        throw ArgumentError('Invalid pagination cursor');
      }
      cursorLastUserMessageAt = decoded['last_user_message_at'];
      cursorSessionId = decoded['session_id'];
    }

    final sql = StringBuffer('SELECT * FROM sessions WHERE 1=1');
    final params = [];

    final normalizedWorkspaceId = _normalizeWorkspaceId(query.workspaceId);
    if (query.unscopedOnly) {
      // A run session is keyed by its execution root, not by a registered
      // workspace, so it belongs to the unscoped list: no workspace group can
      // ever own it, and hiding it from both lists makes it unreachable.
      sql.write(
        ' AND (workspace_id IS NULL OR '
        'substr(workspace_id, 1, ?) = ?)',
      );
      params.addAll([execRootWorkspacePrefix.length, execRootWorkspacePrefix]);
    } else if (normalizedWorkspaceId != null) {
      sql.write(' AND workspace_id = ?');
      params.add(normalizedWorkspaceId);
    }

    if (cursorLastUserMessageAt != null && cursorSessionId != null) {
      sql.write(
        ' AND (last_user_message_at < ? OR (last_user_message_at = ? AND session_id < ?))',
      );
      params.addAll([
        cursorLastUserMessageAt,
        cursorLastUserMessageAt,
        cursorSessionId,
      ]);
    }

    sql.write(' ORDER BY last_user_message_at DESC, session_id DESC LIMIT ?');
    params.add(limit + 1);

    final results = _db.select(sql.toString(), params);

    final sessions = <SessionState>[];
    for (final row in results) {
      sessions.add(SessionState.fromMap(row, []));
    }

    final hasMore = sessions.length > limit;
    if (hasMore) {
      sessions.removeLast();
    }

    String? nextCursor;
    if (sessions.isNotEmpty && hasMore) {
      final lastSession = sessions.last;
      final lastUserMsgAt =
          lastSession.lastUserMessageAt ?? lastSession.createdAt;
      nextCursor = _encodeCursor(lastUserMsgAt, lastSession.sessionId);
    }

    return SessionQueryResult(
      sessions: sessions,
      nextCursor: nextCursor,
      hasMore: hasMore,
    );
  }

  SessionSearchResult searchSessions(SessionSearchRequest request) {
    // A file-backed runtime projects its history progressively; the first
    // search starts that run (it never blocks the answer, and every session it
    // has not reached yet is served by the fallback arm). An in-memory database
    // has no legacy history to backfill.
    if (_state.databasePath != null) {
      unawaited(_searchBackfill.ensureStarted());
    }
    return _searchEngine.search(request);
  }

  final SessionSearchQueryEngine _searchEngine;

  late final SearchProjectionBackfill _searchBackfill =
      _searchBackfillOverride ?? SearchProjectionBackfill(_state);

  /// Starts the projection build before any search needs it.
  ///
  /// The daemon calls this once, after it has signalled readiness: the run is
  /// unawaited, chunked, and yields between chunks, so readiness, transports, and
  /// the request pump are already serving when the first chunk lands. It shares
  /// one instance with the first-search path, so a prewarm and a search can never
  /// run two builds over the same database.
  ///
  /// Returns immediately, and never faults: a database that cannot be read leaves
  /// the read path on its exact fallback, which is the same behaviour as a search
  /// that arrives before the build finishes.
  bool startSearchPrewarmBeforeNeed() {
    if (_state.databasePath == null) return false;
    // Answers "did this call start a build", not "is a build running": a search
    // that arrives later joins the same run and must not report a second one.
    if (_searchBackfill.isRunning) return false;
    return _searchBackfill.ensureStarted() != null;
  }

  String _encodeCursor(DateTime lastUserMessageAt, String sessionId) {
    final jsonStr = jsonEncode({
      'last_user_message_at': _normalizeDateTime(lastUserMessageAt),
      'session_id': sessionId,
    });
    return base64Url.encode(utf8.encode(jsonStr));
  }

  Map<String, String>? _decodeCursor(String cursor) {
    try {
      final decodedStr = utf8.decode(base64Url.decode(cursor));
      final decodedMap = jsonDecode(decodedStr);
      if (decodedMap is Map &&
          decodedMap['last_user_message_at'] is String &&
          decodedMap['session_id'] is String) {
        final normalizedTimestamp = _normalizeTimestampString(
          decodedMap['last_user_message_at'] as String,
        );
        if (normalizedTimestamp == null) {
          return null;
        }
        return {
          'last_user_message_at': normalizedTimestamp,
          'session_id': decodedMap['session_id'] as String,
        };
      }
    } catch (_) {}
    return null;
  }

  /// Reads only the session row. Message rows are never queried or decoded.
  SessionState? getSessionRecord(String sessionId) {
    final result = _db.select('SELECT * FROM sessions WHERE session_id = ?', [
      sessionId,
    ]);
    if (result.isEmpty) return null;
    return SessionState.fromMap(result.first);
  }

  SessionState? getSession(String sessionId) {
    final record = getSessionRecord(sessionId);
    if (record == null) return null;
    return SessionState.fromMap(record.toMap(), _messages.getMessages(sessionId));
  }

  List<SessionState> getAllSessions() {
    final result = _db.select(
      'SELECT * FROM sessions ORDER BY last_user_message_at DESC, session_id DESC',
    );
    return result.map((row) {
      // We don't load all messages for the list to keep it light
      return SessionState.fromMap(row, []);
    }).toList();
  }

  void updateSessionTitle(String sessionId, String title) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        "UPDATE sessions SET title = ?, title_status = 'final', updated_at = ? WHERE session_id = ?",
        [title, _normalizeDateTime(DateTime.now()), sessionId],
      );
      SearchProjectionWriter.syncTitle(_db, sessionId, title);
    });
  }

  bool updateSessionTitleIfCurrent(
    String sessionId, {
    required String? expectedTitle,
    required String title,
  }) {
    return finalizePendingSessionTitle(
      sessionId,
      expectedTitle: expectedTitle,
      title: title,
    );
  }

  bool finalizePendingSessionTitle(
    String sessionId, {
    required String? expectedTitle,
    required String title,
  }) {
    return SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
      UPDATE sessions
      SET title = ?, title_status = 'final', updated_at = ?
      WHERE session_id = ? AND title IS ? AND title_status = 'pending'
      ''',
        [title, _normalizeDateTime(DateTime.now()), sessionId, expectedTitle],
      );
      final updated = _db.updatedRows == 1;
      if (updated) {
        SearchProjectionWriter.syncTitle(_db, sessionId, title);
      }
      return updated;
    });
  }

  List<SessionState> getPendingTitleSessions() {
    final result = _db.select(
      "SELECT * FROM sessions WHERE title_status = 'pending' ORDER BY created_at ASC",
    );
    return result
        .map(
          (row) => SessionState.fromMap(
            row,
            _messages.getMessages(row['session_id'] as String),
          ),
        )
        .toList(growable: false);
  }

  void deleteSession(String sessionId) {
    const savepoint = 'sanad_delete_session';
    _db.execute('SAVEPOINT $savepoint');
    try {
      _db.execute(
        'UPDATE sessions SET parent_session_id = NULL '
        'WHERE parent_session_id = ?',
        [sessionId],
      );
      _db.execute('DELETE FROM sessions WHERE session_id = ?', [sessionId]);
      // Task 720: the conversation's hooks row dies with the session, in
      // the same savepoint. Forks never copy it (no row is created there).
      _db.execute('DELETE FROM conversation_hooks WHERE session_id = ?', [
        sessionId,
      ]);
      // Checkpoints have no foreign key to the session, so they are removed
      // explicitly in the same savepoint: none may outlive its session.
      SuspendedCheckpointRepository.deleteAllForSession(_db, sessionId);
      _db.execute('RELEASE SAVEPOINT $savepoint');
    } catch (_) {
      // SQLite may already have rolled the whole transaction back (for example
      // SQLITE_FULL), which drops this savepoint too; rolling back a savepoint
      // that no longer exists would replace the real failure.
      SqliteTransaction.rollbackSavepointQuietly(_db, savepoint);
      rethrow;
    }
    // Foreign key with ON DELETE CASCADE handles this session's owned rows
    // only. Children survive and lose their parent link in the same commit.
  }

  /// Saves (upserts) arbitrary metrics metadata for the last completed turn
  /// of a session. This is stored as a JSON blob and returned with thread history.
  void saveSessionMetadata(String sessionId, Map<String, dynamic> metadata) {
    // The turn path calls this outside any transaction, so the one statement
    // needs the shared write boundary: a held lock must delay it, not fail the
    // turn, and the update itself is never repeated.
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        'UPDATE sessions SET metadata = ?, updated_at = ? WHERE session_id = ?',
        [jsonEncode(metadata), _normalizeDateTime(DateTime.now()), sessionId],
      );
    });
  }

  /// Returns the persisted metadata JSON for a session, or null if none saved yet.
  Map<String, dynamic>? getSessionMetadata(String sessionId) {
    final result = _db.select(
      'SELECT metadata FROM sessions WHERE session_id = ?',
      [sessionId],
    );
    if (result.isEmpty) return null;
    final raw = result.first['metadata'] as String?;
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static String _normalizeDateTime(DateTime value) =>
      value.toUtc().toIso8601String();

  static String? _normalizeTimestampString(String? value) {
    if (value == null) {
      return null;
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) {
      return null;
    }
    return _normalizeDateTime(parsed);
  }

  static String? _normalizeWorkspaceId(String? workspaceId) {
    if (workspaceId == null) {
      return null;
    }
    final trimmed = workspaceId.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
