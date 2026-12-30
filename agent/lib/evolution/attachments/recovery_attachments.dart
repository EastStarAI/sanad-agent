import 'package:sqlite3/sqlite3.dart';

import '../models/stop_recovery_attachment.dart';
import 'attachment_store.dart';

/// Reads the still-staged attachments linked to one admission.
///
/// The durable link is `user_attachments.admission_id`, the same identity the
/// steer and queued message were admitted under. Only `staged` rows are
/// restored: an `attached` row already belongs to delivered history and must
/// never be offered to a draft again. Media identity is published only while
/// the stored payload still exists; a removed payload is restored as a named
/// unavailable file with no doomed read.
List<StopRecoveryAttachment> recoveryAttachmentsForAdmission(
  Database db, {
  required String sessionId,
  required String admissionId,
  AttachmentStore? attachmentStore,
}) {
  final rows = db.select(
    '''
    SELECT attachment_id, safe_name, mime_type, kind, byte_size, media_id,
           sha256, relative_path
    FROM user_attachments
    WHERE session_id = ? AND admission_id = ? AND status = 'staged'
    ORDER BY created_at, attachment_id
    ''',
    [sessionId, admissionId],
  );
  StopRecoveryAttachment descriptor(Row row) {
    final hasPayload =
        attachmentStore?.stagedPayloadExists(
          row['relative_path'] as String? ?? '',
        ) ??
        false;
    return StopRecoveryAttachment(
      id: row['attachment_id'] as String,
      safeName: row['safe_name'] as String,
      mimeType: row['mime_type'] as String,
      kind: row['kind'] as String,
      byteSize: row['byte_size'] as int,
      mediaId: hasPayload ? row['media_id'] as String : '',
      sha256: hasPayload ? row['sha256'] as String : '',
    );
  }

  return [for (final row in rows) descriptor(row)];
}
