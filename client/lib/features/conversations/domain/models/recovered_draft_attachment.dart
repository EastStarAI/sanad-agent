import 'package:equatable/equatable.dart';

/// Metadata-only attachment restored into a draft.
///
/// Unlike a composer attachment, this never carries bytes, a path, or a local
/// file handle. It points at one still-staged daemon row and the opaque recovery
/// grant that authorizes moving it on submit. A malformed persisted row is
/// dropped individually so one bad entry can never invalidate the whole draft.
class RecoveredDraftAttachment extends Equatable {
  final String grantId;
  final String attachmentId;
  final String safeName;
  final String mimeType;
  final String kind;
  final int byteSize;
  final int order;

  const RecoveredDraftAttachment({
    required this.grantId,
    required this.attachmentId,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
    required this.order,
  });

  static RecoveredDraftAttachment? tryParse(Object? value) {
    if (value is! Map) return null;
    final attachmentId = value['attachmentId']?.toString().trim() ?? '';
    final safeName = value['safeName']?.toString().trim() ?? '';
    if (attachmentId.isEmpty || safeName.isEmpty) return null;
    return RecoveredDraftAttachment(
      grantId: value['grantId']?.toString().trim() ?? '',
      attachmentId: attachmentId,
      safeName: safeName,
      mimeType: value['mimeType']?.toString() ?? '',
      kind: value['kind']?.toString() == 'image' ? 'image' : 'file',
      byteSize: (value['byteSize'] as num?)?.toInt() ?? 0,
      order: (value['order'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'grantId': grantId,
    'attachmentId': attachmentId,
    'safeName': safeName,
    'mimeType': mimeType,
    'kind': kind,
    'byteSize': byteSize,
    'order': order,
  };

  @override
  List<Object?> get props => [
    grantId,
    attachmentId,
    safeName,
    mimeType,
    kind,
    byteSize,
    order,
  ];
}
