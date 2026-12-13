import 'dart:typed_data';

import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_restored_preview.dart';

/// The verified identity and retained pixels of the files this composer sent.
///
/// A submitted file is known to the daemon by the id its admission returned;
/// the composer keeps that mapping per draft scope so a recovered row can take
/// over the row it already owns instead of rendering twice. Thumbnails are
/// memory-only, bounded, and keyed by the same device/session/attachment id.
final class ComposerRestoredAttachmentLedger {
  ComposerRestoredAttachmentLedger({ComposerRestoredPreviewCache? previews})
    : _previews = previews ?? ComposerRestoredPreviewCache.shared;

  final ComposerRestoredPreviewCache _previews;
  final Map<String, Map<String, String>> _admittedByDraftId = {};

  /// Records the daemon id of each submitted file of one admission.
  ///
  /// The reply is in wire order and the composer's own byte files are its last
  /// entries, so the last `attachments.length` ids are exactly the submitted
  /// rows. A reply shorter than that is ignored: identity is never guessed.
  Map<String, String>? record({
    required String scope,
    required List<DraftAttachment> attachments,
    required List<String> admittedIds,
  }) {
    if (attachments.isEmpty || admittedIds.length < attachments.length) {
      return null;
    }
    final freshIds = admittedIds.sublist(admittedIds.length - attachments.length);
    final admitted = _admittedByDraftId.putIfAbsent(scope, () => <String, String>{});
    final mapping = <String, String>{};
    for (var index = 0; index < attachments.length; index++) {
      final attachment = attachments[index];
      final daemonId = freshIds[index];
      admitted[attachment.id] = daemonId;
      mapping[attachment.id] = daemonId;
    }
    return mapping;
  }

  /// Retains a bounded thumbnail for every image in [attachments] that the
  /// daemon admitted. Undecodable bytes simply produce no preview.
  Future<void> retainThumbnails({
    required String deviceId,
    required String sessionId,
    required List<DraftAttachment> attachments,
    required Map<String, String> daemonIdByDraftId,
  }) async {
    for (final attachment in attachments) {
      if (!attachment.isImage) continue;
      final daemonId = daemonIdByDraftId[attachment.id];
      if (daemonId == null) continue;
      final thumbnail = await buildComposerThumbnail(attachment.bytes);
      if (thumbnail == null) continue;
      _previews.put(
        ComposerRestoredPreviewCache.keyFor(
          deviceId: deviceId,
          sessionId: sessionId,
          attachmentId: daemonId,
        ),
        thumbnail,
      );
    }
  }

  /// Whether any of [draftIds] was already admitted in [scope].
  ///
  /// A row stays here from its admission until the daemon canonically accepts
  /// it (the row leaves the composer) or a recovered row takes it over. While
  /// it is here, sending the same draft row again would mint a second
  /// admission for bytes the daemon may already own under the earlier one.
  bool holdsAdmission(String scope, Iterable<String> draftIds) {
    final admitted = _admittedByDraftId[scope];
    if (admitted == null || admitted.isEmpty) return false;
    for (final id in draftIds) {
      if (admitted.containsKey(id)) return true;
    }
    return false;
  }

  /// The pause to report when resending [attachments] would race a recovery.
  ///
  /// A row that this composer already admitted is the one identity the daemon
  /// may own twice: the earlier admission's staged bytes can come back as a
  /// recovered row after a Stop or a restart, while the same draft row is still
  /// here. Re-admitting it under a new request id surfaces the same file twice
  /// and lets a later send carry both identities. While [recoveryPending] says
  /// the daemon's recovery is recorded but not projected, the send waits;
  /// nothing is dropped, and once the recovery lands the row is collapsed into
  /// the recovered one and the send is available again.
  ///
  /// [recoveryPending] is read from the persisted draft, never from a timer:
  /// the pending marker is written before the Stop command is dispatched and
  /// cleared by the projection or by a failed attempt.
  DraftAttachmentError? recoveryProjectionPause({
    required String scope,
    required Iterable<DraftAttachment> attachments,
    required bool recoveryPending,
  }) {
    if (!recoveryPending) return null;
    if (!holdsAdmission(scope, attachments.map((attachment) => attachment.id))) {
      return null;
    }
    return const DraftAttachmentError(
      DraftAttachmentErrorKind.recoveryProjectionPending,
    );
  }

  /// Removes the submitted rows that a recovered row now owns.
  ///
  /// Identity is the exact daemon id in the same draft scope, never a name or a
  /// size comparison, so a distinct file added after the send is preserved.
  Set<String> collapse({
    required String scope,
    required Set<String> recoveredIds,
  }) {
    final admitted = _admittedByDraftId[scope];
    if (admitted == null || admitted.isEmpty || recoveredIds.isEmpty) {
      return const {};
    }
    final collapsed = {
      for (final entry in admitted.entries)
        if (recoveredIds.contains(entry.value)) entry.key,
    };
    if (collapsed.isEmpty) return const {};
    for (final id in collapsed) {
      admitted.remove(id);
    }
    if (admitted.isEmpty) _admittedByDraftId.remove(scope);
    return collapsed;
  }

  /// The recovered rows of [scope] whose preview this Client still holds.
  Set<String> previewIds({
    required String deviceId,
    required String sessionId,
    required String scope,
    required List<RecoveredDraftAttachment> recovered,
  }) {
    final ids = <String>{};
    for (final row in recovered) {
      final key = ComposerRestoredPreviewCache.keyFor(
        deviceId: deviceId,
        sessionId: sessionId,
        attachmentId: row.attachmentId,
      );
      if (_previews.get(key) != null) ids.add(row.attachmentId);
    }
    pruneScope(
      scope,
      keep: {...ids, for (final row in recovered) row.attachmentId},
    );
    return ids;
  }

  /// Drops previews of [scope] that no rail row references any more.
  void pruneScope(String scope, {Iterable<String> keep = const []}) {
    final separator = scope.indexOf('\u0000');
    if (separator < 0) return;
    final deviceId = scope.substring(0, separator);
    final sessionId = scope.substring(separator + 1);
    if (sessionId.isEmpty) return;
    _previews.removeScope(
      deviceId,
      sessionId,
      keep: {
        ...keep,
        for (final daemonId in (_admittedByDraftId[scope] ?? const <String, String>{}).values)
          daemonId,
      },
    );
  }

  /// Forgets the identity of rows that left the composer.
  void forget(String scope, Iterable<String> draftIds) {
    final admitted = _admittedByDraftId[scope];
    if (admitted == null) return;
    for (final id in draftIds) {
      admitted.remove(id);
    }
    if (admitted.isEmpty) _admittedByDraftId.remove(scope);
  }

  Uint8List? preview(String deviceId, String sessionId, String attachmentId) =>
      _previews.get(
        ComposerRestoredPreviewCache.keyFor(
          deviceId: deviceId,
          sessionId: sessionId,
          attachmentId: attachmentId,
        ),
      );
}
