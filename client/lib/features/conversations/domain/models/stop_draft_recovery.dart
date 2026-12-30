import 'package:equatable/equatable.dart';

/// One still-staged file the Agent offers back with a recovered input.
///
/// Additive: an older Agent omits `media_id` and `sha256`, and [mediaId] and
/// [sha256] then stay empty so the file is still named as unavailable instead
/// of dropped.
class RecoveredAttachment extends Equatable {
  final String id;
  final String safeName;
  final String mimeType;
  final String kind;
  final int byteSize;
  final String mediaId;
  final String sha256;

  const RecoveredAttachment({
    required this.id,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
    this.mediaId = '',
    this.sha256 = '',
  });

  factory RecoveredAttachment.fromJson(Map<String, dynamic> json) => RecoveredAttachment(
    id: json['attachment_id']?.toString() ?? '',
    safeName: json['safe_name']?.toString() ?? '',
    mimeType: json['mime_type']?.toString() ?? '',
    kind: json['kind']?.toString() ?? '',
    byteSize: (json['byte_size'] as num?)?.toInt() ?? 0,
    mediaId: json['media_id']?.toString() ?? '',
    sha256: json['sha256']?.toString() ?? '',
  );

  @override
  List<Object?> get props => [id, safeName, mimeType, kind, byteSize, mediaId, sha256];
}

class RecoveredInput extends Equatable {
  final String requestId;
  final String source;
  final String text;
  final DateTime? receivedAt;
  final List<RecoveredAttachment> attachments;

  const RecoveredInput({
    required this.requestId,
    required this.source,
    required this.text,
    required this.receivedAt,
    this.attachments = const [],
  });

  factory RecoveredInput.fromJson(Map<String, dynamic> json) => RecoveredInput(
    requestId: json['request_id']?.toString() ?? '',
    source: json['source']?.toString() ?? '',
    text: json['text']?.toString() ?? '',
    receivedAt: DateTime.tryParse(json['received_at']?.toString() ?? ''),
    attachments: (json['attachments'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => RecoveredAttachment.fromJson(Map<String, dynamic>.from(row)))
        .where((attachment) => attachment.id.isNotEmpty)
        .toList(growable: false),
  );

  @override
  List<Object?> get props => [requestId, source, text, receivedAt, attachments];
}

/// Daemon-authoritative stop-recovery presence observed on a session history
/// snapshot. A `null` [stopRequestId] means that history no longer carries an
/// unacknowledged outcome for the session.
class StopRecoveryHistorySnapshot extends Equatable {
  final String sessionId;
  final String? stopRequestId;

  const StopRecoveryHistorySnapshot({
    required this.sessionId,
    this.stopRequestId,
  });

  @override
  List<Object?> get props => [sessionId, stopRequestId];
}

class StopDraftRecovery extends Equatable {
  final String sessionId;
  final String stopRequestId;
  final List<RecoveredInput> inputs;
  final String recoveryReason;
  final bool claimRequired;
  final String? claimedBy;

  const StopDraftRecovery({
    required this.sessionId,
    required this.stopRequestId,
    required this.inputs,
    this.recoveryReason = 'user_stop',
    this.claimRequired = false,
    this.claimedBy,
  });

  factory StopDraftRecovery.fromJson(Map<String, dynamic> json) {
    final sessionId = json['session_id']?.toString() ?? '';
    final stopRequestId = json['stop_request_id']?.toString() ?? '';
    if (sessionId.isEmpty || stopRequestId.isEmpty) {
      throw const FormatException('Stop recovery requires session_id and stop_request_id.');
    }
    return StopDraftRecovery(
      sessionId: sessionId,
      stopRequestId: stopRequestId,
      recoveryReason: json['recovery_reason']?.toString() ?? 'user_stop',
      claimRequired: json['claim_required'] == true,
      claimedBy: json['claimed_by']?.toString(),
      inputs: (json['inputs'] as List? ?? json['items'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => RecoveredInput.fromJson(Map<String, dynamic>.from(row)))
          .toList(growable: false),
    );
  }

  @override
  List<Object?> get props => [
    sessionId,
    stopRequestId,
    inputs,
    recoveryReason,
    claimRequired,
    claimedBy,
  ];
}
