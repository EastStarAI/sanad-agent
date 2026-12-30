import 'package:sqlite3/sqlite3.dart';

/// `conversation_hooks`: the one validated hooks document attached to a
/// single conversation by `sanad run --settings` (Task 720).
///
/// The document lives in its own table keyed by session id — never in
/// `sessions.metadata`, which generic metadata writes can populate with
/// arbitrary keys. Only local admission writes a row here, and the hook
/// loader reads only here, so provenance is the table itself. Deleting the
/// conversation deletes its row in the same savepoint; a fork gets none.
///
/// `AgentStateDatabase` calls [apply] last in `_createSchemaAndMigrate`, so
/// an existing Home gains one empty table on its next open and no existing
/// table, row, or migration changes. Reads and writes belong to
/// `ConversationHooksRepository`.
class ConversationHooksSchema {
  const ConversationHooksSchema._();

  /// Creates `conversation_hooks` when it is absent (purely additive and
  /// idempotent: a second open re-runs this statement as a no-op).
  static void apply(Database db) {
    // `session_id` is declared NOT NULL explicitly: SQLite allows a NULL in
    // a non-INTEGER primary key, and a row with no session describes no
    // conversation. `document` has no default, so a row can only exist
    // because admission wrote a validated document (or the `{}` clear,
    // which admission routes to a delete instead of a row).
    db.execute('''
      CREATE TABLE IF NOT EXISTS conversation_hooks (
        session_id TEXT PRIMARY KEY NOT NULL,
        document TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');
  }
}
