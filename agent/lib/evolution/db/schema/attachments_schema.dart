import 'package:sqlite3/sqlite3.dart';

import '../sqlite_transaction.dart';
import 'schema_migration_support.dart';

/// Session-owned attachment metadata, including the v2 rebuild and the
/// message-ownership trigger that guards attachment promotion.
///
/// `AgentStateDatabase` calls [apply] at the pinned schema position this
/// module occupied before the SRP 138-11 split.
class AttachmentsSchema {
  const AttachmentsSchema._();

  static const String _table = 'user_attachments';
  static const String _legacyTable = 'user_attachments_v1';

  static const String _createTableSql = '''
    CREATE TABLE IF NOT EXISTS user_attachments (
      attachment_id TEXT PRIMARY KEY,
      media_id TEXT NOT NULL UNIQUE,
      session_id TEXT NOT NULL,
      admission_id TEXT NOT NULL,
      message_id TEXT,
      status TEXT NOT NULL DEFAULT 'staged'
        CHECK (status IN ('staged', 'attached')),
      safe_name TEXT NOT NULL,
      mime_type TEXT NOT NULL,
      byte_size INTEGER NOT NULL CHECK (byte_size >= 0),
      sha256 TEXT NOT NULL,
      kind TEXT NOT NULL CHECK (kind IN ('image', 'file')),
      relative_path TEXT NOT NULL UNIQUE,
      created_at TEXT NOT NULL,
      FOREIGN KEY (session_id) REFERENCES sessions (session_id)
        ON DELETE CASCADE
    );
  ''';

  static const String _copyColumns = '''
    attachment_id, media_id, session_id, admission_id, message_id,
    status, safe_name, mime_type, byte_size, sha256, kind,
    relative_path, created_at
  ''';

  static const String _selectLegacyColumns = '''
    attachment_id, media_id, session_id,
    'legacy:' || attachment_id, message_id, 'attached', safe_name,
    mime_type, byte_size, sha256, kind, relative_path, created_at
  ''';

  /// Creates and migrates `user_attachments`.
  static void apply(Database db) {
    // ── session-owned attachments ───────────────────────────────────────
    db.execute(_createTableSql);
    _migrateUserAttachmentsV2(db);
    db.execute('DROP TRIGGER IF EXISTS user_attachments_message_owner_insert');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_user_attachments_session_admission
      ON user_attachments(session_id, admission_id, status);
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_user_attachments_session_message
      ON user_attachments(session_id, message_id);
    ''');
    db.execute('''
      CREATE TRIGGER IF NOT EXISTS user_attachments_message_owner_update
      BEFORE UPDATE OF message_id, status ON user_attachments
      WHEN NEW.status = 'attached' AND (
        NEW.message_id IS NULL OR NOT EXISTS (
          SELECT 1 FROM messages
          WHERE message_id = NEW.message_id AND session_id = NEW.session_id
        )
      )
      BEGIN
        SELECT RAISE(ABORT, 'attachment message/session ownership mismatch');
      END;
    ''');
  }

  static void _migrateUserAttachmentsV2(Database db) {
    if (!_needsV2Rebuild(db) && !tableExists(db, _legacyTable)) return;

    runTableRebuild(db, () {
      final needsRebuild = _needsV2Rebuild(db);
      final hasStrandedV1 = tableExists(db, _legacyTable);
      if (!needsRebuild && !hasStrandedV1) {
        SqliteTransaction.abort(null);
      }
      if (needsRebuild && hasStrandedV1) {
        throw StateError(
          'cannot migrate $_table: $_legacyTable already exists',
        );
      }
      if (needsRebuild) {
        _rebuildV2(db);
      } else {
        _recoverStrandedV1(db);
      }
    });
  }

  static bool _needsV2Rebuild(Database db) {
    final columns = db.select('PRAGMA table_info($_table)');
    final hasAdmission = columns.any((row) => row['name'] == 'admission_id');
    final messageColumn = columns.where((row) => row['name'] == 'message_id');
    final messageIsNullable =
        messageColumn.isNotEmpty && messageColumn.single['notnull'] == 0;
    return !hasAdmission || !messageIsNullable;
  }

  static void _rebuildV2(Database db) {
    db.execute('DROP TRIGGER IF EXISTS user_attachments_message_owner_insert');
    db.execute('ALTER TABLE $_table RENAME TO $_legacyTable');
    db.execute(_createTableSql);
    db.execute('''
      INSERT INTO $_table ($_copyColumns)
      SELECT $_selectLegacyColumns
      FROM $_legacyTable;
    ''');
    db.execute('DROP TABLE $_legacyTable');
  }

  /// Recovers rows stranded in `user_attachments_v1` by the old
  /// non-transactional rebuild without overwriting newer rows in `$_table`.
  static void _recoverStrandedV1(Database db) {
    db.execute('''
      INSERT INTO $_table ($_copyColumns)
      SELECT $_selectLegacyColumns
      FROM $_legacyTable v1
      WHERE NOT EXISTS (
        SELECT 1 FROM $_table existing
        WHERE existing.attachment_id = v1.attachment_id
           OR existing.media_id = v1.media_id
           OR existing.relative_path = v1.relative_path
      );
    ''');
    db.execute('DROP TABLE $_legacyTable');
  }
}
