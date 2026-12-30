import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_fork_commit_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

/// Prepares the root user row stored with idle admission ownership.
///
/// Returns null when the Send carries neither text nor staged attachments.
/// Validation and staged attachment loading happen outside the admission
/// transaction, exactly like ordinary attachment admission. The returned
/// callback appends (or reuses) the root row and claims those attachment rows
/// inside the caller's admission transaction so ownership and the message
/// commit or roll back together.
RootUserMessageCommit Function(AgentStateTransaction)? prepareIdleRootAdmission({
  required SessionManager sessionManager,
  required AttachmentStore? attachmentStore,
  required String sessionId,
  required String? requestId,
  required String content,
  required DateTime receivedAt,
  required List<String> attachmentIds,
}) {
  if (content.isEmpty && attachmentIds.isEmpty) return null;
  if (attachmentIds.isNotEmpty && (requestId == null || requestId.isEmpty)) {
    throw StateError('Attachment admission requires a request identity.');
  }
  final store = attachmentStore;
  final attachments = attachmentIds.isEmpty
      ? const <UserAttachment>[]
      : (store ??
                (throw StateError(
                  'Attachment admission requires an attachment store.',
                )))
            .loadAdmission(
              sessionId: sessionId,
              admissionId: requestId!,
              attachmentIds: attachmentIds,
            );
  return (transaction) {
    final candidate = Message(
      role: MessageRole.user,
      content: content,
      attachments: attachments,
      metadata: {
        if (requestId != null && requestId.isNotEmpty) 'request_id': requestId,
        'received_at': receivedAt.toUtc().toIso8601String(),
      },
    );
    final commit = sessionManager.appendRootUserMessage(sessionId, candidate);
    if (attachmentIds.isNotEmpty) {
      store!.claimAdmissionRows(
        transaction,
        sessionId: sessionId,
        admissionId: requestId!,
        attachmentIds: attachmentIds,
        messageId: MessageHistoryIdentity.read(commit.message).messageId,
      );
    }
    return commit;
  };
}
