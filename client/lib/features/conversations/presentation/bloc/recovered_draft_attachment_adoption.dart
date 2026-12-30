import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';

final RegExp _opaqueMediaId = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
final RegExp _mimeType = RegExp(r'^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$');
final RegExp _sha256 = RegExp(r'^[a-f0-9]{64}$');

/// The media descriptor the existing attachment media route can fetch for one
/// recovered file, or null when the Agent published no usable identity.
UserMessageAttachment? recoveredMediaAttachment(RecoveredAttachment attachment) {
  if (!_opaqueMediaId.hasMatch(attachment.id) || !_opaqueMediaId.hasMatch(attachment.mediaId)) return null;
  if (!_mimeType.hasMatch(attachment.mimeType) || !_sha256.hasMatch(attachment.sha256)) return null;
  if (attachment.byteSize <= 0 || attachment.safeName.isEmpty) return null;
  if ((attachment.kind == 'image') != attachment.mimeType.startsWith('image/')) return null;
  return UserMessageAttachment(
    id: attachment.id,
    mediaId: attachment.mediaId,
    safeName: attachment.safeName,
    mimeType: attachment.mimeType,
    sizeBytes: attachment.byteSize,
    sha256: attachment.sha256,
    isImage: attachment.kind == 'image',
    isAvailable: true,
  );
}

/// Loads one recovered file through the existing attachment media route.
///
/// Returns null when its bytes can no longer be read: the Agent staged a file
/// that its media route no longer serves, or no loader identity exists.
Future<Uint8List?> loadRecoveredAttachmentBytes(
  RecoveredAttachment attachment, {
  required String sessionId,
  required UserAttachmentMediaLoader? loader,
}) async {
  final media = recoveredMediaAttachment(attachment);
  if (loader == null || media == null) return null;
  try {
    final bytes = await loader.loadAttachment(attachment: media, sessionId: sessionId).bytes;
    return bytes.isEmpty ? null : bytes;
  } on Object {
    return null;
  }
}

/// A recovered file whose bytes are gone stays in the composer named, failed
/// and without bytes: it is never sent and the user can remove it.
DraftAttachment unavailableRecoveredAttachment(RecoveredAttachment attachment) {
  final name = attachment.safeName.split(RegExp(r'[/\\]')).last.trim();
  return DraftAttachment(
    id: const Uuid().v4(),
    name: name.isEmpty || name == '.' || name == '..' ? 'attachment' : name,
    bytes: Uint8List(0),
    source: DraftAttachmentSource.recovered,
    status: DraftAttachmentStatus.failed,
  );
}
