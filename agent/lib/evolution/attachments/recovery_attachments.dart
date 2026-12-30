import 'package:sqlite3/sqlite3.dart';

import '../models/stop_recovery_attachment.dart';

/// Reads the still-staged attachments linked to one admission.
///
/// The durable link is `user_attachments.admission_id`, the same identity the
/// steer and queued message were admitted under. Only `staged` rows are
/// restored: an `attached` row already belongs to delivered history and must
/// never be offered to a draft again.
List<StopRecoveryAttachment> recoveryAttachmentsForAdmission(
  Database db, {
  required String sessionId,
  required String admissionId,
}) {
  final rows = db.select(
    '''
    SELECT attachment_id, safe_name, mime_type, kind, byte_size, media_id,
           sha256
    FROM user_attachments
    WHERE session_id = ? AND admission_id = ? AND status = 'staged'
    ORDER BY created_at, attachment_id
    ''',
    [sessionId, admissionId],
  );
  return [
    for (final row in rows)
      StopRecoveryAttachment(
        id: row['attachment_id'] as String,
        safeName: row['safe_name'] as String,
        mimeType: row['mime_type'] as String,
        kind: row['kind'] as String,
        byteSize: row['byte_size'] as int,
        mediaId: row['media_id'] as String,
        sha256: row['sha256'] as String,
      ),
  ];
}
