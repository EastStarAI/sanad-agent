import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

/// One committed root user row for an idle Send.
class IdleRootCommit {
  final Message message;

  /// False when the request identity already owned a durable row; the row is
  /// reused instead of appended again.
  final bool inserted;

  const IdleRootCommit({required this.message, required this.inserted});
}

/// The root user row stored with idle admission ownership.
///
/// [prepare] reads and validates any staged attachments outside the
/// admission transaction, exactly like the ordinary attachment admission
/// contract; [commitInTransaction] appends the root row and claims those
/// attachment rows inside the caller's admission transaction so ownership and
/// the message commit or roll back together.
class IdleRootAdmission {
  final String sessionId;
  final String? requestId;
  final String content;
  final DateTime receivedAt;
  final List<String> attachmentIds;
  final List<UserAttachment> attachments;
  final SessionManager sessionManager;
  final AttachmentStore? attachmentStore;

  IdleRootAdmission._({
    required this.sessionId,
    required this.requestId,
    required this.content,
    required this.receivedAt,
    required this.attachmentIds,
    required this.attachments,
    required this.sessionManager,
    required this.attachmentStore,
  });

  factory IdleRootAdmission.prepare({
    required SessionManager sessionManager,
    required AttachmentStore? attachmentStore,
    required String sessionId,
    required String? requestId,
    required String content,
    required DateTime receivedAt,
    required List<String> attachmentIds,
  }) {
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
    return IdleRootAdmission._(
      sessionId: sessionId,
      requestId: requestId,
      content: content,
      receivedAt: receivedAt,
      attachmentIds: attachmentIds,
      attachments: attachments,
      sessionManager: sessionManager,
      attachmentStore: store,
    );
  }

  IdleRootCommit commitInTransaction(AgentStateTransaction transaction) {
    final candidate = Message(
      role: MessageRole.user,
      content: content,
      attachments: attachments,
      metadata: {
        if (requestId != null && requestId!.isNotEmpty) 'request_id': requestId,
        'received_at': receivedAt.toUtc().toIso8601String(),
      },
    );
    final commit = sessionManager.appendRootUserMessage(sessionId, candidate);
    if (attachmentIds.isNotEmpty) {
      attachmentStore!.claimAdmissionRows(
        transaction,
        sessionId: sessionId,
        admissionId: requestId!,
        attachmentIds: attachmentIds,
        messageId: MessageHistoryIdentity.read(commit.message).messageId,
      );
    }
    return IdleRootCommit(message: commit.message, inserted: commit.inserted);
  }
}
