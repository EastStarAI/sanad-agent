/// One still-staged attachment restored with a recovered input.
///
/// The payload is additive: an older daemon never emits it, an older client
/// ignores it, and a daemon reading an outcome stored before this field
/// existed simply restores text only.
class StopRecoveryAttachment {
  final String id;
  final String safeName;
  final String mimeType;
  final String kind;
  final int byteSize;

  /// Public media identity and digest of the staged payload, so the Client can
  /// fetch the same bytes through the existing attachment media route and
  /// re-admit them with the next message. Outcomes stored before these fields
  /// existed restore their file as unavailable instead of silently.
  final String mediaId;
  final String sha256;

  const StopRecoveryAttachment({
    required this.id,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
    this.mediaId = '',
    this.sha256 = '',
  });

  factory StopRecoveryAttachment.fromJson(Map<String, dynamic> json) {
    return StopRecoveryAttachment(
      id: json['attachment_id']?.toString() ?? '',
      safeName: json['safe_name']?.toString() ?? '',
      mimeType: json['mime_type']?.toString() ?? '',
      kind: json['kind']?.toString() ?? '',
      byteSize: (json['byte_size'] as num?)?.toInt() ?? 0,
      mediaId: json['media_id']?.toString() ?? '',
      sha256: json['sha256']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'attachment_id': id,
    'safe_name': safeName,
    'mime_type': mimeType,
    'kind': kind,
    'byte_size': byteSize,
    if (mediaId.isNotEmpty) 'media_id': mediaId,
    if (sha256.isNotEmpty) 'sha256': sha256,
  };
}
