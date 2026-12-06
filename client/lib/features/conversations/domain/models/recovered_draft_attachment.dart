import 'package:equatable/equatable.dart';

/// Which authenticated command field carries the admission actor.
///
/// Both values are client-generated capabilities the daemon already compared
/// when it acknowledged the recovery: the owner token for a user stop, and the
/// claim id this client presented for a daemon-restart outcome. The actor is
/// replayed on re-admission only; it never broadens who may claim.
enum RecoveredAttachmentActor {
  owner('recovery_owner_token'),
  claim('claimant_id');

  const RecoveredAttachmentActor(this.wireField);

  /// The canonical command field that carries this actor.
  final String wireField;

  static RecoveredAttachmentActor? tryParse(Object? value) => switch (value) {
    'owner' => RecoveredAttachmentActor.owner,
    'claim' => RecoveredAttachmentActor.claim,
    _ => null,
  };
}

/// Metadata-only attachment restored into a draft.
///
/// Unlike a composer attachment, this never carries bytes, a path, or a local
/// file handle. It points at one still-staged daemon row and the opaque recovery
/// grant that authorizes moving it on submit. A malformed persisted row is
/// dropped individually so one bad entry can never invalidate the whole draft.
///
/// A row is [isRestorable] only after the correlated acknowledgement linked an
/// opaque grant to it. Until then the file stays visible and removable but is
/// reported as not restored instead of being invented, guessed, or sent.
class RecoveredDraftAttachment extends Equatable {
  /// The Stop outcome this file was surfaced with.
  final String stopRequestId;

  /// Opaque, server-minted grant that authorizes exactly one re-admission.
  final String grantId;

  /// Opaque actor that acknowledged the outcome; replayed, never derived.
  final String actorToken;
  final RecoveredAttachmentActor? actorKind;

  final String attachmentId;
  final String safeName;
  final String mimeType;
  final String kind;
  final int byteSize;
  final int order;

  const RecoveredDraftAttachment({
    required this.stopRequestId,
    required this.grantId,
    required this.actorToken,
    required this.actorKind,
    required this.attachmentId,
    required this.safeName,
    required this.mimeType,
    required this.kind,
    required this.byteSize,
    required this.order,
  });

  /// A file surfaced before its grant was linked.
  factory RecoveredDraftAttachment.surfaced({
    required String stopRequestId,
    required String attachmentId,
    required String safeName,
    required String mimeType,
    required String kind,
    required int byteSize,
    required int order,
  }) => RecoveredDraftAttachment(
    stopRequestId: stopRequestId,
    grantId: '',
    actorToken: '',
    actorKind: null,
    attachmentId: attachmentId,
    safeName: safeName,
    mimeType: mimeType,
    kind: kind,
    byteSize: byteSize,
    order: order,
  );

  bool get isImage => kind == 'image';

  /// Whether this row can be re-admitted on submit.
  bool get isRestorable =>
      grantId.trim().isNotEmpty &&
      actorToken.trim().isNotEmpty &&
      actorKind != null &&
      attachmentId.trim().isNotEmpty;

  RecoveredDraftAttachment withGrant({
    required String grantId,
    required String actorToken,
    required RecoveredAttachmentActor actorKind,
  }) => RecoveredDraftAttachment(
    stopRequestId: stopRequestId,
    grantId: grantId,
    actorToken: actorToken,
    actorKind: actorKind,
    attachmentId: attachmentId,
    safeName: safeName,
    mimeType: mimeType,
    kind: kind,
    byteSize: byteSize,
    order: order,
  );

  static RecoveredDraftAttachment? tryParse(Object? value) {
    if (value is! Map) return null;
    final attachmentId = value['attachmentId']?.toString().trim() ?? '';
    final safeName = value['safeName']?.toString().trim() ?? '';
    if (attachmentId.isEmpty || safeName.isEmpty) return null;
    return RecoveredDraftAttachment(
      stopRequestId: value['stopRequestId']?.toString().trim() ?? '',
      grantId: value['grantId']?.toString().trim() ?? '',
      actorToken: value['actorToken']?.toString().trim() ?? '',
      actorKind: RecoveredAttachmentActor.tryParse(value['actorKind']),
      attachmentId: attachmentId,
      safeName: safeName,
      mimeType: value['mimeType']?.toString() ?? '',
      kind: value['kind']?.toString() == 'image' ? 'image' : 'file',
      byteSize: (value['byteSize'] as num?)?.toInt() ?? 0,
      order: (value['order'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'stopRequestId': stopRequestId,
    'grantId': grantId,
    'actorToken': actorToken,
    if (actorKind != null) 'actorKind': actorKind!.name,
    'attachmentId': attachmentId,
    'safeName': safeName,
    'mimeType': mimeType,
    'kind': kind,
    'byteSize': byteSize,
    'order': order,
  };

  @override
  List<Object?> get props => [
    stopRequestId,
    grantId,
    actorToken,
    actorKind,
    attachmentId,
    safeName,
    mimeType,
    kind,
    byteSize,
    order,
  ];
}
