import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';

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

/// One in-flight recovered file read, with the cancel handle that stops a
/// discarded draft or deleted conversation from finishing the transfer.
class RecoveredAttachmentLoad {
  const RecoveredAttachmentLoad({required this.bytes, required this.cancel});

  final Future<Uint8List?> bytes;
  final void Function() cancel;
}

/// Starts one recovered file read through the existing attachment media route.
///
/// Returns null when the Agent published no usable media identity or no loader
/// exists; a read that fails or yields no bytes settles to null so the file
/// stays named as unavailable instead of being dropped.
RecoveredAttachmentLoad? startRecoveredAttachmentLoad(
  RecoveredAttachment attachment, {
  required String sessionId,
  required UserAttachmentMediaLoader? loader,
}) {
  final media = recoveredMediaAttachment(attachment);
  if (loader == null || media == null) return null;
  final ViewImageMediaLoad load;
  try {
    load = loader.loadAttachment(attachment: media, sessionId: sessionId);
  } on Object {
    return null;
  }
  Future<Uint8List?> settle() async {
    try {
      final bytes = await load.bytes;
      return bytes.isEmpty ? null : bytes;
    } on Object {
      return null;
    }
  }

  return RecoveredAttachmentLoad(bytes: settle(), cancel: load.cancel);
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

/// Applies one recovered draft's files to its own device/session scope.
///
/// Admission policy and content duplicates are decided from the descriptor
/// before any bytes are read, so a file already present or over the limit
/// costs no transfer. A file that is not taken stays named in its scope as an
/// unavailable tile even while another conversation is on screen. In-flight
/// reads are tracked per scope and cancelled when that draft is discarded or
/// its conversation is deleted.
class RecoveredDraftAttachmentAdopter {
  RecoveredDraftAttachmentAdopter({
    required this.readScopeAttachments,
    required this.writeScopeAttachments,
    required this.addAttachment,
    required this.reportRejection,
    required this.isClosed,
    required this.scopeKeyFor,
    UserAttachmentMediaLoader? Function(String agentId)? attachmentMediaLoaderFor,
  }) : _attachmentMediaLoaderFor = attachmentMediaLoaderFor;

  final List<DraftAttachment> Function(String scope) readScopeAttachments;
  final void Function(String scope, List<DraftAttachment> attachments) writeScopeAttachments;
  final Future<DraftAttachmentAdmission> Function({
    required String name,
    required Uint8List bytes,
    required DraftAttachmentSource source,
    required Capability capability,
    required String scope,
  })
  addAttachment;
  final void Function(String scope, DraftAttachmentError error) reportRejection;
  final bool Function() isClosed;
  final String Function(String agentId, String sessionId) scopeKeyFor;
  final UserAttachmentMediaLoader? Function(String agentId)? _attachmentMediaLoaderFor;
  final Map<String, Set<_TrackedRecoveredAttachmentLoad>> _loads = {};

  Future<void> adopt(RecoveredDraftAttachments recovered) async {
    if (recovered.attachments.isEmpty) return;
    final scope = scopeKeyFor(recovered.agentId, recovered.sessionId);
    final loader = _attachmentMediaLoaderFor?.call(recovered.agentId);
    final current = readScopeAttachments(scope);
    final seen = <({int size, String digest})>{
      for (final item in current)
        (size: item.sizeBytes, digest: sha256.convert(item.bytes).toString()),
    };
    var count = current.length;
    var totalBytes = current.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    final accepted = <RecoveredAttachment>[];
    final notTakenTiles = <DraftAttachment>[];
    DraftAttachmentError? rejectionError;
    for (final attachment in recovered.attachments) {
      final key = (size: attachment.byteSize, digest: attachment.sha256);
      if (!seen.add(key)) continue;
      final rejection = DraftAttachmentPolicy.check(
        capability: recovered.capability,
        existingCount: count,
        existingBytes: totalBytes,
        nextBytes: attachment.byteSize,
      );
      if (rejection != null) {
        rejectionError ??= rejection;
        notTakenTiles.add(unavailableRecoveredAttachment(attachment));
        continue;
      }
      count += 1;
      totalBytes += attachment.byteSize;
      accepted.add(attachment);
    }
    for (final attachment in accepted) {
      if (isClosed()) return;
      final load = startRecoveredAttachmentLoad(
        attachment,
        sessionId: recovered.sessionId,
        loader: loader,
      );
      if (load == null) {
        notTakenTiles.add(unavailableRecoveredAttachment(attachment));
        continue;
      }
      final tracked = _track(scope, load);
      final bytes = await load.bytes;
      _untrack(scope, tracked);
      if (isClosed() || tracked.cancelled) return;
      if (bytes == null) {
        notTakenTiles.add(unavailableRecoveredAttachment(attachment));
        continue;
      }
      final admission = await addAttachment(
        name: attachment.safeName,
        bytes: bytes,
        source: DraftAttachmentSource.recovered,
        capability: recovered.capability,
        scope: scope,
      );
      if (isClosed()) return;
      if (admission.kind == DraftAttachmentAdmissionKind.rejected) {
        rejectionError ??= admission.error;
        notTakenTiles.add(unavailableRecoveredAttachment(attachment));
      }
    }
    if (isClosed()) return;
    if (notTakenTiles.isNotEmpty) {
      writeScopeAttachments(scope, [...readScopeAttachments(scope), ...notTakenTiles]);
    }
    if (rejectionError != null) reportRejection(scope, rejectionError);
  }

  void cancelScope(String scope) {
    final loads = _loads.remove(scope);
    if (loads == null) return;
    for (final tracked in loads) {
      tracked.cancel();
    }
  }

  void cancelAll() {
    for (final scope in _loads.keys.toList(growable: false)) {
      cancelScope(scope);
    }
  }

  _TrackedRecoveredAttachmentLoad _track(String scope, RecoveredAttachmentLoad load) {
    final tracked = _TrackedRecoveredAttachmentLoad(load);
    (_loads[scope] ??= <_TrackedRecoveredAttachmentLoad>{}).add(tracked);
    return tracked;
  }

  void _untrack(String scope, _TrackedRecoveredAttachmentLoad tracked) {
    final loads = _loads[scope];
    if (loads == null) return;
    loads.remove(tracked);
    if (loads.isEmpty) _loads.remove(scope);
  }
}

class _TrackedRecoveredAttachmentLoad {
  _TrackedRecoveredAttachmentLoad(this.load);

  final RecoveredAttachmentLoad load;
  bool cancelled = false;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    load.cancel();
  }
}
