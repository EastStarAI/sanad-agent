// A damaged legacy agent-state fixture for task 782.
//
// The base shape is the committed `legacy_pre_attachments_v2` fixture: an old
// `user_attachments` v1 table, sessions, and messages. The helper adds two
// rows whose session no longer exists:
//
//   * an orphan message, and
//   * an orphan attachment in the v1 `user_attachments` table.
//
// The rows are synthetic placeholders only: no secrets, tokens, or real user
// data. Every caller writes the fixture into its own temporary directory, so
// no test reaches the real Home.

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// The committed legacy shape the damaged fixture extends.
const String damagedLegacyBaseFixture = 'legacy_pre_attachments_v2';

/// Synthetic session id shared by the two orphan rows; no sessions row has it.
const String orphanSessionId = 'legacy_deleted_session';

/// Synthetic message id of the orphan message.
const String orphanMessageId = 'legacy_orphan_message';

/// Synthetic attachment id of the orphan attachment.
const String orphanAttachmentId = 'legacy_attachment_orphan';

/// Relative path (from the Agent package root) of a legacy fixture SQL file.
String legacyFixtureSqlPath(String fixture) =>
    p.join('test', 'evolution', 'fixtures', 'agent_state', '$fixture.sql.txt');

/// Adds one orphan message and one orphan attachment to [db].
///
/// The attachment stays `staged` so the v1 insert trigger does not hide the
/// foreign-key gap behind an ownership error; the missing `sessions` row is
/// the defect.
void seedDamagedLegacyRows(Database db) {
  db.execute('PRAGMA foreign_keys = OFF');
  db.execute(
    'INSERT INTO messages (session_id, data, message_id) VALUES (?, ?, ?)',
    <Object?>[
      orphanSessionId,
      '{"role":"user","content":"Synthetic orphan message"}',
      orphanMessageId,
    ],
  );
  db.execute(
    'INSERT INTO user_attachments ('
    'attachment_id, media_id, session_id, message_id, status, safe_name, '
    'mime_type, byte_size, sha256, kind, relative_path, created_at'
    ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    <Object?>[
      orphanAttachmentId,
      'legacy_media_orphan',
      orphanSessionId,
      orphanMessageId,
      'staged',
      'orphan-note.txt',
      'text/plain',
      19,
      'legacy-sha256-placeholder-orphan',
      'file',
      'legacy/attachments/orphan/orphan-note.txt',
      '2026-09-10T09:07:00.000Z',
    ],
  );
}

/// Writes the damaged legacy fixture to [path] and closes the file.
void writeDamagedLegacyStateDatabase(String path) {
  final db = sqlite3.open(path);
  try {
    db.execute(
      File(legacyFixtureSqlPath(damagedLegacyBaseFixture)).readAsStringSync(),
    );
    seedDamagedLegacyRows(db);
  } finally {
    db.dispose();
  }
}
