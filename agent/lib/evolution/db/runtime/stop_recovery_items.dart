import 'package:sqlite3/sqlite3.dart';

import '../../attachments/recovery_attachments.dart';
import '../../models/pending_steer_record.dart';
import '../../models/stop_recovery_outcome.dart';
import '../persisted_runtime_state_repository.dart';

/// Builds the ordered Stop/restart recovery items and attaches the staged
/// files of each admission.
///
/// Order is contract: recovered pending steers first, then queued work in FIFO
/// order. A queued item without a request id has no admission identity and
/// therefore no files to restore.
List<StopRecoveryItem> buildStopRecoveryItems({
  required Database db,
  required String sessionId,
  required List<PendingSteerRecord> pending,
  required List<SessionWorkItem> queued,
}) => [
  ...pending.map(
    (record) => StopRecoveryItem(
      requestId: record.requestId,
      source: 'pending_steer',
      text: record.text,
      receivedAt: record.receivedAt,
      attachments: recoveryAttachmentsForAdmission(
        db,
        sessionId: sessionId,
        admissionId: record.requestId,
      ),
    ),
  ),
  ...queued.where((item) => item.requestId != null).map(
    (item) => StopRecoveryItem(
      requestId: item.requestId!,
      source: 'queued',
      text: item.payload['message']?.toString() ?? '',
      receivedAt:
          DateTime.tryParse(
            item.payload['eventMetadata']?['payload']?['received_at']
                    ?.toString() ??
                '',
          )?.toUtc() ??
          item.createdAt.toUtc(),
      attachments: recoveryAttachmentsForAdmission(
        db,
        sessionId: sessionId,
        admissionId: item.requestId!,
      ),
    ),
  ),
];
