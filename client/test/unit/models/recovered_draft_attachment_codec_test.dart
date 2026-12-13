import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/persistence/conversation_cache_codec.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';

void main() {
  const codec = ConversationCacheCodec();
  const key = 'device-a|session-a';

  ConversationDraft draft({
    List<RecoveredDraftAttachment> recovered = const [],
    String text = 'draft text',
  }) => ConversationDraft(
    text: text,
    workspaceId: null,
    providerId: null,
    model: null,
    thinkingMode: null,
    permissionMode: null,
    stopRecoveryOwnerTokens: const {'stop-1': 'owner-token'},
    recoveredAttachments: recovered,
    updatedAt: DateTime.utc(2026, 7, 15, 10),
  );

  DeviceConversationCacheSnapshot snapshot(ConversationDraft value) =>
      DeviceConversationCacheSnapshot(
        activeDeviceId: 'device-a',
        contexts: const {},
        sessionDrafts: {key: value},
      );

  const first = RecoveredDraftAttachment(
    stopRequestId: 'stop-1',
    grantId: 'grant-1',
    actorToken: 'owner-token',
    actorKind: RecoveredAttachmentActor.owner,
    attachmentId: 'att-1',
    safeName: 'report.pdf',
    mimeType: 'application/pdf',
    kind: 'file',
    byteSize: 1200,
    order: 0,
  );
  const second = RecoveredDraftAttachment(
    stopRequestId: 'stop-1',
    grantId: 'grant-1',
    actorToken: 'owner-token',
    actorKind: RecoveredAttachmentActor.owner,
    attachmentId: 'att-2',
    safeName: 'photo.png',
    mimeType: 'image/png',
    kind: 'image',
    byteSize: 340,
    order: 1,
  );

  test('recovered files survive encode and reopen with their grant', () {
    final decoded = codec.decode(
      codec.encode(snapshot(draft(recovered: const [first, second]))),
    );
    final restored = decoded.sessionDrafts[key]!;
    expect(restored.text, 'draft text');
    expect(restored.recoveredAttachments, const [first, second]);
    expect(restored.stopRecoveryOwnerTokens, {'stop-1': 'owner-token'});
    // The replayable grant, its stop, and the actor that earned it all survive,
    // so a restarted client can still re-admit without re-deriving authority.
    expect(restored.recoveredAttachments.first.grantId, 'grant-1');
    expect(restored.recoveredAttachments.first.actorToken, 'owner-token');
    expect(
      restored.recoveredAttachments.first.actorKind,
      RecoveredAttachmentActor.owner,
    );
    expect(restored.recoveredAttachments.first.isRestorable, isTrue);
  });

  test('an older blob without recovered files restores text only', () {
    final raw = jsonDecode(codec.encode(snapshot(draft()))) as Map<String, dynamic>;
    raw['v'] = 4;
    final drafts = raw['sessionDrafts'] as Map<String, dynamic>;
    (drafts[key] as Map<String, dynamic>).remove('recoveredAttachments');
    final restored = codec.decode(jsonEncode(raw)).sessionDrafts[key]!;
    expect(restored.text, 'draft text');
    expect(restored.recoveredAttachments, isEmpty);
  });

  test('malformed rows drop individually and never discard the text', () {
    final raw = jsonDecode(
      codec.encode(snapshot(draft(recovered: const [first]))),
    ) as Map<String, dynamic>;
    final drafts = raw['sessionDrafts'] as Map<String, dynamic>;
    (drafts[key] as Map<String, dynamic>)['recoveredAttachments'] = [
      first.toJson(),
      {'grantId': 'grant-2', 'safeName': 'missing-id.txt'},
      {'grantId': 'grant-3', 'attachmentId': 'att-3', 'safeName': ''},
    ];
    final restored = codec.decode(jsonEncode(raw)).sessionDrafts[key]!;
    expect(restored.text, 'draft text');
    expect(restored.recoveredAttachments, const [first]);
  });
}
