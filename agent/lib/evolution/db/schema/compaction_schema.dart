import 'package:sqlite3/sqlite3.dart';

import '../sqlite_transaction.dart';
import 'schema_migration_support.dart';

/// Plan 53b compaction lifecycle: the revision columns compaction claims
/// against and the `session_compaction_operations` table.
///
/// `AgentStateDatabase` calls [apply] at the pinned schema position this
/// module occupied before the SRP 138-11 split. Rows belong to
/// `CompactionBoundaryRepository`.
class CompactionSchema {
  const CompactionSchema._();

  static const String table = 'session_compaction_operations';

  /// Value of `fork_copy_verified` for a fork copy that is known sound: it was
  /// created correctly or the startup repair proved it.
  static const int forkCopyVerified = 1;

  /// The status column's CHECK constraint, whatever its legacy spacing.
  static final RegExp _statusCheck = RegExp(
    r'status\s+TEXT\s+NOT\s+NULL\s+CHECK\s*\(\s*status\s+IN\s*\(([^)]*)\)',
    caseSensitive: false,
  );

  /// Adds the session projection revisions and creates the compaction
  /// operations table with its additive diagnostic columns and indexes.
  static void apply(Database db) {
    safeAddColumn(
      db,
      'ALTER TABLE sessions ADD COLUMN history_revision INTEGER NOT NULL DEFAULT 0 CHECK (history_revision >= 0)',
    );
    safeAddColumn(
      db,
      'ALTER TABLE sessions ADD COLUMN projection_revision INTEGER NOT NULL DEFAULT 0 CHECK (projection_revision >= 0)',
    );

    db.execute('''
      CREATE TABLE IF NOT EXISTS session_compaction_operations (
        compaction_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        trigger TEXT NOT NULL CHECK (trigger IN ('manual', 'auto', 'overflow')),
        status TEXT NOT NULL CHECK (status IN ('started', 'completed', 'failed', 'cancelled')),
        source_history_revision INTEGER NOT NULL CHECK (source_history_revision >= 0),
        source_start_message_id INTEGER NOT NULL,
        source_end_message_id INTEGER NOT NULL,
        tail_start_message_id INTEGER NOT NULL,
        tail_end_message_id INTEGER NOT NULL,
        tail_end_anchor_fingerprint TEXT,
        tail_end_anchor_ordinal INTEGER CHECK (tail_end_anchor_ordinal > 0),
        provider_instance_id TEXT NOT NULL,
        model_id TEXT NOT NULL,
        template_id TEXT NOT NULL,
        protocol TEXT NOT NULL,
        normalized_base_url TEXT NOT NULL,
        config_revision INTEGER NOT NULL,
        credential_revision INTEGER NOT NULL,
        api_mode TEXT,
        context_window_tokens INTEGER,
        effective_input_budget_tokens INTEGER,
        auto_threshold_tokens INTEGER,
        estimated_request_tokens_before INTEGER,
        estimated_request_tokens_after INTEGER,
        before_measurement_kind TEXT NOT NULL DEFAULT 'estimated'
          CHECK (before_measurement_kind IN ('estimated', 'confirmed', 'mixed')),
        provider_confirmed_request_tokens_after INTEGER
          CHECK (provider_confirmed_request_tokens_after >= 0),
        retained_tail_tokens INTEGER,
        duration_ms INTEGER,
        summarization_input_tokens INTEGER,
        summarization_cached_input_tokens INTEGER,
        summarization_cache_write_tokens INTEGER,
        summarization_output_tokens INTEGER,
        summarization_reasoning_tokens INTEGER,
        summarization_attempts INTEGER NOT NULL DEFAULT 0,
        internal_summary_json TEXT,
        failure_reason TEXT,
        failure_detail_json TEXT,
        diagnostics_json TEXT,
        started_at TEXT NOT NULL,
        completed_at TEXT,
        superseded_by_turn_id TEXT,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE,
        CHECK (source_end_message_id < tail_start_message_id)
      );
    ''');

    safeAddColumn(
      db,
      "ALTER TABLE session_compaction_operations ADD COLUMN before_measurement_kind TEXT NOT NULL DEFAULT 'estimated' CHECK (before_measurement_kind IN ('estimated', 'confirmed', 'mixed'))",
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN effective_input_budget_tokens INTEGER CHECK (effective_input_budget_tokens > 0)',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN auto_threshold_tokens INTEGER CHECK (auto_threshold_tokens > 0)',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN provider_confirmed_request_tokens_after INTEGER CHECK (provider_confirmed_request_tokens_after >= 0)',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN tail_end_anchor_fingerprint TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN tail_end_anchor_ordinal INTEGER CHECK (tail_end_anchor_ordinal > 0)',
    );
    for (final column in const [
      'summarization_input_tokens',
      'summarization_cached_input_tokens',
      'summarization_cache_write_tokens',
      'summarization_output_tokens',
      'summarization_reasoning_tokens',
    ]) {
      safeAddColumn(
        db,
        'ALTER TABLE session_compaction_operations ADD COLUMN $column INTEGER CHECK ($column >= 0)',
      );
    }
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN summarization_attempts INTEGER NOT NULL DEFAULT 0 CHECK (summarization_attempts >= 0)',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN diagnostics_json TEXT',
    );
    // Task 120: catalog-resolved per-model api mode of the route signature.
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN api_mode TEXT',
    );
    // Review-626: soft-rewind marker kept separate from completed/failed so a
    // superseded operation stays stored for diagnostics but leaves projection,
    // lifecycle hydration, and fork cloning.
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN superseded_by_turn_id TEXT',
    );
    // Task 813: a compaction copied into a forked conversation was created
    // correctly or proved sound. The startup repair skips a marked copy, so it
    // is never re-checked and never cancelled when the original is gone.
    safeAddColumn(
      db,
      'ALTER TABLE session_compaction_operations ADD COLUMN fork_copy_verified INTEGER NOT NULL DEFAULT 0 CHECK (fork_copy_verified IN (0, 1))',
    );

    _widenStatusCheck(db);
    _createIndexes(db);
  }

  /// Plan 619a: the status CHECK must accept the `cancelled` terminal.
  ///
  /// SQLite cannot alter a CHECK constraint, so the table is rebuilt inside
  /// one `BEGIN IMMEDIATE` transaction following SQLite's documented order:
  /// create the replacement from the table's own stored DDL with only that
  /// constraint widened, copy the rows by name, drop the old table, rename the
  /// replacement, then restore every dependent index and trigger from its
  /// stored SQL. Foreign-key enforcement is switched off outside the
  /// transaction (SQLite ignores the pragma inside one) and restored after.
  /// Before the commit, `PRAGMA foreign_key_check(session_compaction_operations)`
  /// must report no violation that the rebuild added: a row orphaned before it
  /// is an old defect that is copied unchanged, never a reason to refuse the
  /// start. The decision is made again under the writer lock, so two starters
  /// cannot both copy.
  /// A failure (including lock contention, which the open-time busy policy
  /// retries) rolls back and leaves the previous table intact.
  static void _widenStatusCheck(Database db) {
    if (!tableExists(db, table)) return;
    if (_statusAcceptsCancelled(db)) return;
    runTableRebuild(db, () {
      // Another starter may have widened the CHECK while this one waited
      // for the writer lock; its whole table is already the new shape.
      if (_statusAcceptsCancelled(db)) {
        SqliteTransaction.abort(null);
      }
      _rebuildWithWidenedStatus(db);
    });
  }

  /// Whether the stored table DDL already accepts the `cancelled` terminal.
  ///
  /// A table without the status CHECK is left alone instead of guessing its
  /// intended constraints.
  static bool _statusAcceptsCancelled(Database db) {
    final rows = db.select(
      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    if (rows.isEmpty) return true;
    final stored = rows.single['sql'];
    if (stored is! String) return true;
    final match = _statusCheck.firstMatch(stored);
    return match == null || match.group(1)!.contains("'cancelled'");
  }

  /// The replacement table name used while the old table still exists.
  static const String _rebuildTable = '${table}_rebuild';

  static void _rebuildWithWidenedStatus(Database db) {
    // Only a violation this rebuild adds may fail the start; a row that was
    // already orphaned is an old defect it must copy unchanged.
    final violationsBefore = _foreignKeyViolationCounts(db);
    final stored =
        db
                .select(
                  "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                  [table],
                )
                .single['sql']
            as String;
    final match = _statusCheck.firstMatch(stored)!;
    final widened = stored.replaceRange(
      match.start,
      match.end,
      // The trailing CHECK parenthesis stays in the copied DDL.
      "status TEXT NOT NULL CHECK (status IN "
      "('started', 'completed', 'failed', 'cancelled')",
    );
    // Dependent schema objects die with the old table, so their exact SQL is
    // captured first and replayed after the rename.
    final dependents = db
        .select(
          "SELECT sql FROM sqlite_master WHERE tbl_name = ? "
          "AND type IN ('index', 'trigger') AND sql IS NOT NULL",
          [table],
        )
        .map((row) => row['sql'] as String)
        .toList(growable: false);

    final create = RegExp(
      '^(\\s*CREATE\\s+TABLE\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?)'
      '(?:"$table"|`$table`|\\[$table\\]|$table)',
      caseSensitive: false,
    );
    final replacement = widened.replaceFirstMapped(
      create,
      (m) => '${m.group(1)}$_rebuildTable',
    );
    if (replacement == widened) {
      throw StateError('cannot rebuild $table: unexpected stored DDL');
    }
    db.execute(replacement);

    final existing = db
        .select('PRAGMA table_info($table)')
        .map((row) => row['name'] as String)
        .toSet();
    final columns = db
        .select('PRAGMA table_info($_rebuildTable)')
        .map((row) => row['name'] as String)
        .where(existing.contains)
        .join(', ');
    final before = db.select('SELECT COUNT(*) AS n FROM $table').single['n'];
    db.execute(
      'INSERT INTO $_rebuildTable ($columns) SELECT $columns FROM $table',
    );
    final copied =
        db.select('SELECT COUNT(*) AS n FROM $_rebuildTable').single['n'];
    if (copied != before) {
      throw StateError('$table rebuild copied $copied of $before rows');
    }

    db.execute('DROP TABLE $table');
    db.execute('ALTER TABLE $_rebuildTable RENAME TO $table');
    for (final sql in dependents) {
      db.execute(sql);
    }
    // The canonical indexes belong to the widened shape too, so a conflicting
    // row still rolls the whole rebuild back instead of leaving it committed.
    _createIndexes(db);
    final violationsAfter = _foreignKeyViolationCounts(db);
    final added = {
      for (final entry in violationsAfter.entries)
        if (entry.value > (violationsBefore[entry.key] ?? 0))
          '${entry.key}:+${entry.value - (violationsBefore[entry.key] ?? 0)}',
    };
    if (added.isNotEmpty) {
      throw StateError('$table rebuild added foreign key violations: $added');
    }
  }

  /// Counts the rebuilt table's own foreign-key violations per `(parent, fkid)`.
  ///
  /// Counting avoids rowids, which the copy reassigns when a `TEXT PRIMARY KEY`
  /// row holds NULL, while still failing if the rebuild adds a violation even
  /// when an earlier row already broke the same constraint.
  ///
  /// `PRAGMA foreign_key_check(table)` checks only that table's outgoing
  /// references, never a child table pointing at it; no table in the schema
  /// references [table] today, so a future one must extend this check.
  static Map<String, int> _foreignKeyViolationCounts(Database db) {
    final counts = <String, int>{};
    for (final row in db.select('PRAGMA foreign_key_check($table)')) {
      final key = '${row['parent']}|${row['fkid']}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  static void _createIndexes(Database db) {
    db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_session_compaction_one_started
      ON session_compaction_operations(session_id)
      WHERE status = 'started';
    ''');

    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_compaction_completed
      ON session_compaction_operations(session_id, completed_at DESC)
      WHERE status = 'completed';
    ''');
  }
}
