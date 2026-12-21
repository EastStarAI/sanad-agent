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

  const StopRecoveryAttachment({
    required this.id,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
  });

  factory StopRecoveryAttachment.fromJson(Map<String, dynamic> json) {
    return StopRecoveryAttachment(
      id: json['attachment_id']?.toString() ?? '',
      safeName: json['safe_name']?.toString() ?? '',
      mimeType: json['mime_type']?.toString() ?? '',
      kind: json['kind']?.toString() ?? '',
      byteSize: (json['byte_size'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'attachment_id': id,
    'safe_name': safeName,
    'mime_type': mimeType,
    'kind': kind,
    'byte_size': byteSize,
  };
}
