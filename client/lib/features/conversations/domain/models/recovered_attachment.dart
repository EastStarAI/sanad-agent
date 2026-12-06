import 'package:equatable/equatable.dart';

/// One still-staged file restored with a recovered input.
///
/// The daemon emits metadata only: the client never receives a path, and the
/// bytes remain owned by the agent until the input is resubmitted.
class RecoveredAttachment extends Equatable {
  final String id;
  final String safeName;
  final String mimeType;
  final String kind;
  final int byteSize;

  const RecoveredAttachment({
    required this.id,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
  });

  factory RecoveredAttachment.fromJson(Map<String, dynamic> json) =>
      RecoveredAttachment(
        id: json['attachment_id']?.toString() ?? '',
        safeName: json['safe_name']?.toString() ?? '',
        mimeType: json['mime_type']?.toString() ?? '',
        kind: json['kind']?.toString() ?? '',
        byteSize: (json['byte_size'] as num?)?.toInt() ?? 0,
      );

  @override
  List<Object?> get props => [id, safeName, mimeType, kind, byteSize];
}
