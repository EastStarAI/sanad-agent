import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../core/models/user_attachment.dart';
import '../db/agent_state_database.dart';
import '../models/stop_recovery_outcome.dart';
import 'attachment_store.dart';

const String recoveryGrantInvalid = 'recovery_grant_invalid';
const String recoveryGrantExpired = 'recovery_grant_expired';
const String recoveryLimitExceeded = 'recovery_limit_exceeded';
const String recoveryOwnershipMismatch = 'ownership_mismatch';

class RecoveryGrantFailure implements Exception {
  final String code;

  const RecoveryGrantFailure(this.code);

  @override
  String toString() => 'RecoveryGrantFailure($code)';
}

const Duration recoveryGrantTtl = Duration(hours: 24);
const _grantUuid = Uuid();

class RecoveryGrantDelivery {
  final String grantId;
  final String sourceAdmissionId;
  final List<String> attachmentIds;

  const RecoveryGrantDelivery({
    required this.grantId,
    required this.sourceAdmissionId,
    required this.attachmentIds,
  });

  Map<String, dynamic> toJson() => {
    'grant_id': grantId,
    'attachment_ids': attachmentIds,
  };
}

/// Creates one grant per recovered item that surfaced staged files.
///
/// Must run inside the acknowledgement transaction: the acknowledgement wipes
/// `items_json`, which is the only other proof of what was surfaced.
List<RecoveryGrantDelivery> createRecoveryGrants(
  AgentStateTransaction transaction, {
  required String sessionId,
  required String stopRequestId,
  required String actorId,
  required List<StopRecoveryItem> items,
  DateTime? now,
}) {
  final createdAt = (now ?? DateTime.now()).toUtc();
  final created = <RecoveryGrantDelivery>[];
  for (final item in items.where((item) => item.attachments.isNotEmpty)) {
    final grantId = _grantUuid.v4();
    final attachmentIds = item.attachments
        .map((attachment) => attachment.id)
        .toList(growable: false);
    transaction.db.execute(
      '''
      INSERT INTO attachment_recovery_grants (
        grant_id, session_id, source_admission_id, actor_id,
        attachment_ids_json, created_at, expires_at, stop_request_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        grantId,
        sessionId,
        item.requestId,
        actorId,
        jsonEncode(attachmentIds),
        createdAt.toIso8601String(),
        createdAt.add(recoveryGrantTtl).toIso8601String(),
        stopRequestId,
      ],
    );
    created.add(
      RecoveryGrantDelivery(
        grantId: grantId,
        sourceAdmissionId: item.requestId,
        attachmentIds: attachmentIds,
      ),
    );
  }
  return created;
}

/// Replay-safe view of the grants minted for one acknowledged outcome.
List<RecoveryGrantDelivery> recoveryGrantsForOutcome(
  AgentStateTransaction transaction, {
  required String sessionId,
  required String stopRequestId,
  required String actorId,
}) {
  return transaction.db
      .select(
        '''
        SELECT grant_id, source_admission_id, attachment_ids_json
        FROM attachment_recovery_grants
        WHERE session_id = ? AND stop_request_id = ? AND actor_id = ?
        ORDER BY rowid
        ''',
        [sessionId, stopRequestId, actorId],
      )
      .map(
        (row) => RecoveryGrantDelivery(
          grantId: row['grant_id'] as String,
          sourceAdmissionId: row['source_admission_id'] as String,
          attachmentIds:
              (jsonDecode(row['attachment_ids_json'] as String) as List)
                  .whereType<String>()
                  .toList(growable: false),
        ),
      )
      .toList(growable: false);
}

/// Moves still-staged rows from server-resolved grants to [targetAdmissionId].
///
/// Every grant is resolved by its opaque id, the authenticated session and the
/// authenticated actor. The client never names a source admission. The whole
/// batch is one transaction; a discarded id is deleted (its bytes are unlinked
/// after commit) and an omitted id is never silently retained.
List<UserAttachment> admitRecoveryGrants({
  required AgentStateDatabase state,
  required AttachmentStore store,
  required String sessionId,
  required String actorId,
  required String targetAdmissionId,
  required List<({String grantId, List<String> keptIds})> entries,
  List<UserAttachment> additionalAttachments = const [],
  DateTime? now,
}) {
  if (entries.isEmpty) {
    throw const RecoveryGrantFailure(recoveryGrantInvalid);
  }
  final committedAt = (now ?? DateTime.now()).toUtc();
  final discardPaths = <String>[];
  final admitted = <UserAttachment>[];
  state.transaction((transaction) {
    for (final entry in entries) {
      admitted.addAll(
        _admitOne(
          transaction,
          store: store,
          sessionId: sessionId,
          actorId: actorId,
          targetAdmissionId: targetAdmissionId,
          entry: entry,
          additionalAttachments: additionalAttachments,
          now: committedAt,
          discardPaths: discardPaths,
        ),
      );
    }
    return null;
  });
  store.deleteRelativePaths(discardPaths);
  return List<UserAttachment>.unmodifiable(admitted);
}

List<UserAttachment> _admitOne(
  AgentStateTransaction transaction,
  {
  required AttachmentStore store,
  required String sessionId,
  required String actorId,
  required String targetAdmissionId,
  required ({String grantId, List<String> keptIds}) entry,
  required List<UserAttachment> additionalAttachments,
  required DateTime now,
  required List<String> discardPaths,
}) {
  final grants = transaction.db.select(
    '''
    SELECT grant_id, source_admission_id, attachment_ids_json, expires_at
    FROM attachment_recovery_grants
    WHERE grant_id = ? AND session_id = ? AND actor_id = ?
      AND consumed_at IS NULL
    ''',
    [entry.grantId, sessionId, actorId],
  );
  if (grants.length != 1) {
    throw const RecoveryGrantFailure(recoveryGrantInvalid);
  }
  final grant = grants.single;
  final expiresAt = DateTime.tryParse(
    grant['expires_at']?.toString() ?? '',
  );
  if (expiresAt == null || !expiresAt.isUtc || !expiresAt.isAfter(now)) {
    throw const RecoveryGrantFailure(recoveryGrantExpired);
  }
  final snapshot = (jsonDecode(grant['attachment_ids_json'] as String) as List)
      .whereType<String>()
      .toList(growable: false);
  final sourceAdmissionId = grant['source_admission_id'] as String;

  final stagedRows = transaction.db.select(
    '''
    SELECT attachment_id, relative_path
    FROM user_attachments
    WHERE session_id = ? AND admission_id = ? AND status = 'staged'
    ORDER BY created_at, attachment_id
    ''',
    [sessionId, sourceAdmissionId],
  );
  final staged = {
    for (final row in stagedRows)
      row['attachment_id'] as String: row['relative_path'] as String,
  };
  // A row outside the granted snapshot means the source admission changed
  // after the grant was issued. Fail closed instead of guessing.
  if (staged.keys.any((id) => !snapshot.contains(id))) {
    throw const RecoveryGrantFailure(recoveryOwnershipMismatch);
  }
  final expected = snapshot.where(staged.containsKey).toList(growable: false);
  if (expected.isEmpty) {
    throw const RecoveryGrantFailure(recoveryGrantInvalid);
  }
  final kept = _orderedSubset(entry.keptIds, expected);
  if (kept == null || kept.isEmpty) {
    throw const RecoveryGrantFailure(recoveryGrantInvalid);
  }

  final keptAttachments = () {
    if (kept.length > UserAttachmentPolicy.maxFilesPerMessage) {
      throw const RecoveryGrantFailure(recoveryLimitExceeded);
    }
    try {
      return store.loadAdmission(
        sessionId: sessionId,
        admissionId: sourceAdmissionId,
        attachmentIds: kept,
      );
    } on AttachmentStoreException {
      throw const RecoveryGrantFailure(recoveryOwnershipMismatch);
    }
  }();
  if (UserAttachmentPolicy.validate([
        ...keptAttachments,
        ...additionalAttachments,
      ])
      is AttachmentAdmissionFailure) {
    throw const RecoveryGrantFailure(recoveryLimitExceeded);
  }

  for (final attachmentId in kept) {
    transaction.db.execute(
      '''
      UPDATE user_attachments SET admission_id = ?, status = 'staged'
      WHERE session_id = ? AND admission_id = ? AND attachment_id = ?
        AND status = 'staged'
      ''',
      [targetAdmissionId, sessionId, sourceAdmissionId, attachmentId],
    );
    if (transaction.db.updatedRows != 1) {
      throw const RecoveryGrantFailure(recoveryOwnershipMismatch);
    }
  }
  for (final attachmentId in expected.where((id) => !kept.contains(id))) {
    transaction.db.execute(
      '''
      DELETE FROM user_attachments
      WHERE session_id = ? AND admission_id = ? AND attachment_id = ?
        AND status = 'staged'
      ''',
      [sessionId, sourceAdmissionId, attachmentId],
    );
    if (transaction.db.updatedRows != 1) {
      throw const RecoveryGrantFailure(recoveryOwnershipMismatch);
    }
    final relativePath = staged[attachmentId];
    if (relativePath != null) discardPaths.add(relativePath);
  }

  transaction.db.execute(
    '''
    UPDATE attachment_recovery_grants
    SET consumed_at = ?, consumed_by_request_id = ?
    WHERE grant_id = ? AND session_id = ? AND consumed_at IS NULL
    ''',
    [
      now.toIso8601String(),
      targetAdmissionId,
      entry.grantId,
      sessionId,
    ],
  );
  if (transaction.db.updatedRows != 1) {
    throw const RecoveryGrantFailure(recoveryGrantInvalid);
  }
  return keptAttachments;
}

/// Returns [kept] when it is a non-empty positional subsequence of [expected].
List<String>? _orderedSubset(List<String> kept, List<String> expected) {
  if (kept.toSet().length != kept.length) return null;
  var cursor = 0;
  for (final id in kept) {
    while (cursor < expected.length && expected[cursor] != id) {
      cursor++;
    }
    if (cursor == expected.length) return null;
    cursor++;
  }
  return kept;
}
