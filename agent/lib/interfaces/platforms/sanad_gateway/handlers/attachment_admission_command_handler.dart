import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/evolution/attachments/attachment_recovery_grant.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';

import '../protocol/canonical_events.dart';
import '../sanad_protocol_bridge.dart';

final class AttachmentAdmissionCommandHandler {
  AttachmentAdmissionCommandHandler({
    required AttachmentStore store,
    required SanadProtocolBridge bridge,
  }) : _store = store,
       _bridge = bridge;

  final AttachmentStore _store;
  final SanadProtocolBridge _bridge;

  Future<void> handle(
    CanonicalEvent event,
    Future<void> Function(Map<String, dynamic> envelope) emitEnvelope,
  ) async {
    final sessionId =
        event.sessionId ?? event.payload['session_id']?.toString().trim() ?? '';
    final requestId = event.payload['request_id']?.toString().trim() ?? '';
    final rawAttachments = event.payload['attachments'];
    if (sessionId.isEmpty ||
        requestId.isEmpty ||
        rawAttachments is! List ||
        rawAttachments.isEmpty ||
        rawAttachments.length > UserAttachmentPolicy.maxFilesPerMessage) {
      await _emitResult(
        emitEnvelope,
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'invalid_request',
      );
      return;
    }

    final byIndex = <int, UserAttachment>{};
    final recoveryResults = <List<UserAttachment>>[];
    final recoveryEntries = <({int index, String grantId, List<String> kept})>[];
    try {
      for (var index = 0; index < rawAttachments.length; index++) {
        final raw = rawAttachments[index];
        if (raw is! Map) throw const FormatException();
        final json = Map<String, dynamic>.from(raw);
        if (json.containsKey('recovery')) {
          recoveryEntries.add(_parseRecoveryEntry(index, json));
        } else {
          byIndex[index] = await _stageBytesEntry(json, sessionId, requestId);
        }
      }
      if (recoveryEntries.isNotEmpty) {
        // Aggregate file-count and byte limits are enforced inside the same
        // transaction that reserves the rows, so a refusal rolls the
        // reservation back instead of discarding recovered bytes.
        final actorId =
            (event.payload['recovery_owner_token'] ??
                    event.payload['claimant_id'])
                ?.toString()
                .trim() ??
            '';
        if (actorId.isEmpty) {
          throw const RecoveryGrantFailure(recoveryGrantInvalid);
        }
        final recovered = admitRecoveryGrants(
          state: _store.state,
          store: _store,
          sessionId: sessionId,
          actorId: actorId,
          targetAdmissionId: requestId,
          entries: [
            for (final entry in recoveryEntries)
              (grantId: entry.grantId, keptIds: entry.kept),
          ],
          additionalAttachments: byIndex.values.toList(growable: false),
        );
        var offset = 0;
        for (final entry in recoveryEntries) {
          recoveryResults.add(
            recovered.sublist(offset, offset + entry.kept.length),
          );
          offset += entry.kept.length;
        }
      }
      final ordered = <UserAttachment>[];
      var recoveryIndex = 0;
      for (var index = 0; index < rawAttachments.length; index++) {
        final bytes = byIndex[index];
        if (bytes != null) {
          ordered.add(bytes);
        } else if (recoveryIndex < recoveryResults.length) {
          ordered.addAll(recoveryResults[recoveryIndex++]);
        }
      }
      if (recoveryEntries.isEmpty &&
          UserAttachmentPolicy.validate(ordered) is AttachmentAdmissionFailure) {
        throw const RecoveryGrantFailure(recoveryLimitExceeded);
      }
      await _emitResult(
        emitEnvelope,
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'accepted',
        attachmentIds: ordered
            .map((attachment) => attachment.id)
            .toList(growable: false),
      );
    } on RecoveryGrantFailure catch (failure) {
      await _store.discardAdmission(
        sessionId: sessionId,
        admissionId: requestId,
      );
      await _emitResult(
        emitEnvelope,
        sessionId: sessionId,
        requestId: requestId,
        outcome: failure.code,
      );
    } on FormatException {
      await _store.discardAdmission(
        sessionId: sessionId,
        admissionId: requestId,
      );
      await _emitResult(
        emitEnvelope,
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'invalid_request',
      );
    } on Object {
      await _store.discardAdmission(
        sessionId: sessionId,
        admissionId: requestId,
      );
      await _emitResult(
        emitEnvelope,
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'admission_failed',
      );
    }
  }

  ({int index, String grantId, List<String> kept}) _parseRecoveryEntry(
    int index,
    Map<String, dynamic> json,
  ) {
    const keys = {'recovery', 'attachment_ids'};
    final recovery = json['recovery'];
    final attachmentIds = json['attachment_ids'];
    if (json.keys.toSet().difference(keys).isNotEmpty ||
        json.keys.length != keys.length ||
        recovery is! Map ||
        recovery.length != 1 ||
        recovery['grant_id'] is! String ||
        (recovery['grant_id'] as String).trim().isEmpty ||
        attachmentIds is! List ||
        attachmentIds.isEmpty ||
        attachmentIds.length > UserAttachmentPolicy.maxFilesPerMessage ||
        attachmentIds.any((id) => id is! String || id.trim().isEmpty) ||
        attachmentIds.toSet().length != attachmentIds.length) {
      throw const FormatException();
    }
    return (
      index: index,
      grantId: (recovery['grant_id'] as String).trim(),
      kept: attachmentIds.cast<String>().toList(growable: false),
    );
  }

  Future<UserAttachment> _stageBytesEntry(
    Map<String, dynamic> json,
    String sessionId,
    String requestId,
  ) async {
    const keys = {'name', 'size_bytes', 'sha256', 'data_base64'};
    if (json.keys.toSet().difference(keys).isNotEmpty ||
        json.keys.length != keys.length ||
        json['name'] is! String ||
        json['size_bytes'] is! int ||
        json['sha256'] is! String ||
        json['data_base64'] is! String) {
      throw const FormatException();
    }
    final declaredSize = json['size_bytes'] as int;
    final declaredSha = json['sha256'] as String;
    final encoded = json['data_base64'] as String;
    final maxEncodedLength = ((UserAttachmentPolicy.maxFileBytes + 2) ~/ 3) * 4;
    if (declaredSize < 0 ||
        declaredSize > UserAttachmentPolicy.maxFileBytes ||
        encoded.length > maxEncodedLength) {
      throw const FormatException();
    }
    final bytes = base64Decode(encoded);
    if (declaredSize != bytes.length ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredSha) ||
        sha256.convert(bytes).toString() != declaredSha) {
      throw const FormatException();
    }
    final upload = await _store.create(
      fileName: json['name'] as String,
      expectedSize: declaredSize,
      expectedSha256: declaredSha,
    );
    try {
      await _store.write(upload, bytes);
      return await _store.commit(
        upload,
        sessionId: sessionId,
        admissionId: requestId,
      );
    } on Object {
      await _store.cancel(upload);
      rethrow;
    }
  }

  Future<void> _emitResult(
    Future<void> Function(Map<String, dynamic> envelope) emitEnvelope, {
    required String sessionId,
    required String requestId,
    required String outcome,
    List<String> attachmentIds = const [],
  }) => emitEnvelope(
    _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: 'attachment.admission_result',
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': outcome,
          if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
        },
      ),
    ),
  );
}
