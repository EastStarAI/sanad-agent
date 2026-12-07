import 'package:sqlite3/sqlite3.dart';

/// Write-time search projection: one normalized row per searchable surface.
///
/// `search_surfaces` is the single stored definition of what conversation
/// search can match. Every row is produced by the one projection writer from
/// the same message fields the read path used to project on the fly, so the
/// live write path, the read path, and the backfill can never disagree about
/// which text is searchable.
///
/// Keys:
/// * a message surface is keyed by `message_row_id` (a `messages.id`), so the
///   existing `ON DELETE CASCADE` on every bulk history delete removes it
///   without a new call site;
/// * a session's title surface carries a `NULL` message row and is unique per
///   session through the partial unique index below.
///
/// The table physically cannot hold reasoning, tool arguments or results,
/// system prompts, or compaction text: it has no column for them, and the
/// writer only ever inserts a normalized copy of an already-visible surface.
///
/// `search_projection_state` is the durable completeness watermark. A session
/// row with `complete = 0` (or no row at all) has not been rebuilt yet, so the
/// read path serves it from the legacy scan; `complete = 1` means every active
/// row and the title are represented exactly once. The backfill only ever moves
/// this flag from absent/0 to 1, so completeness is monotone and a partially
/// backfilled database is correct at every instant.
class SearchProjectionSchema {
  const SearchProjectionSchema._();

  static const String surfacesTable = 'search_surfaces';
  static const String stateTable = 'search_projection_state';

  static const String titleKind = 'title';

  /// Creates the projection tables and their indexes. Additive only: no
  /// earlier module's DDL moves, and no existing table is altered.
  static void apply(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS search_surfaces (
        surface_id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id TEXT NOT NULL,
        message_row_id INTEGER,
        surface_kind TEXT NOT NULL
          CHECK (surface_kind IN ('title', 'user_message', 'final_answer', 'thought')),
        anchor_ordinal INTEGER NOT NULL DEFAULT 0,
        candidate_priority INTEGER NOT NULL,
        normalized_text TEXT NOT NULL,
        source_field TEXT NOT NULL
          CHECK (source_field IN ('title', 'content', 'thought')),
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE,
        FOREIGN KEY (message_row_id) REFERENCES messages (id) ON DELETE CASCADE
      );
    ''');
    // SQLite treats NULLs as distinct, so this ordinary unique index allows
    // any number of title rows while still pinning one row per
    // (message, surface kind, ordinal).
    db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_search_surfaces_message
      ON search_surfaces(message_row_id, surface_kind, anchor_ordinal);
    ''');
    db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_search_surfaces_title
      ON search_surfaces(session_id) WHERE surface_kind = 'title';
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_search_surfaces_session
      ON search_surfaces(session_id);
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS search_projection_state (
        session_id TEXT PRIMARY KEY,
        complete INTEGER NOT NULL DEFAULT 0
          CHECK (complete IN (0, 1)),
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
  }
}
