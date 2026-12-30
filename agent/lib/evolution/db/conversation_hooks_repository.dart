import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'agent_state_database.dart';
import 'sqlite_transaction.dart';

/// Sole owner of `conversation_hooks` reads and writes (Task 720).
///
/// Admission is the only writer: it stores the strictly validated document
/// (`replace`) or removes the row (`clear`, the `{"hooks": {}}` clear).
/// The hook loader is the only reader. Generic session-metadata writes
/// never reach this table, which is what makes a stored row proof that
/// local admission wrote it.
class ConversationHooksRepository {
  ConversationHooksRepository(this._state);

  final AgentStateDatabase _state;

  Database get _db => _state.db;

  /// The stored document for [sessionId], or null when the conversation
  /// has none (never attached, cleared, or deleted). An undecodable row
  /// reads as none: admission only writes validated JSON, so anything else
  /// was not written by admission and must not run.
  Map<String, dynamic>? documentFor(String sessionId) {
    final rows = _db.select(
      'SELECT document FROM conversation_hooks WHERE session_id = ? LIMIT 1',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    try {
      final decoded = jsonDecode(rows.first['document'] as String);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  /// Stores [document] as [sessionId]'s conversation hooks, replacing any
  /// previous row.
  void replace(String sessionId, Map<String, dynamic> document) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        '''
        INSERT INTO conversation_hooks (session_id, document, updated_at)
        VALUES (?, ?, ?)
        ON CONFLICT(session_id) DO UPDATE SET
          document = excluded.document,
          updated_at = excluded.updated_at
        ''',
        [sessionId, jsonEncode(document), DateTime.now().toUtc().toIso8601String()],
      );
    });
  }

  /// Removes [sessionId]'s hooks row, if any (the `{"hooks": {}}` clear).
  void clear(String sessionId) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute('DELETE FROM conversation_hooks WHERE session_id = ?', [
        sessionId,
      ]);
    });
  }
}
